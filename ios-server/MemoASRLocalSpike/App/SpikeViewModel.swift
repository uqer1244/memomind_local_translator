import SwiftUI
import UIKit
import Translation
import Combine

@MainActor
final class SpikeViewModel: ObservableObject {
    var isServerRunning: Bool = false
    @Published var selectedBackend: ASRBackend = .apple
    @Published var backendStates: [ASRBackend: ASRModelState] = [
        .qwen: .idle,
        .sensevoice: .idle,
        .apple: .idle,
    ]
    @Published var modelState: ASRModelState = .idle
    @Published var modelProgress: Double = 0
    @Published var modelStatusText: String = "미로드"
    @Published var selectedTranslationBackend: TranslationBackend = .apple
    @Published var plamoModelState: TranslationModelState = .idle
    @Published var plamoProgress: Double = 0
    @Published var plamoStatusText: String = "미로드"
    @Published var isPlamoCachedOnDisk: Bool = PLaMo3TranslateCoreMLRunner.isModelCachedOnDisk()
    @Published var plamoCachedSizeMB: Int = PLaMo3TranslateCoreMLRunner.cachedSizeMB()
    @Published var selectedLLMModel: LocalLLMModel = .gemma4E2B
    @Published var llmStates: [LocalLLMModel: LocalLLMState] = Dictionary(
        uniqueKeysWithValues: LocalLLMModel.allCases.map { ($0, .idle) }
    )
    @Published var llmProgress: Double = 0
    @Published var llmStatusText: String = "미로드"
    @Published var llmCachedModels: Set<LocalLLMModel> = []
    @Published var llmTestInput: String = "안녕하세요! 지금 한 문장으로 자기소개 해주세요."
    @Published var llmTestReply: String = ""
    @Published var isTestingLLM: Bool = false
    @Published var availableMemoryMB: Int = NetworkUtils.availableMemoryMB()
    @Published var thermalState: String = NetworkUtils.thermalStateName()
    @Published var selectedLanguage: String = "Korean"
    @Published var targetLanguage: String = "Korean"
    @Published var packStatuses: [LanguagePackStatus] = []
    @Published var installConfig: TranslationSession.Configuration?
    @Published var translationTestText: String = ""
    @Published var isTestingTranslation: Bool = false
    var logs: [ServerLogEntry] = []
    @Published var isBenchmarking: Bool = false
    @Published var lastBenchmarkText: String = ""

    @Published var currentPhase: String = "unloaded"
    @Published var currentStatusLabel: String = "로딩전"
    @Published var requestCount: Int = 0
    @Published var lastLatencyMs: Int = 0
    @Published var lastTranscript: String = ""
    @Published var lastTranslation: String = ""
    @Published var recentCaptions: [MemoASRActivityAttributes.CaptionItem] = []
    @Published var liveInterimSource: String = ""
    @Published var liveInterimTranslated: String = ""
    @Published var liveLangPair: String = ""
    var activeLanguageLabel: String = "Korean"

    var captionSeq: Int = 0

    let keepAlive = BackgroundKeepAlive()
    let travelLog = TravelLogStore()
    let historyStore = TranslationHistoryStore()
    let recorder = AudioRecorderHelper()
    let liveActivity = LiveActivityManager()
    let asrEngine = ASREngine()
    let translationService = AppleTranslationService()
    let localLLMService = LocalLLMService()
    private static var didScheduleInfoCardDemo = false
    let conversationSupport = ConversationSupportSettings()
    private(set) var hudSimulator: GlassesHUDSimulator!
    private var conversationSupportCancellable: AnyCancellable?
    private var server: LocalHTTPServer?
    private var statsTimer: Timer?

    static let languageOptions = ["Auto", "Korean", "English", "Japanese", "Chinese"]
    static let targetLanguageOptions = ["Off", "Korean", "English", "Japanese", "Chinese", "Spanish", "French", "German"]

