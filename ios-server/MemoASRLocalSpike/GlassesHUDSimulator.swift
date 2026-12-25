import Foundation
import AVFoundation
import UIKit
import SwiftUI

enum HUDDisplayMode: String, CaseIterable, Identifiable, Sendable {
    case both
    case translation

    var id: String { rawValue }

    var label: String {
        switch self {
        case .both: return "원문 + 번역"
        case .translation: return "번역만"
        }
    }
}

enum HUDCaptionFlow: String, CaseIterable, Identifiable, Sendable {
    case rolling
    case fixed

    var id: String { rawValue }

    var label: String {
        switch self {
        case .rolling: return "롤링 넘김"
        case .fixed: return "문장 고정"
        }
    }
}

enum HUDDemoScenario: String, CaseIterable, Identifiable, Sendable {
    case english
    case japanese
    case englishReply
    case japaneseReply

    var id: String { rawValue }

    var label: String {
        switch self {
        case .english: return "영어 (EN→KO)"
        case .japanese: return "일본어 (JA→KO)"
        case .englishReply: return "영어 질문·답변 데모"
        case .japaneseReply: return "일본어 질문·답변 데모"
        }
    }

    var langPair: String {
        switch self {
        case .english, .englishReply: return "EN→KO"
        case .japanese, .japaneseReply: return "JA→KO"
        }
    }

    var sourceCode: String {
        switch self {
        case .english, .englishReply: return "en"
        case .japanese, .japaneseReply: return "ja"
        }
    }
}

struct HUDEventLogItem: Identifiable, Sendable {
    let id = UUID()
    let timestamp: Date
    let kind: String // "interim" | "final"
    let segmentId: Int
    let source: String
    let translated: String
    let translateMs: Int?
    let queueDepth: Int
}

struct HUDRollingLine: Identifiable, Sendable, Equatable {
    let id: UUID
    let text: String
    let sentenceId: Int
    let updatedAt: Date
}

struct HUDRenderSnapshot: Sendable {
    let phase: String
    let statusLabel: String
    let langPair: String
    let elapsedMs: Int
    let source: String
    let translated: String
    let displayMode: HUDDisplayMode
    let captionFlow: HUDCaptionFlow
    let isInterim: Bool
    let vadState: String?
    let rms: Double
    let isRealtime: Bool
    let replyMode: Bool
    let rollingLines: [HUDRollingLine]
    let latestSentenceId: Int
    let exitingLines: [HUDRollingLine]
    let scrollShiftCount: Int
    let previousLineAges: [UUID: Int]
    let scrollProgress: Double
    let enteringLineIds: Set<UUID>
    let enterProgress: Double
    let rollingWaiting: Int
    let rollingProgress: Double
    let readingSpeed: Double
    let liveInterimSource: String
    let liveInterimTranslated: String
    let replyAssist: HUDReplyAssistState
}

enum GlassesHUDTextWrapper {
    static let logicalWidth: CGFloat = 600
    static let logicalHeight: CGFloat = 350
    static let padX: CGFloat = 28
    static let maxTextWidth: CGFloat = logicalWidth - padX * 2 // 544

    static func measureWidth(_ text: String, font: UIFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    static func ellipsize(_ text: String, font: UIFont, maxWidth: CGFloat) -> String {
        var out = text
        while out.count > 1 && measureWidth("\(out)…", font: font) > maxWidth {
            out.removeLast()
        }
        return "\(out)…"
    }

    static func wrapAllLines(text: String, font: UIFont, maxWidth: CGFloat) -> [String] {
        let clean = text
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return [] }

        var lines: [String] = []
        let hasSpaces = clean.contains(" ")
        let units = hasSpaces
            ? clean.split(separator: " ").map(String.init)
            : clean.map(String.init)

        var current = ""
        for unit in units {
            let sep = (hasSpaces && !current.isEmpty) ? " " : ""
            let candidate = current + sep + unit
            if measureWidth(candidate, font: font) <= maxWidth {
                current = candidate
                continue
            }
            if !current.isEmpty {
                lines.append(current)
            }
            if measureWidth(unit, font: font) > maxWidth {
                var chunk = ""
                for ch in unit {
                    let next = chunk + String(ch)
                    if measureWidth(next, font: font) <= maxWidth {
                        chunk = next
                    } else {
                        if !chunk.isEmpty { lines.append(chunk) }
                        chunk = String(ch)
                    }
                }
                current = chunk
            } else {
                current = unit
            }
        }

        if !current.isEmpty {
            lines.append(current)
        }
        return lines
    }

    static func wrapTextLines(text: String, font: UIFont, maxWidth: CGFloat, maxLines: Int) -> [String] {
        let clean = text
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, maxLines > 0 else { return [] }

        var lines: [String] = []
        let hasSpaces = clean.contains(" ")
        let units = hasSpaces
            ? clean.split(separator: " ").map(String.init)
            : clean.map(String.init)

        var current = ""
        for unit in units {
            let sep = (hasSpaces && !current.isEmpty) ? " " : ""
            let candidate = current + sep + unit
            if measureWidth(candidate, font: font) <= maxWidth {
                current = candidate
                continue
            }
            if !current.isEmpty {
                lines.append(current)
                if lines.count == maxLines {
                    lines[maxLines - 1] = ellipsize(lines[maxLines - 1], font: font, maxWidth: maxWidth)
                    return lines
                }
            }
            if measureWidth(unit, font: font) > maxWidth {
                var chunk = ""
                for ch in unit {
                    let next = chunk + String(ch)
                    if measureWidth(next, font: font) <= maxWidth {
                        chunk = next
                    } else {
                        if !chunk.isEmpty {
                            lines.append(chunk)
                            if lines.count == maxLines {
                                lines[maxLines - 1] = ellipsize(lines[maxLines - 1], font: font, maxWidth: maxWidth)
                                return lines
                            }
                        }
                        chunk = String(ch)
                    }
                }
                current = chunk
            } else {
                current = unit
            }
        }

        if !current.isEmpty && lines.count < maxLines {
            lines.append(current)
        }
        return lines
    }

    static func wrapTranslatedLines(_ text: String, displayMode: HUDDisplayMode) -> [String] {
        let size: CGFloat = displayMode == .translation ? 34 : 31
        let font = UIFont.systemFont(ofSize: size, weight: .bold)
        return wrapAllLines(text: text, font: font, maxWidth: maxTextWidth)
    }
}

enum LocalMicStreamError: LocalizedError {
    case permissionDenied
    case formatUnavailable
    case engineUnavailable

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "마이크 권한이 거부되었습니다. 설정에서 마이크 권한을 허용하세요."
        case .formatUnavailable:
            return "16kHz PCM 오디오 변환기를 초기화하지 못했습니다."
        case .engineUnavailable:
            return "오디오 입력 장치를 사용할 수 없습니다."
        }
    }
}

/// Captures live iPhone microphone audio as 16kHz mono Int16 PCM in 100ms (3,200B) chunks.
final class LocalMicStreamCapturer: @unchecked Sendable {
    private static let chunkBytes = 3200 // 1,600 samples * 2 bytes = 100ms @ 16kHz

    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    private var pendingBytes = Data()
    private var onChunk: (@Sendable (Data) -> Void)?
    private var running = false

    func start(onChunk: @escaping @Sendable (Data) -> Void) async throws {
        let granted: Bool
        if #available(iOS 17.0, *) {
            granted = await AVAudioApplication.requestRecordPermission()
        } else {
            granted = await withCheckedContinuation { continuation in
                AVAudioSession.sharedInstance().requestRecordPermission { ok in
                    continuation.resume(returning: ok)
                }
            }
        }
        guard granted else {
            throw LocalMicStreamError.permissionDenied
        }

