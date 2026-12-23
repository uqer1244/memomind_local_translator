import Foundation
import AVFoundation
import Accelerate

enum StreamProfile: String, Codable, Sendable {
    case conversation
    case lecture

    var endSilenceFrames: Int {
        switch self {
        case .conversation: return 35 // 700ms
        case .lecture: return 60      // 1,200ms
        }
    }

    var maxSegmentFrames: Int {
        switch self {
        case .conversation: return 600 // 12s
        case .lecture: return 800      // 16s
        }
    }

    var interimMinFrames: Int {
        switch self {
        case .conversation: return 80  // 1.6s
        case .lecture: return 90       // 1.8s
        }
    }

    var interimStepFrames: Int {
        switch self {
        case .conversation: return 110 // 2.2s
        case .lecture: return 125      // 2.5s
        }
    }

    var minSpeechFrames: Int {
        15 // 300ms
    }

    static func parse(_ raw: String?) -> StreamProfile {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return .conversation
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
}

struct StreamStartResponse: Codable, Sendable {
    let ok: Bool
    let sessionId: String
    let profile: String
    let interimEnabled: Bool
    let engine: String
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
    private static let trailingPadFrames = 8 // 160ms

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
        let reachedMaxLength = segmentFrames >= profile.maxSegmentFrames

        if reachedEndSilence || reachedMaxLength {
            let trimmed = trimTrailingSilence(segmentSamples, trailingSilenceFrames: trailingSilenceFrames)
            let hadEnoughSpeech = activeSpeechFrames >= profile.minSpeechFrames
            let segId = currentSegmentId
            resetSegmentBuffer()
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
    private let onStreamActiveChange: (@MainActor @Sendable (Bool) -> Void)?

    private var sessions: [String: SessionState] = [:]

    init(
        asrEngine: ASREngine,
        translationService: AppleTranslationService,
        onFinalCaption: (@MainActor @Sendable (ASRRunResult) -> Void)? = nil,
        onStreamActiveChange: (@MainActor @Sendable (Bool) -> Void)? = nil
    ) {
        self.asrEngine = asrEngine
        self.translationService = translationService
        self.onFinalCaption = onFinalCaption
        self.onStreamActiveChange = onStreamActiveChange
    }

    func startSession(
        lang: String?,
        target: String?,
        profile: StreamProfile,
        interimEnabled: Bool,
        backend: ASRBackend? = nil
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
        let session = SessionState(
            id: sessionId,
            backend: selectedBackend,
            lang: normalizedLang,
            target: normalizedTarget,
            profile: profile,
            interimEnabled: interimEnabled
        )
        sessions[sessionId] = session

        if let cb = onStreamActiveChange {
            Task { @MainActor in cb(true) }
        }

        return StreamStartResponse(
            ok: true,
            sessionId: sessionId,
            profile: profile.rawValue,
            interimEnabled: interimEnabled,
            engine: selectedBackend.rawValue
        )
    }

    func ingestChunk(sessionId: String, data: Data, appState: String) throws -> StreamChunkResponse {
        guard let session = sessions[sessionId], !session.cancelled else {
            throw RealtimeStreamError.sessionNotFound(sessionId)
        }
        session.lastTouch = Date()

        let samples = try session.decoder.decodeChunk(data)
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
        session.pendingEvents.removeAll()
        if sessions.isEmpty, let cb = onStreamActiveChange {
            Task { @MainActor in cb(false) }
        }
        return true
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
