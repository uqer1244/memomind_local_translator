import Foundation
import SwiftUI
import Translation

@MainActor
extension SpikeViewModel {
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
        if case .loading = backendStates[target] ?? .idle {
            return
        }
        Task { [weak self] in
            guard let self else { return }
            try? await self.ensureBackendReady(target)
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

}
