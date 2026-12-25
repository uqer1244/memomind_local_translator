import SwiftUI
import UIKit
import Translation

@MainActor
final class SpikeViewModel: ObservableObject {
    @Published var isServerRunning: Bool = false
    @Published var serverError: String?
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
    @Published var localIPs: [LocalAddressInfo] = NetworkUtils.localIPv4Addresses()
    @Published var selectedLanguage: String = "Korean"
    @Published var targetLanguage: String = "Korean"
    @Published var packStatuses: [LanguagePackStatus] = []
    @Published var installConfig: TranslationSession.Configuration?
    @Published var translationTestText: String = ""
    @Published var isTestingTranslation: Bool = false
    @Published var logs: [ServerLogEntry] = []
    @Published var isBenchmarking: Bool = false
    @Published var lastBenchmarkText: String = ""

    @Published var currentPhase: String = "unloaded"
    @Published var currentStatusLabel: String = "로딩전"
    @Published var requestCount: Int = 0
    @Published var lastLatencyMs: Int = 0
    @Published var lastRTFx: Double = 0
    @Published var lastTranscript: String = ""
    @Published var lastTranslation: String = ""
    @Published var recentCaptions: [MemoASRActivityAttributes.CaptionItem] = []
    @Published var liveInterimSource: String = ""
    @Published var liveInterimTranslated: String = ""
    @Published var liveLangPair: String = ""
    @Published var activeLanguageLabel: String = "Korean"

    private var captionSeq: Int = 0