        stop(flush: false)

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            throw LocalMicStreamError.engineUnavailable
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16000,
            channels: 1,
            interleaved: true
        ), let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            throw LocalMicStreamError.formatUnavailable
        }

        lock.lock()
        self.engine = engine
        self.converter = converter
        self.targetFormat = targetFormat
        self.pendingBytes = Data()
        self.onChunk = onChunk
        self.running = true
        lock.unlock()

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            self?.handleTapBuffer(buffer)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            stop(flush: false)
            throw error
        }
    }

    func stop(flush: Bool = true) {
        lock.lock()
        let eng = engine
        let callback = onChunk
        let leftover = flush ? pendingBytes : Data()
        engine = nil
        converter = nil
        targetFormat = nil
        pendingBytes.removeAll(keepingCapacity: false)
        onChunk = nil
        running = false
        lock.unlock()

        if let eng {
            eng.inputNode.removeTap(onBus: 0)
            eng.stop()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        if flush && !leftover.isEmpty && leftover.count >= 2 {
            let alignedCount = leftover.count - (leftover.count % 2)
            if alignedCount > 0 {
                callback?(leftover.prefix(alignedCount))
            }
        }
    }

    private func handleTapBuffer(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        guard running, let converter, let targetFormat, let callback = onChunk else {
            lock.unlock()
            return
        }
        lock.unlock()

        let ratio = targetFormat.sampleRate / max(buffer.format.sampleRate, 1)
        let outCap = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 256
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCap) else {
            return
        }

        var provided = false
        var convError: NSError?
        _ = converter.convert(to: outBuffer, error: &convError) { _, outStatus in
            if provided {
                outStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return buffer
        }

        guard convError == nil,
              outBuffer.frameLength > 0,
              let ch = outBuffer.int16ChannelData?[0] else {
            return
        }

        let byteCount = Int(outBuffer.frameLength) * MemoryLayout<Int16>.size
        let newBytes = Data(bytes: ch, count: byteCount)

        var readyChunks: [Data] = []
        lock.lock()
        pendingBytes.append(newBytes)
        while pendingBytes.count >= Self.chunkBytes {
            readyChunks.append(Data(pendingBytes.prefix(Self.chunkBytes)))
            pendingBytes.removeFirst(Self.chunkBytes)
        }
        lock.unlock()

        for chunk in readyChunks {
            callback(chunk)
        }
    }
}

@MainActor
final class GlassesHUDSimulator: ObservableObject {
    static let sourceLanguageOptions = ["Auto", "English", "Japanese", "Chinese", "Korean", "Spanish", "French", "German"]
    static let targetLanguageOptions = ["Korean", "English", "Japanese", "Chinese", "Off"]

