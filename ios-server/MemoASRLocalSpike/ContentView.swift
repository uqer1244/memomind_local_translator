import SwiftUI
import UIKit
import Translation

@MainActor
final class SpikeViewModel: ObservableObject {
    @Published var isServerRunning: Bool = false
    @Published var serverError: String?
    @Published var selectedBackend: ASRBackend = .sensevoice
    @Published var backendStates: [ASRBackend: ASRModelState] = [
        .qwen: .idle,
        .sensevoice: .idle,
        .apple: .idle,
    ]
    @Published var modelState: ASRModelState = .idle
    @Published var modelProgress: Double = 0
    @Published var modelStatusText: String = "미로드"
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
    @Published var copiedToast: String?

    @Published var currentPhase: String = "unloaded"
    @Published var currentStatusLabel: String = "로딩전"
    @Published var requestCount: Int = 0
    @Published var lastLatencyMs: Int = 0
    @Published var lastRTFx: Double = 0
    @Published var lastTranscript: String = ""
    @Published var lastTranslation: String = ""
    @Published var recentCaptions: [MemoASRActivityAttributes.CaptionItem] = []
    @Published var activeLanguageLabel: String = "Korean"

    private var captionSeq: Int = 0

    let keepAlive = BackgroundKeepAlive()
    let recorder = AudioRecorderHelper()
    let liveActivity = LiveActivityManager()
    let asrEngine = ASREngine()
    let translationService = AppleTranslationService()
    private var streamManager: RealtimeStreamManager?
    private var server: LocalHTTPServer?
    private var statsTimer: Timer?

    static let languageOptions = ["Auto", "Korean", "English", "Japanese", "Chinese"]
    static let targetLanguageOptions = ["Off", "Korean", "English", "Japanese", "Chinese", "Spanish", "French", "German"]

    init() {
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
                        targetLang: result.targetLanguage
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
                self.activeLanguageLabel = result.language ?? "Auto"
                if let target = result.targetLanguage, !target.isEmpty {
                    self.targetLanguage = target
                }
                self.appendCaption(
                    source: result.text,
                    translated: result.translatedText,
                    sourceLang: result.language,
                    targetLang: result.targetLanguage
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
                self.refreshStats()
                self.pushLiveActivity(force: true)
            },
            onStreamActiveChange: { [weak self] active in
                guard let self else { return }
                if active {
                    self.currentPhase = "recording"
                    self.currentStatusLabel = "실시간 듣기"
                } else {
                    let isReady: Bool
                    if case .ready = self.modelState { isReady = true } else { isReady = false }
                    self.currentPhase = isReady ? "done" : "unloaded"
                    self.currentStatusLabel = isReady ? "대기중" : "로딩전"
                }
                self.pushLiveActivity(force: true)
            }
        )
        self.streamManager = stream

        self.server = LocalHTTPServer(
            port: LocalHTTPServer.defaultPort,
            asrEngine: asrEngine,
            translationService: translationService,
            streamManager: stream,
            snapshotProvider: provider,
            onStateChange: { [weak self] running, error in
                self?.isServerRunning = running
                self?.serverError = error
                self?.pushLiveActivity(force: true)
            }
        )

