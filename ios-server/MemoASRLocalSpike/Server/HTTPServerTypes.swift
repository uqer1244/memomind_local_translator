import Foundation
import Network

struct ServerLogEntry: Identifiable, Sendable {
    let id = UUID()
    let timestamp: Date
    let method: String
    let path: String
    let status: Int
    let appState: String
    let elapsedMs: Int
    let summary: String
}

struct HealthResponse: Codable, Sendable {
    let ok: Bool
    let port: UInt16
    let uptimeSec: Int
    let heartbeatCount: Int
    let appState: String
    let bgLocationActive: Bool
    let locationAuth: String
    let modelState: String
    let activeEngine: String
    let engineStates: [String: String]
    let translationEngine: String
    let translationStates: [String: String]
    let llmModel: String
    let llmStates: [String: String]
    let availableMemoryMB: Int
    let thermalState: String
    let localIPs: [LocalAddressInfo]
    let hasRecordedSample: Bool
    let installedTranslationPacks: [String]
}

struct TranslateRequestBody: Decodable {
    let text: String
    let source: String?
    let target: String?
    let engine: String?
}

struct EngineSelectRequest: Decodable {
    let engine: String
    let load: Bool?
}

struct EngineSelectResponse: Codable, Sendable {
    let ok: Bool
    let activeEngine: String
    let engineStates: [String: String]
}

struct TranslationEngineSelectRequest: Decodable {
    let engine: String
    let load: Bool?
}

struct TranslationEngineSelectResponse: Codable, Sendable {
    let ok: Bool
    let activeTranslationEngine: String
    let translationStates: [String: String]
}

struct LLMChatRequestBody: Decodable {
    let messages: [LLMChatMessageDTO]?
    let prompt: String?
    let system: String?
    let maxTokens: Int?
    let reset: Bool?
    let model: String?
}

struct LLMModelActionRequest: Decodable {
    let model: String?
    let action: String?
    let load: Bool?
}

struct LLMModelActionResponse: Codable, Sendable {
    let ok: Bool
    let activeLLM: String
    let llmStates: [String: String]
}

struct LLMReplySuggestRequestBody: Decodable {
    let recentTurns: [ConversationTurn]?
    let lastUtterance: String?
    let translatedUtterance: String?
    let replyLanguage: String?
    let count: Int?
    let tone: String?
}

struct OpenAIChatRequest: Decodable {
    let model: String?
    let messages: [LLMChatMessageDTO]
    let max_tokens: Int?
}

struct OpenAIChatMessage: Codable, Sendable {
    let role: String
    let content: String
}

struct OpenAIChatChoice: Codable, Sendable {
    let index: Int
    let message: OpenAIChatMessage
    let finish_reason: String
}

struct OpenAIChatUsage: Codable, Sendable {
    let prompt_tokens: Int
    let completion_tokens: Int
    let total_tokens: Int
}

struct OpenAIChatResponse: Codable, Sendable {
    let id: String
    let object: String
    let created: Int
    let model: String
    let choices: [OpenAIChatChoice]
    let usage: OpenAIChatUsage
}

struct LanguageSyncRequest: Decodable {
    let lang: String?
    let target: String?
}

struct LanguageSyncResponse: Codable, Sendable {
    let ok: Bool
    let sourceLanguage: String
    let targetLanguage: String
}

struct LogItemDTO: Codable, Sendable {
    let timestamp: String
    let method: String
    let path: String
    let status: Int
    let appState: String
    let elapsedMs: Int
    let summary: String
}

struct LogsResponse: Codable, Sendable {
    let ok: Bool
    let activeEngine: String
    let appState: String
    let requestCount: Int
    let recentCaptions: [MemoASRActivityAttributes.CaptionItem]
    let logs: [LogItemDTO]
}

struct ErrorResponse: Codable, Sendable {
    let ok: Bool
    let error: String
}

struct SnapshotProvider: Sendable {
    let getSnapshot: @MainActor @Sendable () -> (
        uptimeSec: Int,
        heartbeatCount: Int,
        appState: String,
        bgLocationActive: Bool,
        locationAuth: String
    )
    let onLog: @MainActor @Sendable (ServerLogEntry) -> Void
    let onInferenceStart: @MainActor @Sendable (_ language: String?) -> Void
    let onInferenceFinish: @MainActor @Sendable (_ result: ASRRunResult?, _ error: String?) -> Void
    let onRemotePhase: @MainActor @Sendable (_ phase: String, _ label: String) -> Void
    let onEngineSelect: @MainActor @Sendable (_ backend: ASRBackend, _ shouldLoad: Bool) -> Void
    let onTranslationEngineSelect: @MainActor @Sendable (_ backend: TranslationBackend, _ shouldLoad: Bool) -> Void
    let onLLMModelAction: @MainActor @Sendable (_ model: LocalLLMModel, _ action: String) -> Void
    let onLanguageSync: @MainActor @Sendable (_ source: String?, _ target: String?) -> Void
    let getLogs: @MainActor @Sendable () -> LogsResponse
}

