import Foundation

enum LiveClauseCommitter {
    static let liveTerminalPunctSet: Set<Character> = [
        ".", "?", "!", "。", "？", "！"
    ]

    static let liveSoftPunctSet: Set<Character> = [
        ",", ";", "、", "，"
    ]

    static let livePunctuationSet: Set<Character> =
        liveTerminalPunctSet.union(liveSoftPunctSet)

    static let liveInterimStopwords: Set<String> = [
        "the", "a", "an", "to", "of", "in", "on", "at", "and", "or", "but", "so",
        "is", "are", "was", "were", "it", "i", "we", "you", "they", "he", "she",
        "that", "this", "not", "for", "with"
    ]

    static let liveEnglishBoundaryWords: Set<String> = [
        "because", "although", "though", "unless", "until", "however", "whereas",
        "while", "when", "whenever", "where", "wherever", "which", "since",
        "but", "so", "yet", "if"
    ]

    static let koBoundarySuffixes: [String] = [
        "거든요", "잖아요", "요", "다", "까", "죠", "네요", "군요",
        "는데", "은데", "ㄴ데", "지만", "니까", "면서", "해서", "거든"
    ]

    static let jaClauseEndings2: Set<String> = [
        "ます", "です", "した", "せん", "ない", "から", "けど", "ので", "のに", "って", "ても", "れば"
    ]
    static let jaTeLinkers: Set<String> = ["て", "で"]
    static let jaContinuationNext: Set<String> = [
        "ら", "す", "る", "い", "っ", "ん", "れ", "し", "き", "ま", "な", "の", "て", "で", "た", "だ"
    ]

    static let zhCutBefore: Set<String> = [
        "但", "而", "并", "和", "与", "或", "因", "所", "如", "当", "在", "把", "被"
    ]
    static let zhCutAfter: Set<String> = ["了", "吗", "呢", "吧"]

    struct LiveCommitTuning: Sendable {
        let guardWords: Int
        let guardCJKChars: Int
        let terminalPunctMinIndex: Int
        let softPunctMinIndex: Int
        let boundaryMinUnits: Int
        let boundaryScanStart: Int
        let fallbackMinUnits: Int
        let cjkTerminalPunctMinIndex: Int
        let cjkSoftPunctMinIndex: Int
        let cjkBoundaryMinUnits: Int
        let cjkScanStart: Int
        let cjkFallbackMinUnits: Int
        let pauseCommitMs: Int

        static func forProfile(_ profile: StreamProfile) -> LiveCommitTuning {
            switch profile {
            case .media:
                return LiveCommitTuning(
                    guardWords: 1,
                    guardCJKChars: 2,
                    terminalPunctMinIndex: 1,
                    softPunctMinIndex: 3,
                    boundaryMinUnits: 7,
                    boundaryScanStart: 4,
                    fallbackMinUnits: 11,
                    cjkTerminalPunctMinIndex: 3,
                    cjkSoftPunctMinIndex: 6,
                    cjkBoundaryMinUnits: 12,
                    cjkScanStart: 8,
                    cjkFallbackMinUnits: 18,
                    pauseCommitMs: 650
                )
            case .conversation:
                return LiveCommitTuning(
                    guardWords: 2,
                    guardCJKChars: 3,
                    terminalPunctMinIndex: 1,
                    softPunctMinIndex: 5,
                    boundaryMinUnits: 10,
                    boundaryScanStart: 6,
                    fallbackMinUnits: 16,
                    cjkTerminalPunctMinIndex: 3,
                    cjkSoftPunctMinIndex: 9,
                    cjkBoundaryMinUnits: 16,
                    cjkScanStart: 10,
                    cjkFallbackMinUnits: 24,
                    pauseCommitMs: 800
                )
            case .lecture:
                return LiveCommitTuning(
                    guardWords: 2,
                    guardCJKChars: 3,
                    terminalPunctMinIndex: 1,
                    softPunctMinIndex: 7,
                    boundaryMinUnits: 14,
                    boundaryScanStart: 8,
                    fallbackMinUnits: 22,
                    cjkTerminalPunctMinIndex: 3,
                    cjkSoftPunctMinIndex: 12,
                    cjkBoundaryMinUnits: 20,
                    cjkScanStart: 14,
                    cjkFallbackMinUnits: 32,
                    pauseCommitMs: 1100
                )
            }
        }
    }

