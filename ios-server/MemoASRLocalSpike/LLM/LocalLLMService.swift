import Foundation
import CoreML
import CoreMLLLM
import Tokenizers


actor LocalLLMService {
    private static let defaultSystemPrompt =
        "You are a helpful, concise conversational assistant. Reply naturally in the user's language."

    var activeModel: LocalLLMModel = .gemma4E2B
    var loadedModel: LocalLLMModel?
    var statefulRunner: Gemma4StatefulEngine?
    private var statefulTokenizer: (any Tokenizer)?
    // Exact token-level KV session state matching Gemma4StatefulEngine.persistedInputIds.
    var replySessionKey: String = ""
    var replySessionTokenIds: [Int32] = []
    private var replySessionLastTokenId: Int32? = nil
    var replySessionTurns: Int = 0
    var replySessionLastOtherText: String = ""
    var replySessionLastUsedAt: CFAbsoluteTime = 0
    private var states: [LocalLLMModel: LocalLLMState] = Dictionary(
        uniqueKeysWithValues: LocalLLMModel.allCases.map { ($0, .idle) }
    )
    private var isCurrentlyLoading: Bool = false

    func currentModel() -> LocalLLMModel {
        activeModel
    }

    func selectModel(_ model: LocalLLMModel) {
        activeModel = model
    }

    func state(for model: LocalLLMModel) -> LocalLLMState {
        states[model] ?? .idle
    }

    func allStateSummaries() -> [String: String] {
        var out: [String: String] = [:]
        for m in LocalLLMModel.allCases {
            out[m.rawValue] = (states[m] ?? .idle).summary
        }
        return out
    }

    func isDownloaded(_ model: LocalLLMModel) -> Bool {
        ModelDownloader.shared.localModelURL(for: model.modelInfo) != nil
    }

    func cachedModelIds() -> [String] {
        LocalLLMModel.allCases
            .filter { isDownloaded($0) }
            .map(\.rawValue)
    }

    func loadedContextLength() -> Int {
        statefulRunner?.modelConfig?.contextLength ?? 0
    }

    func clearReplySession() {
        replySessionKey = ""
        replySessionTokenIds = []
        replySessionLastTokenId = nil
        replySessionTurns = 0
        replySessionLastOtherText = ""
        replySessionLastUsedAt = 0
    }

    func resetReplySession() {
        clearReplySession()
    }

    private func unloadCurrentRunner() {
        clearReplySession()
        statefulRunner?.resetPersistedState()
        statefulRunner = nil
        statefulTokenizer = nil
    }

    private static func formatGemmaPrompt(_ messages: [CoreMLLLM.Message]) -> String {
        var prompt = "<bos>"
        for m in messages {
            switch m.role {
            case .user:
                prompt += "<|turn>user\n\(m.content)<turn|>\n"
            case .assistant:
                prompt += "<|turn>model\n\(m.content)<turn|>\n"
            case .system:
                break
            }
        }
        return prompt + "<|turn>model\n"
    }

    private func runStatefulGemma4(
        messages: [CoreMLLLM.Message],
        maxTokens: Int,
        resetState: Bool,
        onAccumulated: ((String) -> Void)? = nil
    ) async throws -> (text: String, promptTokens: Int, generatedTokens: Int, tokensPerSec: Double) {
        guard let engine = statefulRunner, let tok = statefulTokenizer else {
            throw LocalLLMError.modelNotLoaded(LocalLLMModel.gemma4E2B.displayName)
        }
        if resetState {
            engine.resetPersistedState()
        }
        let prompt = Self.formatGemmaPrompt(messages)
        let inputIds = tok.encode(text: prompt).map(Int32.init)
        var eosSet: Set<Int32> = [1, 106]
        if let cfgEos = engine.modelConfig?.eosTokenId {
            eosSet.insert(Int32(cfgEos))
        }

        var cleanIds: [Int] = []
        cleanIds.reserveCapacity(maxTokens)
        let outIds = try await engine.generate(
            inputIds: inputIds,
            maxNewTokens: maxTokens,
            eosTokenIds: eosSet
        ) { tokenId in
            if !eosSet.contains(tokenId) {
                cleanIds.append(Int(tokenId))
                if let onAccumulated {
                    let partial = tok.decode(tokens: cleanIds, skipSpecialTokens: true)
                    onAccumulated(partial)
                }
            }
        }
        let finalCleanIds = outIds.filter { !eosSet.contains($0) }.map(Int.init)
        let finalText = tok.decode(tokens: finalCleanIds, skipSpecialTokens: true)
            .replacingOccurrences(of: "<turn|>", with: "")
            .replacingOccurrences(of: "<eos>", with: "")
        return (finalText, inputIds.count, outIds.count, engine.lastDecodeTokensPerSecond)
    }

    func runReplyStep1Stateful(
        sessionKey: String,
        canResume: Bool,
        initialPromptText: String,
        deltaTurnText: String,
        maxTokens: Int,
        onAccumulated: ((String) -> Void)? = nil
    ) async throws -> (text: String, promptTokens: Int, resumedPrefixTokens: Int, generatedTokens: Int, tokensPerSec: Double) {
        guard let engine = statefulRunner, let tok = statefulTokenizer else {
            throw LocalLLMError.modelNotLoaded(LocalLLMModel.gemma4E2B.displayName)
        }

        let shouldResume = canResume
            && (replySessionKey == sessionKey)
            && !replySessionTokenIds.isEmpty
            && replySessionTurns < 6
            && replySessionTokenIds.count < 700

        var ids: [Int32]
        let resumedPrefix: Int
        if shouldResume {
            ids = replySessionTokenIds
            resumedPrefix = ids.count
            if let lastTok = replySessionLastTokenId {
                if lastTok == 106 {
                    ids.append(106)
                    let suffix = tok.encode(
                        text: "\n<|turn>user\n\(deltaTurnText)<turn|>\n<|turn>model\n1.",
                        addSpecialTokens: false
                    ).map(Int32.init)
                    ids.append(contentsOf: suffix)
                } else {
                    if lastTok != 1 {
                        ids.append(lastTok)
                    }
                    let suffix = tok.encode(
                        text: "<turn|>\n<|turn>user\n\(deltaTurnText)<turn|>\n<|turn>model\n1.",
                        addSpecialTokens: false
                    ).map(Int32.init)
                    ids.append(contentsOf: suffix)
                }
            } else {
                let suffix = tok.encode(
                    text: "<turn|>\n<|turn>user\n\(deltaTurnText)<turn|>\n<|turn>model\n1.",
                    addSpecialTokens: false
                ).map(Int32.init)
                ids.append(contentsOf: suffix)
            }
        } else {
            clearReplySession()
            let fullPrompt = "<bos><|turn>user\n\(initialPromptText)<turn|>\n<|turn>model\n1."
            ids = tok.encode(text: fullPrompt).map(Int32.init)
            resumedPrefix = 0
        }

        let newPrefillCount = max(0, ids.count - resumedPrefix)
        var eosSet: Set<Int32> = [1, 106]
        if let cfgEos = engine.modelConfig?.eosTokenId {
            eosSet.insert(Int32(cfgEos))
        }

        var cleanIds: [Int] = []
        cleanIds.reserveCapacity(maxTokens)
        let outIds = try await engine.generate(
            inputIds: ids,
            maxNewTokens: maxTokens,
            eosTokenIds: eosSet
        ) { tokenId in
            if !eosSet.contains(tokenId) {
                cleanIds.append(Int(tokenId))
                if let onAccumulated {
                    let partial = "1." + tok.decode(tokens: cleanIds, skipSpecialTokens: true)
                    onAccumulated(partial)
                }
            }
        }

        if !outIds.isEmpty {
            replySessionKey = sessionKey
            var persisted = ids
            persisted.append(contentsOf: outIds.dropLast())
            replySessionTokenIds = persisted
            replySessionLastTokenId = outIds.last
            replySessionTurns = shouldResume ? (replySessionTurns + 1) : 1
            replySessionLastUsedAt = CFAbsoluteTimeGetCurrent()
        } else {
            clearReplySession()
        }

        let finalCleanIds = outIds.filter { !eosSet.contains($0) }.map(Int.init)
        let finalText = "1." + tok.decode(tokens: finalCleanIds, skipSpecialTokens: true)
            .replacingOccurrences(of: "<turn|>", with: "")
            .replacingOccurrences(of: "<eos>", with: "")
        return (finalText, newPrefillCount, resumedPrefix, outIds.count, engine.lastDecodeTokensPerSecond)
    }

    func runSingleTurnText(
        userPrompt: String,
        maxTokens: Int,
        onAccumulated: ((String) -> Void)? = nil
    ) async throws -> (text: String, promptTokens: Int, generatedTokens: Int, tokensPerSec: Double) {
        return try await runStatefulGemma4(
            messages: [.init(role: .user, content: userPrompt)],
            maxTokens: maxTokens,
            resetState: false,
            onAccumulated: onAccumulated
        )
    }

    /// One-shot prompt that resets the KV state so it does not corrupt the reply suggestion session.
    func runFreshText(
        userPrompt: String,
        maxTokens: Int,
        onAccumulated: ((String) -> Void)? = nil
    ) async throws -> (text: String, promptTokens: Int, generatedTokens: Int, tokensPerSec: Double) {
        guard loadedModel != nil, statefulRunner != nil else {
            throw LocalLLMError.modelNotLoaded(activeModel.displayName)
        }
        clearReplySession()
        return try await runStatefulGemma4(
            messages: [.init(role: .user, content: userPrompt)],
            maxTokens: maxTokens,
            resetState: true,
            onAccumulated: onAccumulated
        )
    }

    func loadModel(
        _ model: LocalLLMModel,
        progressHandler: @escaping @Sendable (Double, String) -> Void
    ) async throws {
        if isCurrentlyLoading {
            throw LocalLLMError.alreadyLoading
        }
        isCurrentlyLoading = true
        defer { isCurrentlyLoading = false }

        // Fast path if the single Gemma 4 E2B runner is already loaded.
        if loadedModel == model, statefulRunner != nil {
            activeModel = model
            states[model] = .ready
            progressHandler(1.0, "준비 완료 (\(model.displayName))")
            return
        }

        activeModel = model
        states[model] = .loading(progress: 0, status: "다운로드/로딩 시작...")
        progressHandler(0, "다운로드/로딩 시작...")

        // Download text-only weights for Gemma 4 E2B (skip ~900 MB vision/audio/video encoders).
        UserDefaults.standard.set(false, forKey: ModelDownloader.includeMultimodalKey)

        let info = model.modelInfo
        do {
            let modelURL: URL
            if let existingURL = ModelDownloader.shared.localModelURL(for: info) {
                modelURL = existingURL
                states[model] = .loading(progress: 0.85, status: "로컬 캐시 확인 완료")
                progressHandler(0.85, "로컬 캐시 확인 완료")
            } else {
                let pollTask = Task { [weak self] in
                    while !Task.isCancelled {
                        let rawProgress = ModelDownloader.shared.progress
                        let rawStatus = ModelDownloader.shared.status
                        let scaled = min(0.84, max(0.0, rawProgress * 0.84))
                        let label = rawStatus.isEmpty
                            ? String(format: "%@ 다운로드 중 %.0f%%", model.displayName, rawProgress * 100)
                            : rawStatus
                        progressHandler(scaled, label)
                        await self?.updateLoadingState(model: model, progress: scaled, status: label)
                        try? await Task.sleep(nanoseconds: 200_000_000)
                    }
                }
                defer { pollTask.cancel() }

                modelURL = try await ModelDownloader.shared.download(info)
                pollTask.cancel()
                states[model] = .loading(progress: 0.85, status: "다운로드 완료 · 모델 로드 준비 중...")
                progressHandler(0.85, "다운로드 완료 · 모델 로드 준비 중...")
            }

            let modelDir: URL
            if FileManager.default.fileExists(atPath: modelURL.appendingPathComponent("model_config.json").path) {
                modelDir = modelURL
            } else {
                modelDir = modelURL.deletingLastPathComponent()
            }
            states[model] = .loading(progress: 0.90, status: "Gemma 4 E2B 토크나이저 로딩 중...")
            progressHandler(0.90, "Gemma 4 E2B 토크나이저 로딩 중...")
            let hfDir = modelDir.appendingPathComponent("hf_model")
            let tokenizer = try await AutoTokenizer.from(modelFolder: hfDir)

            states[model] = .loading(progress: 0.94, status: "Gemma 4 E2B Stateful MLState 로딩 중...")
            progressHandler(0.94, "Gemma 4 E2B Stateful MLState 로딩 중...")
            // Strictly avoid .all (Metal GPU) for iOS background execution safety.
            let engine = Gemma4StatefulEngine(config: .init(computeUnits: .cpuAndNeuralEngine))
            try await engine.load(modelDirectory: modelDir)

            unloadCurrentRunner()
            statefulRunner = engine
            statefulTokenizer = tokenizer
            loadedModel = model
            activeModel = model
            states[model] = .ready
            progressHandler(1.0, "준비 완료 (\(model.displayName))")
        } catch {
            states[model] = .failed(error.localizedDescription)
            throw error
        }
    }

    private func updateLoadingState(model: LocalLLMModel, progress: Double, status: String) {
        if case .loading = states[model] ?? .idle {
            states[model] = .loading(progress: progress, status: status)
        }
    }

    func cancelDownload() {
        ModelDownloader.shared.cancelDownload()
    }

    func unloadModel(_ model: LocalLLMModel? = nil) {
        if let target = model {
            if loadedModel == target {
                unloadCurrentRunner()
                loadedModel = nil
            }
            states[target] = .idle
        } else {
            if let current = loadedModel {
                states[current] = .idle
            }
            unloadCurrentRunner()
            loadedModel = nil
        }
    }

    func deleteCachedModel(_ model: LocalLLMModel) throws {
        if loadedModel == model {
            unloadCurrentRunner()
            loadedModel = nil
        }
        states[model] = .idle
        try ModelDownloader.shared.delete(model.modelInfo)
    }

    func chat(
        messages: [LLMChatMessageDTO]?,
        prompt: String?,
        system: String?,
        maxTokens: Int?,
        reset: Bool = true,
        appState: String,
        modelOverride: LocalLLMModel? = nil
    ) async throws -> LLMChatResult {
        if let requested = modelOverride, requested != loadedModel {
            throw LocalLLMError.modelNotLoaded(requested.displayName)
        }
        guard let loaded = loadedModel, statefulRunner != nil else {
            throw LocalLLMError.modelNotLoaded((modelOverride ?? activeModel).displayName)
        }
        // Regular chat shares the same MLState, so invalidate any reply-suggest KV session.
        clearReplySession()

        var coreMessages: [CoreMLLLM.Message] = []
        var hasConversationContent = false

        if let messages, !messages.isEmpty {
            for msg in messages {
                let text = msg.content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let roleLower = msg.role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                switch roleLower {
                case "system":
                    coreMessages.append(.init(role: .system, content: text))
                case "assistant":
                    coreMessages.append(.init(role: .assistant, content: text))
                    hasConversationContent = true
                default:
                    coreMessages.append(.init(role: .user, content: text))
                    hasConversationContent = true
                }
            }
        } else if let prompt {
            let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                coreMessages.append(.init(role: .user, content: trimmed))
                hasConversationContent = true
            }
        }

        guard hasConversationContent else {
            throw LocalLLMError.emptyPrompt
        }

        let explicitSystem = system?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let existingSystem = coreMessages
            .filter { $0.role == .system }
            .map(\.content)
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveSystem: String
        if !explicitSystem.isEmpty {
            effectiveSystem = explicitSystem
        } else if !existingSystem.isEmpty {
            effectiveSystem = existingSystem
        } else {
            effectiveSystem = Self.defaultSystemPrompt
        }

        // CoreMLLLM.buildGemmaPrompt skips `.system` messages (`case .system: break`),
        // so inline system instructions into the first `.user` message.
        coreMessages.removeAll { $0.role == .system }
        if let firstUserIdx = coreMessages.firstIndex(where: { $0.role == .user }) {
            let userContent = coreMessages[firstUserIdx].content
            coreMessages[firstUserIdx] = .init(
                role: .user,
                content: "System instructions:\n\(effectiveSystem)\n\n\(userContent)"
            )
        }

        let clampedMaxTokens = min(1024, max(16, maxTokens ?? 256))
        let start = CFAbsoluteTimeGetCurrent()

        guard let engine = statefulRunner else {
            throw LocalLLMError.modelNotLoaded(loaded.displayName)
        }
        let res = try await runStatefulGemma4(
            messages: coreMessages,
            maxTokens: clampedMaxTokens,
            resetState: reset
        )
        let elapsedMs = Int(((CFAbsoluteTimeGetCurrent() - start) * 1000.0).rounded())
        return LLMChatResult(
            ok: true,
            model: loaded.rawValue,
            reply: res.text.trimmingCharacters(in: .whitespacesAndNewlines),
            promptTokens: res.promptTokens,
            generatedTokens: res.generatedTokens,
            tokensPerSec: res.tokensPerSec,
            elapsedMs: elapsedMs,
            contextLength: engine.modelConfig?.contextLength ?? 2048,
            appState: appState,
            availableMemoryMB: NetworkUtils.availableMemoryMB()
        )
    }

}
