import Foundation
import AVFoundation
import Accelerate

enum StreamProfile: String, Codable, Sendable {
    case media
    case conversation
    case lecture

    var endSilenceFrames: Int {
        switch self {
        case .media: return 12        // 240ms
        case .conversation: return 35 // 700ms
        case .lecture: return 60      // 1,200ms
        }
    }

    var softBreakMinFrames: Int {
        switch self {
        case .media: return 70        // 1.4s
        case .conversation, .lecture: return Int.max
        }
    }

    var softBreakSilenceFrames: Int {
        switch self {
        case .media: return 6         // 120ms brief breath
        case .conversation, .lecture: return Int.max
        }
    }

    var maxSegmentFrames: Int {
        switch self {
        case .media: return 145       // 2.9s hard cap for continuous video speech
        case .conversation: return 600 // 12s
        case .lecture: return 800      // 16s
        }
    }

    var interimMinFrames: Int {
        switch self {
        case .media: return 9999
        case .conversation: return 80  // 1.6s
        case .lecture: return 90       // 1.8s
        }
    }

    var interimStepFrames: Int {
        switch self {
        case .media: return 9999
        case .conversation: return 110 // 2.2s
        case .lecture: return 125      // 2.5s
        }
    }

    var minSpeechFrames: Int {
        switch self {
        case .media: return 12 // 240ms
        case .conversation, .lecture: return 15 // 300ms
        }
    }

    static func parse(_ raw: String?) -> StreamProfile {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return .conversation
        }
        if raw == "media" || raw == "video" || raw == "youtube" {
            return .media
        }
        if raw == "lecture" || raw == "meeting" {
            return .lecture
        }
        return .conversation
    }
}

struct StreamStartRequest: Decodable, Sendable {
    let lang: String?
    let target: String?
    let profile: String?
    let interimEnabled: Bool?
    let engine: String?
    let appleMode: String?
}

struct StreamStartResponse: Codable, Sendable {
    let ok: Bool
    let sessionId: String
    let profile: String
    let interimEnabled: Bool
    let engine: String
    let appleMode: String?
}

struct StreamCaptionEvent: Codable, Sendable {
    let kind: String // "interim" | "final"
    let engine: String
    let segmentId: Int
    let revision: Int
    let text: String
    let translatedText: String?
    let language: String?
    let targetLanguage: String?
    let asrMs: Int
    let translateMs: Int?
    let elapsedMs: Int
    let audioSec: Double
    let rtfx: Double
    let translationError: String?
}

struct StreamChunkResponse: Codable, Sendable {
    let ok: Bool
    let sessionId: String
    let vadState: String // "silence" | "speaking"
    let rms: Double
    let segmentId: Int
    let speechMs: Int
    let queueDepth: Int
    let events: [StreamCaptionEvent]
}

struct StreamStopResponse: Codable, Sendable {
    let ok: Bool
    let sessionId: String
    let events: [StreamCaptionEvent]
}

enum RealtimeStreamError: LocalizedError {
    case sessionNotFound(String)
    case modelNotLoaded

    var errorDescription: String? {
        switch self {
        case .sessionNotFound(let id):
            return "스트림 세션을 찾을 수 없습니다: \(id)"
        case .modelNotLoaded:
            return "CoreML 모델이 아직 로드되지 않았습니다."
        }
    }
}

/// Persistent CoreAudio Opus stream decoder preserving packet boundary state across chunks.