    let keepAlive = BackgroundKeepAlive()
    let travelLog = TravelLogStore()
    let historyStore = TranslationHistoryStore()
    let recorder = AudioRecorderHelper()
    let liveActivity = LiveActivityManager()
    let asrEngine = ASREngine()
    let translationService = AppleTranslationService()
    let localLLMService = LocalLLMService()
    private var streamManager: RealtimeStreamManager?
    private(set) var hudSimulator: GlassesHUDSimulator!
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
            onInferenceStart: { [weak self] endpoint, language in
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
                    self.lastRTFx = result.rtfx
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
                self.lastRTFx = result.rtfx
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
        self.streamManager = stream
        self.hudSimulator = GlassesHUDSimulator(
            streamManager: stream,
            localLLMService: localLLMService,
            translationService: translationService
        )

        self.server = LocalHTTPServer(
            port: LocalHTTPServer.defaultPort,
            asrEngine: asrEngine,
            translationService: translationService,
            localLLMService: localLLMService,
            streamManager: stream,
            snapshotProvider: provider,
            onStateChange: { [weak self] running, error in
                self?.isServerRunning = running
                self?.serverError = error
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
    }

    private var preferredTailscaleIP: String {
        localIPs.first(where: { $0.label == "Tailscale" })?.ip
            ?? localIPs.first(where: { $0.label == "Wi-Fi" })?.ip
            ?? "127.0.0.1"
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
            heartbeatCount: keepAlive.heartbeatCount,
            requestCount: requestCount,
            lastLatencyMs: lastLatencyMs,
            lastRTFx: lastRTFx,
            availableMemoryMB: availableMemoryMB,
            thermalState: thermalState,
            lastTranscript: lastTranscript,
            tailscaleIP: preferredTailscaleIP,
            targetLanguage: targetLanguage,
            lastTranslation: lastTranslation,
            recentCaptions: recentCaptions,
            liveInterimSource: liveInterimSource,
            liveInterimTranslated: liveInterimTranslated,
            liveLangPair: liveLangPair
        )
    }

    private func canonicalLanguageName(_ raw: String?, isTarget: Bool) -> String {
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

    private func shortLangCode(_ raw: String?) -> String {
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

    private func appendCaption(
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

    func refreshPackStatuses() {
        Task { [weak self] in
            guard let self else { return }
            let statuses = await self.translationService.checkPackStatuses()
            self.packStatuses = statuses
        }
    }

    func installLanguagePack(source: String, target: String) {
        let newConfig = TranslationSession.Configuration(
            source: Locale.Language(identifier: source),
            target: Locale.Language(identifier: target)
        )
        installConfig = newConfig
    }

    func runTranslationTest() {
        guard !isTestingTranslation else { return }
        let tgt = targetLanguage == "Off" ? "Korean" : targetLanguage
        let backend = selectedTranslationBackend
        if backend == .plamo3 {
            guard case .ready = plamoModelState else {
                translationTestText = "PLaMo 3 0.8B가 아직 로드되지 않았습니다. 위에서 먼저 준비하세요."
                return
            }
        }
        isTestingTranslation = true
        translationTestText = "번역 중 (\(backend.displayName))..."
        currentPhase = "processing"
        currentStatusLabel = "처리중"
        pushLiveActivity(force: true)
        Task { [weak self] in
            guard let self else { return }
            defer { self.isTestingTranslation = false }
            do {
                let res = try await self.translationService.translate(
                    text: "The train leaves at six, not seven.",
                    source: "en",
                    target: tgt,
                    appState: NetworkUtils.appStateName(),
                    backend: backend
                )
                self.translationTestText = "[\(res.engine)] \(res.sourceLanguage)→\(res.targetLanguage) (\(res.elapsedMs)ms)\n\(res.translatedText)"
                self.lastTranslation = res.translatedText
                self.lastTranscript = res.sourceText
                self.lastLatencyMs = res.elapsedMs
                self.appendCaption(
                    source: res.sourceText,
                    translated: res.translatedText,
                    sourceLang: res.sourceLanguage,
                    targetLang: res.targetLanguage,
                    engine: res.engine,
                    elapsedMs: res.elapsedMs,
                    translateMs: res.elapsedMs,
                    origin: "번역 테스트"
                )
                self.currentPhase = "done"
                self.currentStatusLabel = "처리완료 · 대기중"
                self.pushLiveActivity(force: true)
                self.refreshPackStatuses()
            } catch {
                self.translationTestText = "실패: \(error.localizedDescription)"
                self.currentPhase = "error"
                self.currentStatusLabel = "오류"
                self.pushLiveActivity(force: true)
            }
        }
    }

    func selectTranslationBackend(_ backend: TranslationBackend) {
        selectedTranslationBackend = backend
        isPlamoCachedOnDisk = PLaMo3TranslateCoreMLRunner.isModelCachedOnDisk()
        plamoCachedSizeMB = PLaMo3TranslateCoreMLRunner.cachedSizeMB()
        Task { [weak self] in
            guard let self else { return }
            await self.translationService.selectBackend(backend)
        }
    }

    func loadPlamo3() {
        if case .loading = plamoModelState { return }
        plamoModelState = .loading(progress: 0, status: "로딩 시작...")
        plamoProgress = 0
        plamoStatusText = "로딩 시작..."
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.translationService.loadPlamo3 { [weak self] pct, msg in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.plamoProgress = pct
                        self.plamoStatusText = msg
                        self.plamoModelState = .loading(progress: pct, status: msg)
                    }
                }
                self.plamoModelState = .ready
                self.plamoProgress = 1.0
                self.plamoStatusText = "준비 완료 (PLaMo 3 0.8B)"
                self.isPlamoCachedOnDisk = PLaMo3TranslateCoreMLRunner.isModelCachedOnDisk()
                self.plamoCachedSizeMB = PLaMo3TranslateCoreMLRunner.cachedSizeMB()
                self.refreshStats()
            } catch {
                self.plamoModelState = .failed(error.localizedDescription)
                self.plamoStatusText = "실패: \(error.localizedDescription)"
                self.isPlamoCachedOnDisk = PLaMo3TranslateCoreMLRunner.isModelCachedOnDisk()
                self.plamoCachedSizeMB = PLaMo3TranslateCoreMLRunner.cachedSizeMB()
            }
        }
    }

    func unloadPlamo3() {
        Task { [weak self] in
            guard let self else { return }
            await self.translationService.unloadPlamo3()
            self.plamoModelState = .idle
            self.plamoProgress = 0
            self.plamoStatusText = "언로드됨"
            self.refreshStats()
        }
    }

    func clearPlamo3Cache() {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.translationService.clearPlamo3Cache()
                self.plamoModelState = .idle
                self.plamoProgress = 0
                self.plamoStatusText = "캐시 삭제됨"
                self.isPlamoCachedOnDisk = false
                self.plamoCachedSizeMB = 0
                self.refreshStats()
            } catch {
                self.plamoStatusText = "캐시 삭제 실패: \(error.localizedDescription)"
            }
        }
    }

    func refreshLLMCachedModels() {
        Task { [weak self] in
            guard let self else { return }
            let ids = await self.localLLMService.cachedModelIds()
            self.llmCachedModels = Set(ids.compactMap { LocalLLMModel(rawValue: $0) })
        }
    }

    func selectLLMModel(_ model: LocalLLMModel) {
        selectedLLMModel = model
        let st = llmStates[model] ?? .idle
        switch st {
        case .idle:
            llmProgress = 0
            llmStatusText = "미로드"
        case .loading(let pct, let status):
            llmProgress = pct
            llmStatusText = status
        case .ready:
            llmProgress = 1.0
            llmStatusText = "준비 완료 (\(model.displayName))"
        case .failed(let msg):
            llmProgress = 0
            llmStatusText = "실패: \(msg)"
        }
        refreshLLMCachedModels()
        Task { [weak self] in
            guard let self else { return }
            await self.localLLMService.selectModel(model)
        }
    }

    func loadLLMModel() {
        let target = selectedLLMModel
        if case .loading = llmStates[target] ?? .idle { return }
        llmStates[target] = .loading(progress: 0, status: "다운로드/로딩 시작...")
        llmProgress = 0
        llmStatusText = "다운로드/로딩 시작..."
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.localLLMService.loadModel(target) { [weak self] pct, msg in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.llmStates[target] = .loading(progress: pct, status: msg)
                        guard self.selectedLLMModel == target else { return }
                        self.llmProgress = pct
                        self.llmStatusText = msg
                    }
                }
                for m in LocalLLMModel.allCases {
                    self.llmStates[m] = await self.localLLMService.state(for: m)
                }
                if self.selectedLLMModel == target {
                    self.llmProgress = 1.0
                    self.llmStatusText = "준비 완료 (\(target.displayName))"
                }
                self.refreshLLMCachedModels()
                self.refreshStats()
            } catch {
                self.llmStates[target] = .failed(error.localizedDescription)
                if self.selectedLLMModel == target {
                    self.llmStatusText = "실패: \(error.localizedDescription)"
                }
                self.refreshLLMCachedModels()
            }
        }
    }

    func cancelLLMDownload() {
        Task { [weak self] in
            guard let self else { return }
            await self.localLLMService.cancelDownload()
        }
    }

    func unloadLLMModel(_ model: LocalLLMModel? = nil) {
        let target = model ?? selectedLLMModel
        Task { [weak self] in
            guard let self else { return }
            await self.localLLMService.unloadModel(target)
            self.llmStates[target] = .idle
            if self.selectedLLMModel == target {
                self.llmProgress = 0
                self.llmStatusText = "언로드됨"
            }
            self.refreshStats()
        }
    }

    func deleteLLMCache() {
        let target = selectedLLMModel
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.localLLMService.deleteCachedModel(target)
                self.llmStates[target] = .idle
                if self.selectedLLMModel == target {
                    self.llmProgress = 0
                    self.llmStatusText = "캐시 삭제됨"
                }
                self.refreshLLMCachedModels()
                self.refreshStats()
            } catch {
                self.llmStatusText = "캐시 삭제 실패: \(error.localizedDescription)"
            }
        }
    }

    func runLLMChatTest() {
        guard !isTestingLLM else { return }
        let model = selectedLLMModel
        guard case .ready = llmStates[model] ?? .idle else {
            llmTestReply = "\(model.displayName)가 아직 로드되지 않았습니다. 위에서 먼저 준비하세요."
            return
        }
        let prompt = llmTestInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else {
            llmTestReply = "질문을 입력하세요."
            return
        }
        isTestingLLM = true
        llmTestReply = "응답 생성 중 (\(model.displayName))..."
        Task { [weak self] in
            guard let self else { return }
            defer { self.isTestingLLM = false }
            do {
                let res = try await self.localLLMService.chat(
                    messages: nil,
                    prompt: prompt,
                    system: nil,
                    maxTokens: 256,
                    reset: true,
                    appState: NetworkUtils.appStateName(),
                    modelOverride: model
                )
                self.llmTestReply = String(
                    format: "[%@] %.1f tok/s · %dms (%d→%d tok)\n%@",
                    res.model, res.tokensPerSec, res.elapsedMs, res.promptTokens, res.generatedTokens, res.reply
                )
                self.logs.insert(ServerLogEntry(
                    timestamp: Date(),
                    method: "LOCAL",
                    path: "/llm/chat",
                    status: 200,
                    appState: res.appState,
                    elapsedMs: res.elapsedMs,
                    summary: "[\(res.model)] \(res.generatedTokens)tok \"\(res.reply.prefix(40))\""
                ), at: 0)
                if self.logs.count > 50 { self.logs.removeLast(self.logs.count - 50) }
                self.refreshStats()
            } catch {
                self.llmTestReply = "실패: \(error.localizedDescription)"
            }
        }
    }

    func pushLiveActivity(force: Bool, minInterval: TimeInterval = 5.0) {
        liveActivity.update(state: makeActivityState(), force: force, minInterval: minInterval)
    }

    func toggleLiveActivity() {
        if liveActivity.isActive {
            liveActivity.stop(finalState: makeActivityState())
        } else {
            refreshStats()
            liveActivity.start(
                initialState: makeActivityState(),
                port: Int(LocalHTTPServer.defaultPort)
            )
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
        localIPs = NetworkUtils.localIPv4Addresses()
    }

    func startServer() {
        server?.start()
    }

    func selectBackend(_ backend: ASRBackend) {
        selectedBackend = backend
        let st = backendStates[backend] ?? .idle
        modelState = st
        switch st {
        case .idle:
            modelProgress = 0
            modelStatusText = "미로드"
            currentPhase = "unloaded"
            currentStatusLabel = "로딩전"
        case .loading(let pct, let status):
            modelProgress = pct
            modelStatusText = status
            currentPhase = "loading"
            currentStatusLabel = String(format: "로딩중 %.0f%%", pct * 100)
        case .ready:
            modelProgress = 1.0
            modelStatusText = "준비 완료 (\(backend.displayName))"
            currentPhase = "ready"
            currentStatusLabel = "대기중"
        case .failed(let msg):
            modelProgress = 0
            modelStatusText = "실패: \(msg)"
            currentPhase = "error"
            currentStatusLabel = "오류"
        }
        Task { [weak self] in
            guard let self else { return }
            await self.asrEngine.selectBackend(backend)
        }
        pushLiveActivity(force: true)
    }

    func ensureBackendReady(_ target: ASRBackend) async throws {
        selectedBackend = target
        await asrEngine.selectBackend(target)
        if case .ready = await asrEngine.state(for: target) {
            backendStates[target] = .ready
            modelState = .ready
            modelProgress = 1.0
            modelStatusText = "준비 완료 (\(target.displayName))"
            return
        }
        backendStates[target] = .loading(progress: 0, status: "다운로드/로딩 시작...")
        modelState = .loading(progress: 0, status: "다운로드/로딩 시작...")
        modelProgress = 0
        modelStatusText = "다운로드/로딩 시작..."
        currentPhase = "loading"
        currentStatusLabel = "로딩중"
        pushLiveActivity(force: true)

        do {
            try await asrEngine.loadModel(backend: target) { [weak self] pct, msg in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.backendStates[target] = .loading(progress: pct, status: msg)
                    guard self.selectedBackend == target else { return }
                    self.modelProgress = pct
                    self.modelStatusText = msg
                    self.modelState = .loading(progress: pct, status: msg)
                    self.currentPhase = "loading"
                    self.currentStatusLabel = String(format: "로딩중 %.0f%%", pct * 100)
                    self.pushLiveActivity(force: false)
                }
            }
            backendStates[.qwen] = await asrEngine.state(for: .qwen)
            backendStates[.sensevoice] = await asrEngine.state(for: .sensevoice)
            backendStates[.apple] = await asrEngine.state(for: .apple)
            if selectedBackend == target {
                modelState = .ready
                modelProgress = 1.0
                modelStatusText = "준비 완료 (\(target.displayName))"
                currentPhase = "ready"
                currentStatusLabel = "대기중"
            }
            refreshStats()
            pushLiveActivity(force: true)
        } catch {
            backendStates[target] = .failed(error.localizedDescription)
            if selectedBackend == target {
                modelState = .failed(error.localizedDescription)
                modelStatusText = "실패: \(error.localizedDescription)"
                currentPhase = "error"
                currentStatusLabel = "오류"
            }
            pushLiveActivity(force: true)
            throw error
        }
    }

    func loadModel() {
        let target = selectedBackend
        guard case .loading = backendStates[target] ?? .idle else {
            backendStates[target] = .loading(progress: 0, status: "다운로드/로딩 시작...")
            modelState = .loading(progress: 0, status: "다운로드/로딩 시작...")
            modelProgress = 0
            modelStatusText = "다운로드/로딩 시작..."
            currentPhase = "loading"
            currentStatusLabel = "로딩중"
            pushLiveActivity(force: true)
            Task { [weak self] in
                guard let self else { return }
                do {
                    try await self.asrEngine.loadModel(backend: target) { [weak self] pct, msg in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            self.backendStates[target] = .loading(progress: pct, status: msg)
                            guard self.selectedBackend == target else { return }
                            self.modelProgress = pct
                            self.modelStatusText = msg
                            self.modelState = .loading(progress: pct, status: msg)
                            self.currentPhase = "loading"
                            self.currentStatusLabel = String(format: "로딩중 %.0f%%", pct * 100)
                            self.pushLiveActivity(force: false)
                        }
                    }
                    // Sync CoreML mutual exclusion states
                    self.backendStates[.qwen] = await self.asrEngine.state(for: .qwen)
                    self.backendStates[.sensevoice] = await self.asrEngine.state(for: .sensevoice)
                    self.backendStates[.apple] = await self.asrEngine.state(for: .apple)
                    if self.selectedBackend == target {
                        self.modelState = .ready
                        self.modelProgress = 1.0
                        self.modelStatusText = "준비 완료 (\(target.displayName))"
                        self.currentPhase = "ready"
                        self.currentStatusLabel = "대기중"
                    }
                    self.refreshStats()
                    self.pushLiveActivity(force: true)
                } catch {
                    self.backendStates[target] = .failed(error.localizedDescription)
                    if self.selectedBackend == target {
                        self.modelState = .failed(error.localizedDescription)
                        self.modelStatusText = "실패: \(error.localizedDescription)"
                        self.currentPhase = "error"
                        self.currentStatusLabel = "오류"
                    }
                    self.pushLiveActivity(force: true)
                }
            }
            return
        }
    }

    func unloadModel() {
        let target = selectedBackend
        Task { [weak self] in
            guard let self else { return }
            await self.asrEngine.unloadModel(backend: target)
            self.backendStates[target] = .idle
            if self.selectedBackend == target {
                self.modelState = .idle
                self.modelProgress = 0
                self.modelStatusText = "언로드됨"
                self.currentPhase = "unloaded"
                self.currentStatusLabel = "로딩전"
            }
            self.refreshStats()
            self.pushLiveActivity(force: true)
        }
    }

    func toggleRecordSample() {
        let starting = !recorder.isRecording
        if starting {
            currentPhase = "recording"
            currentStatusLabel = "녹음중"
            pushLiveActivity(force: true)
        }
        recorder.toggleRecording { [weak self] url in
            guard let self else { return }
            let isReady: Bool
            if case .ready = self.modelState { isReady = true } else { isReady = false }
            do {
                let dur = try await self.asrEngine.setTestAudio(wavURL: url)
                self.recorder.setLastDuration(dur)
                self.currentPhase = isReady ? "ready" : "unloaded"
                self.currentStatusLabel = isReady ? "대기중" : "로딩전"
                self.pushLiveActivity(force: true)
            } catch {
                self.lastBenchmarkText = "샘플 저장 실패: \(error.localizedDescription)"
                self.currentPhase = "error"
                self.currentStatusLabel = "오류"
                self.pushLiveActivity(force: true)
            }
        }
    }

    func runLocalBenchmark() {
        guard !isBenchmarking else { return }
        isBenchmarking = true
        lastBenchmarkText = "실행 중..."
        let lang = selectedLanguage == "Auto" ? nil : selectedLanguage
        let backend = selectedBackend
        activeLanguageLabel = selectedLanguage
        currentPhase = "processing"
        currentStatusLabel = "처리중"
        pushLiveActivity(force: true)
        Task { [weak self] in
            guard let self else { return }
            defer { self.isBenchmarking = false }
            do {
                let stateName = NetworkUtils.appStateName()
                var result = try await self.asrEngine.runBenchmark(language: lang, backend: backend, appState: stateName)
                if self.targetLanguage != "Off",
                   let normalizedTarget = AppleTranslationService.normalizeLanguageIdentifier(self.targetLanguage) {
                    do {
                        let tr = try await self.translationService.translate(
                            text: result.text,
                            source: result.language,
                            target: normalizedTarget,
                            appState: stateName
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
                            targetLanguage: normalizedTarget,
                            translateMs: nil,
                            translationError: error.localizedDescription
                        )
                    }
                }
                if let translated = result.translatedText {
                    self.lastBenchmarkText = String(
                        format: "[%@ · %@] ASR %dms (%.2fs, %.2fx) · 번역 %dms\n원문: %@\n번역: %@",
                        result.engine, result.source, result.asrMs, result.audioSec, result.rtfx, result.translateMs ?? 0, result.text, translated
                    )
                } else {
                    var msg = String(
                        format: "[%@ · %@] %dms (%.2fs, %.2fx)\n%@",
                        result.engine, result.source, result.asrMs, result.audioSec, result.rtfx, result.text
                    )
                    if let trErr = result.translationError {
                        msg += "\n(번역 실패: \(trErr))"
                    }
                    self.lastBenchmarkText = msg
                }
                self.requestCount += 1
                self.lastLatencyMs = result.elapsedMs
                self.lastRTFx = result.rtfx
                self.lastTranscript = result.text
                self.lastTranslation = result.translatedText ?? ""
                self.appendCaption(
                    source: result.text,
                    translated: result.translatedText,
                    sourceLang: result.language,
                    targetLang: result.targetLanguage,
                    engine: result.engine,
                    elapsedMs: result.elapsedMs,
                    translateMs: result.translateMs,
                    origin: "벤치마크"
                )
                self.currentPhase = "done"
                self.currentStatusLabel = "처리완료 · 대기중"
                self.logs.insert(ServerLogEntry(
                    timestamp: Date(),
                    method: "LOCAL",
                    path: "/benchmark",
                    status: 200,
                    appState: result.appState,
                    elapsedMs: result.elapsedMs,
                    summary: "[\(result.source)] \(result.rtfx)x \"\(result.text.prefix(40))\""
                ), at: 0)
                if self.logs.count > 50 { self.logs.removeLast(self.logs.count - 50) }
                self.refreshStats()
                self.pushLiveActivity(force: true)
            } catch {
                self.lastBenchmarkText = "실패: \(error.localizedDescription)"
                self.currentPhase = "error"
                self.currentStatusLabel = "오류"
                self.pushLiveActivity(force: true)
            }
        }
    }

    func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    #if targetEnvironment(simulator)
    private func applySimulatorLaunchArguments() {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("-ui-demo") else { return }
        var phase = "recording"
        if let idx = args.firstIndex(of: "-ui-demo-phase"), idx + 1 < args.count {
            phase = args[idx + 1]
        }
        loadSimulatorDemo(phase: phase)
    }

    func loadSimulatorDemo(phase: String = "recording") {
        let now = Date()
        selectedBackend = .apple
        backendStates[.apple] = .ready
        modelState = .ready
        modelProgress = 1.0
        modelStatusText = "준비 완료 (Apple)"
        availableMemoryMB = 3174
        thermalState = "nominal"
        targetLanguage = "Korean"
        activeLanguageLabel = "English"
        requestCount = 12
        lastLatencyMs = 680
        lastRTFx = 4.2
        lastTranscript = "Please take the exit on the left toward Shibuya Crossing."
        lastTranslation = "시부야 교차로 방면 왼쪽 출구로 나가 주세요."
        recentCaptions = [
            MemoASRActivityAttributes.CaptionItem(
                id: 3,
                source: "Please take the exit on the left toward Shibuya Crossing.",
                translated: "시부야 교차로 방면 왼쪽 출구로 나가 주세요.",
                langPair: "EN→KO"
            ),
            MemoASRActivityAttributes.CaptionItem(
                id: 2,
                source: "この電車は原宿駅に停まりますか？",
                translated: "이 전철은 하라주쿠역에 정차하나요?",
                langPair: "JA→KO"
            ),
        ]
        if phase == "recording" {
            liveInterimSource = "The next train arrives in five"
            liveInterimTranslated = "다음 열차는 5분 후에 도착합"
            liveLangPair = "EN→KO"
        } else {
            liveInterimSource = ""
            liveInterimTranslated = ""
            liveLangPair = "EN→KO"
        }
        logs = [
            ServerLogEntry(
                timestamp: now.addingTimeInterval(-12),
                method: "STREAM",
                path: "/stream/final",
                status: 200,
                appState: "background",
                elapsedMs: 680,
                summary: "2.4s 4.2x \"시부야 교차로 방면 왼쪽 출구로 나가 주세요.\""
            ),
            ServerLogEntry(
                timestamp: now.addingTimeInterval(-48),
                method: "POST",
                path: "/translate",
                status: 200,
                appState: "foreground",
                elapsedMs: 140,
                summary: "JA→KO \"이 전철은 하라주쿠역에 정차하나요?\""
            ),
            ServerLogEntry(
                timestamp: now.addingTimeInterval(-125),
                method: "GET",
                path: "/health",
                status: 200,
                appState: "background",
                elapsedMs: 4,
                summary: "ok (apple ready, gps active)"
            ),
            ServerLogEntry(
                timestamp: now.addingTimeInterval(-210),
                method: "POST",
                path: "/transcribe",
                status: 503,
                appState: "background",
                elapsedMs: 19,
                summary: "model loading retry requested"
            ),
        ]
        packStatuses = [
            LanguagePackStatus(label: "EN → KO", source: "en", target: "ko", status: "installed"),
            LanguagePackStatus(label: "JA → KO", source: "ja", target: "ko", status: "installed"),
            LanguagePackStatus(label: "ZH → KO", source: "zh", target: "ko", status: "supported"),
        ]
        historyStore.seedDemoHistory()
        travelLog.seedDemoTrip()
        setSimulatorDemoPhase(phase)
        if !liveActivity.isActive {
            liveActivity.start(initialState: makeActivityState(), port: Int(LocalHTTPServer.defaultPort))
        } else {
            pushLiveActivity(force: true)
        }
    }

    func setSimulatorDemoPhase(_ phase: String) {
        currentPhase = phase
        switch phase {
        case "recording":
            currentStatusLabel = "실시간 듣기"
            liveInterimSource = "The next train arrives in five"
            liveInterimTranslated = "다음 열차는 5분 후에 도착합"
            liveLangPair = "EN→KO"
        case "done":
            currentStatusLabel = "처리완료 · 대기중"
            liveInterimSource = ""
            liveInterimTranslated = ""
        case "loading":
            modelState = .loading(progress: 0.64, status: "모델 로딩 중 64%")
            modelProgress = 0.64
            modelStatusText = "모델 로딩 중 64%"
            currentStatusLabel = "로딩중 64%"
            liveInterimSource = ""
            liveInterimTranslated = ""
        case "error":
            currentStatusLabel = "오류"
            liveInterimSource = ""
            liveInterimTranslated = ""
        default:
            currentStatusLabel = "대기중"
            liveInterimSource = ""
            liveInterimTranslated = ""
        }
        pushLiveActivity(force: true)
    }

    func clearSimulatorDemo() {
        liveActivity.stop(finalState: makeActivityState())
        recentCaptions.removeAll()
        liveInterimSource = ""
        liveInterimTranslated = ""
        liveLangPair = ""
        lastTranscript = ""
        lastTranslation = ""
        logs.removeAll()
        requestCount = 0
        lastLatencyMs = 0
        lastRTFx = 0
        currentPhase = "unloaded"
        currentStatusLabel = "로딩전"
        modelState = .idle
        backendStates[.apple] = .idle
        modelProgress = 0
        modelStatusText = "미로드"
        historyStore.clearAll()
        travelLog.clearAll()
    }
    #endif
}