    static let maxVisibleLines = 3
    static let captionHoldOptions: [Int] = [0, 5, 8, 15, 30]
    private static let maxEventLogs = 40
    private static let baseScrollAnimDurationSec = 0.26
    private static let baseEnterAnimDurationSec = 0.22
    private static let terminalPunctRegex = try! NSRegularExpression(pattern: #"[.?!。？！…]["'”’)\]]*$"#)

    // Settings
    @Published var selectedBackend: ASRBackend = .apple
    @Published var appleMode: AppleLiveMode = .dictation
    @Published var sourceLanguage: String = "English" {
        didSet {
            if sourceLanguage != oldValue {
                onSyncLanguage?(sourceLanguage, targetLanguage)
            }
        }
    }
    @Published var targetLanguage: String = "Korean" {
        didSet {
            if targetLanguage != oldValue {
                onSyncLanguage?(sourceLanguage, targetLanguage)
            }
        }
    }
    @Published var profile: StreamProfile = .conversation
    @Published var captionFlow: HUDCaptionFlow = .rolling {
        didSet {
            if captionFlow != oldValue {
                scheduleCaptionExpiration()
            }
        }
    }
    @Published var captionHoldSec: Int = 8 {
        didSet {
            if captionHoldSec != oldValue {
                scheduleCaptionExpiration()
            }
        }
    }
    @Published var displayMode: HUDDisplayMode = .both
    @Published var readingSpeed: Double = 1.0 {
        didSet {
            let clamped = max(0.5, min(4.0, (readingSpeed * 10).rounded() / 10))
            if clamped != readingSpeed {
                readingSpeed = clamped
            }
        }
    }
    @Published var interimEnabled: Bool = true
    @Published var replyAssistEnabled: Bool = true
    @Published var speculativeReplyEnabled: Bool = true
    @Published var replyAssistCount: Int = 2

    // Runtime state
    @Published private(set) var replyAssistState: HUDReplyAssistState = .empty
    @Published private(set) var conversationTurns: [ConversationTurn] = []
    @Published private(set) var isLocalMicActive: Bool = false
    @Published private(set) var isStartingOrStopping: Bool = false
    @Published private(set) var isDemoPlaying: Bool = false
    @Published private(set) var demoLangPairOverride: String? = nil
    @Published private(set) var isMirroringExternal: Bool = false
    @Published private(set) var replyMode: Bool = false
    @Published private(set) var phase: String = "ready"
    @Published private(set) var statusLabel: String = "대기중"
    @Published private(set) var notice: String = "마이크 듣기 또는 자막 흐름 데모로 안경 화면을 확인하세요."
    @Published private(set) var noticeIsError: Bool = false
    @Published private(set) var vadState: String? = nil
    @Published private(set) var rms: Double = 0
    @Published private(set) var source: String = ""
    @Published private(set) var translated: String = ""
    @Published private(set) var elapsedMs: Int = 0
    @Published private(set) var isInterim: Bool = false
    @Published private(set) var liveInterimSource: String = ""
    @Published private(set) var liveInterimTranslated: String = ""
    @Published private(set) var rollingQueue: [HUDRollingLine] = []
    @Published private(set) var exitingLines: [HUDRollingLine] = []
    @Published private(set) var scrollShiftCount: Int = 0
    @Published private(set) var previousLineAges: [UUID: Int] = [:]
    @Published private(set) var scrollProgress: Double = 1.0
    @Published private(set) var enteringLineIds: Set<UUID> = []
    @Published private(set) var enterProgress: Double = 1.0
    @Published private(set) var eventLogs: [HUDEventLogItem] = []

    var ensureEngineReady: (@MainActor (ASRBackend) async throws -> Void)?
    var onSyncLanguage: (@MainActor (String, String) -> Void)?

    private let streamManager: RealtimeStreamManager
    private let localLLMService: LocalLLMService
    private let translationService: AppleTranslationService
    private let micCapturer = LocalMicStreamCapturer()
    private var activeSessionId: String? = nil
    private var chunkTaskChain: Task<Void, Never>? = nil
    private var captureCancelled = false
    private var savedBeforeReply: (source: String, target: String)? = nil
    private var finalizedSegmentKeys: Set<String> = []
    private var suppressedReplySegmentKeys: Set<String> = []
    private var replyCooldownUntil: Date = .distantPast
    private var replyGenerationTask: Task<Void, Never>? = nil
    private var replyDismissTimer: Timer? = nil
    private var replyConfirmTimer: Timer? = nil
    private var speculativeTimer: Timer? = nil
    private var speculativeTask: Task<ReplySuggestResult?, Never>? = nil
    private var speculativeSegmentKey: String? = nil
    private var speculativeSourceText: String = ""
    private var speculativeCompletedResult: ReplySuggestResult? = nil
    private var liveInterimSegId: Int = 0
    private var externalSegCounter: Int = 10000

    private var animTimer: Timer? = nil
    private var captionExpireTimer: Timer? = nil
    private var scrollAnimStart: Date? = nil
    private var enterAnimStart: Date? = nil
    private var nextSentenceId: Int = 0
    private var demoTask: Task<Void, Never>? = nil

    init(
        streamManager: RealtimeStreamManager,
        localLLMService: LocalLLMService,
        translationService: AppleTranslationService
    ) {
        self.streamManager = streamManager
        self.localLLMService = localLLMService
        self.translationService = translationService
    }

    var isRealtimeActive: Bool {
        isLocalMicActive || isDemoPlaying || isMirroringExternal
    }

    var activeSourceBadge: String {
        if isLocalMicActive { return "로컬 마이크" }
        if isDemoPlaying { return "데모 재생" }
        if isMirroringExternal { return "안경 미러링" }
        return "대기"
    }

    var langPair: String {
        if isDemoPlaying, let override = demoLangPairOverride {
            return override
        }
        let s = Self.shortCode(sourceLanguage)
        let d = Self.shortCode(targetLanguage)
        let src = s.isEmpty ? "AUTO" : s
        return (!d.isEmpty && d != src) ? "\(src)→\(d)" : src
    }

    var visibleMax: Int {
        Self.maxVisibleLines
    }

    var rollingWaitingCount: Int {
        0
    }

    private var scrollAnimDurationSec: Double {
        max(0.14, min(0.45, Self.baseScrollAnimDurationSec / max(0.5, min(2.0, readingSpeed))))
    }

    private var enterAnimDurationSec: Double {
        max(0.12, min(0.38, Self.baseEnterAnimDurationSec / max(0.5, min(2.0, readingSpeed))))
    }

    func makeSnapshot() -> HUDRenderSnapshot {
        let visibleLines = Array(rollingQueue.prefix(Self.maxVisibleLines))
        return HUDRenderSnapshot(
            phase: phase,
            statusLabel: statusLabel,
            langPair: langPair,
            elapsedMs: elapsedMs,
            source: source,
            translated: translated,
            displayMode: displayMode,
            captionFlow: captionFlow,
            isInterim: isInterim,
            vadState: vadState,
            rms: isRealtimeActive ? rms : 0,
            isRealtime: isRealtimeActive,
            replyMode: replyMode,
            rollingLines: visibleLines,
            latestSentenceId: visibleLines.last?.sentenceId ?? 0,
            exitingLines: exitingLines,
            scrollShiftCount: scrollShiftCount,
            previousLineAges: previousLineAges,
            scrollProgress: scrollProgress,
            enteringLineIds: enteringLineIds,
            enterProgress: enterProgress,
            rollingWaiting: 0,
            rollingProgress: 0,
            readingSpeed: readingSpeed,
            liveInterimSource: liveInterimSource,
            liveInterimTranslated: liveInterimTranslated,
            replyAssist: replyAssistState
        )
    }

    // MARK: - Glasses Temple Button Actions

    func simulateSinglePress() {
        if isDemoPlaying {
            stopDemo()
        } else if isLocalMicActive {
            stopLocalMic(cancel: false)
        } else {
            startLocalMic()
        }
    }

    func simulateDoublePress() {
        displayMode = displayMode == .both ? .translation : .both
        setNotice("안경 2회 터치: \(displayMode.label)", isError: false)
    }

    func simulateLongPress() {
        if isLocalMicActive {
            stopLocalMic(cancel: true)
        } else if isDemoPlaying {
            stopDemo()
            clearDisplay()
        } else {
            toggleReplyMode()
        }
    }

    func toggleReplyMode() {
        if !replyMode {
            let prevSrc = sourceLanguage
            let prevDst = targetLanguage
            savedBeforeReply = (prevSrc, prevDst)

            var nextSrc = "Korean"
            var nextDst = "English"
            if prevDst != "Off" {
                nextSrc = prevDst
                if prevSrc != "Auto" && prevSrc != prevDst {
                    nextDst = prevSrc
                } else {
                    nextDst = prevDst == "Korean" ? "English" : "Korean"
                }
            }
            sourceLanguage = nextSrc
            targetLanguage = nextDst
            replyMode = true
            setNotice("내 답변 모드 켜짐 (\(langPair))", isError: false)
        } else {
            if let saved = savedBeforeReply {
                sourceLanguage = saved.source
                targetLanguage = saved.target
            }
            savedBeforeReply = nil
            replyMode = false
            setNotice("내 답변 모드 해제 (\(langPair))", isError: false)
        }
        if isLocalMicActive {
            setNotice("언어 방향 변경됨 (\(langPair)) · 다음 듣기 시작부터 적용됩니다.", isError: false)
        }
    }

    func clearDisplay() {
        clearRollingQueue()
        source = ""
        translated = ""
        elapsedMs = 0
        isInterim = false
        liveInterimSource = ""
        liveInterimTranslated = ""
        liveInterimSegId = 0
        vadState = nil
        rms = 0
        eventLogs.removeAll()
        finalizedSegmentKeys.removeAll()
        suppressedReplySegmentKeys.removeAll()
        conversationTurns.removeAll()
        Task { await self.localLLMService.resetReplySession() }
        dismissReplySuggestions(resetCooldown: true)
        if !isLocalMicActive && !isDemoPlaying {
            phase = "ready"
            statusLabel = "대기중"
        }
        setNotice("안경 화면과 이벤트 기록을 비웠습니다.", isError: false)
    }

    // MARK: - Live Local Microphone Session

    func toggleLocalMic() {
        if isLocalMicActive {
            stopLocalMic(cancel: false)
        } else {
            startLocalMic()
        }
    }

    func startLocalMic() {
        guard !isLocalMicActive && !isStartingOrStopping else { return }
        if isDemoPlaying { stopDemo() }

        isStartingOrStopping = true
        captureCancelled = false
        phase = "loading"
        statusLabel = "준비중"
        setNotice("\(selectedBackend.displayName) 엔진 및 번역 세션 준비 중...", isError: false)

        Task { [weak self] in
            guard let self else { return }
            defer { self.isStartingOrStopping = false }

            do {
                if let ensureEngineReady = self.ensureEngineReady {
                    try await ensureEngineReady(self.selectedBackend)
                }
                let langParam = self.sourceLanguage == "Auto" ? nil : self.sourceLanguage
                let targetParam = self.targetLanguage == "Off" ? nil : self.targetLanguage
                let startRes = try await self.streamManager.startSession(
                    lang: langParam,
                    target: targetParam,
                    profile: self.profile,
                    interimEnabled: self.interimEnabled,
                    backend: self.selectedBackend,
                    appleMode: self.appleMode
                )

                self.activeSessionId = startRes.sessionId
                self.chunkTaskChain = nil
                self.isMirroringExternal = false
                self.isLocalMicActive = true
                self.vadState = "silence"
                self.rms = 0
                self.phase = "recording"
                self.statusLabel = "실시간 듣기"
                self.onSyncLanguage?(self.sourceLanguage, self.targetLanguage)

                let sessionId = startRes.sessionId
                try await self.micCapturer.start { [weak self] pcmChunk in
                    guard let self else { return }
                    Task { @MainActor [weak self] in
                        self?.enqueueLocalChunk(sessionId: sessionId, data: pcmChunk)
                    }
                }

                self.setNotice("로컬 마이크 듣기 시작 (\(self.selectedBackend.displayName) · \(self.langPair))", isError: false)
            } catch {
                if let sid = self.activeSessionId {
                    let _ = await self.streamManager.cancelSession(sessionId: sid)
                    self.activeSessionId = nil
                }
                self.micCapturer.stop(flush: false)
                self.isLocalMicActive = false
                self.vadState = nil
                self.rms = 0
                self.phase = "error"
                self.statusLabel = "오류"
                self.setNotice("시작 실패: \(error.localizedDescription)", isError: true)
            }
        }
    }

    func stopLocalMic(cancel: Bool) {
        guard isLocalMicActive && !isStartingOrStopping else { return }
        cancelSpeculativeReply()
        isStartingOrStopping = true
        captureCancelled = cancel

        let sessionId = activeSessionId
        micCapturer.stop(flush: !cancel)

        if cancel {
            activeSessionId = nil
            chunkTaskChain?.cancel()
            chunkTaskChain = nil
            isLocalMicActive = false
            vadState = nil
            rms = 0
            clearRollingQueue()
            liveInterimSource = ""
            liveInterimTranslated = ""
            isInterim = false
            phase = "ready"
            statusLabel = "대기중"
            setNotice("로컬 마이크 듣기가 취소되었습니다.", isError: false)
            Task { [weak self] in
                defer { self?.isStartingOrStopping = false }
                if let self, let sessionId {
                    _ = await self.streamManager.cancelSession(sessionId: sessionId)
                }
            }
            return
        }

        phase = "processing"
        statusLabel = "마무리 중"
        let pendingChain = chunkTaskChain
        Task { [weak self] in
            defer { self?.isStartingOrStopping = false }
            await pendingChain?.value
            guard let self else { return }
            if let sessionId {
                do {
                    let stopRes = try await self.streamManager.stopSession(
                        sessionId: sessionId,
                        appState: NetworkUtils.appStateName()
                    )
                    for ev in stopRes.events {
                        self.applyStreamEvent(ev, sessionId: sessionId)
                    }
                } catch {
                    self.setNotice("마무리 오류: \(error.localizedDescription)", isError: true)
                }
            }
            self.activeSessionId = nil
            self.chunkTaskChain = nil
            self.isLocalMicActive = false
            self.vadState = nil
            self.rms = 0
            self.liveInterimSource = ""
            self.liveInterimTranslated = ""
            self.phase = "ready"
            self.statusLabel = "대기중"
            self.setNotice("로컬 마이크 듣기 종료 (최신 3줄 유지)", isError: false)
        }
    }

    private func enqueueLocalChunk(sessionId: String, data: Data) {
        guard !captureCancelled, activeSessionId == sessionId else { return }
        let prev = chunkTaskChain
        let task = Task { @MainActor [weak self] in
            await prev?.value
            guard let self, !self.captureCancelled, self.activeSessionId == sessionId else { return }
            do {
                let res = try await self.streamManager.ingestChunk(
                    sessionId: sessionId,
                    data: data,
                    appState: NetworkUtils.appStateName()
                )
                self.vadState = res.vadState
                self.rms = res.rms
                for ev in res.events {
                    self.applyStreamEvent(ev, sessionId: sessionId)
                }
            } catch {
                if !self.captureCancelled {
                    self.setNotice("스트림 오류: \(error.localizedDescription)", isError: true)
                }
            }
        }
        chunkTaskChain = task
    }

    // MARK: - Scripted Demo (No Mic / Simulator Friendly)

    func runScriptedDemo(scenario: HUDDemoScenario? = nil) {
        if isLocalMicActive { stopLocalMic(cancel: true) }
        stopDemo()

        let resolved: HUDDemoScenario = scenario ?? (sourceLanguage.lowercased().hasPrefix("ja") ? .japanese : .english)
        isDemoPlaying = true
        demoLangPairOverride = resolved.langPair
        isMirroringExternal = false
        clearRollingQueue()
        eventLogs.removeAll()
        finalizedSegmentKeys.removeAll()
        suppressedReplySegmentKeys.removeAll()
        conversationTurns.removeAll()
        Task { await self.localLLMService.resetReplySession() }
        dismissReplySuggestions(resetCooldown: true)
        phase = "recording"
        statusLabel = "실시간 듣기"
        vadState = "speaking"
        rms = 0.08
        setNotice("\(resolved.label) 데모 재생 중", isError: false)

        let sid = "demo-\(resolved.rawValue)-\(Int(Date().timeIntervalSince1970))"
        let srcLang = resolved.sourceCode

        if resolved == .englishReply || resolved == .japaneseReply {
            demoTask = Task { [weak self] in
                guard let self else { return }
                let qSrc: String
                let qDst: String
                let fallbackReplies: [SuggestedReply]
                let spokenReplyText: String
                if resolved == .englishReply {
                    qSrc = "Would you like a bag or a receipt?"
                    qDst = "봉투나 영수증 필요하세요?"
                    fallbackReplies = [
                        SuggestedReply(index: 1, foreignText: "Just the receipt, please.", pronunciationKo: "저스트 더 리시트, 플리즈", meaningKo: "영수증만 주세요"),
                        SuggestedReply(index: 2, foreignText: "No thanks, I'm good.", pronunciationKo: "노 땡스, 아임 굿", meaningKo: "아니요, 괜찮습니다"),
                    ]
                    spokenReplyText = "Just the receipt please"
                } else {
                    qSrc = "この電車は原宿駅に停まりますか？"
                    qDst = "이 전철은 하라주쿠역에 정차하나요?"
                    fallbackReplies = [
                        SuggestedReply(index: 1, foreignText: "はい、停まります。", pronunciationKo: "하이, 토마리마스", meaningKo: "네, 정차합니다"),
                        SuggestedReply(index: 2, foreignText: "すみません、分かりません。", pronunciationKo: "스미마센, 와카리마센", meaningKo: "죄송하지만 잘 모릅니다"),
                    ]
                    spokenReplyText = "はいとまります"
                }

                self.rms = 0.075
                self.applyStreamEvent(self.makeDemoEvent(kind: "interim", seg: 1, src: qSrc, dst: qDst, lang: srcLang, ms: 220), sessionId: sid)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }

                self.rms = 0.09
                // Record question without auto-firing if we handle live/fallback explicitly below.
                self.applyStreamEvent(self.makeDemoEvent(kind: "final", seg: 1, src: qSrc, dst: qDst, lang: srcLang, ms: 420), sessionId: sid, allowAutoReply: false)

                // Use live Gemma 4 E2B/E4B if loaded; otherwise fall back to built-in demo replies.
                let llmState = await self.localLLMService.state(for: await self.localLLMService.currentModel())
                if case .ready = llmState {
                    self.requestReplySuggestions(manual: true)
                    for _ in 0..<40 {
                        if !self.replyAssistState.isLoading && self.replyAssistState.hasVisibleOverlay {
                            break
                        }
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        guard !Task.isCancelled else { return }
                    }
                } else {
                    self.setNotice("로컬 LLM 미로드 — 내장 예시 추천 답변으로 시뮬레이션 중", isError: false)
                    self.replyAssistState = HUDReplyAssistState(
                        isLoading: false,
                        contextPromptKo: qDst,
                        suggestions: Array(fallbackReplies.prefix(max(1, min(3, self.replyAssistCount)))),
                        selectedIndex: nil,
                        matchedByVoice: false
                    )
                    self.scheduleReplyAutoDismiss()
                }

                try? await Task.sleep(nanoseconds: 2_600_000_000)
                guard !Task.isCancelled else { return }

                // Simulate user speaking reply #1 through the real SpokenReplyMatcher!
                self.rms = 0.085
                self.setNotice("사용자 발화 감지 테스트: \"\(spokenReplyText)\"", isError: false)
                self.applyStreamEvent(
                    self.makeDemoEvent(kind: "final", seg: 2, src: spokenReplyText, dst: "", lang: srcLang, ms: 0),
                    sessionId: sid,
                    allowAutoReply: false
                )

                try? await Task.sleep(nanoseconds: 1_800_000_000)
                guard !Task.isCancelled else { return }
                self.vadState = "silence"
                self.rms = 0
                self.isDemoPlaying = false
                self.demoLangPairOverride = nil
                self.phase = "ready"
                self.statusLabel = "대기중"
                self.setNotice("\(resolved.label) 완료 — 자동 음성 선택 및 문맥 반영됨", isError: false)
            }
            return
        }

        let steps: [(delayMs: UInt64, event: StreamCaptionEvent)]
        switch resolved {
        case .english:
            steps = [
                (250, makeDemoEvent(kind: "interim", seg: 1, src: "I went to the station", dst: "역에 갔는데", lang: srcLang, ms: 240)),
                (1100, makeDemoEvent(kind: "final", seg: 1, src: "I went to the station yesterday,", dst: "어제 역에 갔는데", lang: srcLang, ms: 310)),
                (550, makeDemoEvent(kind: "interim", seg: 2, src: "and the train leaves at six", dst: "기차가 여섯 시에 출발", lang: srcLang, ms: 220)),
                (1200, makeDemoEvent(kind: "final", seg: 2, src: "and the train leaves at six o'clock.", dst: "기차가 여섯 시에 출발한다고 하더라고요.", lang: srcLang, ms: 360)),
                (950, makeDemoEvent(kind: "interim", seg: 3, src: "So please check platform four", dst: "그러니 4번 승강장을", lang: srcLang, ms: 210)),
                (1150, makeDemoEvent(kind: "final", seg: 3, src: "So please check platform four right away.", dst: "그러니 4번 승강장을 바로 확인해 주세요.", lang: srcLang, ms: 340)),
                (1050, makeDemoEvent(kind: "interim", seg: 4, src: "After we arrive we will meet", dst: "도착하면 북쪽 출구", lang: srcLang, ms: 230)),
                (1250, makeDemoEvent(kind: "final", seg: 4, src: "After we arrive, we will meet near the north exit.", dst: "도착하면 북쪽 출구 근처에서 만나겠습니다.", lang: srcLang, ms: 390)),
            ]
        case .japanese:
            steps = [
                (250, makeDemoEvent(kind: "interim", seg: 1, src: "昨日、駅に行ったんです", dst: "어제 역에 갔는데", lang: srcLang, ms: 250)),
                (1100, makeDemoEvent(kind: "final", seg: 1, src: "昨日、駅に行ったんですけど、", dst: "어제 역에 갔는데", lang: srcLang, ms: 320)),
                (550, makeDemoEvent(kind: "interim", seg: 2, src: "電車は六時に出発すると", dst: "전철은 6시에 출발한다고", lang: srcLang, ms: 240)),
                (1200, makeDemoEvent(kind: "final", seg: 2, src: "電車は六時に出発すると言われました。", dst: "전철은 6시에 출발한다고 들었습니다.", lang: srcLang, ms: 350)),
                (950, makeDemoEvent(kind: "interim", seg: 3, src: "四番ホームをすぐ確認して", dst: "4번 승강장을 바로 확인", lang: srcLang, ms: 220)),
                (1150, makeDemoEvent(kind: "final", seg: 3, src: "四番ホームをすぐ確認してください。", dst: "4번 승강장을 바로 확인해 주세요.", lang: srcLang, ms: 340)),
                (1050, makeDemoEvent(kind: "interim", seg: 4, src: "到着したら北口の近くで", dst: "도착하면 북쪽 출구 근처에서", lang: srcLang, ms: 230)),
                (1250, makeDemoEvent(kind: "final", seg: 4, src: "到着したら北口の近くで会いましょう。", dst: "도착하면 북쪽 출구 근처에서 만나요.", lang: srcLang, ms: 360)),
            ]
        default:
            return
        }

        demoTask = Task { [weak self] in
            let demoRmsLevels: [Double] = [0.06, 0.085, 0.055, 0.095, 0.07, 0.09, 0.065, 0.08]
            for (idx, step) in steps.enumerated() {
                try? await Task.sleep(nanoseconds: step.delayMs * 1_000_000)
                guard let self, !Task.isCancelled else { return }
                self.rms = demoRmsLevels[idx % demoRmsLevels.count]
                self.applyStreamEvent(step.event, sessionId: sid)
            }
            guard let self, !Task.isCancelled else { return }
            self.vadState = "silence"
            self.rms = 0
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            self.isDemoPlaying = false
            self.demoLangPairOverride = nil
            self.liveInterimSource = ""
            self.liveInterimTranslated = ""
            self.phase = "ready"
            self.statusLabel = "대기중"
            self.setNotice("\(resolved.label) 데모 완료 — 최신 3줄 밝기 단계를 확인하세요.", isError: false)
        }
    }