    init() {
        keepAlive.onLocationUpdate = { [weak self] location in
            self?.travelLog.recordTrackPoint(location)
        }
        let provider = SnapshotProvider(
            getSnapshot: { [weak self] in
                guard let self else {
                    return (0, 0, "unknown", false, "unknown")
                }
                return (
                    uptimeSec: self.keepAlive.uptimeSeconds,
                    heartbeatCount: self.keepAlive.heartbeatCount,
                    appState: NetworkUtils.appStateName(),
                    bgLocationActive: self.keepAlive.isRunning,
                    locationAuth: self.keepAlive.authStatusShort
                )
            },
            onLog: { [weak self] entry in
                guard let self else { return }
                self.logs.insert(entry, at: 0)
                if self.logs.count > 50 {
                    self.logs.removeLast(self.logs.count - 50)
                }
            },
            onInferenceStart: { [weak self] language in
                guard let self else { return }
                self.activeLanguageLabel = (language?.isEmpty == false) ? language! : "Auto"
                self.currentPhase = "processing"
                self.currentStatusLabel = "처리중"
                self.pushLiveActivity(force: true)
            },
            onInferenceFinish: { [weak self] result, error in
                guard let self else { return }
                if let result {
                    self.requestCount += 1
                    self.lastLatencyMs = result.elapsedMs
                    self.lastTranscript = result.text
                    self.lastTranslation = result.translatedText ?? ""
                    self.activeLanguageLabel = result.language ?? "Auto"
                    if let target = result.targetLanguage, !target.isEmpty {
                        self.targetLanguage = target
                    }
                    self.appendCaption(
                        source: result.text,
                        translated: result.translatedText,
                        sourceLang: result.language,
                        targetLang: result.targetLanguage,
                        engine: result.engine,
                        elapsedMs: result.elapsedMs,
                        translateMs: result.translateMs,
                        origin: "요청"
                    )
                    self.currentPhase = "done"
                    self.currentStatusLabel = "처리완료 · 대기중"
                } else {
                    self.currentPhase = "error"
                    self.currentStatusLabel = error ?? "오류"
                }
                self.refreshStats()
                self.pushLiveActivity(force: true)
            },
            onRemotePhase: { [weak self] phase, label in
                guard let self else { return }
                self.currentPhase = phase
                self.currentStatusLabel = label
                self.pushLiveActivity(force: true)
            },
            onEngineSelect: { [weak self] backend, shouldLoad in
                guard let self else { return }
                self.selectBackend(backend)
                if shouldLoad {
                    if case .ready = self.backendStates[backend] ?? .idle {
                        return
                    }
                    self.loadModel()
                }
            },
            onTranslationEngineSelect: { [weak self] backend, shouldLoad in
                guard let self else { return }
                self.selectTranslationBackend(backend)
                if shouldLoad && backend == .plamo3 {
                    if case .ready = self.plamoModelState {
                        return
                    }
                    self.loadPlamo3()
                }
            },
            onLLMModelAction: { [weak self] model, action in
                guard let self else { return }
                switch action {
                case "load":
                    self.selectLLMModel(model)
                    if case .ready = self.llmStates[model] ?? .idle {
                        return
                    }
                    self.loadLLMModel()
                case "unload":
                    self.unloadLLMModel(model)
                default:
                    self.selectLLMModel(model)
                }
            },
            onLanguageSync: { [weak self] source, target in
                guard let self else { return }
                let canonicalSource = self.canonicalLanguageName(source, isTarget: false)
                let canonicalTarget = self.canonicalLanguageName(target, isTarget: true)
                self.selectedLanguage = canonicalSource
                self.targetLanguage = canonicalTarget
                self.activeLanguageLabel = canonicalSource
                let src = self.shortLangCode(canonicalSource)
                let dst = self.shortLangCode(canonicalTarget)
                self.liveLangPair = (!dst.isEmpty && dst != src)
                    ? "\(src.isEmpty ? "AUTO" : src)→\(dst)"
                    : (src.isEmpty ? "AUTO" : src)
                self.pushLiveActivity(force: true)
            },
            getLogs: { [weak self] in
                guard let self else {
                    return LogsResponse(ok: false, activeEngine: "unknown", appState: "unknown", requestCount: 0, recentCaptions: [], logs: [])
                }
                let fmt = ISO8601DateFormatter()
                let items = self.logs.map {
                    LogItemDTO(
                        timestamp: fmt.string(from: $0.timestamp),
                        method: $0.method,
                        path: $0.path,
                        status: $0.status,
                        appState: $0.appState,
                        elapsedMs: $0.elapsedMs,
                        summary: $0.summary
                    )
                }
                return LogsResponse(
                    ok: true,
                    activeEngine: self.selectedBackend.rawValue,
                    appState: NetworkUtils.appStateName(),
                    requestCount: self.requestCount,
                    recentCaptions: self.recentCaptions,
                    logs: items
                )
            }
        )

        let stream = RealtimeStreamManager(
            asrEngine: asrEngine,
            translationService: translationService,
            onFinalCaption: { [weak self] result in
                guard let self else { return }
                self.requestCount += 1
                self.lastLatencyMs = result.elapsedMs
                self.lastTranscript = result.text
                self.lastTranslation = result.translatedText ?? ""
                self.liveInterimSource = ""
                self.liveInterimTranslated = ""
                self.activeLanguageLabel = result.language ?? "Auto"
                if let target = result.targetLanguage, !target.isEmpty {
                    self.targetLanguage = target
                }
                let src = self.shortLangCode(result.language)
                let dst = self.shortLangCode(result.targetLanguage)
                self.liveLangPair = (!dst.isEmpty && dst != src)
                    ? "\(src.isEmpty ? "AUTO" : src)→\(dst)"
                    : (src.isEmpty ? "AUTO" : src)
                self.appendCaption(
                    source: result.text,
                    translated: result.translatedText,
                    sourceLang: result.language,
                    targetLang: result.targetLanguage,
                    engine: result.engine,
                    elapsedMs: result.elapsedMs,
                    translateMs: result.translateMs,
                    origin: "실시간"
                )
                let preview = result.translatedText ?? result.text
                self.logs.insert(ServerLogEntry(
                    timestamp: Date(),
                    method: "STREAM",
                    path: "/stream/final",
                    status: 200,
                    appState: result.appState,
                    elapsedMs: result.elapsedMs,
                    summary: "\(result.audioSec)s \(result.rtfx)x \"\(preview.prefix(40))\""
                ), at: 0)
                if self.logs.count > 50 { self.logs.removeLast(self.logs.count - 50) }
                if !self.hudSimulator.isLocalMicActive && !self.hudSimulator.isDemoPlaying {
                    self.hudSimulator.mirrorExternalFinal(result: result)
                }
                self.refreshStats()
                self.pushLiveActivity(force: true)
            },
            onInterimCaption: { [weak self] source, translated, sourceLang, targetLang, elapsedMs in
                guard let self else { return }
                self.liveInterimSource = String(source.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
                self.liveInterimTranslated = String(translated.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
                let src = self.shortLangCode(sourceLang)
                let dst = self.shortLangCode(targetLang)
                self.liveLangPair = (!dst.isEmpty && dst != src)
                    ? "\(src.isEmpty ? "AUTO" : src)→\(dst)"
                    : (src.isEmpty ? "AUTO" : src)
                if elapsedMs > 0 {
                    self.lastLatencyMs = elapsedMs
                }
                if !self.hudSimulator.isLocalMicActive && !self.hudSimulator.isDemoPlaying {
                    self.hudSimulator.mirrorExternalInterim(
                        source: source,
                        translated: translated,
                        sourceLang: sourceLang,
                        targetLang: targetLang,
                        elapsedMs: elapsedMs
                    )
                }
                self.pushLiveActivity(force: false, minInterval: 0.45)
            },
            onStreamActiveChange: { [weak self] active in
                guard let self else { return }
                if active {
                    self.currentPhase = "recording"
                    self.currentStatusLabel = "실시간 듣기"
                } else {
                    self.liveInterimSource = ""
                    self.liveInterimTranslated = ""
                    let isReady: Bool
                    if case .ready = self.modelState { isReady = true } else { isReady = false }
                    self.currentPhase = isReady ? "done" : "unloaded"
                    self.currentStatusLabel = isReady ? "대기중" : "로딩전"
                }
                if !self.hudSimulator.isLocalMicActive && !self.hudSimulator.isDemoPlaying {
                    self.hudSimulator.mirrorExternalStreamActive(active)
                }
                self.pushLiveActivity(force: true)
            }
        )
        self.hudSimulator = GlassesHUDSimulator(
            streamManager: stream,
            localLLMService: localLLMService,
            translationService: translationService,
            conversationSupport: conversationSupport
        )

        self.conversationSupportCancellable = conversationSupport.$isEnabled
            .dropFirst()
            .sink { [weak self] enabled in
                guard !enabled else { return }
                Task { @MainActor [weak self] in
                    self?.unloadLLMModel()
                }
            }

        self.server = LocalHTTPServer(
            port: LocalHTTPServer.defaultPort,
            asrEngine: asrEngine,
            translationService: translationService,
            localLLMService: localLLMService,
            streamManager: stream,
            snapshotProvider: provider,
            onStateChange: { [weak self] running, error in
                self?.isServerRunning = running
                self?.pushLiveActivity(force: true)
            }
        )

        self.hudSimulator.ensureEngineReady = { [weak self] backend in
            guard let self else { return }
            try await self.ensureBackendReady(backend)
        }
        self.hudSimulator.onSyncLanguage = { [weak self] source, target in
            guard let self else { return }
            let canonicalSource = self.canonicalLanguageName(source, isTarget: false)
            let canonicalTarget = self.canonicalLanguageName(target, isTarget: true)
            self.selectedLanguage = canonicalSource
            self.targetLanguage = canonicalTarget
            self.activeLanguageLabel = canonicalSource
            let src = self.shortLangCode(canonicalSource)
            let dst = self.shortLangCode(canonicalTarget)
            self.liveLangPair = (!dst.isEmpty && dst != src)
                ? "\(src.isEmpty ? "AUTO" : src)→\(dst)"
                : (src.isEmpty ? "AUTO" : src)
            self.pushLiveActivity(force: true)
        }

        startServer()
        startStatsTimer()
        refreshPackStatuses()
        refreshLLMCachedModels()
        #if targetEnvironment(simulator)
        applySimulatorLaunchArguments()
        #endif
        if ProcessInfo.processInfo.arguments.contains("-info-card-demo"),
           !SpikeViewModel.didScheduleInfoCardDemo {
            SpikeViewModel.didScheduleInfoCardDemo = true
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                self?.hudSimulator.runScriptedDemo(scenario: .infoCard)
            }
        }
    }


    func makeActivityState() -> MemoASRActivityAttributes.ContentState {
        let isReady: Bool
        if case .ready = modelState { isReady = true } else { isReady = false }
        return MemoASRActivityAttributes.ContentState(
            phase: currentPhase,
            statusLabel: currentStatusLabel,
            isServerRunning: isServerRunning,
            isGPSActive: keepAlive.isRunning,
            modelReady: isReady,
            language: activeLanguageLabel,
            requestCount: requestCount,
            lastLatencyMs: lastLatencyMs,
            availableMemoryMB: availableMemoryMB,
            thermalState: thermalState,
            lastTranscript: lastTranscript,
            targetLanguage: targetLanguage,
            lastTranslation: lastTranslation,
            recentCaptions: recentCaptions,
            liveInterimSource: liveInterimSource,
            liveInterimTranslated: liveInterimTranslated,
            liveLangPair: liveLangPair
        )
    }

    func canonicalLanguageName(_ raw: String?, isTarget: Bool) -> String {
        guard let raw else { return isTarget ? "Off" : "Auto" }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return isTarget ? "Off" : "Auto" }
        switch trimmed.replacingOccurrences(of: "_", with: "-").lowercased() {
        case "auto": return isTarget ? "Off" : "Auto"
        case "off", "none": return isTarget ? "Off" : "Auto"
        case "korean", "ko", "ko-kr": return "Korean"
        case "english", "en", "en-us", "en-gb": return "English"
        case "japanese", "ja", "ja-jp": return "Japanese"
        case "chinese", "zh", "zh-cn", "zh-hans", "zh-tw", "zh-hant": return "Chinese"
        case "spanish", "es": return "Spanish"
        case "french", "fr": return "French"
        case "german", "de": return "German"
        default: return trimmed
        }
    }

