import Foundation
import SwiftUI
import Translation

@MainActor
extension SpikeViewModel {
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


    #if targetEnvironment(simulator)
    func applySimulatorLaunchArguments() {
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
            liveActivity.start(initialState: makeActivityState())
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