    func stopDemo() {
        cancelSpeculativeReply()
        demoTask?.cancel()
        demoTask = nil
        demoLangPairOverride = nil
        if isDemoPlaying {
            isDemoPlaying = false
            vadState = nil
            rms = 0
            liveInterimSource = ""
            liveInterimTranslated = ""
            phase = "ready"
            statusLabel = "대기중"
        }
    }

    private func makeDemoEvent(kind: String, seg: Int, src: String, dst: String, lang: String, ms: Int) -> StreamCaptionEvent {
        StreamCaptionEvent(
            kind: kind,
            engine: "apple",
            segmentId: seg,
            revision: 1,
            text: src,
            translatedText: dst,
            language: lang,
            targetLanguage: "ko",
            asrMs: 0,
            translateMs: ms,
            elapsedMs: ms,
            audioSec: 0,
            rtfx: 0,
            translationError: nil
        )
    }

    // MARK: - External Glasses Mirroring

    func mirrorExternalStreamActive(_ active: Bool) {
        guard !isLocalMicActive && !isDemoPlaying else { return }
        isMirroringExternal = active
        if active {
            phase = "recording"
            statusLabel = "실시간 듣기"
            vadState = "speaking"
            setNotice("외부 MemoMind 앱 스트림을 미러링 중입니다.", isError: false)
        } else {
            liveInterimSource = ""
            liveInterimTranslated = ""
            vadState = nil
            rms = 0
            phase = "ready"
            statusLabel = "대기중"
        }
    }

