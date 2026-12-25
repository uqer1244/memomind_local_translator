import Foundation
import CoreML
import CoreMLLLM
import Tokenizers

enum LocalLLMModel: String, Codable, Sendable, CaseIterable, Identifiable {
    case gemma4E2B = "gemma4-e2b"

    var id: String { rawValue }

    var displayName: String {
        "Gemma 4 E2B"
    }

    var shortSubtitle: String {
        "5.1B (활성 2.3B) · Stateful MLState · ~33 tok/s · 텍스트 전용"
    }

    var diskSizeHint: String {
        "~3.7 GB (Stateful 텍스트 전용)"
    }

    var modelInfo: ModelDownloader.ModelInfo {
        .gemma4e2bStatefulLinear
    }

    static func parse(_ raw: String?) -> LocalLLMModel? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty, raw != "auto", raw != "default" else {
            return nil
        }
        switch raw {
        case "e2b", "gemma4-e2b", "gemma-4-e2b", "gemma4e2b", "gemma4-e2b-3way", "gemma4-e2b-stateful-linear":
            return .gemma4E2B
        default:
            return nil
        }
    }
}

enum LocalLLMState: Sendable, Equatable {
    case idle
    case loading(progress: Double, status: String)
    case ready
    case failed(String)

    var summary: String {
        switch self {
        case .idle: return "idle"
        case .loading(let progress, let status):
            return String(format: "loading (%.0f%%): %@", progress * 100, status)
        case .ready: return "ready"
        case .failed(let message): return "failed: \(message)"
        }
    }
}

struct LLMChatMessageDTO: Codable, Sendable {
    let role: String
    let content: String
}

struct LLMChatResult: Codable, Sendable {
    let ok: Bool
    let model: String
    let reply: String
    let promptTokens: Int
    let generatedTokens: Int
    let tokensPerSec: Double
    let elapsedMs: Int
    let contextLength: Int
    let appState: String
    let availableMemoryMB: Int
}

struct LLMStatusResponse: Codable, Sendable {
    let ok: Bool
    let activeLLM: String
    let llmStates: [String: String]
    let cachedModels: [String]
    let contextLength: Int
    let availableMemoryMB: Int
    let thermalState: String
}

enum LocalLLMError: LocalizedError {
    case modelNotLoaded(String)
    case alreadyLoading
    case emptyPrompt

    var errorDescription: String? {
        switch self {
        case .modelNotLoaded(let name):
            return "로컬 LLM(\(name))이 아직 로드되지 않았습니다. 앱에서 먼저 준비하세요."
        case .alreadyLoading:
            return "로컬 LLM을 이미 다운로드/로드 중입니다."
        case .emptyPrompt:
            return "질문 또는 대화 메시지가 비어 있습니다."
        }
    }
}

