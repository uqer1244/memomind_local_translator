import Foundation
import AVFoundation
import Accelerate

enum StreamProfile: String, Codable, Sendable {
    case media
    case conversation
    case lecture

    var endSilenceFrames: Int {
        switch self {
        case .media: return 12        // 240ms
        case .conversation: return 35 // 700ms
        case .lecture: return 60      // 1,200ms
        }
    }

    var softBreakMinFrames: Int {
        switch self {
        case .media: return 70        // 1.4s
        case .conversation, .lecture: return Int.max
        }
    }

    var softBreakSilenceFrames: Int {
        switch self {
        case .media: return 6         // 120ms brief breath
        case .conversation, .lecture: return Int.max
        }
    }

    var maxSegmentFrames: Int {
        switch self {
        case .media: return 145       // 2.9s hard cap for continuous video speech
        case .conversation: return 600 // 12s
        case .lecture: return 800      // 16s
        }
    }

    var interimMinFrames: Int {
        switch self {
        case .media: return 9999
        case .conversation: return 80  // 1.6s
        case .lecture: return 90       // 1.8s
        }
    }

    var interimStepFrames: Int {
        switch self {
        case .media: return 9999
        case .conversation: return 110 // 2.2s
        case .lecture: return 125      // 2.5s
        }
    }

    var minSpeechFrames: Int {
        switch self {
        case .media: return 12 // 240ms
        case .conversation, .lecture: return 15 // 300ms
        }
    }

    static func parse(_ raw: String?) -> StreamProfile {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return .conversation
        }
        if raw == "media" || raw == "video" || raw == "youtube" {
            return .media
        }
        if raw == "lecture" || raw == "meeting" {
            return .lecture
        }
        return .conversation
    }
}

struct StreamStartRequest: Decodable, Sendable {
    let lang: String?
    let target: String?
    let profile: String?
    let interimEnabled: Bool?
    let engine: String?
    let appleMode: String?
}

struct StreamStartResponse: Codable, Sendable {
    let ok: Bool
    let sessionId: String
    let profile: String
    let interimEnabled: Bool
    let engine: String
    let appleMode: String?
}

struct StreamCaptionEvent: Codable, Sendable {
    let kind: String // "interim" | "final"
    let engine: String
    let segmentId: Int
    let revision: Int
    let text: String
    let translatedText: String?
    let language: String?
    let targetLanguage: String?
    let asrMs: Int
    let translateMs: Int?
    let elapsedMs: Int
    let audioSec: Double
    let rtfx: Double
    let translationError: String?
}

struct StreamChunkResponse: Codable, Sendable {
    let ok: Bool
    let sessionId: String
    let vadState: String // "silence" | "speaking"
    let rms: Double
    let segmentId: Int
    let speechMs: Int
    let queueDepth: Int
    let events: [StreamCaptionEvent]
}

struct StreamStopResponse: Codable, Sendable {
    let ok: Bool
    let sessionId: String
    let events: [StreamCaptionEvent]
}

enum RealtimeStreamError: LocalizedError {
    case sessionNotFound(String)
    case modelNotLoaded

    var errorDescription: String? {
        switch self {
        case .sessionNotFound(let id):
            return "스트림 세션을 찾을 수 없습니다: \(id)"
        case .modelNotLoaded:
            return "CoreML 모델이 아직 로드되지 않았습니다."
        }
    }
}

/// Persistent CoreAudio Opus stream decoder preserving packet boundary state across chunks.
final class PersistentAudioDecoder {
    private var converter: AVAudioConverter?
    private var opusFormat: AVAudioFormat?
    private var pcmFormat: AVAudioFormat?
    private var compBuffer: AVAudioCompressedBuffer?

    private func ensureOpusDecoder() throws -> (AVAudioConverter, AVAudioFormat, AVAudioCompressedBuffer) {
        if let converter, let pcmFormat, let compBuffer {
            return (converter, pcmFormat, compBuffer)
        }
        var opusAsbd = AudioStreamBasicDescription(
            mSampleRate: 16000,
            mFormatID: kAudioFormatOpus,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: 320,
            mBytesPerFrame: 0,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 0,
            mReserved: 0
        )
        guard let opus = AVAudioFormat(streamDescription: &opusAsbd),
              let pcm = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 16000,
                channels: 1,
                interleaved: false
              ),
              let conv = AVAudioConverter(from: opus, to: pcm) else {
            throw ASREngineError.invalidAudioData("CoreAudio Opus 스트림 디코더 초기화 실패")
        }
        let buf = AVAudioCompressedBuffer(format: opus, packetCapacity: 1, maximumPacketSize: 1275)
        self.opusFormat = opus
        self.pcmFormat = pcm
        self.converter = conv
        self.compBuffer = buf
        return (conv, pcm, buf)
    }

    func decodeChunk(_ data: Data) throws -> [Float] {
        guard !data.isEmpty else { return [] }

        let isGMOP = data.count >= 4 &&
            data[data.startIndex] == 0x47 && // G
            data[data.startIndex + 1] == 0x4D && // M
            data[data.startIndex + 2] == 0x4F && // O
            data[data.startIndex + 3] == 0x50 // P

        if isGMOP {
            return try decodeGMOP(data)
        }

        // Raw 16kHz mono little-endian Int16 PCM fallback.
        guard data.count >= 2 && data.count % 2 == 0 else {
            throw ASREngineError.invalidAudioData("유효하지 않은 스트림 오디오 데이터 (\(data.count)B)")
        }
        let sampleCount = data.count / 2
        var samples = [Float](repeating: 0, count: sampleCount)
        data.withUnsafeBytes { rawBuffer in
            for i in 0..<sampleCount {
                let lo = UInt16(rawBuffer[i * 2])
                let hi = UInt16(rawBuffer[i * 2 + 1])
                let value = Int16(bitPattern: lo | (hi << 8))
                samples[i] = Float(value) / 32768.0
            }
        }
        return samples
    }

    private func decodeGMOP(_ data: Data) throws -> [Float] {
        let (conv, pcm, compBuffer) = try ensureOpusDecoder()
        var offset = data.startIndex + 4
        let end = data.endIndex
        var allSamples: [Float] = []

        while offset < end {
            guard end - offset >= 2 else {
                throw ASREngineError.invalidAudioData("GMOP 길이 헤더가 잘렸습니다.")
            }
            let hi = Int(data[offset])
            let lo = Int(data[offset + 1])
            let packetLen = (hi << 8) | lo
            offset += 2

            guard packetLen >= 1 && packetLen <= 1275 else {
                throw ASREngineError.invalidAudioData("유효하지 않은 Opus 패킷 길이: \(packetLen)")
            }
            guard end - offset >= packetLen else {
                throw ASREngineError.invalidAudioData("GMOP 패킷 데이터가 잘렸습니다.")
            }

            let packetSlice = data[offset..<(offset + packetLen)]
            offset += packetLen

            packetSlice.withUnsafeBytes { rawBuf in
                guard let src = rawBuf.baseAddress else { return }
                memcpy(compBuffer.data, src, packetLen)
            }
            compBuffer.byteLength = UInt32(packetLen)
            compBuffer.packetCount = 1
            if let pd = compBuffer.packetDescriptions {
                pd[0] = AudioStreamPacketDescription(
                    mStartOffset: 0,
                    mVariableFramesInPacket: 0,
                    mDataByteSize: UInt32(packetLen)
                )
            }

            guard let outBuffer = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 960) else {
                throw ASREngineError.invalidAudioData("Opus 출력 PCM 버퍼 생성 실패")
            }

            var provided = false
            var convError: NSError?
            let status = conv.convert(to: outBuffer, error: &convError) { _, outStatus in
                if provided {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                provided = true
                outStatus.pointee = .haveData
                return compBuffer
            }

            if let convError {
                throw ASREngineError.invalidAudioData("Opus 디코드 실패: \(convError.localizedDescription)")
            }
            if status == .error {
                throw ASREngineError.invalidAudioData("Opus 디코더 오류 상태")
            }
            if outBuffer.frameLength > 0, let ch = outBuffer.floatChannelData?[0] {
                allSamples.append(contentsOf: UnsafeBufferPointer(start: ch, count: Int(outBuffer.frameLength)))
            }
        }

        return allSamples
    }
}