    static let liveInterimDebounceNs: UInt64 = 200_000_000
    static let liveKeepWarmNs: UInt64 = 25_000_000_000
    static let liveCJKInterimMinChars = 3  // 1-2 char CJK tails translate to noise
    static let liveCacheMaxEntries = 16

    static func shouldTranslateInterim(_ text: String, lang: String, isCJKNoSpace: Bool) -> Bool {
        guard Self.hasTranslatableContent(text) else { return false }
        if isCJKNoSpace {
            return text.count >= Self.liveCJKInterimMinChars
        }
        let words = text.split(whereSeparator: \.isWhitespace)
        if words.count >= 2 { return true }
        guard let first = words.first else { return false }
        let lower = first.trimmingCharacters(in: .punctuationCharacters).lowercased()
        if lang.lowercased().hasPrefix("ko") {
            return lower.count >= 2
        }
        return first.count >= 3 && !liveInterimStopwords.contains(lower)
    }

    static func isCJKNoSpaceLanguage(_ lang: String) -> Bool {
        let lower = lang.lowercased()
        return lower.hasPrefix("ja") || lower.hasPrefix("zh")
    }

    static func splitLiveUnits(_ text: String, isCJKNoSpace: Bool) -> [String] {
        if isCJKNoSpace {
            return Array(text).map(String.init)
        }
        return text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    static func joinLiveUnits(_ units: [String], isCJKNoSpace: Bool) -> String {
        units.joined(separator: isCJKNoSpace ? "" : " ")
    }

    static func liveCacheKey(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Normalize trailing period only (preserve '?' and '!' which change meaning).
        while s.hasSuffix(".") || s.hasSuffix("。") {
            s.removeLast()
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s
    }

    static func normalizeAnchorUnit(_ unit: String) -> String {
        unit.trimmingCharacters(in: .punctuationCharacters).lowercased()
    }

    static func isPunctuationOnlyUnit(_ unit: String) -> Bool {
        let stripped = unit.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return true }
        return stripped.allSatisfy { livePunctuationSet.contains($0) }
    }

    static func hasTranslatableContent(_ text: String) -> Bool {
        text.contains { $0.isLetter || $0.isNumber }
    }

    static func resolveCommittedStartIndex(
        units: [String],
        committedCount: Int,
        anchor: [String],
        isCJKNoSpace: Bool
    ) -> Int {
        guard committedCount > 0, !units.isEmpty else { return 0 }
        guard !anchor.isEmpty else { return min(committedCount, units.count) }

        let normUnits = units.map(normalizeAnchorUnit)
        let normAnchor = anchor.filter { !$0.isEmpty }
        guard !normAnchor.isEmpty else { return min(committedCount, units.count) }

        let candidateSpecs: [(len: Int, radius: Int, allowSingle: Bool)] = isCJKNoSpace
            ? [(4, 8, false), (3, 8, false), (2, 8, false)]
            : [(3, 6, false), (2, 6, false), (1, 3, true)]

        for spec in candidateSpecs {
            guard normAnchor.count >= spec.len else { continue }
            let suffix = Array(normAnchor.suffix(spec.len))
            if spec.len == 1 {
                guard spec.allowSingle,
                      let last = suffix.first,
                      last.count >= 4,
                      !liveInterimStopwords.contains(last) else {
                    continue
                }
            }

            let winStart = max(spec.len, committedCount - spec.radius)
            let winEnd = min(normUnits.count, committedCount + spec.radius)
            guard winStart <= winEnd else { continue }

            var bestEnd: Int? = nil
            var bestDist = Int.max
            for endIdx in winStart...winEnd {
                let startIdx = endIdx - spec.len
                if startIdx >= 0 && Array(normUnits[startIdx..<endIdx]) == suffix {
                    let dist = abs(endIdx - committedCount)
                    if dist < bestDist {
                        bestDist = dist
                        bestEnd = endIdx
                    }
                }
            }
            if let bestEnd {
                return bestEnd
            }
        }

        return min(committedCount, units.count)
    }

}