    func mirrorExternalInterim(source: String, translated: String, sourceLang: String?, targetLang: String?, elapsedMs: Int) {
        guard !isLocalMicActive && !isDemoPlaying else { return }
        externalSegCounter += 1
        let ev = StreamCaptionEvent(
            kind: "interim",
            engine: selectedBackend.rawValue,
            segmentId: externalSegCounter,
            revision: 1,
            text: source,
            translatedText: translated,
            language: sourceLang,
            targetLanguage: targetLang,
            asrMs: 0,
            translateMs: elapsedMs > 0 ? elapsedMs : nil,
            elapsedMs: elapsedMs,
            audioSec: 0,
            rtfx: 0,
            translationError: nil
        )
        applyStreamEvent(ev, sessionId: "external")
    }

    func mirrorExternalFinal(result: ASRRunResult) {
        guard !isLocalMicActive && !isDemoPlaying else { return }
        externalSegCounter += 1
        let ev = StreamCaptionEvent(
            kind: "final",
            engine: result.engine,
            segmentId: externalSegCounter,
            revision: 1,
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
        )
        applyStreamEvent(ev, sessionId: "external")
    }

    // MARK: - Event Application & Rolling Queue (mirrors web-plugin/plugin.js)

    private func applyStreamEvent(_ ev: StreamCaptionEvent, sessionId: String, allowAutoReply: Bool = true) {
        let key = "\(sessionId):\(ev.segmentId)"

        // Swallow residual interim/final events from the user's own matched spoken reply.
        if suppressedReplySegmentKeys.contains(key) {
            return
        }

        // Check if the user spoke one of the currently displayed suggested replies.
        if replyAssistState.isAwaitingSelection && !replyMode {
            let isInterimEv = (ev.kind == "interim")
            if let match = SpokenReplyMatcher.match(
                spokenText: ev.text,
                translatedText: ev.translatedText,
                candidates: replyAssistState.suggestions,
                isInterim: isInterimEv
            ) {
                confirmSelectedReply(
                    match.candidate,
                    byVoice: true,
                    suppressSegmentKey: sessionId != "external" ? key : nil
                )
                return
            }
            if ev.kind == "final" {
                // Other person moved on to a new sentence without picking a reply; dismiss stale overlay.
                dismissReplySuggestions()
            }
        }

        if ev.kind == "interim" {
            if sessionId != "external" && finalizedSegmentKeys.contains(key) { return }
            isInterim = true
            liveInterimSegId = ev.segmentId
            liveInterimSource = ev.text
            liveInterimTranslated = ev.translatedText ?? ev.text
            source = ev.text
            translated = ev.translatedText ?? ""
            elapsedMs = ev.elapsedMs
            appendEventLog(kind: "interim", ev: ev)

            if allowAutoReply &&
                replyAssistEnabled &&
                speculativeReplyEnabled &&
                !replyMode &&
                Date() >= replyCooldownUntil &&
                !replyAssistState.hasVisibleOverlay &&
                !replyAssistState.isLoading {
                let resolvedLang = ev.language ?? (sourceLanguage == "Auto" ? "en" : sourceLanguage)
                scheduleSpeculativeReplyIfNeeded(
                    segmentKey: key,
                    sourceText: ev.text,
                    translatedText: ev.translatedText ?? "",
                    language: resolvedLang
                )
            }
            return
        }

        if ev.kind == "final" {
            if sessionId != "external" {
                finalizedSegmentKeys.insert(key)
            }
            isInterim = false
            if ev.segmentId >= liveInterimSegId || sessionId == "external" {
                liveInterimSource = ""
                liveInterimTranslated = ""
            }
            source = ev.text
            translated = ev.translatedText ?? ""
            elapsedMs = ev.elapsedMs
            if captionFlow == .rolling {
                let targetText = (ev.translatedText?.isEmpty == false ? ev.translatedText! : ev.text)
                enqueueRollingText(targetText)
            } else {
                scheduleCaptionExpiration()
            }
            appendEventLog(kind: "final", ev: ev)
            if let err = ev.translationError {
                setNotice("번역 오류: \(err)", isError: true)
            }

            let resolvedLang = ev.language ?? (sourceLanguage == "Auto" ? "en" : sourceLanguage)
            recordConversationTurn(
                speaker: replyMode ? "me" : "other",
                text: ev.text,
                translated: ev.translatedText ?? "",
                language: resolvedLang
            )

            if allowAutoReply &&
                replyAssistEnabled &&
                !replyMode &&
                Date() >= replyCooldownUntil &&
                ReplyTriggerDetector.needsReply(
                    source: ev.text,
                    translated: ev.translatedText ?? "",
                    sourceLang: resolvedLang
                ) {
                let specMatches = (speculativeSegmentKey == key) ||
                    (!speculativeSourceText.isEmpty && SpokenReplyMatcher.scorePair(ev.text, speculativeSourceText) >= 0.68)
                if specMatches, let ready = speculativeCompletedResult {
                    cancelSpeculativeReply()
                    let contextCue = (ev.translatedText?.isEmpty == false ? ev.translatedText! : ev.text)
                    if !ready.suggestions.isEmpty {
                        replyAssistState = HUDReplyAssistState(
                            isLoading: false,
                            contextPromptKo: contextCue,
                            suggestions: ready.suggestions,
                            selectedIndex: nil,
                            matchedByVoice: false
                        )
                        scheduleReplyAutoDismiss()
                        setNotice(
                            String(format: "선행 생성 적중 (0ms · %d개) — 발음대로 말하면 자동 선택", ready.suggestions.count),
                            isError: false
                        )
                        return
                    }
                } else if specMatches, let inflightTask = speculativeTask {
                    let contextCue = (ev.translatedText?.isEmpty == false ? ev.translatedText! : ev.text)
                    speculativeTimer?.invalidate()
                    speculativeTimer = nil
                    speculativeTask = nil
                    speculativeSegmentKey = nil
                    speculativeSourceText = ""
                    speculativeCompletedResult = nil
                    adoptInflightSpeculativeReply(task: inflightTask, contextCue: contextCue)
                    return
                }
                cancelSpeculativeReply()
                requestReplySuggestions(manual: false)
            } else {
                cancelSpeculativeReply()
            }
        }
    }