        startServer()
        startStatsTimer()
        refreshPackStatuses()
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
            recentCaptions: recentCaptions
        )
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

    private func appendCaption(source: String, translated: String?, sourceLang: String?, targetLang: String?) {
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
        isTestingTranslation = true
        translationTestText = "번역 중..."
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
                    appState: NetworkUtils.appStateName()
                )
                self.translationTestText = "\(res.sourceLanguage)→\(res.targetLanguage) (\(res.elapsedMs)ms)\n\(res.translatedText)"
                self.lastTranslation = res.translatedText
                self.lastTranscript = res.sourceText
                self.lastLatencyMs = res.elapsedMs
                self.appendCaption(
                    source: res.sourceText,
                    translated: res.translatedText,
                    sourceLang: res.sourceLanguage,
                    targetLang: res.targetLanguage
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

    func pushLiveActivity(force: Bool) {
        liveActivity.update(state: makeActivityState(), force: force)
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
        availableMemoryMB = NetworkUtils.availableMemoryMB()
        thermalState = NetworkUtils.thermalStateName()
        localIPs = NetworkUtils.localIPv4Addresses()
    }

    func startServer() {
        server?.start()
    }

    func stopServer() {
        server?.stop()
    }

    func toggleServer() {
        if isServerRunning {
            stopServer()
        } else {
            startServer()
        }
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
                    targetLang: result.targetLanguage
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

    func copyCurl(ip: String) {
        let cmd = "curl http://\(ip):\(LocalHTTPServer.defaultPort)/health"
        UIPasteboard.general.string = cmd
        copiedToast = cmd
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if self.copiedToast == cmd {
                self.copiedToast = nil
            }
        }
    }

    func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

struct ContentView: View {
    @StateObject private var vm = SpikeViewModel()

    var body: some View {
        NavigationStack {
            List {
                LiveActivitySectionView(manager: vm.liveActivity, toggle: vm.toggleLiveActivity, statusLabel: vm.currentStatusLabel)
                serverSection
                GPSSectionView(keepAlive: vm.keepAlive, toggleGPS: vm.toggleGPS, openSettings: vm.openAppSettings)
                ModelSectionView(vm: vm, recorder: vm.recorder)
                TranslationSectionView(vm: vm)
                logSection
            }
            .navigationTitle("MemoASR Spike")
            .translationTask(vm.installConfig) { session in
                try? await session.prepareTranslation()
                await MainActor.run {
                    vm.installConfig = nil
                    vm.refreshPackStatuses()
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        vm.refreshStats()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
        }
    }

    private var serverSection: some View {
        Section("로컬 HTTP 서버 (포트 \(LocalHTTPServer.defaultPort))") {
            HStack {
                Circle()
                    .fill(vm.isServerRunning ? Color.green : Color.red)
                    .frame(width: 10, height: 10)
                Text(vm.isServerRunning ? "실행 중" : "중지됨")
                    .fontWeight(.semibold)
                Spacer()
                Button(vm.isServerRunning ? "중지" : "시작") {
                    vm.toggleServer()
                }
                .buttonStyle(.borderedProminent)
                .tint(vm.isServerRunning ? .red : .blue)
            }

            if let err = vm.serverError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            ForEach(vm.localIPs) { info in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(info.label) (\(info.interfaceName))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("http://\(info.ip):\(LocalHTTPServer.defaultPort)/health")
                            .font(.system(.caption, design: .monospaced))
                    }
                    Spacer()
                    Button("복사") {
                        vm.copyCurl(ip: info.ip)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if let toast = vm.copiedToast {
                Text("복사됨: \(toast)")
                    .font(.caption2)
                    .foregroundStyle(.green)
            }
        }
    }

    private var logSection: some View {
        Section("요청 로그 (\(vm.logs.count))") {
            if vm.logs.isEmpty {
                Text("아직 수신된 요청이 없습니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(vm.logs) { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(entry.appState == "background" ? "BG" : "FG")
                                .font(.caption2.bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(entry.appState == "background" ? Color.purple.opacity(0.2) : Color.blue.opacity(0.2))
                                .foregroundStyle(entry.appState == "background" ? Color.purple : Color.blue)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                            Text("\(entry.method) \(entry.path)")
                                .font(.system(.caption, design: .monospaced).bold())
                            Spacer()
                            Text("\(entry.status) · \(entry.elapsedMs)ms")
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(entry.status >= 400 ? .red : .secondary)
                        }
                        Text(entry.summary)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            }
        }
    }
}

private struct LiveActivitySectionView: View {
    @ObservedObject var manager: LiveActivityManager
    let toggle: () -> Void
    let statusLabel: String

    var body: some View {
        Section("다이나믹 아일랜드 (Live Activity)") {
            HStack {
                Circle()
                    .fill(manager.isActive ? Color.green : Color.secondary)
                    .frame(width: 10, height: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(manager.isActive ? "활성 · \(statusLabel)" : "비활성")
                        .fontWeight(.semibold)
                    Text(manager.areActivitiesEnabled ? "실시간 현황 허용됨" : "실시간 현황 비허용 (설정 확인)")
                        .font(.caption2)
                        .foregroundStyle(manager.areActivitiesEnabled ? Color.secondary : Color.orange)
                }
                Spacer()
                Button(manager.isActive ? "종료" : "시작") {
                    toggle()
                }
                .buttonStyle(.borderedProminent)
                .tint(manager.isActive ? .red : .purple)
            }

            if let err = manager.lastError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Text("포그라운드에서 한 번 켜두면 백그라운드 추론·녹음·메모리·자막이 실시간 반영됩니다.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

private struct TranslationSectionView: View {
    @ObservedObject var vm: SpikeViewModel

    var body: some View {
        Section("Apple 내장 오프라인 번역 (RAM +0 MB)") {
            Picker("번역 대상 언어", selection: $vm.targetLanguage) {
                ForEach(SpikeViewModel.targetLanguageOptions, id: \.self) { lang in
                    Text(lang).tag(lang)
                }
            }

            HStack(spacing: 12) {
                Button("번역 테스트") {
                    vm.runTranslationTest()
                }
                .buttonStyle(.borderedProminent)
                .disabled(vm.isTestingTranslation)

                Button("상태 새로고침") {
                    vm.refreshPackStatuses()
                }
                .buttonStyle(.bordered)
            }

            if !vm.translationTestText.isEmpty {
                Text(vm.translationTestText)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
            }

            ForEach(vm.packStatuses) { pack in
                HStack {
                    Text(pack.label)
                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                    Spacer()
                    if pack.status == "installed" {
                        Text("설치됨")
                            .font(.caption2.bold())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.green.opacity(0.2))
                            .foregroundStyle(.green)
                            .clipShape(Capsule())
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
    }
}

private struct GPSSectionView: View {
    @ObservedObject var keepAlive: BackgroundKeepAlive
    let toggleGPS: () -> Void
    let openSettings: () -> Void

    var body: some View {
        Section("백그라운드 GPS Keep-Alive") {
            LabeledContent("권한 상태", value: keepAlive.authStatusText)
            LabeledContent("동작 상태", value: keepAlive.isRunning ? "활성 (3km 저전력)" : "비활성")
            LabeledContent("Heartbeat / Uptime", value: "\(keepAlive.heartbeatCount)회 / \(keepAlive.uptimeSeconds)초")
            LabeledContent("최근 위치", value: keepAlive.lastLocationText)

            if let err = keepAlive.lastError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 12) {
                Button(keepAlive.isRunning ? "GPS 중지" : "GPS 시작") {
                    toggleGPS()
                }
                .buttonStyle(.borderedProminent)
                .tint(keepAlive.isRunning ? .orange : .green)

                Button("권한 요청") {
                    keepAlive.requestAuthorization()
                }
                .buttonStyle(.bordered)

                Button("설정 열기") {
                    openSettings()
                }
                .buttonStyle(.bordered)
            }
        }
    }
}

private struct ModelSectionView: View {
    @ObservedObject var vm: SpikeViewModel
    @ObservedObject var recorder: AudioRecorderHelper

    var body: some View {
        Section("음성 인식 엔진 (3종 선택)") {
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

            LabeledContent("여유 메모리 / 발열", value: "\(vm.availableMemoryMB) MB / \(vm.thermalState)")
            LabeledContent("엔진 상태", value: vm.modelStatusText)

            if case .loading = vm.modelState {
                ProgressView(value: vm.modelProgress)
            }

            HStack(spacing: 12) {
                if case .ready = vm.modelState {
                    Button("엔진 언로드", role: .destructive) {
                        vm.unloadModel()
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button("\(vm.selectedBackend.displayName) 준비") {
                        vm.loadModel()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled({
                        if case .loading = vm.modelState { return true }
                        return false
                    }())
                }
            }

            Picker("언어", selection: $vm.selectedLanguage) {
                ForEach(SpikeViewModel.languageOptions, id: \.self) { lang in
                    Text(lang).tag(lang)
                }
            }

            HStack(spacing: 12) {
                Button(recorder.isRecording ? "녹음 중지" : "테스트 음성 녹음") {
                    vm.toggleRecordSample()
                }
                .buttonStyle(.bordered)
                .tint(recorder.isRecording ? .red : .blue)

                Button("로컬 벤치마크 실행") {
                    vm.runLocalBenchmark()
                }
                .buttonStyle(.borderedProminent)
                .disabled({
                    if vm.isBenchmarking { return true }
                    if case .ready = vm.modelState { return false }
                    return true
                }())
            }

            if recorder.lastDurationSec > 0 {
                Text(String(format: "저장된 테스트 음성: %.2f초", recorder.lastDurationSec))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let recErr = recorder.lastError {
                Text(recErr)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if !vm.lastBenchmarkText.isEmpty {
                Text(vm.lastBenchmarkText)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
            }
        }
    }
}