    func shortLangCode(_ raw: String?) -> String {
        guard let raw else { return "" }
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "korean", "ko", "ko-kr": return "KO"
        case "english", "en", "en-us", "en-gb": return "EN"
        case "japanese", "ja", "ja-jp": return "JA"
        case "chinese", "zh", "zh-cn", "zh-hans": return "ZH"
        case "zh-tw", "zh-hant": return "ZH-T"
        case "spanish", "es": return "ES"
        case "french", "fr": return "FR"
        case "german", "de": return "DE"
        case "italian", "it": return "IT"
        case "portuguese", "pt": return "PT"
        case "russian", "ru": return "RU"
        case "arabic", "ar": return "AR"
        case "auto": return "AUTO"
        case "off", "none", "": return ""
        default: return String(raw.prefix(4)).uppercased()
        }
    }

    func appendCaption(
        source: String,
        translated: String?,
        sourceLang: String?,
        targetLang: String?,
        engine: String = "",
        elapsedMs: Int = 0,
        translateMs: Int? = nil,
        origin: String = ""
    ) {
        let trimmedSource = String(source.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        let trimmedTranslated = String((translated ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        guard !trimmedSource.isEmpty || !trimmedTranslated.isEmpty else { return }

        let src = shortLangCode(sourceLang)
        let dst = shortLangCode(targetLang)
        let pair: String
        if !dst.isEmpty && dst != src {
            pair = "\(src.isEmpty ? "AUTO" : src)→\(dst)"
        } else {
            pair = src.isEmpty ? "AUTO" : src
        }

        captionSeq += 1
        let item = MemoASRActivityAttributes.CaptionItem(
            id: captionSeq,
            source: trimmedSource,
            translated: trimmedTranslated,
            langPair: pair
        )
        recentCaptions.insert(item, at: 0)
        if recentCaptions.count > 3 {
            recentCaptions = Array(recentCaptions.prefix(3))
        }
        travelLog.recordTranslation(
            source: trimmedSource,
            translated: trimmedTranslated,
            langPair: pair,
            location: keepAlive.lastLocation
        )
        historyStore.record(
            source: trimmedSource,
            translated: trimmedTranslated,
            langPair: pair,
            engine: engine,
            elapsedMs: elapsedMs,
            translateMs: translateMs,
            origin: origin,
            placeName: travelLog.nearestPlaceName(for: keepAlive.lastLocation)
        )
    }


    func pushLiveActivity(force: Bool, minInterval: TimeInterval = 5.0) {
        liveActivity.update(state: makeActivityState(), force: force, minInterval: minInterval)
    }

    func toggleLiveActivity() {
        if liveActivity.isActive {
            liveActivity.stop(finalState: makeActivityState())
        } else {
            refreshStats()
            liveActivity.start(initialState: makeActivityState())
        }
    }

    func toggleGPS() {
        if keepAlive.isRunning {
            keepAlive.stop()
        } else {
            keepAlive.start()
        }
        pushLiveActivity(force: true)
    }

    func startStatsTimer() {
        statsTimer?.invalidate()
        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshStats()
                self.pushLiveActivity(force: false)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        statsTimer = timer
    }

    func refreshStats() {
        let mem = NetworkUtils.availableMemoryMB()
        if mem > 0 {
            availableMemoryMB = mem
        }
        thermalState = NetworkUtils.thermalStateName()
    }

    func startServer() {
        server?.start()
    }


    var isModelReady: Bool {
        if case .ready = modelState { return true }
        return false
    }

    var resolvedMonitorLangPair: String {
        if !liveLangPair.isEmpty { return liveLangPair }
        return recentCaptions.first?.langPair ?? ""
    }

    func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
