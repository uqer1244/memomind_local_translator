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
    let matchedByVoice: Bool

    static let empty = HUDReplyAssistState(
        isLoading: false,
        contextPromptKo: "",
        suggestions: [],
        selectedIndex: nil,
        matchedByVoice: false
    )

    var hasVisibleOverlay: Bool {
        !suggestions.isEmpty
    }

    var isAwaitingSelection: Bool {
        !suggestions.isEmpty && selectedIndex == nil
    }
}

struct SpokenReplyMatch: Sendable, Equatable {
    let candidate: SuggestedReply
    let score: Double
}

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

enum JapanesePronouncer {
    private static let threeCharMap: [String: Character] = [
        "sha": "샤", "shu": "슈", "sho": "쇼",
        "shi": "시", "chi": "치", "cha": "차", "chu": "추", "cho": "초",
        "tsu": "츠", "dzu": "즈", "sya": "샤", "syu": "슈", "syo": "쇼",
        "tya": "차", "tyu": "추", "tyo": "초", "jya": "자", "jyu": "주", "jyo": "조",
        "kya": "캬", "kyu": "큐", "kyo": "쿄",
        "gya": "갸", "gyu": "규", "gyo": "교",
        "nya": "냐", "nyu": "뉴", "nyo": "뇨",
        "hya": "햐", "hyu": "휴", "hyo": "효",
        "bya": "뱌", "byu": "뷰", "byo": "뵤",
        "pya": "퍄", "pyu": "퓨", "pyo": "표",
        "mya": "먀", "myu": "뮤", "myo": "묘",
        "rya": "랴", "ryu": "류", "ryo": "료",
    ]

    private static let twoCharMap: [String: Character] = [
        "ka": "카", "ki": "키", "ku": "쿠", "ke": "케", "ko": "코",
        "ga": "가", "gi": "기", "gu": "구", "ge": "게", "go": "고",
        "sa": "사", "si": "시", "su": "스", "se": "세", "so": "소",
        "za": "자", "zi": "지", "zu": "즈", "ze": "제", "zo": "조",
        "ja": "자", "ji": "지", "ju": "주", "je": "제", "jo": "조",
        "ta": "타", "ti": "치", "tu": "츠", "te": "테", "to": "토",
        "da": "다", "di": "지", "du": "즈", "de": "데", "do": "도",
        "na": "나", "ni": "니", "nu": "누", "ne": "네", "no": "노",
        "ha": "하", "hi": "히", "hu": "후", "fu": "후", "he": "헤", "ho": "호",
        "ba": "바", "bi": "비", "bu": "부", "be": "베", "bo": "보",
        "pa": "파", "pi": "피", "pu": "푸", "pe": "페", "po": "포",
        "ma": "마", "mi": "미", "mu": "무", "me": "메", "mo": "모",
        "ya": "야", "yu": "유", "yo": "요",
        "ra": "라", "ri": "리", "ru": "루", "re": "레", "ro": "로",
        "wa": "와", "wi": "위", "we": "웨", "wo": "오",
        "fa": "파", "fi": "피", "fe": "페", "fo": "포",
        "va": "바", "vi": "비", "vu": "부", "ve": "베", "vo": "보",
    ]

    private static let oneCharVowelMap: [Character: Character] = [
        "a": "아", "i": "이", "u": "우", "e": "에", "o": "오",
    ]

    private static let attachSuffixes: Set<String> = [
        "n", "masu", "mase", "mashita", "desu", "deshita",
        "ka", "wa", "ga", "wo", "o", "e", "ni", "de", "no",
        "yo", "ne", "te", "ta", "shi", "eki", "san", "chan", "kun",
        "to", "mo", "ya", "na", "da", "re", "ru", "ri",
    ]