struct ContentView: View {
    @StateObject private var vm = SpikeViewModel()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var selectedTab: Int = {
        #if targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-ui-tab"), idx + 1 < args.count,
           let parsed = Int(args[idx + 1]), (0...3).contains(parsed) {
            return parsed
        }
        #endif
        return 0
    }()
    @State private var showLanguagePacks: Bool = false
    @State private var didAutoExpandPacks: Bool = false
    @State private var showDiagnostics: Bool = false
    @State private var showLLMChatTest: Bool = true

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack {
                List {
                    liveStatusDashboardSection
                    speechAndTranslationSection
                    localLLMSection
                    GPSSectionView(keepAlive: vm.keepAlive, toggleGPS: vm.toggleGPS, openSettings: vm.openAppSettings)
                }
                .listStyle(.insetGrouped)
                .navigationTitle("MemoLocal")
                .translationTask(vm.installConfig) { session in
                    try? await session.prepareTranslation()
                    await MainActor.run {
                        vm.installConfig = nil
                        vm.refreshPackStatuses()
                    }
                }
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        #if targetEnvironment(simulator)
                        Menu {
                            Button {
                                vm.loadSimulatorDemo(phase: "recording")
                            } label: {
                                Label("데모 로드 (실시간 듣기)", systemImage: "waveform")
                            }
                            Button {
                                vm.setSimulatorDemoPhase("done")
                            } label: {
                                Label("상태: 처리 완료", systemImage: "checkmark.circle")
                            }
                            Button {
                                vm.setSimulatorDemoPhase("loading")
                            } label: {
                                Label("상태: 로딩중", systemImage: "arrow.down.circle")
                            }
                            Button {
                                vm.setSimulatorDemoPhase("error")
                            } label: {
                                Label("상태: 오류", systemImage: "exclamationmark.triangle")
                            }
                            Divider()
                            Button(role: .destructive) {
                                vm.clearSimulatorDemo()
                            } label: {
                                Label("데모 초기화", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "sparkles")
                        }
                        .accessibilityLabel("시뮬레이터 데모")
                        #endif

                        Button {
                            vm.refreshStats()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .accessibilityLabel("상태 새로고침")
                    }
                }
                .onChange(of: vm.packStatuses.count) { _, _ in
                    if !didAutoExpandPacks && !vm.packStatuses.isEmpty {
                        let installedCount = vm.packStatuses.filter { $0.status == "installed" }.count
                        if installedCount == 0 {
                            showLanguagePacks = true
                        }
                        didAutoExpandPacks = true
                    }
                }
            }
            .tabItem {
                Label("홈", systemImage: "waveform.circle")
            }
            .tag(0)