actor LocalLLMService {
    private static let defaultSystemPrompt =
        "You are a helpful, concise conversational assistant. Reply naturally in the user's language."

    private var activeModel: LocalLLMModel = .gemma4E2B
    private var loadedModel: LocalLLMModel?
    private var statefulRunner: Gemma4StatefulEngine?
    private var statefulTokenizer: (any Tokenizer)?
    // Exact token-level KV session state matching Gemma4StatefulEngine.persistedInputIds.
    private var replySessionKey: String = ""
    private var replySessionTokenIds: [Int32] = []
    private var replySessionLastTokenId: Int32? = nil
    private var replySessionTurns: Int = 0
    private var replySessionLastOtherText: String = ""
    private var replySessionLastUsedAt: CFAbsoluteTime = 0
    private var states: [LocalLLMModel: LocalLLMState] = Dictionary(
        uniqueKeysWithValues: LocalLLMModel.allCases.map { ($0, .idle) }
    )
    private var isCurrentlyLoading: Bool = false

    init() {
        Self.cleanupDeprecatedCachedModels()
    }

    private static func cleanupDeprecatedCachedModels() {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return
        }
        let modelsDir = docs.appendingPathComponent("Models", isDirectory: true)
        for folder in ["lfm2.5-350m", "qwen3.5-0.8b", "gemma4-e4b"] {
            let target = modelsDir.appendingPathComponent(folder, isDirectory: true)
            if fm.fileExists(atPath: target.path) {
                try? fm.removeItem(at: target)
            }
        }
    }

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

    private func clearReplySession() {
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

    private func runReplyStep1Stateful(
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

    private func runSingleTurnText(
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

    func loadModel(
        _ model: LocalLLMModel,
        progressHandler: @escaping @Sendable (Double, String) -> Void
    ) async throws {
        if isCurrentlyLoading {
            throw LocalLLMError.alreadyLoading
        }
        isCurrentlyLoading = true
        defer { isCurrentlyLoading = false }

        // Single-model RAM safety: unload any previously loaded runner instance first.
        if let existing = loadedModel, existing != model {
            unloadCurrentRunner()
            loadedModel = nil
            states[existing] = .idle
        } else if loadedModel == model, statefulRunner != nil {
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

    func suggestReplies(
        recentTurns: [ConversationTurn],
        replyLanguage: String,
        count: Int = 2,
        tone: String = "polite",
        appState: String,
        translateBatchToKorean: (@Sendable ([String], String) async -> [String]?)? = nil,
        onPartial: (@Sendable ([SuggestedReply]) -> Void)? = nil
    ) async throws -> ReplySuggestResult {
        guard let loaded = loadedModel, statefulRunner != nil else {
            throw LocalLLMError.modelNotLoaded(activeModel.displayName)
        }

        let trimmedTurns = recentTurns.filter {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            !$0.translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !trimmedTurns.isEmpty else {
            throw LocalLLMError.emptyPrompt
        }

        let clampedCount = min(3, max(1, count))
        let targetLangName = Self.resolvedLanguageName(replyLanguage)
        let toneDesc = tone.lowercased() == "casual" ? "natural casual" : "natural polite"

        func turnPrimaryText(_ turn: ConversationTurn) -> String {
            let src = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !src.isEmpty { return src }
            return turn.translated.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func normalizeTurnText(_ s: String) -> String {
            s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }

        let isJaPrompt = (targetLangName == "Japanese")
        let meLabel = isJaPrompt ? "自分" : "Me"
        let otherLabel = isJaPrompt ? "相手" : "Other"

        // Omit redundant Korean parentheticals to shave ~18-25 prefill tokens (~600ms).
        var historyLines: [String] = []
        for turn in trimmedTurns.suffix(4) {
            let roleLabel = turn.speaker == "me" ? meLabel : otherLabel
            let primary = turnPrimaryText(turn)
            if !primary.isEmpty {
                historyLines.append("\(roleLabel): \(primary)")
            }
        }

        let lastTurnText = trimmedTurns.last.map(turnPrimaryText) ?? ""
        let normalizedLastTurnText = normalizeTurnText(lastTurnText)
        let sessionKey = "\(targetLangName)|\(clampedCount)|\(toneDesc)"

        let start = CFAbsoluteTimeGetCurrent()

        var canResume = false
        var deltaTurns: [ConversationTurn] = []
        if replySessionKey == sessionKey,
           !replySessionTokenIds.isEmpty,
           replySessionTurns < 6,
           replySessionTokenIds.count < 700,
           (start - replySessionLastUsedAt) < 90.0,
           !replySessionLastOtherText.isEmpty,
           trimmedTurns.count >= 2,
           normalizedLastTurnText != replySessionLastOtherText,
           let matchIdx = trimmedTurns.dropLast().lastIndex(where: {
               normalizeTurnText(turnPrimaryText($0)) == replySessionLastOtherText
           }) {
            canResume = true
            deltaTurns = Array(trimmedTurns[(matchIdx + 1)...])
        }

        // Build Turn-1 real-life context prompt (native JA when replying in Japanese) and Turn-2+ delta.
        let deltaLines = deltaTurns.compactMap { turn -> String? in
            let roleLabel = turn.speaker == "me" ? meLabel : otherLabel
            let primary = turnPrimaryText(turn)
            return primary.isEmpty ? nil : "\(roleLabel): \(primary)"
        }
        let initialPromptText: String
        let deltaTurnText: String
        if isJaPrompt {
            let jaTone = tone.lowercased() == "casual" ? "カジュアルな口語" : "丁寧な口語"
            initialPromptText = """
            あなたは実生活の会話（店・カフェ・ホテル・電車など）で声に出して返事をする本人です。相手の最後の発言に対する自然で実用的な日本語の返答を\(clampedCount)つ、異なる選択肢（例：肯定と否定、別の選び方）で番号付き（1.〜\(clampedCount).）で書いてください。\(jaTone)・短め・日本語のセリフのみ（太字・ローマ字・英語・括弧・説明なし）。
            \(historyLines.joined(separator: "\n"))
            """
            deltaTurnText = """
            \(deltaLines.joined(separator: "\n"))
            異なる短い日本語の返答を\(clampedCount)つ（1.〜\(clampedCount).、セリフのみ）:
            """
        } else {
            initialPromptText = """
            You are Me replying aloud in a real-life conversation (cafe, shop, hotel, transit). Write ONLY \(clampedCount) short, direct, distinct spoken \(targetLangName) replies (\(toneDesc), 2-5 words, e.g. yes/no or choice A/B) to Other's last line. Plain text numbered 1.-\(clampedCount) only: no bold, no quotes, no explanations.
            \(historyLines.joined(separator: "\n"))
            """
            deltaTurnText = """
            \(deltaLines.joined(separator: "\n"))
            Write \(clampedCount) short distinct spoken \(targetLangName) replies for Me (1.-\(clampedCount), plain text only):
            """
        }

        let step1MaxTokens = clampedCount <= 2 ? (isJaPrompt ? 34 : 30) : 52
        let isLocalPron = (targetLangName == "Japanese" || targetLangName == "English")
        var emittedEarlyCount = 0
        let earlyHandler: ((String) -> Void)? = (isLocalPron && onPartial != nil) ? { accumulated in
            guard accumulated.contains("\n") else { return }
            let lines = accumulated.components(separatedBy: "\n")
            guard lines.count >= 2 else { return }
            let completeText = lines.dropLast().joined(separator: "\n")
            let parsed = ReplySuggestionParser.parseNumberedLines(rawText: completeText, maxCount: clampedCount)
            if parsed.count > emittedEarlyCount {
                emittedEarlyCount = parsed.count
                let isJa = (targetLangName == "Japanese")
                let partialReplies = parsed.enumerated().map { idx, reply in
                    let pron = isJa ? JapanesePronouncer.toHangul(reply) : EnglishPronouncer.toHangul(reply)
                    return SuggestedReply(
                        index: idx + 1,
                        foreignText: reply,
                        pronunciationKo: pron.isEmpty ? reply : pron,
                        meaningKo: ""
                    )
                }
                onPartial?(partialReplies)
            }
        } : nil

        let step1Res = try await runReplyStep1Stateful(
            sessionKey: sessionKey,
            canResume: canResume,
            initialPromptText: initialPromptText,
            deltaTurnText: deltaTurnText,
            maxTokens: step1MaxTokens,
            onAccumulated: earlyHandler
        )
        let step1Raw = step1Res.text
        let step1PromptTok = step1Res.promptTokens
        let step1ResumedTok = step1Res.resumedPrefixTokens
        let step1GenTok = step1Res.generatedTokens
        let step1TokPerSec = step1Res.tokensPerSec
        let replies = ReplySuggestionParser.parseNumberedLines(rawText: step1Raw, maxCount: clampedCount)

        if replies.count < clampedCount {
            clearReplySession()
        } else {
            replySessionLastOtherText = normalizedLastTurnText
        }

        guard !replies.isEmpty else {
            clearReplySession()
            let elapsedMs = Int(((CFAbsoluteTimeGetCurrent() - start) * 1000.0).rounded())
            return ReplySuggestResult(
                ok: true,
                model: loaded.rawValue,
                replyLanguage: targetLangName,
                suggestions: [],
                rawOutput: "[Step1 resumed=\(step1ResumedTok) new=\(step1PromptTok)]\n\(step1Raw.trimmingCharacters(in: .whitespacesAndNewlines))",
                promptTokens: step1PromptTok,
                generatedTokens: step1GenTok,
                tokensPerSec: step1TokPerSec,
                elapsedMs: elapsedMs,
                appState: appState,
                availableMemoryMB: NetworkUtils.availableMemoryMB()
            )
        }

        var step2PromptTok = 0
        var step2GenTok = 0
        var step2TokPerSec = 0.0
        var step2Raw = ""
        let finalSuggestions: [SuggestedReply]

        if targetLangName == "Korean" {
            finalSuggestions = replies.enumerated().map { idx, reply in
                SuggestedReply(
                    index: idx + 1,
                    foreignText: reply,
                    pronunciationKo: reply,
                    meaningKo: reply
                )
            }
            onPartial?(finalSuggestions)
        } else if targetLangName == "Japanese" || targetLangName == "English" {
            let isJapanese = (targetLangName == "Japanese")
            let sourceCode = isJapanese ? "ja" : "en"

            // Instant local Hangul pronunciation (<1ms): CFStringTokenizer (JA) / CMUdict (EN).
            let pronunciations = replies.map {
                isJapanese ? JapanesePronouncer.toHangul($0) : EnglishPronouncer.toHangul($0)
            }
            if let onPartial {
                let immediate = replies.enumerated().map { idx, reply in
                    SuggestedReply(
                        index: idx + 1,
                        foreignText: reply,
                        pronunciationKo: pronunciations[idx].isEmpty ? reply : pronunciations[idx],
                        meaningKo: ""
                    )
                }
                onPartial(immediate)
            }

            // Prefer a single batch local translation call (Apple Translation / PLaMo 3).
            var meanings = Array(repeating: "", count: replies.count)
            var translatedAny = false
            if let translateBatchToKorean,
               let batch = await translateBatchToKorean(replies, sourceCode) {
                for idx in 0..<min(batch.count, meanings.count) {
                    let cleaned = batch[idx].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleaned.isEmpty {
                        meanings[idx] = cleaned
                        translatedAny = true
                    }
                }
            }

            // Fallback to a tiny meaning-only LLM call only if translator was unavailable/empty.
            if !translatedAny {
                clearReplySession()
                let numbered = replies.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
                let step2Prompt = """
                Translate each numbered \(targetLangName) reply into very short natural Korean. Output ONLY numbered lines.
                \(numbered)
                """
                let step2MaxTokens = clampedCount <= 2 ? 48 : 72
                let step2Res = try await runSingleTurnText(userPrompt: step2Prompt, maxTokens: step2MaxTokens)
                step2Raw = step2Res.text
                step2PromptTok = step2Res.promptTokens
                step2GenTok = step2Res.generatedTokens
                step2TokPerSec = step2Res.tokensPerSec

                let parsedMeanings = ReplySuggestionParser.parseNumberedLines(rawText: step2Raw, maxCount: replies.count)
                for idx in 0..<min(parsedMeanings.count, meanings.count) {
                    meanings[idx] = parsedMeanings[idx]
                }
            }

            finalSuggestions = replies.enumerated().map { idx, reply in
                let pron = pronunciations[idx].isEmpty ? reply : pronunciations[idx]
                return SuggestedReply(
                    index: idx + 1,
                    foreignText: reply,
                    pronunciationKo: pron,
                    meaningKo: meanings[idx]
                )
            }
            onPartial?(finalSuggestions)
        } else {
            // Other languages (e.g. French/Spanish/Chinese): Step 2 Hangul pronunciation + Korean meaning
            clearReplySession()
            let numbered = replies.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
            let step2Prompt = """
            For each \(targetLangName) phrase, write ONLY:
            1. <소리나는 대로 한글 발음> / <짧은 한국어 뜻>
            Example:
            Input:
            1. For here, please.
            2. To go, please.
            Output:
            1. 포 히어, 플리즈. / 여기서 먹을게요.
            2. 투 고, 플리즈. / 포장해 주세요.

            Input:
            \(numbered)
            Output:
            """
            let step2MaxTokens = clampedCount <= 2 ? 72 : 110
            let step2Res = try await runSingleTurnText(userPrompt: step2Prompt, maxTokens: step2MaxTokens)
            step2Raw = step2Res.text
            step2PromptTok = step2Res.promptTokens
            step2GenTok = step2Res.generatedTokens
            step2TokPerSec = step2Res.tokensPerSec

            let parsedMeta = ReplySuggestionParser.parsePronunciationAndMeaning(
                rawText: step2Raw,
                expectedCount: replies.count
            )
            finalSuggestions = replies.enumerated().map { idx, reply in
                let meta = idx < parsedMeta.count ? parsedMeta[idx] : (pronunciation: "", meaning: "")
                let pron = ReplySuggestionParser.containsHangul(meta.pronunciation) ? meta.pronunciation : reply
                return SuggestedReply(
                    index: idx + 1,
                    foreignText: reply,
                    pronunciationKo: pron,
                    meaningKo: meta.meaning
                )
            }
            onPartial?(finalSuggestions)
        }

        let elapsedMs = Int(((CFAbsoluteTimeGetCurrent() - start) * 1000.0).rounded())
        let step1Tag = "[Step1 resumed=\(step1ResumedTok) new=\(step1PromptTok)]"
        let combinedRaw = step2Raw.isEmpty
            ? "\(step1Tag)\n\(step1Raw.trimmingCharacters(in: .whitespacesAndNewlines))"
            : "\(step1Tag)\n\(step1Raw.trimmingCharacters(in: .whitespacesAndNewlines))\n[Step2]\n\(step2Raw.trimmingCharacters(in: .whitespacesAndNewlines))"

        return ReplySuggestResult(
            ok: true,
            model: loaded.rawValue,
            replyLanguage: targetLangName,
            suggestions: finalSuggestions,
            rawOutput: combinedRaw,
            promptTokens: step1PromptTok + step2PromptTok,
            generatedTokens: step1GenTok + step2GenTok,
            tokensPerSec: step2TokPerSec > 0 ? step2TokPerSec : step1TokPerSec,
            elapsedMs: elapsedMs,
            appState: appState,
            availableMemoryMB: NetworkUtils.availableMemoryMB()
        )
    }

    private static func resolvedLanguageName(_ raw: String) -> String {
        let lower = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
        switch lower {
        case "ja", "ja-jp", "japanese": return "Japanese"
        case "en", "en-us", "en-gb", "english": return "English"
        case "zh", "zh-cn", "zh-hans", "zh-hant", "zh-tw", "chinese": return "Chinese"
        case "ko", "ko-kr", "korean": return "Korean"
        case "es", "es-es", "spanish": return "Spanish"
        case "fr", "fr-fr", "french": return "French"
        case "de", "de-de", "german": return "German"
        default: return raw.isEmpty ? "English" : raw
        }
    }
}