    static func toHangul(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let nsText = trimmed as NSString
        let cfText = trimmed as CFString
        let fullRange = CFRangeMake(0, nsText.length)
        let locale = Locale(identifier: "ja") as CFLocale
        guard let tokenizer = CFStringTokenizerCreate(
            nil,
            cfText,
            fullRange,
            kCFStringTokenizerUnitWord,
            locale
        ) else {
            return ""
        }

        var result = ""
        var prevEnd = 0
        var prevRomaji = ""
        var prevEndedWithPunct = false

        while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
            let tokenRange = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            var sawPunctuation = false

            if tokenRange.location > prevEnd {
                let gapRange = NSRange(location: prevEnd, length: tokenRange.location - prevEnd)
                let gap = nsText.substring(with: gapRange)
                for ch in gap {
                    switch ch {
                    case "、", ",":
                        trimTrailingSpaces(&result)
                        if !result.isEmpty { result += ", " }
                        sawPunctuation = true
                    case "。", ".":
                        trimTrailingSpaces(&result)
                        if !result.isEmpty { result += ". " }
                        sawPunctuation = true
                    case "？", "?":
                        trimTrailingSpaces(&result)
                        if !result.isEmpty { result += "? " }
                        sawPunctuation = true
                    case "！", "!":
                        trimTrailingSpaces(&result)
                        if !result.isEmpty { result += "! " }
                        sawPunctuation = true
                    default:
                        break
                    }
                }
            }

            let rawToken = nsText.substring(with: NSRange(location: tokenRange.location, length: tokenRange.length))
            let romaji: String
            switch rawToken {
            case "は":
                romaji = "wa"
            case "へ":
                romaji = "e"
            case "を":
                romaji = "o"
            default:
                if let attr = CFStringTokenizerCopyCurrentTokenAttribute(
                    tokenizer,
                    kCFStringTokenizerAttributeLatinTranscription
                ) as? String {
                    let clean = (attr.applyingTransform(.stripDiacritics, reverse: false) ?? attr)
                        .lowercased()
                    romaji = clean.filter { ($0 >= "a" && $0 <= "z") || $0 == "'" }
                } else {
                    romaji = ""
                }
            }

            if !romaji.isEmpty {
                let isN = romaji == "n"
                if isN {
                    trimTrailingSpaces(&result)
                    if !attachBatchim(&result, jong: 4) {
                        result += "은"
                    }
                } else {
                    let hangul = romajiToHangul(romaji)
                    if !hangul.isEmpty {
                        let shouldAttach = !result.isEmpty
                            && !sawPunctuation
                            && !prevEndedWithPunct
                            && (attachSuffixes.contains(romaji) || prevRomaji == "o")
                        if !result.isEmpty && !sawPunctuation && !prevEndedWithPunct && !shouldAttach {
                            result += " "
                        }
                        result += hangul
                    }
                }
                prevRomaji = romaji
                prevEndedWithPunct = false
            } else if sawPunctuation {
                prevEndedWithPunct = true
            }

            prevEnd = tokenRange.location + tokenRange.length
        }

        // Capture any trailing punctuation after the last word token.
        if prevEnd < nsText.length {
            let tail = nsText.substring(from: prevEnd)
            for ch in tail {
                switch ch {
                case "、", ",":
                    trimTrailingSpaces(&result)
                    result += ","
                case "。", ".":
                    trimTrailingSpaces(&result)
                    result += "."
                case "？", "?":
                    trimTrailingSpaces(&result)
                    result += "?"
                case "！", "!":
                    trimTrailingSpaces(&result)
                    result += "!"
                default:
                    break
                }
            }
        }

        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func romajiToHangul(_ romaji: String) -> String {
        let chars = Array(romaji.lowercased())
        var out = ""
        var i = 0

        func isConsonant(_ ch: Character) -> Bool {
            return ch >= "a" && ch <= "z" && oneCharVowelMap[ch] == nil
        }

        while i < chars.count {
            let ch = chars[i]
            if ch == "'" || ch == "-" || ch == " " {
                i += 1
                continue
            }

            // 3-char mora match first (e.g. sha, chi, tsu, nya)
            if i + 3 <= chars.count {
                let s3 = String(chars[i..<(i + 3)])
                if let h = threeCharMap[s3] {
                    out.append(h)
                    i += 3
                    continue
                }
            }

            // Handle geminate consonants (kk, tt, pp, ss, cc, tch) -> batchim ㅅ (19)
            if i + 1 < chars.count {
                let next = chars[i + 1]
                let isGeminate = (ch == next && (ch == "k" || ch == "t" || ch == "p" || ch == "s" || ch == "c"))
                    || (ch == "t" && i + 2 < chars.count && chars[i + 1] == "c" && chars[i + 2] == "h")
                if isGeminate {
                    if !attachBatchim(&out, jong: 19) {
                        out.append("ㅅ")
                    }
                    i += 1
                    continue
                }
            }

            // 2-char mora match (e.g. ka, si, de, wa)
            if i + 2 <= chars.count {
                let s2 = String(chars[i..<(i + 2)])
                if let h = twoCharMap[s2] {
                    out.append(h)
                    i += 2
                    continue
                }
            }

            // Syllabic nasal 'n' before consonant or end of word -> batchim ㄴ (4)
            if ch == "n" {
                let atEnd = (i + 1 == chars.count)
                let nextIsSepOrCons = i + 1 < chars.count && (chars[i + 1] == "'" || isConsonant(chars[i + 1]))
                if atEnd || nextIsSepOrCons {
                    if !attachBatchim(&out, jong: 4) {
                        out.append("은")
                    }
                    i += 1
                    continue
                }
            }

            // Single vowel
            if let v = oneCharVowelMap[ch] {
                out.append(v)
                i += 1
                continue
            }

            // Skip any stray unrecognized Latin consonant cleanly
            i += 1
        }

        return out
    }

    private static func trimTrailingSpaces(_ s: inout String) {
        while s.last == " " {
            s.removeLast()
        }
    }

    @discardableResult
    private static func attachBatchim(_ s: inout String, jong: UInt32) -> Bool {
        guard let last = s.unicodeScalars.last else { return false }
        let code = last.value
        guard code >= 0xAC00 && code <= 0xD7A3 else { return false }
        let offset = code - 0xAC00
        let existingJong = offset % 28
        guard existingJong == 0 else { return false }
        guard let combined = UnicodeScalar(code + jong) else { return false }
        s.removeLast()
        s.unicodeScalars.append(combined)
        return true
    }
}

