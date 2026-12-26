import Foundation

enum ReplyTriggerDetector {
    private static let englishCues: [String] = [
        "would you", "do you", "did you", "can you", "could you", "will you",
        "are you", "is this", "is there", "what ", "where ", "when ", "which ",
        "how much", "how many", "how long", "anything else", "for here or to go",
        "cash or card", "receipt", "ready to order", "may i help", "how about",
        "would you like", "do we",
    ]

    private static let japaneseCues: [String] = [
        "ですか", "ますか", "でしょうか", "ですかね", "いかが", "よろしい",
        "お決まり", "ご利用", "お持ち帰り", "袋", "レシート", "大丈夫",
        "どちら", "何名", "何時", "いくら", "停まりますか", "ありますか",
    ]

    private static let koreanSuffixes: [String] = [
        "나요", "까요", "신가요", "인가요", "습니까", "입니까", "할까요",
        "드실래요", "필요하세요", "괜찮으세요", "있으세요", "어떠세요",
        "주시겠어요", "되세요", "하실래요", "건가요", "얼마예요", "어디예요", "맞나요",
    ]

    static func needsReply(source: String, translated: String, sourceLang: String? = nil) -> Bool {
        let src = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let dst = translated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard src.count >= 2 || dst.count >= 2 else { return false }

        if src.hasSuffix("?") || src.hasSuffix("？") || dst.hasSuffix("?") || dst.hasSuffix("？") {
            return true
        }

        let srcLower = src.lowercased()
        let langLower = (sourceLang ?? "").lowercased()

        if langLower.hasPrefix("en") || langLower.isEmpty || srcLower.contains(" ") {
            if englishCues.contains(where: { srcLower.contains($0) }) {
                return true
            }
        }

        if langLower.hasPrefix("ja") || langLower.isEmpty {
            if japaneseCues.contains(where: { src.contains($0) }) {
                return true
            }
        }

        let strippedDst = dst.trimmingCharacters(in: CharacterSet(charactersIn: ".?!。？！…\"'”’)] "))
        if koreanSuffixes.contains(where: { strippedDst.hasSuffix($0) }) {
            return true
        }

        return false
    }
}