/// Adaptive energy VAD segmenter operating on 20ms (320-sample @ 16kHz) frames.
struct AdaptiveSpeechSegmenter {
    static let frameSize = 320 // 20ms @ 16kHz
    private static let prerollMaxFrames = 15 // 300ms
    private static let startConsecutiveFrames = 3 // 60ms
    private static let trailingPadFrames = 5 // 100ms

    struct SegmentPayload: Sendable {
        let segmentId: Int
        let samples: [Float]
    }

    struct StepOutput: Sendable {
        var interimSnapshots: [SegmentPayload] = []
        var finalSegments: [SegmentPayload] = []
    }

    let profile: StreamProfile
    let interimEnabled: Bool

    private var residual: [Float] = []
    private var preroll: [[Float]] = []
    private var noiseFloor: Float = 0.008
    private var consecutiveStartFrames: Int = 0

    private(set) var isSpeaking: Bool = false
    private(set) var currentSegmentId: Int = 0
    private(set) var lastRms: Double = 0

    private var segmentSamples: [Float] = []
    private var segmentFrames: Int = 0
    private var activeSpeechFrames: Int = 0
    private var trailingSilenceFrames: Int = 0
    private var lastInterimFrame: Int = 0

    var currentSpeechMs: Int {
        isSpeaking ? segmentFrames * 20 : 0
    }

    init(profile: StreamProfile, interimEnabled: Bool) {
        self.profile = profile
        self.interimEnabled = interimEnabled
        self.lastInterimFrame = -profile.interimStepFrames
    }

    mutating func push(samples: [Float]) -> StepOutput {
        var output = StepOutput()
        guard !samples.isEmpty else { return output }

        residual.append(contentsOf: samples)
        var cursor = 0
        let total = residual.count

        while total - cursor >= Self.frameSize {
            let frame = Array(residual[cursor..<(cursor + Self.frameSize)])
            cursor += Self.frameSize
            processFrame(frame, output: &output)
        }

        if cursor > 0 {
            residual.removeFirst(cursor)
        }
        return output
    }

    mutating func flush() -> SegmentPayload? {
        guard isSpeaking else { return nil }
        defer { resetSegmentBuffer() }

        guard activeSpeechFrames >= profile.minSpeechFrames else {
            return nil
        }
        let trimmed = trimTrailingSilence(segmentSamples, trailingSilenceFrames: trailingSilenceFrames)
        guard !trimmed.isEmpty else { return nil }
        return SegmentPayload(segmentId: currentSegmentId, samples: trimmed)
    }

    private mutating func processFrame(_ frame: [Float], output: inout StepOutput) {
        var rmsValue: Float = 0
        vDSP_rmsqv(frame, 1, &rmsValue, vDSP_Length(frame.count))
        lastRms = Double(rmsValue)

        let startThreshold = max(0.014, noiseFloor * 2.6)
        let keepThreshold = max(0.010, noiseFloor * 1.9)

        if !isSpeaking {
            // Update noise floor EMA during silence only.
            let clamped = min(rmsValue, 0.06)
            let updated = 0.96 * noiseFloor + 0.04 * clamped
            noiseFloor = min(max(updated, 0.003), 0.05)

            preroll.append(frame)
            if preroll.count > Self.prerollMaxFrames {
                preroll.removeFirst(preroll.count - Self.prerollMaxFrames)
            }

            if rmsValue >= startThreshold {
                consecutiveStartFrames += 1
                if consecutiveStartFrames >= Self.startConsecutiveFrames {
                    isSpeaking = true
                    currentSegmentId += 1
                    segmentSamples.removeAll(keepingCapacity: true)
                    for pre in preroll {
                        segmentSamples.append(contentsOf: pre)
                    }
                    segmentFrames = preroll.count
                    activeSpeechFrames = consecutiveStartFrames
                    trailingSilenceFrames = 0
                    lastInterimFrame = -profile.interimStepFrames
                    consecutiveStartFrames = 0
                    preroll.removeAll(keepingCapacity: true)
                }
            } else {
                consecutiveStartFrames = 0
            }
            return
        }

        // Speaking state
        segmentSamples.append(contentsOf: frame)
        segmentFrames += 1

        if rmsValue >= keepThreshold {
            trailingSilenceFrames = 0
            activeSpeechFrames += 1
        } else {
            trailingSilenceFrames += 1
        }

        let reachedEndSilence = trailingSilenceFrames >= profile.endSilenceFrames
        let reachedSoftBreak = segmentFrames >= profile.softBreakMinFrames &&
            trailingSilenceFrames >= profile.softBreakSilenceFrames
        let reachedMaxLength = segmentFrames >= profile.maxSegmentFrames

        if reachedEndSilence || reachedSoftBreak || reachedMaxLength {
            // Preserve a tiny overlap when hard-splitting mid-sentence so the next chunk keeps its onset.
            var overlapFrames: [[Float]] = []
            if reachedMaxLength && !reachedEndSilence && !reachedSoftBreak {
                let tailCount = Self.frameSize * 5
                if segmentSamples.count >= tailCount {
                    let start = segmentSamples.count - tailCount
                    for i in 0..<5 {
                        let s = start + i * Self.frameSize
                        overlapFrames.append(Array(segmentSamples[s..<(s + Self.frameSize)]))
                    }
                }
            }
            let trimmed = trimTrailingSilence(segmentSamples, trailingSilenceFrames: trailingSilenceFrames)
            let hadEnoughSpeech = activeSpeechFrames >= profile.minSpeechFrames
            let segId = currentSegmentId
            resetSegmentBuffer()
            if !overlapFrames.isEmpty {
                preroll = overlapFrames
            }
            if hadEnoughSpeech && !trimmed.isEmpty {
                output.finalSegments.append(SegmentPayload(segmentId: segId, samples: trimmed))
            }
            return
        }

        if interimEnabled &&
            trailingSilenceFrames < 10 &&
            segmentFrames >= profile.interimMinFrames &&
            (segmentFrames - lastInterimFrame) >= profile.interimStepFrames {
            lastInterimFrame = segmentFrames
            output.interimSnapshots.append(SegmentPayload(segmentId: currentSegmentId, samples: segmentSamples))
        }
    }

