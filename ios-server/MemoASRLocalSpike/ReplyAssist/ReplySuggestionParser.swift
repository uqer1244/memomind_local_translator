import Foundation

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
        for ctrl in ["<turn|>", "<eos>"] {
            cleanedRaw = cleanedRaw.replacingOccurrences(of: ctrl, with: "")
        }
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

