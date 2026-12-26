import Foundation

enum InfoTriggerDetector {
    private static let koreanCues: [String] = [
        "뭐", "무슨", "무엇", "어디", "언제", "얼마", "몇", "어떻게", "왜", "누구",
        "뜻", "의미", "차이", "추천", "예약", "환율", "날씨", "영업", "비자",
        "가격", "메뉴", "지하철", "택시", "호텔", "병원", "약국", "가능",
        "알려", "설명", "비교", "어때", "괜찮", "맞나", "인가", "인지", "필요",
    ]

    private static let englishCues: [String] = [
        "what", "where", "when", "how much", "how many", "how long", "which", "who",
        "why", "do you", "can you", "is there", "does it", "what's", "how do",
    ]

    private static let japaneseCues: [String] = [
        "何", "どこ", "いつ", "いくら", "どう", "なぜ", "ですか", "ますか", "でしょうか",
    ]

    private static let koreanQuestionWords: [String] = [
        "뭐", "무엇", "어디", "언제", "얼마", "몇", "어떻게", "왜", "누구",
        "알려줘", "알려", "설명해", "설명", "추천해", "추천",
        "인가요", "인가", "이에요", "예요", "인지", "이나", "일까", "할까",
        "필요해", "필요한", "있어", "있나요", "있어요", "되나요", "돼요", "할 수", "수 있",
    ]

    static func shouldInspect(source: String, translated: String, sourceLang: String?) -> Bool {
        let src = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let dst = translated.trimmingCharacters(in: .whitespacesAndNewlines)
        let ko = dst.isEmpty ? src : dst
        guard ko.count >= 4 else { return false }

        if src.hasSuffix("?") || src.hasSuffix("？") || dst.hasSuffix("?") || dst.hasSuffix("？") {
            return true
        }
        if koreanCues.contains(where: { ko.contains($0) }) {
            return true
        }

        let srcLower = src.lowercased()
        if englishCues.contains(where: { srcLower.contains($0) }) {
            return true
        }
        if japaneseCues.contains(where: { src.contains($0) }) {
            return true
        }
        return false
    }

    static func searchQuery(from turn: ConversationTurn) -> String {
        let raw = turn.translated.isEmpty ? turn.text : turn.translated
        var q = raw
        for token in koreanQuestionWords {
            q = q.replacingOccurrences(of: token, with: " ")
        }
        let cleaned = q
            .components(separatedBy: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return String(raw.prefix(40)) }
        return String(trimmed.prefix(40))
    }
}