            GlassesHUDSimulatorView(simulator: vm.hudSimulator)
                .tabItem {
                    Label("안경 HUD", systemImage: "eyeglasses")
                }
                .tag(1)

            TranslationHistoryView(store: vm.historyStore)
                .tabItem {
                    Label("번역 기록", systemImage: "text.bubble.fill")
                }
                .tag(2)

            TravelMapView(store: vm.travelLog, keepAlive: vm.keepAlive)
                .tabItem {
                    Label("여행 지도", systemImage: "map.fill")
                }
                .tag(3)
        }
        .onOpenURL { _ in
            selectedTab = 0
        }
    }

    // MARK: - Section 1: At-a-Glance Dashboard

    private var liveStatusDashboardSection: some View {
        Section("실시간 현황") {
            VStack(spacing: 10) {
                StatusTileButton(
                    icon: "cpu",
                    title: "음성 엔진",
                    value: engineTileValue,
                    tint: engineTileTint,
                    isActive: isModelReady
                ) {
                    if !isModelReady {
                        vm.loadModel()
                    }
                }

                HStack(spacing: 10) {
                    StatusTileButton(
                        icon: "location.fill",
                        title: "GPS 경로",
                        value: vm.keepAlive.isRunning ? vm.keepAlive.precisionMode.shortTitle : "꺼짐",
                        tint: vm.keepAlive.isRunning ? (vm.keepAlive.precisionMode == .travel ? .green : .orange) : .secondary,
                        isActive: vm.keepAlive.isRunning
                    ) {
                        vm.toggleGPS()
                    }

                    StatusTileButton(
                        icon: "rectangle.topthird.inset.filled",
                        title: "아일랜드",
                        value: vm.liveActivity.isActive ? "활성" : "비활성",
                        tint: vm.liveActivity.isActive ? .purple : .secondary,
                        isActive: vm.liveActivity.isActive
                    ) {
                        vm.toggleLiveActivity()
                    }
                }
            }
            .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
            .listRowBackground(Color.clear)

            liveCaptionMonitorCard

            if let err = vm.liveActivity.lastError {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack(spacing: 12) {
                telemetryItem(label: "여유 RAM", value: formattedRAM(vm.availableMemoryMB), tint: .primary)
                Divider().frame(height: 16)
                telemetryItem(label: "발열", value: localizedThermalState(vm.thermalState), tint: thermalColor(vm.thermalState))
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
        }
    }

    private var liveCaptionMonitorCard: some View {
        let liveTr = vm.liveInterimTranslated.trimmingCharacters(in: .whitespacesAndNewlines)
        let liveSrc = vm.liveInterimSource.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasLive = !liveTr.isEmpty
        let confirmed = Array(vm.recentCaptions.prefix(hasLive ? 1 : 2).reversed())
        let pair = resolvedMonitorLangPair

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(vm.currentStatusLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(statusPhaseColor)
                if !pair.isEmpty {
                    Text(pair)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                }
                Spacer(minLength: 4)
                if vm.lastLatencyMs > 0 {
                    Text("\(vm.lastLatencyMs)ms")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                } else if vm.requestCount > 0 {
                    Text("캐시 0ms")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.green)
                }
            }

            if !confirmed.isEmpty || hasLive {
                let topSrc = !liveSrc.isEmpty ? liveSrc : (confirmed.last?.source ?? "")
                if !topSrc.isEmpty {
                    Text(topSrc)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }

                ForEach(confirmed) { item in
                    Text(item.translated.isEmpty ? item.source : item.translated)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                }

                if hasLive {
                    if !confirmed.isEmpty {
                        Divider()
                    }
                    HStack(spacing: 6) {
                        Text("LIVE")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.red.opacity(0.16), in: Capsule())
                            .foregroundStyle(.red)
                        Text(liveTr.hasSuffix("…") ? liveTr : "\(liveTr)…")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary.opacity(0.85))
                            .lineLimit(2)
                    }
                }
            } else if !vm.lastTranslation.isEmpty || !vm.lastTranscript.isEmpty {
                Text(vm.lastTranslation.isEmpty ? vm.lastTranscript : vm.lastTranslation)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
            } else {
                Text("실시간 듣기나 번역 테스트를 시작하면 자막이 여기에 표시됩니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private func telemetryItem(label: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
        }
    }

    private var isModelReady: Bool {
        if case .ready = vm.modelState { return true }
        return false
    }

    private var engineTileValue: String {
        let name: String = {
            switch vm.selectedBackend {
            case .apple: return "Apple"
            case .sensevoice: return "SenseVoice"
            case .qwen: return "Qwen3"
            }
        }()
        switch vm.modelState {
        case .idle: return "\(name) · 미로드"
        case .loading(let pct, _): return String(format: "%@ · %.0f%%", name, pct * 100)
        case .ready: return "\(name) · 준비"
        case .failed: return "\(name) · 오류"
        }
    }

    private var engineTileTint: Color {
        switch vm.modelState {
        case .idle: return .secondary
        case .loading: return .orange
        case .ready: return .cyan
        case .failed: return .red
        }
    }

    private var statusPhaseColor: Color {
        switch vm.currentPhase {
        case "recording": return .red
        case "processing", "transcribing": return .purple
        case "done": return .green
        case "ready": return .cyan
        case "loading": return .orange
        case "error": return .red
        default: return .secondary
        }
    }

    private var resolvedMonitorLangPair: String {
        if !vm.liveLangPair.isEmpty { return vm.liveLangPair }
        return vm.recentCaptions.first?.langPair ?? ""
    }

    private func formattedRAM(_ mb: Int) -> String {
        guard mb > 0 else { return "—" }
        if mb >= 1024 {
            return String(format: "%.1f GB", Double(mb) / 1024.0)
        }
        return "\(mb) MB"
    }

    private func localizedThermalState(_ raw: String) -> String {
        switch raw.lowercased() {
        case "nominal": return "정상"
        case "fair": return "보통"
        case "serious": return "주의"
        case "critical": return "위험"
        default: return raw
        }
    }

    private func thermalColor(_ raw: String) -> Color {
        switch raw.lowercased() {
        case "fair": return .orange
        case "serious", "critical": return .red
        default: return .primary
        }
    }

    // MARK: - Section 2: Speech & Translation (Progressive Disclosure)

    private var speechAndTranslationSection: some View {
        let installedCount = vm.packStatuses.filter { $0.status == "installed" }.count
        let totalCount = vm.packStatuses.count

        return Section("음성 인식 · 번역") {
            Picker("엔진", selection: Binding(
                get: { vm.selectedBackend },
                set: { vm.selectBackend($0) }
            )) {
                ForEach(ASRBackend.allCases) { backend in
                    Text(backend.displayName).tag(backend)
                }
            }
            .pickerStyle(.segmented)

            Text(vm.selectedBackend.shortSubtitle)
                .font(.caption)
                .foregroundStyle(.secondary)

            if case .loading = vm.modelState {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: vm.modelProgress)
                    Text(vm.modelStatusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if isModelReady {
                Button("엔진 언로드", role: .destructive) {
                    vm.unloadModel()
                }
                .frame(maxWidth: .infinity)
                .buttonStyle(.bordered)
            } else {
                Button {
                    vm.loadModel()
                } label: {
                    Text("\(vm.selectedBackend.displayName) 준비")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled({
                    if case .loading = vm.modelState { return true }
                    return false
                }())
            }

            LabeledContent("활성 언어") {
                Text(resolvedMonitorLangPair.isEmpty ? "MemoMind 앱 연동" : resolvedMonitorLangPair)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.accentColor)
            }

            Text("듣기·번역 언어는 MemoMind 앱에서 변경하면 자동 반영됩니다.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("번역 엔진")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Picker("번역 엔진", selection: Binding(
                    get: { vm.selectedTranslationBackend },
                    set: { vm.selectTranslationBackend($0) }
                )) {
                    ForEach(TranslationBackend.allCases) { backend in
                        Text(backend.displayName).tag(backend)
                    }
                }
                .pickerStyle(.segmented)

                Text(vm.selectedTranslationBackend.shortSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if vm.selectedTranslationBackend == .plamo3 {
                    if case .loading = vm.plamoModelState {
                        VStack(alignment: .leading, spacing: 4) {
                            ProgressView(value: vm.plamoProgress)
                            Text(vm.plamoStatusText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if case .failed(let errMsg) = vm.plamoModelState {
                        Text(errMsg)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    if case .ready = vm.plamoModelState {
                        Button("PLaMo 3 0.8B 언로드", role: .destructive) {
                            vm.unloadPlamo3()
                        }
                        .frame(maxWidth: .infinity)
                        .buttonStyle(.bordered)
                    } else {
                        HStack(spacing: 8) {
                            Button {
                                vm.loadPlamo3()
                            } label: {
                                Text(vm.isPlamoCachedOnDisk ? "PLaMo 3 0.8B 로드" : "PLaMo 3 0.8B 준비")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled({
                                if case .loading = vm.plamoModelState { return true }
                                return false
                            }())

                            if vm.isPlamoCachedOnDisk {
                                Button(role: .destructive) {
                                    vm.clearPlamo3Cache()
                                } label: {
                                    Text("캐시 삭제")
                                }
                                .buttonStyle(.bordered)
                                .disabled({
                                    if case .loading = vm.plamoModelState { return true }
                                    return false
                                }())
                            }
                        }

                        if vm.isPlamoCachedOnDisk && vm.plamoCachedSizeMB > 0 {
                            Text(String(format: "로컬 모델 준비됨 (%d MB) · ANE+CPU 실행", vm.plamoCachedSizeMB))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Documents/Models/plamo3-translate-0.8b/에 변환된 .mlmodelc + tokenizer.jsonl을 넣어주세요.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(.vertical, 2)

            DisclosureGroup("오프라인 언어팩 (\(installedCount)/\(totalCount) 설치됨)", isExpanded: $showLanguagePacks) {
                if vm.packStatuses.isEmpty {
                    Text("언어팩 상태를 불러오는 중…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(vm.packStatuses) { pack in
                        HStack {
                            Text(pack.label)
                                .font(.caption.monospaced().weight(.semibold))
                            Spacer()
                            if pack.status == "installed" {
                                Text("설치됨")
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.green.opacity(0.18), in: Capsule())
                                    .foregroundStyle(.green)
                            } else if pack.status == "supported" {
                                Button("설치") {
                                    vm.installLanguagePack(source: pack.source, target: pack.target)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            } else {
                                Text("미지원")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                Button("상태 새로고침") {
                    vm.refreshPackStatuses()
                }
                .font(.caption.weight(.semibold))
            }

            DisclosureGroup("음성·번역 진단 테스트", isExpanded: $showDiagnostics) {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("테스트 원본 언어", selection: $vm.selectedLanguage) {
                        ForEach(SpikeViewModel.languageOptions, id: \.self) { lang in
                            Text(lang).tag(lang)
                        }
                    }

                    Picker("테스트 번역 언어", selection: $vm.targetLanguage) {
                        ForEach(SpikeViewModel.targetLanguageOptions, id: \.self) { lang in
                            Text(lang).tag(lang)
                        }
                    }

                    Button {
                        vm.toggleRecordSample()
                    } label: {
                        Label(
                            vm.recorder.isRecording ? "녹음 중지" : "테스트 음성 녹음",
                            systemImage: vm.recorder.isRecording ? "stop.circle.fill" : "mic.circle"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(vm.recorder.isRecording ? .red : .accentColor)

                    Button {
                        vm.runLocalBenchmark()
                    } label: {
                        Label("로컬 벤치마크 실행", systemImage: "gauge.with.dots.needle.67percent")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(vm.isBenchmarking || !isModelReady)

                    Button {
                        vm.runTranslationTest()
                    } label: {
                        Label("번역 테스트 (\(vm.selectedTranslationBackend.displayName))", systemImage: "character.bubble")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(vm.isTestingTranslation)

                    if vm.recorder.lastDurationSec > 0 {
                        Text(String(format: "저장된 테스트 음성: %.2f초", vm.recorder.lastDurationSec))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let recErr = vm.recorder.lastError {
                        Text(recErr)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    if !vm.lastBenchmarkText.isEmpty {
                        Text(vm.lastBenchmarkText)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                    if !vm.translationTestText.isEmpty {
                        Text(vm.translationTestText)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - Section 3: Local LLM (Conversation Support)

    private var localLLMSection: some View {
        let model = vm.selectedLLMModel
        let state = vm.llmStates[model] ?? .idle
        let isCached = vm.llmCachedModels.contains(model)
        let isReady: Bool = {
            if case .ready = state { return true }
            return false
        }()
        let isLoading: Bool = {
            if case .loading = state { return true }
            return false
        }()

        return Section("로컬 LLM (대화 지원)") {
            HStack {
                Text("LLM 모델")
                Spacer()
                Text(model.displayName)
                    .foregroundStyle(.secondary)
            }

            Text(model.shortSubtitle)
                .font(.caption)
                .foregroundStyle(.secondary)

            if isLoading {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: vm.llmProgress)
                    HStack {
                        Text(vm.llmStatusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        Spacer()
                        Button("취소", role: .destructive) {
                            vm.cancelLLMDownload()
                        }
                        .font(.caption.weight(.semibold))
                    }
                }
            }

            if case .failed(let errMsg) = state {
                Text(errMsg)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if isReady {
                Button("\(model.displayName) 언로드", role: .destructive) {
                    vm.unloadLLMModel()
                }
                .frame(maxWidth: .infinity)
                .buttonStyle(.bordered)
            } else {
                HStack(spacing: 8) {
                    Button {
                        vm.loadLLMModel()
                    } label: {
                        Text(isCached ? "캐시에서 로드" : "\(model.displayName) 준비")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isLoading)

                    if isCached {
                        Button(role: .destructive) {
                            vm.deleteLLMCache()
                        } label: {
                            Text("캐시 삭제")
                        }
                        .buttonStyle(.bordered)
                        .disabled(isLoading)
                    }
                }

                Text(isCached
                     ? "로컬 캐시됨 · ANE+CPU로 백그라운드 안전 실행 (단일 모델 로드)"
                     : "최초 1회 \(model.diskSizeHint) 다운로드 필요 · ANE+CPU 실행")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            DisclosureGroup("대화 테스트", isExpanded: $showLLMChatTest) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("질문을 입력하세요", text: $vm.llmTestInput, axis: .vertical)
                        .lineLimit(1...3)
                        .textFieldStyle(.roundedBorder)

                    Button {
                        vm.runLLMChatTest()
                    } label: {
                        Label("전송 (\(model.displayName))", systemImage: "paperplane.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(vm.isTestingLLM || !isReady)

                    if !vm.llmTestReply.isEmpty {
                        Text(vm.llmTestReply)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

}

private struct StatusTileButton: View {
    let icon: String
    let title: String
    let value: String
    let tint: Color
    let isActive: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(tint)
                    Text(title)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Circle()
                        .fill(isActive ? tint : Color.secondary.opacity(0.35))
                        .frame(width: 7, height: 7)
                }
                Text(value)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
            .background(
                isActive ? tint.opacity(0.10) : Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isActive ? tint.opacity(0.28) : Color.primary.opacity(0.06), lineWidth: 0.75)
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

private struct GPSSectionView: View {
    @ObservedObject var keepAlive: BackgroundKeepAlive
    let toggleGPS: () -> Void
    let openSettings: () -> Void

    var body: some View {
        Section("백그라운드 GPS · 여행 경로") {
            Picker("정밀도", selection: $keepAlive.precisionMode) {
                ForEach(GPSPrecisionMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            Toggle("백그라운드 GPS 유지", isOn: Binding(
                get: { keepAlive.isRunning },
                set: { newValue in
                    if newValue != keepAlive.isRunning {
                        toggleGPS()
                    }
                }
            ))

            LabeledContent("권한 상태", value: keepAlive.authStatusText)
            LabeledContent("최근 위치", value: keepAlive.lastLocationText)
            LabeledContent("가동 시간", value: formattedUptime)

            if let err = keepAlive.lastError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if keepAlive.authStatus != .authorizedAlways {
                VStack(spacing: 8) {
                    Button {
                        keepAlive.requestAuthorization()
                    } label: {
                        Text("위치 권한 요청")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        openSettings()
                    } label: {
                        Text("설정 열기")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var formattedUptime: String {
        let secs = keepAlive.uptimeSeconds
        if secs >= 60 {
            return String(format: "%02d:%02d · %d회", secs / 60, secs % 60, keepAlive.heartbeatCount)
        }
        return "\(secs)초 · \(keepAlive.heartbeatCount)회"
    }
}