    private func trimTrailingSilence(_ samples: [Float], trailingSilenceFrames: Int) -> [Float] {
        let excessFrames = max(0, trailingSilenceFrames - Self.trailingPadFrames)
        let trimSamples = excessFrames * Self.frameSize
        if trimSamples <= 0 || trimSamples >= samples.count {
            return samples
        }
        return Array(samples.prefix(samples.count - trimSamples))
    }

    private mutating func resetSegmentBuffer() {
        isSpeaking = false
        segmentSamples.removeAll(keepingCapacity: false)
        segmentFrames = 0
        activeSpeechFrames = 0
        trailingSilenceFrames = 0
        lastInterimFrame = -profile.interimStepFrames
        consecutiveStartFrames = 0
        preroll.removeAll(keepingCapacity: true)
    }
}

actor RealtimeStreamManager {
    private final class SessionState {
        let id: String
        let backend: ASRBackend
        let lang: String?
        let target: String?
        let profile: StreamProfile
        let interimEnabled: Bool
        let decoder = PersistentAudioDecoder()
        var segmenter: AdaptiveSpeechSegmenter
        var pendingEvents: [StreamCaptionEvent] = []
        var segmentRevisions: [Int: Int] = [:]
        var pendingFinalSegmentIds: Set<Int> = []
        var finalizedSegmentIds: Set<Int> = []
        var interimInFlight: Bool = false
        var finalTask: Task<Void, Never>?
        var pendingFinalCount: Int = 0
        var cancelled: Bool = false
        var lastTouch: Date = Date()

        // Apple SpeechAnalyzer continuous live streaming state
        var appleLiveSession: AnyObject? = nil
        var liveNormalizedLang: String = "en"
        var liveCommittedUnits: Int = 0
        var liveNextSegmentId: Int = 1
        var liveCurrentInterimSegId: Int = 1
        var liveLastVolatileTail: String = ""
        var livePendingInterimText: String? = nil
        var liveInterimTranslating: Bool = false
        var liveInterimDebounceTask: Task<Void, Never>? = nil
        var liveFinalTask: Task<Void, Never>? = nil
        var liveAppState: String = "active"
        var liveSpeechStartTime: CFAbsoluteTime = 0
        var liveLastRms: Double = 0
        var liveTotalAudioSec: Double = 0
        var liveCachedKey: String = ""
        var liveCachedTarget: String? = nil
        var liveCachedOutcome: LiveTranslationOutcome? = nil
        var liveInFlightKey: String = ""
        var liveInFlightTarget: String? = nil
        var liveInFlightTask: Task<LiveTranslationOutcome, Never>? = nil
        var liveCommittedTailAnchor: [String] = []
        var livePendingFinals: [(segmentId: Int, text: String)] = []
        var liveFinalBatchRunning: Bool = false

        init(id: String, backend: ASRBackend, lang: String?, target: String?, profile: StreamProfile, interimEnabled: Bool) {
            self.id = id
            self.backend = backend
            self.lang = lang
            self.target = target
            self.profile = profile
            self.interimEnabled = interimEnabled
            self.segmenter = AdaptiveSpeechSegmenter(profile: profile, interimEnabled: interimEnabled)
        }
    }

    private static let sessionTTLSec: TimeInterval = 120

    private let asrEngine: ASREngine
    private let translationService: AppleTranslationService
    private let onFinalCaption: (@MainActor @Sendable (ASRRunResult) -> Void)?
    private let onInterimCaption: (@MainActor @Sendable (
        _ source: String,
        _ translated: String,
        _ sourceLang: String?,
        _ targetLang: String?,
        _ elapsedMs: Int
    ) -> Void)?
    private let onStreamActiveChange: (@MainActor @Sendable (Bool) -> Void)?

    private var sessions: [String: SessionState] = [:]

    init(
        asrEngine: ASREngine,
        translationService: AppleTranslationService,
        onFinalCaption: (@MainActor @Sendable (ASRRunResult) -> Void)? = nil,
        onInterimCaption: (@MainActor @Sendable (
            _ source: String,
            _ translated: String,
            _ sourceLang: String?,
            _ targetLang: String?,
            _ elapsedMs: Int
        ) -> Void)? = nil,
        onStreamActiveChange: (@MainActor @Sendable (Bool) -> Void)? = nil
    ) {
        self.asrEngine = asrEngine
        self.translationService = translationService
        self.onFinalCaption = onFinalCaption
        self.onInterimCaption = onInterimCaption
        self.onStreamActiveChange = onStreamActiveChange
    }

    func startSession(
        lang: String?,
        target: String?,
        profile: StreamProfile,
        interimEnabled: Bool,
        backend: ASRBackend? = nil,
        appleMode: AppleLiveMode = .dictation
    ) async throws -> StreamStartResponse {
        pruneExpiredSessions()
        let selectedBackend = await {
            if let backend { return backend }
            return await asrEngine.currentBackend()
        }()
        let modelState = await asrEngine.state(for: selectedBackend)
        guard case .ready = modelState else {
            throw RealtimeStreamError.modelNotLoaded
        }

        let normalizedLang = (lang?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty || $0.lowercased() == "auto" ? nil : $0
        }
        let normalizedTarget = target.flatMap { AppleTranslationService.normalizeLanguageIdentifier($0) }

        let sessionId = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        var effectiveInterim = interimEnabled
        let session = SessionState(
            id: sessionId,
            backend: selectedBackend,
            lang: normalizedLang,
            target: normalizedTarget,
            profile: profile,
            interimEnabled: effectiveInterim
        )

        if selectedBackend == .apple {
            if #available(iOS 26.0, *) {
                let live = try await asrEngine.createAppleLiveStream(
                    language: normalizedLang,
                    mode: appleMode,
                    onTranscript: { [weak self] text, isFinal in
                        guard let self else { return }
                        Task {
                            await self.handleLiveTranscript(sessionId: sessionId, text: text, isFinal: isFinal)
                        }
                    }
                )
                try await live.start()
                session.appleLiveSession = live
                session.liveNormalizedLang = live.normalizedLang
                session.liveSpeechStartTime = CFAbsoluteTimeGetCurrent()
                effectiveInterim = interimEnabled
            }
        }

        sessions[sessionId] = session

        // Warm the translation pair now so the first caption does not wait 2-3s
        // for a cold TranslationSession, then keep it warm: the framework drops an
        // idle session after ~45s and re-creating it costs the same 2-3s.
        if let warmTarget = normalizedTarget {
            let warmSource = normalizedLang ?? session.liveNormalizedLang
            let warmAppState = session.liveAppState
            let service = translationService
            Task.detached { [weak self] in
                await service.warm(source: warmSource, target: warmTarget, appState: warmAppState)
                while true {
                    try? await Task.sleep(nanoseconds: Self.liveKeepWarmNs)
                    guard let self, await self.isSessionAlive(sessionId) else { return }
                    await service.warm(source: warmSource, target: warmTarget, appState: warmAppState)
                }
            }
        }

        if let cb = onStreamActiveChange {
            Task { @MainActor in cb(true) }
        }

        return StreamStartResponse(
            ok: true,
            sessionId: sessionId,
            profile: profile.rawValue,
            interimEnabled: effectiveInterim,
            engine: selectedBackend.rawValue,
            appleMode: selectedBackend == .apple ? appleMode.rawValue : nil
        )
    }

    func ingestChunk(sessionId: String, data: Data, appState: String) throws -> StreamChunkResponse {
        guard let session = sessions[sessionId], !session.cancelled else {
            throw RealtimeStreamError.sessionNotFound(sessionId)
        }
        session.lastTouch = Date()
        session.liveAppState = appState

        let samples = try session.decoder.decodeChunk(data)

        if #available(iOS 26.0, *),
           let live = session.appleLiveSession as? any AppleLiveStreaming {
            var rmsValue: Float = 0
            if !samples.isEmpty {
                vDSP_rmsqv(samples, 1, &rmsValue, vDSP_Length(samples.count))
                live.feed(samples: samples)
            }
            session.liveLastRms = Double(rmsValue)
            session.liveTotalAudioSec += Double(samples.count) / 16000.0
            let events = drainEvents(session: session)
            return StreamChunkResponse(
                ok: true,
                sessionId: sessionId,
                vadState: rmsValue >= 0.012 ? "speaking" : "silence",
                rms: (session.liveLastRms * 10000).rounded() / 10000,
                segmentId: session.liveCurrentInterimSegId,
                speechMs: Int(session.liveTotalAudioSec * 1000),
                queueDepth: session.pendingFinalCount + (session.liveInterimTranslating ? 1 : 0),
                events: events
            )
        }

        let step = session.segmenter.push(samples: samples)

        for seg in step.finalSegments {
            enqueueFinal(session: session, payload: seg, appState: appState)
        }

        // Only run interim snapshots when idle to prevent queue buildup and never block final segments.
        if let latestInterim = step.interimSnapshots.last,
           !session.interimInFlight && session.pendingFinalCount == 0 {
            enqueueInterim(session: session, payload: latestInterim, appState: appState)
        }

        let events = drainEvents(session: session)
        return StreamChunkResponse(
            ok: true,
            sessionId: sessionId,
            vadState: session.segmenter.isSpeaking ? "speaking" : "silence",
            rms: (session.segmenter.lastRms * 10000).rounded() / 10000,
            segmentId: session.segmenter.currentSegmentId,
            speechMs: session.segmenter.currentSpeechMs,
            queueDepth: session.pendingFinalCount + (session.interimInFlight ? 1 : 0),
            events: events
        )
    }

    func stopSession(sessionId: String, appState: String) async throws -> StreamStopResponse {
        guard let session = sessions[sessionId] else {
            throw RealtimeStreamError.sessionNotFound(sessionId)
        }
        session.lastTouch = Date()
        session.liveAppState = appState

        if #available(iOS 26.0, *),
           let live = session.appleLiveSession as? any AppleLiveStreaming {
            await live.finish()
            session.appleLiveSession = nil
            await session.liveFinalTask?.value
            let events = drainEvents(session: session)
            sessions.removeValue(forKey: sessionId)
            if sessions.isEmpty, let cb = onStreamActiveChange {
                Task { @MainActor in cb(false) }
            }
            return StreamStopResponse(ok: true, sessionId: sessionId, events: events)
        }

        if let tail = session.segmenter.flush() {
            enqueueFinal(session: session, payload: tail, appState: appState)
        }

        let lastTask = session.finalTask
        await lastTask?.value

        let events = drainEvents(session: session)
        sessions.removeValue(forKey: sessionId)

        if sessions.isEmpty, let cb = onStreamActiveChange {
            Task { @MainActor in cb(false) }
        }

        return StreamStopResponse(ok: true, sessionId: sessionId, events: events)
    }

    func cancelSession(sessionId: String) -> Bool {
        guard let session = sessions.removeValue(forKey: sessionId) else {
            return false
        }
        session.cancelled = true
        session.liveInterimDebounceTask?.cancel()
        session.liveInterimDebounceTask = nil
        session.pendingEvents.removeAll()
        if #available(iOS 26.0, *),
           let live = session.appleLiveSession as? any AppleLiveStreaming {
            session.appleLiveSession = nil
            Task { await live.cancel() }
        }
        if sessions.isEmpty, let cb = onStreamActiveChange {
            Task { @MainActor in cb(false) }
        }
        return true
    }

    // MARK: - Apple SpeechAnalyzer Continuous Live Streaming

    private struct LiveTranslationOutcome: Sendable {
        let translatedText: String?
        let targetLanguage: String?
        let translateMs: Int?
        let translationError: String?
        let availableMemoryMB: Int
    }

    private static let livePunctuationSet: Set<Character> = [
        ".", "?", "!", ",", ";", "。", "？", "！", "、", "，"
    ]

    private static let liveInterimStopwords: Set<String> = [
        "the", "a", "an", "to", "of", "in", "on", "at", "and", "or", "but", "so",
        "is", "are", "was", "were", "it", "i", "we", "you", "they", "he", "she",
        "that", "this", "not", "for", "with"
    ]

    private static let liveEnglishBoundaryWords: Set<String> = [
        "that", "which", "who", "whom", "whose", "where", "when", "while",
        "because", "since", "although", "though", "unless", "until", "if",
        "so", "but", "and", "or", "yet", "for", "with", "without", "from",
        "into", "about", "after", "before", "during", "through", "between",
        "under", "over", "to"
    ]

    private static let jaPostParticles: Set<String> = ["は", "が", "を", "に", "で", "て", "も"]
    private static let jaContinuationNext: Set<String> = [
        "ら", "す", "る", "い", "っ", "ん", "れ", "し", "き", "ま", "な", "の", "て", "で", "た", "だ"
    ]

    private static let zhCutBefore: Set<String> = [
        "但", "而", "并", "和", "与", "或", "因", "所", "如", "当", "在", "把", "被"
    ]
    private static let zhCutAfter: Set<String> = ["了", "吗", "呢", "吧"]

    // Speed-first simultaneous-interpretation tuning. Lower values commit earlier:
    // shorter latency, higher risk of locking in a misrecognized unit.
    private static let liveGuardWords = 1          // trailing words left uncommitted (EN)
    private static let liveGuardCJKChars = 2       // trailing chars left uncommitted (JA/ZH)
    private static let livePunctMinIndex = 1       // min unit index for a punctuation commit (EN)
    private static let liveBoundaryMinUnits = 3    // min units before scanning boundary words (EN)
    private static let liveBoundaryScanStart = 1   // boundary word scan start index (EN)
    private static let liveFallbackMinUnits = 6    // min units before a forced commit (EN)
    private static let liveCJKPunctMinIndex = 3
    private static let liveCJKBoundaryMinUnits = 8
    private static let liveCJKScanStart = 5
    private static let liveCJKFallbackMinUnits = 12
    private static let liveInterimDebounceNs: UInt64 = 15_000_000
    private static let liveKeepWarmNs: UInt64 = 25_000_000_000
    private static let liveCJKInterimMinChars = 3  // 1-2 char CJK tails translate to noise

    private static func shouldTranslateInterim(_ text: String, isCJKNoSpace: Bool) -> Bool {
        guard Self.hasTranslatableContent(text) else { return false }
        if isCJKNoSpace {
            return text.count >= Self.liveCJKInterimMinChars
        }
        let words = text.split(whereSeparator: \.isWhitespace)
        if words.count >= 2 { return true }
        guard let first = words.first else { return false }
        let lower = first.trimmingCharacters(in: .punctuationCharacters).lowercased()
        return first.count >= 3 && !liveInterimStopwords.contains(lower)
    }

    private static func isCJKNoSpaceLanguage(_ lang: String) -> Bool {
        let lower = lang.lowercased()
        return lower.hasPrefix("ja") || lower.hasPrefix("zh")
    }

    private static func splitLiveUnits(_ text: String, isCJKNoSpace: Bool) -> [String] {
        if isCJKNoSpace {
            return Array(text).map(String.init)
        }
        return text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func joinLiveUnits(_ units: [String], isCJKNoSpace: Bool) -> String {
        units.joined(separator: isCJKNoSpace ? "" : " ")
    }

    private static func liveCacheKey(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Normalize trailing period only (preserve '?' and '!' which change meaning).
        while s.hasSuffix(".") || s.hasSuffix("。") {
            s.removeLast()
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s
    }

    private static func normalizeAnchorUnit(_ unit: String) -> String {
        unit.trimmingCharacters(in: .punctuationCharacters).lowercased()
    }

    private static func isPunctuationOnlyUnit(_ unit: String) -> Bool {
        let stripped = unit.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return true }
        return stripped.allSatisfy { livePunctuationSet.contains($0) }
    }

    private static func hasTranslatableContent(_ text: String) -> Bool {
        text.contains { $0.isLetter || $0.isNumber }
    }

    private static func resolveCommittedStartIndex(
        units: [String],
        committedCount: Int,
        anchor: [String],
        isCJKNoSpace: Bool
    ) -> Int {
        guard committedCount > 0, !units.isEmpty else { return 0 }
        guard !anchor.isEmpty else { return min(committedCount, units.count) }

        let normUnits = units.map(normalizeAnchorUnit)
        let normAnchor = anchor.filter { !$0.isEmpty }
        guard !normAnchor.isEmpty else { return min(committedCount, units.count) }

        let candidateSpecs: [(len: Int, radius: Int, allowSingle: Bool)] = isCJKNoSpace
            ? [(4, 8, false), (3, 8, false), (2, 8, false)]
            : [(3, 6, false), (2, 6, false), (1, 3, true)]

        for spec in candidateSpecs {
            guard normAnchor.count >= spec.len else { continue }
            let suffix = Array(normAnchor.suffix(spec.len))
            if spec.len == 1 {
                guard spec.allowSingle,
                      let last = suffix.first,
                      last.count >= 4,
                      !liveInterimStopwords.contains(last) else {
                    continue
                }
            }

            let winStart = max(spec.len, committedCount - spec.radius)
            let winEnd = min(normUnits.count, committedCount + spec.radius)
            guard winStart <= winEnd else { continue }

            var bestEnd: Int? = nil
            var bestDist = Int.max
            for endIdx in winStart...winEnd {
                let startIdx = endIdx - spec.len
                if startIdx >= 0 && Array(normUnits[startIdx..<endIdx]) == suffix {
                    let dist = abs(endIdx - committedCount)
                    if dist < bestDist {
                        bestDist = dist
                        bestEnd = endIdx
                    }
                }
            }
            if let bestEnd {
                return bestEnd
            }
        }

        return min(committedCount, units.count)
    }

    private func handleLiveTranscript(sessionId: String, text: String, isFinal: Bool) {
        guard let session = sessions[sessionId], !session.cancelled else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let isCJKNoSpace = Self.isCJKNoSpaceLanguage(session.liveNormalizedLang)
        let units = Self.splitLiveUnits(trimmed, isCJKNoSpace: isCJKNoSpace)
        var startIdx = Self.resolveCommittedStartIndex(
            units: units,
            committedCount: session.liveCommittedUnits,
            anchor: session.liveCommittedTailAnchor,
            isCJKNoSpace: isCJKNoSpace
        )
        // A segment never starts with punctuation, but after a final resets the
        // committed state the previous sentence's closing mark leaks into the head
        // of the next segment and shows up as ".내일은" in the translation.
        while startIdx < units.count, Self.isPunctuationOnlyUnit(units[startIdx]) {
            startIdx += 1
        }
        var remaining = Array(units[startIdx...])

        if isFinal {
            session.liveInterimDebounceTask?.cancel()
            session.liveInterimDebounceTask = nil
            session.livePendingInterimText = nil
            session.liveLastVolatileTail = ""
            if !remaining.isEmpty {
                let finalText = Self.joinLiveUnits(remaining, isCJKNoSpace: isCJKNoSpace)
                let segId = session.liveCurrentInterimSegId
                session.liveNextSegmentId += 1
                session.liveCurrentInterimSegId = session.liveNextSegmentId
                enqueueLiveFinal(session: session, segmentId: segId, text: finalText)
            }
            session.liveCommittedUnits = 0
            session.liveCommittedTailAnchor.removeAll(keepingCapacity: true)
            return
        }

        // Volatile word-by-word update: CMT/SASST-inspired monotonic clause-boundary micro-commit.
        var commitCount = 0
        if !isCJKNoSpace {
            let guardCount = Self.liveGuardWords
            let safeEnd = max(0, remaining.count - guardCount)
            var lastPunctIdx: Int? = nil
            for idx in 0..<remaining.count {
                if let lastCh = remaining[idx].last, Self.livePunctuationSet.contains(lastCh) {
                    lastPunctIdx = idx
                }
            }
            if let idx = lastPunctIdx, idx >= Self.livePunctMinIndex {
                commitCount = idx + 1
            } else if remaining.count >= Self.liveBoundaryMinUnits && safeEnd > Self.liveBoundaryScanStart {
                var bestBoundary: Int? = nil
                for idx in Self.liveBoundaryScanStart..<safeEnd {
                    let stem = remaining[idx].trimmingCharacters(in: .punctuationCharacters).lowercased()
                    if Self.liveEnglishBoundaryWords.contains(stem) {
                        bestBoundary = idx
                    }
                }
                if let boundaryIdx = bestBoundary {
                    commitCount = boundaryIdx
                } else if remaining.count >= Self.liveFallbackMinUnits {
                    commitCount = remaining.count - guardCount
                }
            } else if remaining.count >= Self.liveFallbackMinUnits {
                commitCount = remaining.count - guardCount
            }
        } else {
            let guardCount = Self.liveGuardCJKChars
            let safeEnd = max(0, remaining.count - guardCount)
            var lastPunctIdx: Int? = nil
            for idx in 0..<remaining.count {
                if let lastCh = remaining[idx].last, Self.livePunctuationSet.contains(lastCh) {
                    lastPunctIdx = idx
                }
            }
            if let idx = lastPunctIdx, idx >= Self.liveCJKPunctMinIndex {
                commitCount = idx + 1
            } else if remaining.count >= Self.liveCJKBoundaryMinUnits && safeEnd > Self.liveCJKScanStart {
                let isJa = session.liveNormalizedLang.lowercased().hasPrefix("ja")
                var bestBoundary: Int? = nil
                for idx in Self.liveCJKScanStart..<safeEnd {
                    if isJa {
                        if Self.jaPostParticles.contains(remaining[idx]),
                           idx + 1 < remaining.count,
                           !Self.jaContinuationNext.contains(remaining[idx + 1]) {
                            bestBoundary = idx + 1
                        }
                    } else {
                        if Self.zhCutAfter.contains(remaining[idx]) {
                            bestBoundary = idx + 1
                        } else if Self.zhCutBefore.contains(remaining[idx]) {
                            bestBoundary = idx
                        }
                    }
                }
                if let boundaryIdx = bestBoundary {
                    commitCount = boundaryIdx
                } else if remaining.count >= Self.liveCJKFallbackMinUnits {
                    commitCount = remaining.count - guardCount
                }
            } else if remaining.count >= Self.liveCJKFallbackMinUnits {
                commitCount = remaining.count - guardCount
            }
        }

        if commitCount > 0 {
            let committedSlice = Array(remaining[0..<commitCount])
            let commitText = Self.joinLiveUnits(committedSlice, isCJKNoSpace: isCJKNoSpace)
            session.liveCommittedUnits = startIdx + commitCount
            session.liveCommittedTailAnchor.append(contentsOf: committedSlice.map(Self.normalizeAnchorUnit))
            if session.liveCommittedTailAnchor.count > 4 {
                session.liveCommittedTailAnchor = Array(session.liveCommittedTailAnchor.suffix(4))
            }
            let segId = session.liveCurrentInterimSegId
            session.liveNextSegmentId += 1
            session.liveCurrentInterimSegId = session.liveNextSegmentId
            enqueueLiveFinal(session: session, segmentId: segId, text: commitText)
            remaining = Array(remaining[commitCount...])
            if remaining.isEmpty {
                session.liveInterimDebounceTask?.cancel()
                session.liveInterimDebounceTask = nil
                session.livePendingInterimText = nil
            }
        }

        if session.interimEnabled {
            let tailText = Self.joinLiveUnits(remaining, isCJKNoSpace: isCJKNoSpace)
            let allowInterim = session.target == nil
                || Self.shouldTranslateInterim(tailText, isCJKNoSpace: isCJKNoSpace)
            if allowInterim && !tailText.isEmpty && tailText != session.liveLastVolatileTail {
                session.liveLastVolatileTail = tailText
                session.livePendingInterimText = tailText
                if session.target == nil {
                    // Raw STT mode (no translation): emit immediately for accurate latency measurement.
                    kickLiveInterimTranslator(session: session)
                } else {
                    // Coalesce rapid 1ms volatile bursts so Apple Translation only runs on the latest phrase.
                    session.liveInterimDebounceTask?.cancel()
                    let sid = session.id
                    session.liveInterimDebounceTask = Task {
                        try? await Task.sleep(nanoseconds: Self.liveInterimDebounceNs)
                        guard !Task.isCancelled else { return }
                        await self.flushDebouncedInterim(sessionId: sid)
                    }
                }
            }
        }
    }

    private func flushDebouncedInterim(sessionId: String) {
        guard let session = sessions[sessionId], !session.cancelled else { return }
        session.liveInterimDebounceTask = nil
        kickLiveInterimTranslator(session: session)
    }

    private func kickLiveInterimTranslator(session: SessionState) {
        guard !session.liveInterimTranslating else { return }
        guard let nextText = session.livePendingInterimText, !nextText.isEmpty else { return }
        session.livePendingInterimText = nil
        session.liveInterimTranslating = true

        let sessionId = session.id
        let segId = session.liveCurrentInterimSegId
        let sourceLang = session.liveNormalizedLang
        let target = session.target
        let appState = session.liveAppState
        let cacheKey = Self.liveCacheKey(nextText)

        let translationTask = Task<LiveTranslationOutcome, Never> {
            if let target {
                do {
                    let tr = try await self.translationService.translate(
                        text: nextText,
                        source: sourceLang,
                        target: target,
                        appState: appState
                    )
                    return LiveTranslationOutcome(
                        translatedText: tr.translatedText,
                        targetLanguage: tr.targetLanguage,
                        translateMs: tr.elapsedMs,
                        translationError: nil,
                        availableMemoryMB: tr.availableMemoryMB
                    )
                } catch {
                    return LiveTranslationOutcome(
                        translatedText: nil,
                        targetLanguage: target,
                        translateMs: nil,
                        translationError: error.localizedDescription,
                        availableMemoryMB: NetworkUtils.availableMemoryMB()
                    )
                }
            }
            return LiveTranslationOutcome(
                translatedText: nil,
                targetLanguage: nil,
                translateMs: nil,
                translationError: nil,
                availableMemoryMB: NetworkUtils.availableMemoryMB()
            )
        }

        session.liveInFlightKey = cacheKey
        session.liveInFlightTarget = target
        session.liveInFlightTask = translationTask

        Task {
            let outcome = await translationTask.value
            self.finishLiveInterim(
                sessionId: sessionId,
                segmentId: segId,
                sourceText: nextText,
                cacheKey: cacheKey,
                sourceLang: sourceLang,
                targetLang: target,
                outcome: outcome
            )
        }
    }

    private func finishLiveInterim(
        sessionId: String,
        segmentId: Int,
        sourceText: String,
        cacheKey: String,
        sourceLang: String,
        targetLang: String?,
        outcome: LiveTranslationOutcome
    ) {
        guard let session = sessions[sessionId] else { return }
        session.liveInterimTranslating = false
        if session.liveInFlightKey == cacheKey {
            session.liveInFlightKey = ""
            session.liveInFlightTarget = nil
            session.liveInFlightTask = nil
        }
        if outcome.translationError == nil,
           let translated = outcome.translatedText,
           !translated.isEmpty {
            session.liveCachedKey = cacheKey
            session.liveCachedTarget = targetLang
            session.liveCachedOutcome = outcome
        }
        if !session.cancelled && !session.finalizedSegmentIds.contains(segmentId) {
            let nextRev = (session.segmentRevisions[segmentId] ?? 0) + 1
            session.segmentRevisions[segmentId] = nextRev
            session.pendingEvents.append(StreamCaptionEvent(
                kind: "interim",
                engine: "apple",
                segmentId: segmentId,
                revision: nextRev,
                text: sourceText,
                translatedText: outcome.translatedText,
                language: sourceLang,
                targetLanguage: outcome.targetLanguage ?? targetLang,
                asrMs: 0,
                translateMs: outcome.translateMs,
                elapsedMs: outcome.translateMs ?? 0,
                audioSec: 0,
                rtfx: 0,
                translationError: outcome.translationError
            ))
            if let cb = onInterimCaption {
                let tr = outcome.translatedText ?? ""
                let tgt = outcome.targetLanguage ?? targetLang
                let ms = outcome.translateMs ?? 0
                Task { @MainActor in
                    cb(sourceText, tr, sourceLang, tgt, ms)
                }
            }
        }
        if !session.cancelled && session.livePendingInterimText != nil {
            kickLiveInterimTranslator(session: session)
        }
    }

    private func enqueueLiveFinal(session: SessionState, segmentId: Int, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        session.pendingFinalSegmentIds.insert(segmentId)
        session.pendingFinalCount += 1

        guard Self.hasTranslatableContent(trimmed) else {
            finishFinal(sessionId: session.id, segmentId: segmentId, result: nil)
            return
        }

        session.livePendingFinals.append((segmentId: segmentId, text: trimmed))

        // One drain loop per session. While it runs, later finals only queue up and
        // are translated together in the next batch instead of waiting behind each other.
        guard !session.liveFinalBatchRunning else { return }
        session.liveFinalBatchRunning = true

        let previous = session.liveFinalTask
        let sessionId = session.id
        let task = Task {
            await previous?.value
            await self.drainLiveFinals(sessionId: sessionId)
        }
        session.liveFinalTask = task
    }

    private func drainLiveFinals(sessionId: String) async {
        while let session = sessions[sessionId], !session.cancelled {
            let batch = session.livePendingFinals
            guard !batch.isEmpty else { break }
            session.livePendingFinals.removeAll(keepingCapacity: true)

            let outcomes = await translateLiveBatch(session: session, texts: batch.map(\.text))
            for (item, outcome) in zip(batch, outcomes) {
                let result = makeLiveFinalResult(
                    text: item.text,
                    sourceLang: session.liveNormalizedLang,
                    appState: session.liveAppState,
                    outcome: outcome
                )
                finishFinal(sessionId: sessionId, segmentId: item.segmentId, result: result)
            }
        }
        sessions[sessionId]?.liveFinalBatchRunning = false
    }

    private func translateLiveBatch(session: SessionState, texts: [String]) async -> [LiveTranslationOutcome] {
        let sourceLang = session.liveNormalizedLang
        let target = session.target
        let appState = session.liveAppState

        guard let target else {
            return texts.map { _ in
                LiveTranslationOutcome(
                    translatedText: nil,
                    targetLanguage: nil,
                    translateMs: nil,
                    translationError: nil,
                    availableMemoryMB: NetworkUtils.availableMemoryMB()
                )
            }
        }

        if texts.count == 1 {
            let outcome = await translateLiveSingle(
                session: session,
                text: texts[0],
                source: sourceLang,
                target: target,
                appState: appState
            )
            return [outcome]
        }

        // Fragments that piled up while a request was in flight go out as one
        // newline-joined call: one round trip instead of N, and each fragment keeps
        // the context of its neighbours, which short fragments lose on their own.
        do {
            let tr = try await translationService.translate(
                text: texts.joined(separator: "\n"),
                source: sourceLang,
                target: target,
                appState: appState
            )
            let parts = tr.translatedText
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }

            if parts.count == texts.count {
                return parts.map { part in
                    LiveTranslationOutcome(
                        translatedText: part,
                        targetLanguage: tr.targetLanguage,
                        translateMs: tr.elapsedMs,
                        translationError: nil,
                        availableMemoryMB: tr.availableMemoryMB
                    )
                }
            }
        } catch {
            // Line structure lost or the batch call failed: translate one by one.
        }

        var outcomes: [LiveTranslationOutcome] = []
        outcomes.reserveCapacity(texts.count)
        for text in texts {
            let outcome = await translateLiveSingle(
                session: session,
                text: text,
                source: sourceLang,
                target: target,
                appState: appState
            )
            outcomes.append(outcome)
        }
        return outcomes
    }

    private func translateLiveSingle(
        session: SessionState,
        text: String,
        source: String,
        target: String,
        appState: String
    ) async -> LiveTranslationOutcome {
        let cacheKey = Self.liveCacheKey(text)

        if cacheKey == session.liveCachedKey,
           target == session.liveCachedTarget,
           let hit = session.liveCachedOutcome {
            session.liveCachedKey = ""
            session.liveCachedOutcome = nil
            return LiveTranslationOutcome(
                translatedText: hit.translatedText,
                targetLanguage: hit.targetLanguage ?? target,
                translateMs: 0,
                translationError: hit.translationError,
                availableMemoryMB: hit.availableMemoryMB
            )
        }

        if cacheKey == session.liveInFlightKey,
           target == session.liveInFlightTarget,
           let sharedTask = session.liveInFlightTask {
            let hit = await sharedTask.value
            if hit.translationError == nil, let textHit = hit.translatedText, !textHit.isEmpty {
                return LiveTranslationOutcome(
                    translatedText: textHit,
                    targetLanguage: hit.targetLanguage ?? target,
                    translateMs: 0,
                    translationError: nil,
                    availableMemoryMB: hit.availableMemoryMB
                )
            }
        }

        do {
            let tr = try await translationService.translate(
                text: text,
                source: source,
                target: target,
                appState: appState
            )
            return LiveTranslationOutcome(
                translatedText: tr.translatedText,
                targetLanguage: tr.targetLanguage,
                translateMs: tr.elapsedMs,
                translationError: nil,
                availableMemoryMB: tr.availableMemoryMB
            )
        } catch {
            return LiveTranslationOutcome(
                translatedText: nil,
                targetLanguage: target,
                translateMs: nil,
                translationError: error.localizedDescription,
                availableMemoryMB: NetworkUtils.availableMemoryMB()
            )
        }
    }

    private func makeLiveFinalResult(
        text: String,
        sourceLang: String,
        appState: String,
        outcome: LiveTranslationOutcome
    ) -> ASRRunResult {
        ASRRunResult(
            ok: true,
            engine: "apple",
            text: text,
            elapsedMs: outcome.translateMs ?? 0,
            asrMs: 0,
            translateMs: outcome.translateMs,
            translatedText: outcome.translatedText,
            targetLanguage: outcome.targetLanguage,
            translationError: outcome.translationError,
            audioSec: 0,
            rtfx: 0,
            language: sourceLang,
            appState: appState,
            availableMemoryMB: outcome.availableMemoryMB,
            thermalState: NetworkUtils.thermalStateName(),
            source: "stream_live_final",
            error: nil
        )
    }

    private func isSessionAlive(_ sessionId: String) -> Bool {
        guard let session = sessions[sessionId] else { return false }
        return !session.cancelled
    }

    private func pruneExpiredSessions() {
        let now = Date()
        let expired = sessions.filter { now.timeIntervalSince($0.value.lastTouch) > Self.sessionTTLSec }.map(\.key)
        for key in expired {
            sessions[key]?.cancelled = true
            sessions.removeValue(forKey: key)
        }
    }

    private func shouldContinueInterim(sessionId: String, segmentId: Int) -> Bool {
        guard let session = sessions[sessionId] else { return false }
        return !session.cancelled
            && !session.pendingFinalSegmentIds.contains(segmentId)
            && !session.finalizedSegmentIds.contains(segmentId)
    }

    private func enqueueInterim(
        session: SessionState,
        payload: AdaptiveSpeechSegmenter.SegmentPayload,
        appState: String
    ) {
        session.interimInFlight = true
        let sessionId = session.id
        let backend = session.backend
        let lang = session.lang
        let target = session.target

        Task {
            let result = await self.runInterimPipeline(
                sessionId: sessionId,
                segmentId: payload.segmentId,
                backend: backend,
                samples: payload.samples,
                lang: lang,
                target: target,
                appState: appState
            )
            self.finishInterim(sessionId: sessionId, segmentId: payload.segmentId, result: result)
        }
    }

    private func finishInterim(sessionId: String, segmentId: Int, result: ASRRunResult?) {
        guard let session = sessions[sessionId] else { return }
        session.interimInFlight = false
        guard !session.cancelled,
              !session.pendingFinalSegmentIds.contains(segmentId),
              !session.finalizedSegmentIds.contains(segmentId),
              let result else {
            return
        }
        let trimmed = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let nextRev = (session.segmentRevisions[segmentId] ?? 0) + 1
        session.segmentRevisions[segmentId] = nextRev

        session.pendingEvents.append(StreamCaptionEvent(
            kind: "interim",
            engine: result.engine,
            segmentId: segmentId,
            revision: nextRev,
            text: result.text,
            translatedText: result.translatedText,
            language: result.language,
            targetLanguage: result.targetLanguage,
            asrMs: result.asrMs,
            translateMs: result.translateMs,
            elapsedMs: result.elapsedMs,
            audioSec: result.audioSec,
            rtfx: result.rtfx,
            translationError: result.translationError
        ))
        if let cb = onInterimCaption {
            let src = result.text
            let tr = result.translatedText ?? ""
            let srcLang = result.language
            let tgtLang = result.targetLanguage
            let ms = result.elapsedMs
            Task { @MainActor in
                cb(src, tr, srcLang, tgtLang, ms)
            }
        }
    }

    private func enqueueFinal(
        session: SessionState,
        payload: AdaptiveSpeechSegmenter.SegmentPayload,
        appState: String
    ) {
        session.pendingFinalSegmentIds.insert(payload.segmentId)
        session.pendingFinalCount += 1
        let previous = session.finalTask
        let sessionId = session.id
        let backend = session.backend
        let lang = session.lang
        let target = session.target

        let task = Task {
            await previous?.value
            let result = await self.runPipeline(
                backend: backend,
                samples: payload.samples,
                lang: lang,
                target: target,
                appState: appState,
                source: "stream_final"
            )
            self.finishFinal(sessionId: sessionId, segmentId: payload.segmentId, result: result)
        }
        session.finalTask = task
    }

    private func finishFinal(sessionId: String, segmentId: Int, result: ASRRunResult?) {
        guard let session = sessions[sessionId] else { return }
        session.pendingFinalCount = max(0, session.pendingFinalCount - 1)
        session.finalizedSegmentIds.insert(segmentId)
        guard !session.cancelled, let result else { return }

        let trimmed = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let nextRev = (session.segmentRevisions[segmentId] ?? 0) + 1
        session.segmentRevisions[segmentId] = nextRev

        session.pendingEvents.append(StreamCaptionEvent(
            kind: "final",
            engine: result.engine,
            segmentId: segmentId,
            revision: nextRev,
            text: result.text,
            translatedText: result.translatedText,
            language: result.language,
            targetLanguage: result.targetLanguage,
            asrMs: result.asrMs,
            translateMs: result.translateMs,
            elapsedMs: result.elapsedMs,
            audioSec: result.audioSec,
            rtfx: result.rtfx,
            translationError: result.translationError
        ))

        if let cb = onFinalCaption {
            Task { @MainActor in cb(result) }
        }
    }

    private func drainEvents(session: SessionState) -> [StreamCaptionEvent] {
        guard !session.pendingEvents.isEmpty else { return [] }
        let out = session.pendingEvents
        session.pendingEvents.removeAll(keepingCapacity: true)
        return out
    }

    private func runInterimPipeline(
        sessionId: String,
        segmentId: Int,
        backend: ASRBackend,
        samples: [Float],
        lang: String?,
        target: String?,
        appState: String
    ) async -> ASRRunResult? {
        guard shouldContinueInterim(sessionId: sessionId, segmentId: segmentId) else {
            return nil
        }
        do {
            var result = try await asrEngine.transcribeSamples(
                samples,
                language: lang,
                backend: backend,
                appState: appState,
                source: "stream_interim"
            )
            // Skip Apple Translation if FINAL has already been queued for this segment.
            guard shouldContinueInterim(sessionId: sessionId, segmentId: segmentId) else {
                return nil
            }
            if let target {
                do {
                    let tr = try await translationService.translate(
                        text: result.text,
                        source: result.language,
                        target: target,
                        appState: appState
                    )
                    result = result.withTranslation(
                        translatedText: tr.translatedText,
                        targetLanguage: tr.targetLanguage,
                        translateMs: tr.elapsedMs,
                        translationError: nil,
                        availableMemoryMB: tr.availableMemoryMB
                    )
                } catch {
                    result = result.withTranslation(
                        translatedText: nil,
                        targetLanguage: target,
                        translateMs: nil,
                        translationError: error.localizedDescription
                    )
                }
            }
            return result
        } catch {
            print("[RealtimeStream] pipeline error (stream_interim): \(error.localizedDescription)")
            return nil
        }
    }

    private func runPipeline(
        backend: ASRBackend,
        samples: [Float],
        lang: String?,
        target: String?,
        appState: String,
        source: String
    ) async -> ASRRunResult? {
        do {
            var result = try await asrEngine.transcribeSamples(
                samples,
                language: lang,
                backend: backend,
                appState: appState,
                source: source
            )
            if let target {
                do {
                    let tr = try await translationService.translate(
                        text: result.text,
                        source: result.language,
                        target: target,
                        appState: appState
                    )
                    result = result.withTranslation(
                        translatedText: tr.translatedText,
                        targetLanguage: tr.targetLanguage,
                        translateMs: tr.elapsedMs,
                        translationError: nil,
                        availableMemoryMB: tr.availableMemoryMB
                    )
                } catch {
                    result = result.withTranslation(
                        translatedText: nil,
                        targetLanguage: target,
                        translateMs: nil,
                        translationError: error.localizedDescription
                    )
                }
            }
            return result
        } catch {
            print("[RealtimeStream] pipeline error (\(source)): \(error.localizedDescription)")
            return nil
        }
    }
}
