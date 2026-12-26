import Foundation
import AVFoundation
import UIKit
import SwiftUI

enum HUDDisplayMode: String, CaseIterable, Identifiable, Sendable {
    case both
    case translation

    var id: String { rawValue }

    var label: String {
        switch self {
        case .both: return "원문 + 번역"
        case .translation: return "번역만"
        }
    }
}

enum HUDCaptionFlow: String, CaseIterable, Identifiable, Sendable {
    case rolling
    case fixed

    var id: String { rawValue }

    var label: String {
        switch self {
        case .rolling: return "롤링 넘김"
        case .fixed: return "문장 고정"
        }
    }
}

enum HUDDemoScenario: String, CaseIterable, Identifiable, Sendable {
    case english
    case japanese
    case englishReply
    case japaneseReply
    case infoCard

    var id: String { rawValue }

    var label: String {
        switch self {
        case .english: return "영어 (EN→KO)"
        case .japanese: return "일본어 (JA→KO)"
        case .englishReply: return "영어 질문·답변 데모"
        case .japaneseReply: return "일본어 질문·답변 데모"
        case .infoCard: return "정보 카드 데모"
        }
    }

    var langPair: String {
        switch self {
        case .english, .englishReply, .infoCard: return "EN→KO"
        case .japanese, .japaneseReply: return "JA→KO"
        }
    }

    var sourceCode: String {
        switch self {
        case .english, .englishReply, .infoCard: return "en"
        case .japanese, .japaneseReply: return "ja"
        }
    }
}

struct HUDEventLogItem: Identifiable, Sendable {
    let id = UUID()
    let timestamp: Date
    let kind: String // "interim" | "final"
    let segmentId: Int
    let source: String
    let translated: String
    let translateMs: Int?
    let queueDepth: Int
}

struct HUDRollingLine: Identifiable, Sendable, Equatable {
    let id: UUID
    let text: String
    let sentenceId: Int
    let updatedAt: Date
}

struct HUDRenderSnapshot: Sendable {
    let phase: String
    let source: String
    let translated: String
    let displayMode: HUDDisplayMode
    let captionFlow: HUDCaptionFlow
    let isInterim: Bool
    let vadState: String?
    let rms: Double
    let rollingLines: [HUDRollingLine]
    let exitingLines: [HUDRollingLine]
    let scrollShiftCount: Int
    let previousLineAges: [UUID: Int]
    let scrollProgress: Double
    let enteringLineIds: Set<UUID>
    let enterProgress: Double
    let liveInterimSource: String
    let liveInterimTranslated: String
    let replyAssist: HUDReplyAssistState
    let infoCard: HUDInfoCardState
}
