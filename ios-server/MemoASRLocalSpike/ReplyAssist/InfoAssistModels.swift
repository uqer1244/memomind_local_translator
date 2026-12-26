import Foundation

enum InfoCardKind: String, Codable, Sendable {
    case info
    case term
    case hint

    static func parse(_ raw: String) -> InfoCardKind {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.contains("용어") || s.contains("term") || s.contains("뜻") {
            return .term
        }
        if s.contains("확인") || s.contains("hint") || s.contains("보충") {
            return .hint
        }
        return .info
    }

    var label: String {
        switch self {
        case .info: return "정보"
        case .term: return "용어"
        case .hint: return "확인"
        }
    }
}

struct InfoCard: Codable, Sendable, Equatable, Identifiable {
    let id: UUID
    let kind: InfoCardKind
    let title: String
    let body: String
    let sourceNote: String

    init(
        id: UUID = UUID(),
        kind: InfoCardKind,
        title: String,
        body: String,
        sourceNote: String = ""
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.body = body
        self.sourceNote = sourceNote
    }
}

struct HUDInfoCardState: Sendable, Equatable {
    let isLoading: Bool
    let cueKo: String
    let card: InfoCard?

    static let empty = HUDInfoCardState(isLoading: false, cueKo: "", card: nil)

    var hasVisibleCard: Bool {
        card != nil
    }

    var isBusy: Bool {
        isLoading || card != nil
    }
}