enum ReplySuggestionParser {
    private static let leadingPrefixRegex = try! NSRegularExpression(
        pattern: #"^\s*(?:[-*•]\s*|\d+[.)]\s*)"#
    )
    private static let trailingKoreanParenRegex = try! NSRegularExpression(
        pattern: #"\s*\([^)]*[가-힣]+[^)]*\)\s*$"#
    )
    private static let trailingLatinGlossRegex = try! NSRegularExpression(
        pattern: #"\s*(?:\([A-Za-z][^)]*\)|[-–—]\s*[*_"]?[A-Za-z]).*$"#
    )

    private static let thinkBlockRegex = try! NSRegularExpression(
        pattern: #"<think>[\s\S]*?</think>"#,
        options: [.caseInsensitive]
    )
    private static let unclosedThinkRegex = try! NSRegularExpression(
        pattern: #"<think>[\s\S]*$"#,
        options: [.caseInsensitive]
    )

    static func containsHangul(_ s: String) -> Bool {
        s.unicodeScalars.contains { $0.value >= 0xAC00 && $0.value <= 0xD7A3 }
    }

    static func containsJapaneseOrCJK(_ s: String) -> Bool {
        s.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (v >= 0x3040 && v <= 0x30FF) || (v >= 0x4E00 && v <= 0x9FFF)
        }
    }

    static func parseNumberedLines(rawText: String, maxCount: Int) -> [String] {
        guard maxCount > 0 else { return [] }
        var cleanedRaw = rawText.replacingOccurrences(of: "\r\n", with: "\n")
        for ctrl in ["<|im_end|>", "<|endoftext|>", "<|im_start|>", "<turn|>", "<eos>"] {
            cleanedRaw = cleanedRaw.replacingOccurrences(of: ctrl, with: "")
        }
        let fullRange1 = NSRange(cleanedRaw.startIndex..<cleanedRaw.endIndex, in: cleanedRaw)
        cleanedRaw = thinkBlockRegex.stringByReplacingMatches(in: cleanedRaw, options: [], range: fullRange1, withTemplate: "")
        let fullRange2 = NSRange(cleanedRaw.startIndex..<cleanedRaw.endIndex, in: cleanedRaw)
        cleanedRaw = unclosedThinkRegex.stringByReplacingMatches(in: cleanedRaw, options: [], range: fullRange2, withTemplate: "")
        let normalizedNewlines = cleanedRaw
        var results: [String] = []
        var seen: Set<String> = []

        for rawLine in normalizedNewlines.components(separatedBy: "\n") {
            if results.count >= maxCount { break }
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.hasSuffix(":") { continue }

            let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
            line = leadingPrefixRegex.stringByReplacingMatches(in: line, options: [], range: nsRange, withTemplate: "")
            line = line.replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "`", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            line = trimSurroundingQuotes(line)

            // Strip accidental trailing parenthetical Korean translation if main text is foreign
            let parenRange = NSRange(line.startIndex..<line.endIndex, in: line)
            let withoutParen = trailingKoreanParenRegex.stringByReplacingMatches(
                in: line,
                options: [],
                range: parenRange,
                withTemplate: ""
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            if !withoutParen.isEmpty && !containsHangul(withoutParen) {
                line = trimSurroundingQuotes(withoutParen)
            }

            // Safety net: strip accidental trailing romaji/English glosses on Japanese/CJK lines.
            if containsJapaneseOrCJK(line) {
                let glossRange = NSRange(line.startIndex..<line.endIndex, in: line)
                let withoutGloss = trailingLatinGlossRegex.stringByReplacingMatches(
                    in: line,
                    options: [],
                    range: glossRange,
                    withTemplate: ""
                ).trimmingCharacters(in: .whitespacesAndNewlines)
                if !withoutGloss.isEmpty && containsJapaneseOrCJK(withoutGloss) {
                    line = trimSurroundingQuotes(withoutGloss)
                }
            }

            guard !line.isEmpty else { continue }
            let dedupKey = line.lowercased()
            guard !seen.contains(dedupKey) else { continue }
            seen.insert(dedupKey)
            results.append(line)
        }
        return results
    }

    static func parsePronunciationAndMeaning(
        rawText: String,
        expectedCount: Int
    ) -> [(pronunciation: String, meaning: String)] {
        guard expectedCount > 0 else { return [] }
        let normalizedNewlines = rawText.replacingOccurrences(of: "\r\n", with: "\n")
        var results: [(pronunciation: String, meaning: String)] = []

        for rawLine in normalizedNewlines.components(separatedBy: "\n") {
            if results.count >= expectedCount { break }
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.hasSuffix(":") { continue }

            let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
            line = leadingPrefixRegex.stringByReplacingMatches(in: line, options: [], range: nsRange, withTemplate: "")
            line = line.replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "`", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            let parts: [String]
            if line.contains("/") {
                parts = line.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
                    .map { trimSurroundingQuotes(String($0)) }
            } else if line.contains("|") || line.contains("｜") {
                let normalizedPipe = line.replacingOccurrences(of: "｜", with: "|")
                parts = normalizedPipe.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
                    .map { trimSurroundingQuotes(String($0)) }
            } else {
                continue
            }

            guard parts.count >= 2 else { continue }
            let pron = parts[0]
            let meaning = parts[1]
            guard !pron.isEmpty else { continue }
            if (pron.hasPrefix("<") && pron.hasSuffix(">")) || meaning.contains("짧은 한국어 뜻") {
                continue
            }
            results.append((pronunciation: pron, meaning: meaning))
        }
        return results
    }

    static func parse(
        rawText: String,
        maxCount: Int,
        completeLinesOnly: Bool = false
    ) -> [SuggestedReply] {
        guard maxCount > 0 else { return [] }
        let normalizedNewlines = rawText.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = normalizedNewlines.components(separatedBy: "\n")
        if completeLinesOnly && !normalizedNewlines.hasSuffix("\n") {
            if !lines.isEmpty {
                lines.removeLast()
            }
        }

        var results: [SuggestedReply] = []
        var seenForeign: Set<String> = []

        for rawLine in lines {
            if results.count >= maxCount { break }
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            // Remove leading numbering / bullets and markdown bold markers.
            let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
            line = leadingPrefixRegex.stringByReplacingMatches(in: line, options: [], range: nsRange, withTemplate: "")
            line = line.replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "`", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            let normalizedPipe = line.replacingOccurrences(of: "｜", with: "|")
            let parts = normalizedPipe.split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard parts.count >= 3 else { continue }

            let foreign = trimSurroundingQuotes(parts[0])
            let pronunciation = trimSurroundingQuotes(parts[1])
            let meaning = trimSurroundingQuotes(parts[2])
            guard !foreign.isEmpty, !pronunciation.isEmpty, !meaning.isEmpty else { continue }
            if (foreign.hasPrefix("<") && foreign.hasSuffix(">")) ||
                foreign.lowercased().contains("foreign_reply") {
                continue
            }

            let dedupKey = foreign.lowercased()
            guard !seenForeign.contains(dedupKey) else { continue }
            seenForeign.insert(dedupKey)

            results.append(SuggestedReply(
                index: results.count + 1,
                foreignText: foreign,
                pronunciationKo: pronunciation,
                meaningKo: meaning
            ))
        }

        return results
    }

    private static func trimSurroundingQuotes(_ s: String) -> String {
        var result = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let pairs: [(Character, Character)] = [
            ("\"", "\""),
            ("'", "'"),
            ("「", "」"),
            ("『", "』"),
        ]
        var stripped = true
        while stripped && result.count >= 2 {
            stripped = false
            for (open, close) in pairs {
                if result.first == open && result.last == close {
                    result.removeFirst()
                    result.removeLast()
                    result = result.trimmingCharacters(in: .whitespacesAndNewlines)
                    stripped = true
                    break
                }
            }
        }
        return result
    }
}

