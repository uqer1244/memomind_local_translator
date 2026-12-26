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
        case "e2b", "gemma4-e2b", "gemma-4-e2b", "gemma4e2b", "gemma4-e2b-stateful-linear":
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

