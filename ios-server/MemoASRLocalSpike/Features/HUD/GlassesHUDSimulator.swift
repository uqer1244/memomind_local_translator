import Foundation
import UIKit
import Combine

@MainActor
final class GlassesHUDSimulator: ObservableObject {
    static let sourceLanguageOptions = ["Auto", "English", "Japanese", "Chinese", "Korean", "Spanish", "French", "German"]
    static let targetLanguageOptions = ["Korean", "English", "Japanese", "Chinese", "Off"]

    static let maxVisibleLines = 3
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
    @Published var infoCardEnabled: Bool = {
        if UserDefaults.standard.object(forKey: "infoCardEnabled") == nil { return true }
        return UserDefaults.standard.bool(forKey: "infoCardEnabled")
    }() {
        didSet {
            guard infoCardEnabled != oldValue else { return }
            UserDefaults.standard.set(infoCardEnabled, forKey: "infoCardEnabled")
        }
    }
    @Published var webSearchEnabled: Bool = {
        if UserDefaults.standard.object(forKey: "webSearchEnabled") == nil { return true }
        return UserDefaults.standard.bool(forKey: "webSearchEnabled")
    }() {
        didSet {
            guard webSearchEnabled != oldValue else { return }
            UserDefaults.standard.set(webSearchEnabled, forKey: "webSearchEnabled")
        }
    }

    // Runtime state
    @Published var replyAssistState: HUDReplyAssistState = .empty
    @Published var infoCardState: HUDInfoCardState = .empty
    @Published var conversationTurns: [ConversationTurn] = []
    @Published var isLocalMicActive: Bool = false
    @Published var isStartingOrStopping: Bool = false
    @Published var isDemoPlaying: Bool = false
    @Published var demoLangPairOverride: String? = nil
    @Published var isMirroringExternal: Bool = false
    @Published var replyMode: Bool = false
    @Published var phase: String = "ready"
    @Published var statusLabel: String = "대기중"
    @Published var notice: String = "마이크 듣기 또는 자막 흐름 데모로 안경 화면을 확인하세요."
    @Published var noticeIsError: Bool = false
    @Published var vadState: String? = nil
    @Published var rms: Double = 0
    @Published var source: String = ""
    @Published var translated: String = ""
    @Published var elapsedMs: Int = 0
    @Published var isInterim: Bool = false
    @Published var liveInterimSource: String = ""
    @Published var liveInterimTranslated: String = ""
    @Published var rollingQueue: [HUDRollingLine] = []
    @Published var exitingLines: [HUDRollingLine] = []
    @Published var scrollShiftCount: Int = 0
    @Published var previousLineAges: [UUID: Int] = [:]
    @Published var scrollProgress: Double = 1.0
    @Published var enteringLineIds: Set<UUID> = []
    @Published var enterProgress: Double = 1.0
    @Published var eventLogs: [HUDEventLogItem] = []

    var ensureEngineReady: (@MainActor (ASRBackend) async throws -> Void)?
    var onSyncLanguage: (@MainActor (String, String) -> Void)?

    private let streamManager: RealtimeStreamManager
    let localLLMService: LocalLLMService
    let translationService: AppleTranslationService
    let conversationSupport: ConversationSupportSettings
    private var conversationSupportCancellable: AnyCancellable? = nil
    private let micCapturer = LocalMicStreamCapturer()
    private var activeSessionId: String? = nil
    private var chunkTaskChain: Task<Void, Never>? = nil
    private var captureCancelled = false
    private var savedBeforeReply: (source: String, target: String)? = nil
    var finalizedSegmentKeys: Set<String> = []
    var suppressedReplySegmentKeys: Set<String> = []
    var replyCooldownUntil: Date = .distantPast
    var replyGenerationTask: Task<Void, Never>? = nil
    var replyDismissTimer: Timer? = nil
    var replyConfirmTimer: Timer? = nil
    var speculativeTimer: Timer? = nil
    var speculativeTask: Task<ReplySuggestResult?, Never>? = nil
    var speculativeSegmentKey: String? = nil
    var speculativeSourceText: String = ""
    var speculativeCompletedResult: ReplySuggestResult? = nil
    var infoCardTask: Task<Void, Never>? = nil
    var infoCardDebounceTask: Task<Void, Never>? = nil
    var infoCardDismissTimer: Timer? = nil
    var infoCardCooldownUntil: Date = .distantPast
    let webSearchClient = WebSearchClient()
    private var liveInterimSegId: Int = 0
    private var externalSegCounter: Int = 10000