enum SpokenReplyMatcher {
    static func phoneticLatin(_ text: String) -> String {
        let latin = text.applyingTransform(.toLatin, reverse: false) ?? text
        let stripped = latin.applyingTransform(.stripDiacritics, reverse: false) ?? latin
        let lower = stripped.lowercased()
        var out = ""
        out.reserveCapacity(lower.count)
        for scalar in lower.unicodeScalars {
            let v = scalar.value
            if (v >= 97 && v <= 122) || (v >= 48 && v <= 57) {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    static func normalizedRaw(_ text: String) -> String {
        let lower = text.lowercased()
        var out = ""
        out.reserveCapacity(lower.count)
        for scalar in lower.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    private static func wordTokens(_ text: String) -> Set<String> {
        let lower = text.lowercased()
        let cleaned = lower.unicodeScalars.map { scalar -> Character in
            (CharacterSet.alphanumerics.contains(scalar) || scalar == " ") ? Character(scalar) : " "
        }
        let joined = String(cleaned)
        return Set(
            joined.split(separator: " ")
                .map(String.init)
                .filter { !$0.isEmpty }
        )
    }

    static func diceBigramSimilarity(_ a: String, _ b: String) -> Double {
        let ac = Array(a)
        let bc = Array(b)
        guard !ac.isEmpty, !bc.isEmpty else { return 0 }
        if a == b { return 1.0 }
        if ac.count == 1 || bc.count == 1 {
            return a.contains(b) || b.contains(a) ? 0.65 : 0.0
        }

        var countsA: [String: Int] = [:]
        for i in 0..<(ac.count - 1) {
            let bg = String(ac[i...i + 1])
            countsA[bg, default: 0] += 1
        }
        var matches = 0
        for i in 0..<(bc.count - 1) {
            let bg = String(bc[i...i + 1])
            if let c = countsA[bg], c > 0 {
                matches += 1
                countsA[bg] = c - 1
            }
        }
        return (2.0 * Double(matches)) / Double((ac.count - 1) + (bc.count - 1))
    }

    static func wordOverlap(_ a: String, _ b: String) -> Double {
        let wa = wordTokens(a)
        let wb = wordTokens(b)
        guard !wa.isEmpty, !wb.isEmpty else { return 0 }
        let inter = wa.intersection(wb).count
        guard inter > 0 else { return 0 }
        let recall = Double(inter) / Double(min(wa.count, wb.count))
        let f1 = (2.0 * Double(inter)) / Double(wa.count + wb.count)
        return max(f1, recall * 0.85)
    }

    static func scorePair(_ spoken: String, _ target: String) -> Double {
        let rawS = normalizedRaw(spoken)
        let rawT = normalizedRaw(target)
        guard !rawS.isEmpty, !rawT.isEmpty else { return 0 }
        if rawS == rawT { return 1.0 }

        let latS = phoneticLatin(spoken)
        let latT = phoneticLatin(target)
        if !latS.isEmpty, latS == latT { return 0.98 }

        let rawDice = diceBigramSimilarity(rawS, rawT)
        let latDice = (!latS.isEmpty && !latT.isEmpty) ? diceBigramSimilarity(latS, latT) : 0.0
        let overlap = wordOverlap(spoken, target)

        var containment = 0.0
        let shorterRaw = min(rawS.count, rawT.count)
        if shorterRaw >= 4 && (rawS.contains(rawT) || rawT.contains(rawS)) {
            containment = max(containment, Double(shorterRaw) / Double(max(rawS.count, rawT.count)))
        }
        let shorterLat = min(latS.count, latT.count)
        if shorterLat >= 4 && (latS.contains(latT) || latT.contains(latS)) {
            containment = max(containment, Double(shorterLat) / Double(max(latS.count, latT.count)))
        }

        // Boost containment when the user clearly spoke a distinctive phrase prefix/core.
        let weightedContain = containment >= 0.55 ? max(containment, 0.72 * containment + 0.25) : containment * 0.8
        return max(rawDice, latDice, overlap, weightedContain)
    }

    static func match(
        spokenText: String,
        translatedText: String?,
        candidates: [SuggestedReply],
        isInterim: Bool
    ) -> SpokenReplyMatch? {
        guard !candidates.isEmpty else { return nil }
        let rawLen = normalizedRaw(spokenText).count
        guard rawLen >= (isInterim ? 3 : 2) else { return nil }

        var scored: [(candidate: SuggestedReply, score: Double)] = []
        scored.reserveCapacity(candidates.count)

        for candidate in candidates {
            let sForeign = scorePair(spokenText, candidate.foreignText)
            let sPron = scorePair(spokenText, candidate.pronunciationKo)
            let sMeaning: Double
            if let tr = translatedText, !tr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sMeaning = scorePair(tr, candidate.meaningKo) * 0.85
            } else {
                sMeaning = 0.0
            }
            let best = max(sForeign, sPron, sMeaning)
            scored.append((candidate, best))
        }

        scored.sort { $0.score > $1.score }
        guard let top = scored.first else { return nil }
        let secondScore = scored.count > 1 ? scored[1].score : 0.0
        let gap = top.score - secondScore

        if isInterim {
            let ok = top.score >= 0.74 && (candidates.count == 1 || gap >= 0.14)
            return ok ? SpokenReplyMatch(candidate: top.candidate, score: top.score) : nil
        } else {
            let ok = top.score >= 0.48 && (candidates.count == 1 || gap >= 0.10 || top.score >= 0.72)
            return ok ? SpokenReplyMatch(candidate: top.candidate, score: top.score) : nil
        }
    }
}

enum EnglishPronouncer {
    /// Optional override URL for CLI unit tests without an app bundle.
    static var testDictionaryURL: URL? = nil

    private static let lock = NSLock()
    private static var cachedDict: [String: String]? = nil

    static func dictionaryEntryCount() -> Int {
        loadDefaultDictionary().count
    }

    static func loadDictionary(from url: URL) -> [String: String] {
        guard let compressed = try? Data(contentsOf: url),
              let raw = try? (compressed as NSData).decompressed(using: .zlib) as Data,
              let text = String(data: raw, encoding: .utf8) else {
            return [:]
        }
        var dict: [String: String] = [:]
        dict.reserveCapacity(130_000)
        text.enumerateLines { line, _ in
            guard let tabIdx = line.firstIndex(of: "\t") else { return }
            let word = String(line[..<tabIdx])
            let phones = String(line[line.index(after: tabIdx)...])
            if !word.isEmpty && !phones.isEmpty {
                dict[word] = phones
            }
        }
        return dict
    }

    private static func loadDefaultDictionary() -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        if let existing = cachedDict {
            return existing
        }
        let url = testDictionaryURL ?? Bundle.main.url(forResource: "cmudict_en", withExtension: "zlib")
        let loaded: [String: String]
        if let url {
            loaded = loadDictionary(from: url)
        } else {
            loaded = [:]
        }
        cachedDict = loaded
        return loaded
    }

    private static let commonOverrides: [String: String] = [
        "yes": "예스", "yeah": "예", "yep": "옙", "no": "노", "nope": "놉",
        "please": "플리즈", "thanks": "땡스", "thank": "땡크", "you": "유",
        "sorry": "쏘리", "excuse": "익스큐즈", "me": "미", "okay": "오케이", "ok": "오케이",
        "sure": "슈어", "fine": "파인", "good": "굿", "great": "그레잇", "cool": "쿨",
        "just": "저스트", "the": "더", "a": "어", "an": "언", "and": "앤드", "or": "오어",
        "for": "포", "here": "히어", "there": "데어", "to": "투", "go": "고",
        "bag": "백", "receipt": "리싯", "card": "카드", "cash": "캐시",
        "hot": "핫", "iced": "아이스드", "ice": "아이스", "cold": "콜드", "warm": "웜",
        "water": "워터", "coffee": "커피", "tea": "티", "latte": "라떼",
        "milk": "밀크", "sugar": "슈거", "size": "사이즈",
        "small": "스몰", "medium": "미디엄", "large": "라지",
        "both": "보스", "either": "이더", "neither": "니더",
        "would": "우드", "could": "쿠드", "should": "슈드", "will": "윌",
        "be": "비", "is": "이즈", "are": "아", "was": "워즈", "am": "앰",
        "it": "잇", "it's": "이츠", "that": "댓", "that's": "댓츠", "this": "디스",
        "i": "아이", "i'm": "아임", "i'll": "아일", "i'd": "아이드", "i've": "아이브",
        "you're": "유어", "we're": "위어", "there's": "데어즈", "let's": "렛츠",
        "don't": "돈트", "can't": "캔트", "won't": "원트", "didn't": "디든트",
        "take": "테이크", "have": "해브", "want": "원트", "need": "니드", "like": "라이크",
        "get": "겟", "can": "캔", "with": "위드", "without": "위다웃", "only": "온리",
        "one": "원", "two": "투", "three": "쓰리", "four": "포", "five": "파이브",
        "check": "체크", "bill": "빌", "menu": "메뉴", "wifi": "와이파이",
        "right": "라잇", "left": "레프트", "straight": "스트레잇",
        "here's": "히어즈", "what's": "왓츠", "where's": "웨어즈",
        "all": "올", "set": "셋", "of": "오브", "in": "인", "on": "온", "at": "앳",
        "my": "마이", "your": "유어", "not": "낫", "very": "베리", "much": "머치",
        "maybe": "메이비", "later": "레이터", "now": "나우", "today": "투데이",
        "help": "헬프", "welcome": "웰컴", "problem": "프라블럼", "worries": "워리즈",
    ]

    static func toHangul(_ text: String) -> String {
        let normalized = text
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return "" }

        let dict = loadDefaultDictionary()
        var out = ""
        var wordBuf = ""

        func flushWord() {
            guard !wordBuf.isEmpty else { return }
            out += convertWord(wordBuf, dict: dict)
            wordBuf = ""
        }

        for ch in normalized {
            if ch.isASCII && (ch.isLetter || ch == "'") {
                wordBuf.append(ch)
            } else {
                flushWord()
                if ch == " " || ch == "\t" || ch == "\n" {
                    if !out.isEmpty && out.last != " " {
                        out.append(" ")
                    }
                } else if ch == "," || ch == "." || ch == "?" || ch == "!" || ch == "-" || ch.isNumber {
                    out.append(ch)
                }
            }
        }
        flushWord()
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func convertWord(_ rawWord: String, dict: [String: String]) -> String {
        let trimmed = rawWord.trimmingCharacters(in: CharacterSet(charactersIn: "'"))
        guard !trimmed.isEmpty else { return "" }
        let lower = trimmed.lowercased()

        if let ov = commonOverrides[lower] {
            return ov
        }
        if let phones = dict[lower] {
            return arpabetToHangul(phones)
        }
        // Try possessive / plural / common suffixes if base word is in CMUdict.
        if lower.hasSuffix("'s") {
            let base = String(lower.dropLast(2))
            if let ov = commonOverrides[base] { return ov + "즈" }
            if let phones = dict[base] { return arpabetToHangul(phones + " Z") }
        }
        if lower.hasSuffix("s"), lower.count > 3 {
            let base = String(lower.dropLast())
            if let phones = dict[base] { return arpabetToHangul(phones + " Z") }
        }
        if lower.hasSuffix("ed"), lower.count > 4 {
            let base = String(lower.dropLast(2))
            if let phones = dict[base] { return arpabetToHangul(phones + " D") }
        }
        if lower.hasSuffix("ing"), lower.count > 5 {
            let base = String(lower.dropLast(3))
            if let phones = dict[base] { return arpabetToHangul(phones + " IH NG") }
        }
        return fallbackWordToHangul(lower)
    }

    // Hangul Jamo tables (Unicode composition: 0xAC00 + (cho * 21 + jung) * 28 + jong)
    // cho: 0 ㄱ, 1 ㄲ, 2 ㄴ, 3 ㄷ, 4 ㄸ, 5 ㄹ, 6 ㅁ, 7 ㅂ, 8 ㅃ, 9 ㅅ, 10 ㅆ, 11 ㅇ, 12 ㅈ, 13 ㅉ, 14 ㅊ, 15 ㅋ, 16 ㅌ, 17 ㅍ, 18 ㅎ
    // jung: 0 ㅏ, 1 ㅐ, 2 ㅑ, 3 ㅒ, 4 ㅓ, 5 ㅔ, 6 ㅕ, 7 ㅖ, 8 ㅗ, 9 ㅘ, 10 ㅙ, 11 ㅚ, 12 ㅛ, 13 ㅜ, 14 ㅝ, 15 ㅞ, 16 ㅟ, 17 ㅠ, 18 ㅡ, 19 ㅢ, 20 ㅣ
    // jong: 0 none, 1 ㄱ, 4 ㄴ, 8 ㄹ, 16 ㅁ, 17 ㅂ, 19 ㅅ, 21 ㅇ
    private static func compose(cho: UInt32, jung: UInt32, jong: UInt32 = 0) -> Character {
        let code = 0xAC00 + (cho * 21 + jung) * 28 + jong
        return Character(UnicodeScalar(code)!)
    }

    private static let onsetCho: [String: UInt32] = [
        "P": 17, "B": 7, "T": 16, "D": 3, "K": 15, "G": 0,
        "CH": 14, "JH": 12, "F": 17, "V": 7, "TH": 10, "DH": 3,
        "S": 9, "Z": 12, "SH": 9, "ZH": 12, "HH": 18,
        "M": 6, "N": 2, "NG": 11, "L": 5, "R": 5, "W": 11, "Y": 11,
    ]

    private static let vowelSet: Set<String> = [
        "AA", "AE", "AH", "AO", "AW", "AY", "EH", "ER", "EY", "IH", "IY", "OW", "OY", "UH", "UW",
    ]

    private static func vowelJungs(_ v: String) -> [UInt32] {
        switch v {
        case "AA": return [0]       // ㅏ
        case "AE": return [1]       // ㅐ
        case "AH": return [4]       // ㅓ
        case "AO": return [8]       // ㅗ
        case "AW": return [0, 13]   // ㅏ우
        case "AY": return [0, 20]   // ㅏ이
        case "EH": return [5]       // ㅔ
        case "ER": return [4]       // ㅓ
        case "EY": return [5, 20]   // ㅔ이
        case "IH": return [20]      // ㅣ
        case "IY": return [20]      // ㅣ
        case "OW": return [8]       // ㅗ
        case "OY": return [8, 20]   // ㅗ이
        case "UH": return [13]      // ㅜ
        case "UW": return [13]      // ㅜ
        default:   return [18]      // ㅡ
        }
    }

    private static func codaBatchim(_ c: String) -> UInt32? {
        switch c {
        case "M":  return 16 // ㅁ
        case "N":  return 4  // ㄴ
        case "NG": return 21 // ㅇ
        case "L":  return 8  // ㄹ
        case "K", "G": return 1 // ㄱ
        case "P", "B": return 17 // ㅂ
        case "T":  return 19 // ㅅ
        default:   return nil
        }
    }

    private static func epentheticVowel(_ c: String) -> UInt32 {
        switch c {
        case "CH", "JH", "SH", "ZH": return 20 // ㅣ (치/지/시/지)
        default: return 18 // ㅡ (스/즈/프/브/트/드/크/그/르)
        }
    }

    private static func attachBatchim(_ s: inout String, jong: UInt32) -> Bool {
        guard let last = s.unicodeScalars.last else { return false }
        let code = last.value
        guard code >= 0xAC00 && code <= 0xD7A3 else { return false }
        guard (code - 0xAC00) % 28 == 0 else { return false }
        guard let combined = UnicodeScalar(code + jong) else { return false }
        s.removeLast()
        s.unicodeScalars.append(combined)
        return true
    }

    static func arpabetToHangul(_ arpabet: String) -> String {
        let phones = arpabet
            .uppercased()
            .split(separator: " ")
            .map { $0.filter { $0.isLetter } }
            .filter { !$0.isEmpty }
        guard !phones.isEmpty else { return "" }

        var out = ""
        var i = 0

        while i < phones.count {
            let p = phones[i]

            // Vowel (no onset consonant -> ㅇ)
            if vowelSet.contains(p) {
                let jungs = vowelJungs(p)
                out.append(compose(cho: 11, jung: jungs[0]))
                for extra in jungs.dropFirst() {
                    out.append(compose(cho: 11, jung: extra))
                }
                i += 1
                // Swallow trailing R after vowel cleanly into natural Korean ending
                if i < phones.count && phones[i] == "R" {
                    let nextIsVowel = (i + 1 < phones.count && vowelSet.contains(phones[i + 1]))
                    if !nextIsVowel {
                        if p == "IY" || p == "EH" || p == "UH" || p == "AO" {
                            out.append("어")
                        }
                        i += 1
                    }
                }
                continue
            }

            // Consonant followed by vowel -> compose CV syllable(s)
            if i + 1 < phones.count && vowelSet.contains(phones[i + 1]) {
                let v = phones[i + 1]
                let cho = onsetCho[p] ?? 11

                // Swallow post-vocalic R helper (shared across glide and plain CV paths)
                func consumeTrailingR(after vowel: String) {
                    if i < phones.count && phones[i] == "R" {
                        let nextIsVowel = (i + 1 < phones.count && vowelSet.contains(phones[i + 1]))
                        if !nextIsVowel {
                            if vowel == "IY" || vowel == "EH" || vowel == "UH" || vowel == "AO" {
                                out.append("어")
                            }
                            i += 1
                        }
                    }
                }

                // W + vowel glide
                if p == "W" {
                    switch v {
                    case "AA": out.append("와")
                    case "AE", "EH": out.append("웨")
                    case "AH", "AO", "ER": out.append("워")
                    case "AW": out.append("와우")
                    case "AY": out.append("와이")
                    case "EY": out.append("웨이")
                    case "IH", "IY": out.append("위")
                    case "OW": out.append("워")
                    case "OY": out.append("워이")
                    case "UH", "UW": out.append("우")
                    default: out.append("우")
                    }
                    i += 2
                    consumeTrailingR(after: v)
                    continue
                }

                // Y + vowel glide
                if p == "Y" {
                    switch v {
                    case "AA": out.append("야")
                    case "AE", "EH": out.append("예")
                    case "AH", "ER": out.append("여")
                    case "AO", "OW": out.append("요")
                    case "AW": out.append("야우")
                    case "AY": out.append("야이")
                    case "EY": out.append("예이")
                    case "IH", "IY": out.append("이")
                    case "OY": out.append("요이")
                    case "UH", "UW": out.append("유")
                    default: out.append("유")
                    }
                    i += 2
                    consumeTrailingR(after: v)
                    continue
                }

                // SH + vowel glide
                if p == "SH" {
                    switch v {
                    case "AA": out.append("샤")
                    case "AE", "EH": out.append("셰")
                    case "AH", "ER": out.append("셔")
                    case "AO", "OW": out.append("쇼")
                    case "AW": out.append("샤우")
                    case "AY": out.append("샤이")
                    case "EY": out.append("셰이")
                    case "IH": out.append("쉬")
                    case "IY": out.append("시")
                    case "OY": out.append("쇼이")
                    case "UH", "UW": out.append("슈")
                    default: out.append("쉬")
                    }
                    i += 2
                    consumeTrailingR(after: v)
                    continue
                }

                let jungs = vowelJungs(v)
                out.append(compose(cho: cho, jung: jungs[0]))
                for extra in jungs.dropFirst() {
                    out.append(compose(cho: 11, jung: extra))
                }
                i += 2
                consumeTrailingR(after: v)
                continue
            }

            // Coda or consonant in cluster
            let isLast = (i + 1 == phones.count)
            let prevIsVowel = (i > 0 && vowelSet.contains(phones[i - 1]))
            let nextPhone = i + 1 < phones.count ? phones[i + 1] : nil
            if p == "M" || p == "N" || p == "NG" || p == "L" {
                if let jong = codaBatchim(p), attachBatchim(&out, jong: jong) {
                    i += 1
                    continue
                }
                out.append(compose(cho: onsetCho[p] ?? 11, jung: 18))
                i += 1
                continue
            }

            // Attach K before S (accept, extra) and P before T (accept) as batchim after a vowel.
            if prevIsVowel, (p == "K" && nextPhone == "S") || (p == "P" && nextPhone == "T") {
                if let jong = codaBatchim(p), attachBatchim(&out, jong: jong) {
                    i += 1
                    continue
                }
            }

            // Word-final stops attach as batchim only when preceded by a vowel
            // (so hot->핫, get->겟, bag->백, while best->베스트, left->레프트, accept->액셉트).
            if isLast && prevIsVowel, let jong = codaBatchim(p), (p == "P" || p == "B" || p == "K" || p == "G" || p == "T") {
                if attachBatchim(&out, jong: jong) {
                    i += 1
                    continue
                }
            }

            if p == "R" && !isLast && phones[i + 1] != "R" {
                out.append("르")
                i += 1
                continue
            }
            if p == "R" && isLast {
                i += 1
                continue
            }

            let cho = onsetCho[p] ?? 11
            out.append(compose(cho: cho, jung: epentheticVowel(p)))
            i += 1
        }

        return out
    }

    /// Simple grapheme-to-Hangul fallback for out-of-vocabulary proper nouns/words.
    private static func fallbackWordToHangul(_ word: String) -> String {
        let chars = Array(word.lowercased())
        var phones: [String] = []
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            let next = i + 1 < chars.count ? chars[i + 1] : nil
            if ch == "s" && next == "h" { phones.append("SH"); i += 2; continue }
            if ch == "c" && next == "h" { phones.append("CH"); i += 2; continue }
            if ch == "t" && next == "h" { phones.append("TH"); i += 2; continue }
            if ch == "p" && next == "h" { phones.append("F"); i += 2; continue }
            if ch == "n" && next == "g" { phones.append("NG"); i += 2; continue }
            if ch == "c" && next == "k" { phones.append("K"); i += 2; continue }
            if ch == "e" && next == "e" { phones.append("IY"); i += 2; continue }
            if ch == "o" && next == "o" { phones.append("UW"); i += 2; continue }
            if ch == "q" && next == "u" { phones.append("K"); phones.append("W"); i += 2; continue }
            switch ch {
            case "a": phones.append("AA")
            case "e": phones.append("EH")
            case "i": phones.append("IY")
            case "o": phones.append("OW")
            case "u": phones.append("UW")
            case "y": phones.append("IY")
            case "b": phones.append("B")
            case "c": phones.append((next == "e" || next == "i" || next == "y") ? "S" : "K")
            case "d": phones.append("D")
            case "f": phones.append("F")
            case "g": phones.append("G")
            case "h": phones.append("HH")
            case "j": phones.append("JH")
            case "k": phones.append("K")
            case "l": phones.append("L")
            case "m": phones.append("M")
            case "n": phones.append("N")
            case "p": phones.append("P")
            case "q": phones.append("K")
            case "r": phones.append("R")
            case "s": phones.append("S")
            case "t": phones.append("T")
            case "v": phones.append("V")
            case "w": phones.append("W")
            case "x": phones.append("K"); phones.append("S")
            case "z": phones.append("Z")
            default: break
            }
            i += 1
        }
        return arpabetToHangul(phones.joined(separator: " "))
    }
}