    // MARK: - Reply Assist (Closed-Loop Spoken Selection)

    private func recordConversationTurn(speaker: String, text: String, translated: String, language: String) {
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTr = translated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty || !cleanTr.isEmpty else { return }

        conversationTurns.append(ConversationTurn(
            speaker: speaker,
            text: cleanText,
            translated: cleanTr,
            language: language
        ))
        if conversationTurns.count > 8 {
            conversationTurns.removeFirst(conversationTurns.count - 8)
        }
    }

    func requestReplySuggestions(manual: Bool = true) {
        if manual {
            cancelSpeculativeReply()
        }
        var turns = conversationTurns
        if turns.isEmpty {
            let s = source.trimmingCharacters(in: .whitespacesAndNewlines)
            let t = translated.trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty || !t.isEmpty {
                turns = [ConversationTurn(speaker: "other", text: s, translated: t, language: sourceLanguage)]
            }
        }
        guard let lastOther = turns.last(where: { $0.speaker == "other" }) ?? turns.last else {
            if manual {
                setNotice("먼저 상대방 문장이 인식된 뒤 추천 답변을 생성할 수 있습니다.", isError: true)
            }
            return
        }

        let contextCue = lastOther.translated.isEmpty ? lastOther.text : lastOther.translated
        let replyLang = (lastOther.language.lowercased() == "auto" || lastOther.language.isEmpty)
            ? (sourceLanguage == "Auto" ? "en" : sourceLanguage)
            : lastOther.language
        let requestedCount = min(3, max(1, replyAssistCount))

        replyGenerationTask?.cancel()
        replyConfirmTimer?.invalidate()
        replyConfirmTimer = nil
        replyDismissTimer?.invalidate()
        replyDismissTimer = nil

        replyAssistState = HUDReplyAssistState(
            isLoading: true,
            contextPromptKo: contextCue,
            suggestions: [],
            selectedIndex: nil,
            matchedByVoice: false
        )

        replyGenerationTask = Task { [weak self] in
            guard let self else { return }
            do {
                let translator = self.translationService
                let currentAppState = NetworkUtils.appStateName()
                let res = try await self.localLLMService.suggestReplies(
                    recentTurns: turns,
                    replyLanguage: replyLang,
                    count: requestedCount,
                    tone: "polite",
                    appState: currentAppState,
                    translateBatchToKorean: { texts, sourceCode in
                        try? await translator.translateBatch(
                            texts: texts,
                            source: sourceCode,
                            target: "ko",
                            appState: currentAppState
                        )
                    }
                ) { [weak self] partial in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        guard self.replyAssistState.isLoading else { return }
                        self.replyAssistState = HUDReplyAssistState(
                            isLoading: true,
                            contextPromptKo: contextCue,
                            suggestions: partial,
                            selectedIndex: nil,
                            matchedByVoice: false
                        )
                    }
                }
                guard !Task.isCancelled else { return }
                if res.suggestions.isEmpty {
                    self.replyAssistState = .empty
                    if manual {
                        self.setNotice("추천 답변 형식을 파싱하지 못했습니다.", isError: true)
                    }
                    return
                }
                self.replyAssistState = HUDReplyAssistState(
                    isLoading: false,
                    contextPromptKo: contextCue,
                    suggestions: res.suggestions,
                    selectedIndex: nil,
                    matchedByVoice: false
                )
                self.scheduleReplyAutoDismiss()
                self.setNotice(
                    String(format: "추천 답변 %d개 준비 (%dms · %.1f tok/s) — 발음대로 말하면 자동 선택", res.suggestions.count, res.elapsedMs, res.tokensPerSec),
                    isError: false
                )
            } catch {
                guard !Task.isCancelled else { return }
                self.replyAssistState = .empty
                if manual {
                    self.setNotice("추천 생성 실패: \(error.localizedDescription)", isError: true)
                }
            }
        }
    }

    func selectSuggestedReply(index: Int) {
        guard let candidate = replyAssistState.suggestions.first(where: { $0.index == index }) else {
            return
        }
        confirmSelectedReply(candidate, byVoice: false, suppressSegmentKey: nil)
    }

    private func confirmSelectedReply(
        _ candidate: SuggestedReply,
        byVoice: Bool,
        suppressSegmentKey: String?
    ) {
        if let suppressSegmentKey {
            suppressedReplySegmentKeys.insert(suppressSegmentKey)
        }
        cancelSpeculativeReply()
        replyGenerationTask?.cancel()
        replyGenerationTask = nil
        replyDismissTimer?.invalidate()
        replyDismissTimer = nil
        replyConfirmTimer?.invalidate()

        liveInterimSource = ""
        liveInterimTranslated = ""
        isInterim = false
        replyCooldownUntil = Date().addingTimeInterval(3.0)

        replyAssistState = HUDReplyAssistState(
            isLoading: false,
            contextPromptKo: replyAssistState.contextPromptKo,
            suggestions: replyAssistState.suggestions,
            selectedIndex: candidate.index,
            matchedByVoice: byVoice
        )

        recordConversationTurn(
            speaker: "me",
            text: candidate.foreignText,
            translated: candidate.meaningKo,
            language: sourceLanguage
        )

        setNotice(
            byVoice
                ? "음성 자동 선택: #\(candidate.index) \(candidate.pronunciationKo)"
                : "답변 선택: #\(candidate.index) \(candidate.pronunciationKo)",
            isError: false
        )

        let timer = Timer(timeInterval: 1.3, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.replyConfirmTimer = nil
                self?.replyAssistState = .empty
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        replyConfirmTimer = timer
    }

    func dismissReplySuggestions(resetCooldown: Bool = false) {
        cancelSpeculativeReply()
        replyGenerationTask?.cancel()
        replyGenerationTask = nil
        replyDismissTimer?.invalidate()
        replyDismissTimer = nil
        replyConfirmTimer?.invalidate()
        replyConfirmTimer = nil
        replyAssistState = .empty
        if resetCooldown {
            replyCooldownUntil = .distantPast
        }
    }

    private func cancelSpeculativeReply() {
        speculativeTimer?.invalidate()
        speculativeTimer = nil
        speculativeTask?.cancel()
        speculativeTask = nil
        speculativeSegmentKey = nil
        speculativeSourceText = ""
        speculativeCompletedResult = nil
    }

    private func scheduleSpeculativeReplyIfNeeded(
        segmentKey: String,
        sourceText: String,
        translatedText: String,
        language: String
    ) {
        let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8,
              ReplyTriggerDetector.needsReply(source: trimmed, translated: translatedText, sourceLang: language) else {
            return
        }

        // Do not restart if already debouncing/generating for substantially the same utterance.
        if speculativeSegmentKey == segmentKey &&
            !speculativeSourceText.isEmpty &&
            SpokenReplyMatcher.scorePair(trimmed, speculativeSourceText) >= 0.80 {
            return
        }

        cancelSpeculativeReply()
        speculativeSegmentKey = segmentKey
        speculativeSourceText = trimmed

        let timer = Timer(timeInterval: 0.45, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.speculativeTimer = nil
                guard self.speculativeSegmentKey == segmentKey,
                      self.replyAssistEnabled,
                      self.speculativeReplyEnabled,
                      !self.replyMode,
                      !self.replyAssistState.hasVisibleOverlay,
                      !self.replyAssistState.isLoading else {
                    return
                }

                var turns = self.conversationTurns
                turns.append(ConversationTurn(
                    speaker: "other",
                    text: trimmed,
                    translated: translatedText,
                    language: language
                ))
                let replyLang = (language.lowercased() == "auto" || language.isEmpty)
                    ? (self.sourceLanguage == "Auto" ? "en" : self.sourceLanguage)
                    : language
                let requestedCount = min(3, max(1, self.replyAssistCount))
                let translator = self.translationService
                let currentAppState = NetworkUtils.appStateName()
                let llm = self.localLLMService

                self.speculativeTask = Task {
                    let res = try? await llm.suggestReplies(
                        recentTurns: turns,
                        replyLanguage: replyLang,
                        count: requestedCount,
                        tone: "polite",
                        appState: currentAppState,
                        translateBatchToKorean: { texts, sourceCode in
                            try? await translator.translateBatch(
                                texts: texts,
                                source: sourceCode,
                                target: "ko",
                                appState: currentAppState
                            )
                        }
                    )
                    guard !Task.isCancelled else { return nil }
                    await MainActor.run { [weak self] in
                        guard let self, self.speculativeSegmentKey == segmentKey else { return }
                        self.speculativeCompletedResult = res
                        self.speculativeTask = nil
                    }
                    return res
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        speculativeTimer = timer
    }

    private func adoptInflightSpeculativeReply(
        task: Task<ReplySuggestResult?, Never>,
        contextCue: String
    ) {
        replyGenerationTask?.cancel()
        replyConfirmTimer?.invalidate()
        replyConfirmTimer = nil
        replyDismissTimer?.invalidate()
        replyDismissTimer = nil

        replyAssistState = HUDReplyAssistState(
            isLoading: true,
            contextPromptKo: contextCue,
            suggestions: [],
            selectedIndex: nil,
            matchedByVoice: false
        )

        replyGenerationTask = Task { [weak self] in
            guard let self else { return }
            let res = await task.value
            guard !Task.isCancelled else { return }
            guard let res, !res.suggestions.isEmpty else {
                self.replyAssistState = .empty
                return
            }
            self.replyAssistState = HUDReplyAssistState(
                isLoading: false,
                contextPromptKo: contextCue,
                suggestions: res.suggestions,
                selectedIndex: nil,
                matchedByVoice: false
            )
            self.scheduleReplyAutoDismiss()
            self.setNotice(
                String(format: "선행 생성 합류 (%d개 · %dms) — 발음대로 말하면 자동 선택", res.suggestions.count, res.elapsedMs),
                isError: false
            )
        }
    }

    private func scheduleReplyAutoDismiss() {
        replyDismissTimer?.invalidate()
        let timer = Timer(timeInterval: 20.0, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.replyDismissTimer = nil
                if self.replyAssistState.isAwaitingSelection {
                    self.replyAssistState = .empty
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        replyDismissTimer = timer
    }

    private func appendEventLog(kind: String, ev: StreamCaptionEvent) {
        let item = HUDEventLogItem(
            timestamp: Date(),
            kind: kind,
            segmentId: ev.segmentId,
            source: ev.text,
            translated: ev.translatedText ?? "",
            translateMs: ev.translateMs,
            queueDepth: rollingQueue.count
        )
        eventLogs.insert(item, at: 0)
        if eventLogs.count > Self.maxEventLogs {
            eventLogs.removeLast(eventLogs.count - Self.maxEventLogs)
        }
    }

    private func clearCaptionExpireTimer() {
        captionExpireTimer?.invalidate()
        captionExpireTimer = nil
    }

    private func scheduleCaptionExpiration() {
        clearCaptionExpireTimer()
        let holdSec = captionHoldSec
        guard holdSec > 0 else { return }
        let holdInterval = TimeInterval(holdSec)

        if captionFlow == .rolling {
            guard let oldest = rollingQueue.first else { return }
            let delay = max(0.05, oldest.updatedAt.addingTimeInterval(holdInterval).timeIntervalSinceNow)
            let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.captionExpireTimer = nil
                    guard !self.rollingQueue.isEmpty else { return }

                    let now = Date()
                    let prevCount = self.rollingQueue.count
                    var prevAges: [UUID: Int] = [:]
                    for (i, item) in self.rollingQueue.enumerated() {
                        prevAges[item.id] = (prevCount - 1) - i
                    }

                    var dropped: [HUDRollingLine] = []
                    while let head = self.rollingQueue.first,
                          now.timeIntervalSince(head.updatedAt) >= holdInterval - 0.04 {
                        dropped.append(self.rollingQueue.removeFirst())
                    }

                    if !dropped.isEmpty {
                        if self.rollingQueue.isEmpty && self.liveInterimTranslated.isEmpty {
                            self.source = ""
                            self.translated = ""
                        }
                        self.previousLineAges = prevAges
                        self.exitingLines = Array(dropped.suffix(Self.maxVisibleLines))
                        self.scrollShiftCount = min(dropped.count, Self.maxVisibleLines)
                        self.enteringLineIds.removeAll()
                        self.scrollProgress = 0.0
                        self.scrollAnimStart = Date()
                        self.enterProgress = 1.0
                        self.enterAnimStart = nil
                        self.startAnimTicker()
                    }
                    self.scheduleCaptionExpiration()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            captionExpireTimer = timer
            return
        }

        if !isInterim && (!source.isEmpty || !translated.isEmpty) {
            let timer = Timer(timeInterval: holdInterval, repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.captionExpireTimer = nil
                    if !self.isInterim {
                        self.source = ""
                        self.translated = ""
                    }
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            captionExpireTimer = timer
        }
    }

    private func clearRollingQueue() {
        animTimer?.invalidate()
        animTimer = nil
        clearCaptionExpireTimer()
        rollingQueue.removeAll()
        exitingLines.removeAll()
        scrollShiftCount = 0
        previousLineAges.removeAll()
        scrollProgress = 1.0
        scrollAnimStart = nil
        enteringLineIds.removeAll()
        enterProgress = 1.0
        enterAnimStart = nil
        nextSentenceId = 0
    }

    private func isTerminalSentenceEnd(_ line: String) -> Bool {
        let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
        return Self.terminalPunctRegex.firstMatch(in: line, range: nsRange) != nil
    }

    private func isNoSpaceTargetLang() -> Bool {
        let key = targetLanguage.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["japanese", "ja", "chinese", "zh", "zh-hans", "zh-hant"].contains(key)
    }

    func enqueueRollingText(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }

        let now = Date()
        let prevCount = rollingQueue.count
        var prevAges: [UUID: Int] = [:]
        for (i, item) in rollingQueue.enumerated() {
            prevAges[item.id] = (prevCount - 1) - i
        }

        var newIds: Set<UUID> = []

        if let lastLine = rollingQueue.last, !isTerminalSentenceEnd(lastLine.text) {
            rollingQueue.removeLast()
            let sid = lastLine.sentenceId
            let prevId = lastLine.id
            let sep = isNoSpaceTargetLang() ? "" : " "
            let merged = GlassesHUDTextWrapper.wrapTranslatedLines(lastLine.text + sep + clean, displayMode: displayMode)
            for (idx, lineText) in merged.enumerated() {
                let itemId = (idx == 0) ? prevId : UUID()
                rollingQueue.append(HUDRollingLine(id: itemId, text: lineText, sentenceId: sid, updatedAt: now))
                if idx > 0 {
                    newIds.insert(itemId)
                }
            }
        } else {
            nextSentenceId += 1
            let sid = nextSentenceId
            let lines = GlassesHUDTextWrapper.wrapTranslatedLines(clean, displayMode: displayMode)
            for lineText in lines {
                let item = HUDRollingLine(id: UUID(), text: lineText, sentenceId: sid, updatedAt: now)
                rollingQueue.append(item)
                newIds.insert(item.id)
            }
        }

        previousLineAges = prevAges

        if rollingQueue.count > Self.maxVisibleLines {
            let overflow = rollingQueue.count - Self.maxVisibleLines
            let dropped = Array(rollingQueue.prefix(overflow))
            rollingQueue.removeFirst(overflow)
            exitingLines = Array(dropped.suffix(Self.maxVisibleLines))
            scrollShiftCount = min(overflow, Self.maxVisibleLines)
            let survivingIds = Set(rollingQueue.map(\.id))
            enteringLineIds = newIds.intersection(survivingIds)
            scrollProgress = 0.0
            scrollAnimStart = Date()
            enterProgress = 1.0
            enterAnimStart = nil
            startAnimTicker()
        } else if !newIds.isEmpty {
            exitingLines.removeAll()
            scrollShiftCount = 0
            scrollProgress = 1.0
            scrollAnimStart = nil
            enteringLineIds = newIds
            enterProgress = 0.0
            enterAnimStart = Date()
            startAnimTicker()
        }

        scheduleCaptionExpiration()
    }

    private func startAnimTicker() {
        animTimer?.invalidate()
        let scrollDur = scrollAnimDurationSec
        let enterDur = enterAnimDurationSec
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let now = Date()
                var active = false

                if let sStart = self.scrollAnimStart {
                    let p = now.timeIntervalSince(sStart) / scrollDur
                    if p >= 1.0 {
                        self.scrollProgress = 1.0
                        self.scrollAnimStart = nil
                        self.exitingLines.removeAll()
                        self.scrollShiftCount = 0
                        self.enteringLineIds.removeAll()
                        self.previousLineAges.removeAll()
                    } else {
                        self.scrollProgress = max(0.0, p)
                        active = true
                    }
                }

                if let eStart = self.enterAnimStart {
                    let p = now.timeIntervalSince(eStart) / enterDur
                    if p >= 1.0 {
                        self.enterProgress = 1.0
                        self.enterAnimStart = nil
                        self.enteringLineIds.removeAll()
                        self.previousLineAges.removeAll()
                    } else {
                        self.enterProgress = max(0.0, p)
                        active = true
                    }
                }

                if !active {
                    self.animTimer?.invalidate()
                    self.animTimer = nil
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        animTimer = timer
    }

    private func setNotice(_ text: String, isError: Bool) {
        notice = text
        noticeIsError = isError
    }

    private static func shortCode(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "auto": return "AUTO"
        case "korean", "ko", "ko-kr": return "KO"
        case "english", "en", "en-us", "en-gb": return "EN"
        case "japanese", "ja", "ja-jp": return "JA"
        case "chinese", "zh", "zh-cn", "zh-hans": return "ZH"
        case "spanish", "es": return "ES"
        case "french", "fr": return "FR"
        case "german", "de": return "DE"
        case "off", "none", "": return ""
        default: return String(raw.prefix(2)).uppercased()
        }
    }
}