    private var animTimer: Timer? = nil
    private var captionExpireTimer: Timer? = nil
    private var scrollAnimStart: Date? = nil
    private var enterAnimStart: Date? = nil
    private var nextSentenceId: Int = 0
    var demoTask: Task<Void, Never>? = nil

    init(
        streamManager: RealtimeStreamManager,
        localLLMService: LocalLLMService,
        translationService: AppleTranslationService,
        conversationSupport: ConversationSupportSettings
    ) {
        self.streamManager = streamManager
        self.localLLMService = localLLMService
        self.translationService = translationService
        self.conversationSupport = conversationSupport
        self.conversationSupportCancellable = conversationSupport.$isEnabled
            .dropFirst()
            .sink { [weak self] enabled in
                Task { @MainActor [weak self] in
                    self?.applyConversationSupportEnabled(enabled)
                }
            }
    }

    func applyConversationSupportEnabled(_ enabled: Bool) {
        guard !enabled else { return }
        cancelSpeculativeReply()
        replyGenerationTask?.cancel()
        replyGenerationTask = nil
        replyConfirmTimer?.invalidate()
        replyConfirmTimer = nil
        replyDismissTimer?.invalidate()
        replyDismissTimer = nil
        replyAssistState = .empty
        dismissInfoCard(resetCooldown: true)
        if replyMode {
            if let saved = savedBeforeReply {
                sourceLanguage = saved.source
                targetLanguage = saved.target
            }
            savedBeforeReply = nil
            replyMode = false
        }
        setNotice("대화 지원이 꺼짐 · 홈 탭에서 켤 수 있습니다", isError: false)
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
            source: source,
            translated: translated,
            displayMode: displayMode,
            captionFlow: captionFlow,
            isInterim: isInterim,
            vadState: vadState,
            rms: isRealtimeActive ? rms : 0,
            rollingLines: visibleLines,
            exitingLines: exitingLines,
            scrollShiftCount: scrollShiftCount,
            previousLineAges: previousLineAges,
            scrollProgress: scrollProgress,
            enteringLineIds: enteringLineIds,
            enterProgress: enterProgress,
            liveInterimSource: liveInterimSource,
            liveInterimTranslated: liveInterimTranslated,
            replyAssist: replyAssistState,
            infoCard: infoCardState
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
        guard conversationSupport.isEnabled else {
            setNotice("대화 지원이 꺼짐 · 홈 탭에서 켤 수 있습니다", isError: true)
            return
        }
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

    func applyStreamEvent(_ ev: StreamCaptionEvent, sessionId: String, allowAutoReply: Bool = true) {
        let key = "\(sessionId):\(ev.segmentId)"

        // Swallow residual interim/final events from the user's own matched spoken reply.
        if suppressedReplySegmentKeys.contains(key) {
            return
        }

        // Check if the user spoke one of the currently displayed suggested replies.
        if replyAssistState.isAwaitingSelection && !replyMode {
            let isInterimEv = (ev.kind == "interim")
            if let matchedCandidate = SpokenReplyMatcher.match(
                spokenText: ev.text,
                translatedText: ev.translatedText,
                candidates: replyAssistState.suggestions,
                isInterim: isInterimEv
            ) {
                confirmSelectedReply(
                    matchedCandidate,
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
                conversationSupport.isEnabled &&
                replyAssistEnabled &&
                speculativeReplyEnabled &&
                !replyMode &&
                Date() >= replyCooldownUntil &&
                !replyAssistState.hasVisibleOverlay &&
                !replyAssistState.isLoading &&
                !isInfoCardCandidate(source: ev.text, translated: ev.translatedText ?? "", sourceLang: ev.language) {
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
                conversationSupport.isEnabled &&
                infoCardEnabled &&
                !replyMode {
                triggerInfoCardIfNeeded(for: ConversationTurn(
                    speaker: "other",
                    text: ev.text,
                    translated: ev.translatedText ?? "",
                    language: resolvedLang
                ))
            }

            if allowAutoReply &&
                conversationSupport.isEnabled &&
                replyAssistEnabled &&
                !replyMode &&
                Date() >= replyCooldownUntil &&
                !isInfoCardCandidate(source: ev.text, translated: ev.translatedText ?? "", sourceLang: resolvedLang) &&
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
                            selectedIndex: nil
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

    func clearRollingQueue() {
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

    func setNotice(_ text: String, isError: Bool) {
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
