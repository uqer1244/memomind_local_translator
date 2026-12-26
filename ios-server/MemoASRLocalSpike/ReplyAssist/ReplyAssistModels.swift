import Foundation

struct ConversationTurn: Codable, Sendable, Equatable {
    let speaker: String // "other" | "me"
    let text: String
    let translated: String
    let language: String
    let timestamp: Date

    init(
        speaker: String,
        text: String,
        translated: String,
        language: String,
        timestamp: Date = Date()
    ) {
        self.speaker = speaker
        self.text = text
        self.translated = translated
        self.language = language
        self.timestamp = timestamp
    }
}

struct SuggestedReply: Codable, Sendable, Equatable, Identifiable {
    let id: UUID
    let index: Int
    let foreignText: String
    let pronunciationKo: String
    let meaningKo: String

    init(
        id: UUID = UUID(),
        index: Int,
        foreignText: String,
        pronunciationKo: String,
        meaningKo: String
    ) {
        self.id = id
        self.index = index
        self.foreignText = foreignText
        self.pronunciationKo = pronunciationKo
        self.meaningKo = meaningKo
    }
}

struct ReplySuggestResult: Codable, Sendable {
    let ok: Bool
    let model: String
    let replyLanguage: String
    let suggestions: [SuggestedReply]
    let rawOutput: String
    let promptTokens: Int
    let generatedTokens: Int
    let tokensPerSec: Double
    let elapsedMs: Int
    let appState: String
    let availableMemoryMB: Int
}

struct HUDReplyAssistState: Sendable, Equatable {
    let isLoading: Bool
    let contextPromptKo: String
    let suggestions: [SuggestedReply]
    let selectedIndex: Int?

    static let empty = HUDReplyAssistState(
        isLoading: false,
        contextPromptKo: "",
        suggestions: [],
        selectedIndex: nil
    )

    var hasVisibleOverlay: Bool {
        !suggestions.isEmpty
    }

    var isAwaitingSelection: Bool {
        !suggestions.isEmpty && selectedIndex == nil
    }
}

