import Foundation

enum Plamo3TokenizerError: LocalizedError {
    case invalidFormat(String)

    var errorDescription: String? {
        switch self {
        case .invalidFormat(let reason):
            return "PLaMo 3 토크나이저 형식 오류: \(reason)"
        }
    }
}

/// Zero-dependency Swift port of `pfnet/plamo-3-translate-0.8b/tokenization_plamo.py`.
/// Uses a prefix trie + backward Viterbi DP over Unicode scalars matching Python exactly.
final class Plamo3Tokenizer: @unchecked Sendable {
    static let unkTokenId: Int32 = 0
    static let bosTokenId: Int32 = 1
    static let eosTokenId: Int32 = 2
    static let padTokenId: Int32 = 3
    static let tagTokenId: Int32 = 16

    static let stopTokenIds: Set<Int32> = [bosTokenId, eosTokenId, padTokenId, tagTokenId]

    private static let boundaryScalar: UInt32 = 0xEE00
    private static let boundaryString = "\u{EE00}"
    private static let boundaryTokenId: Int32 = 10_000_000
    private static let invalidScore: Int64 = -20_000_000
    private static let unknownScore: Int64 = -10_000_000
    private static let infinityScore: Int64 = 1 << 60

    private let tokens: [String]
    private let byteTokenIds: [Int32]
    // Compact prefix trie node arrays.
    private let children: [[UInt32: Int32]]
    private let nodeToken: [Int32]
    private let nodeScore: [Int64]

    private let spTokenRegex: NSRegularExpression
    private let breakRegex: NSRegularExpression

    private init(
        tokens: [String],
        byteTokenIds: [Int32],
        children: [[UInt32: Int32]],
        nodeToken: [Int32],
        nodeScore: [Int64]
    ) {
        self.tokens = tokens
        self.byteTokenIds = byteTokenIds
        self.children = children
        self.nodeToken = nodeToken
        self.nodeScore = nodeScore
        self.spTokenRegex = try! NSRegularExpression(pattern: "(<\\|plamo:[^|\\s]{0,64}\\|>)")
        self.breakRegex = try! NSRegularExpression(pattern: "((.)\\2{3,}| {2,})")
    }

    static func load(from jsonlURL: URL) throws -> Plamo3Tokenizer {
        var result: Plamo3Tokenizer?
        var loadError: Error?

        autoreleasepool {
            do {
                let raw = try String(contentsOf: jsonlURL, encoding: .utf8)
                var tokens: [String] = []
                tokens.reserveCapacity(110_000)

                var byteTokenIds = Array(repeating: unkTokenId, count: 256)
                var children: [[UInt32: Int32]] = [[:]]
                var nodeToken: [Int32] = [-1]
                var nodeScore: [Int64] = [invalidScore]
                children.reserveCapacity(160_000)
                nodeToken.reserveCapacity(160_000)
                nodeScore.reserveCapacity(160_000)

                func insert(piece: String, tokenId: Int32, scoreInt: Int64) {
                    var node = 0
                    for scalar in piece.unicodeScalars {
                        let cp = scalar.value
                        if let next = children[node][cp] {
                            node = Int(next)
                        } else {
                            let newIdx = Int32(children.count)
                            children[node][cp] = newIdx
                            children.append([:])
                            nodeToken.append(-1)
                            nodeScore.append(invalidScore)
                            node = Int(newIdx)
                        }
                    }
                    nodeToken[node] = tokenId
                    nodeScore[node] = scoreInt
                }

                var tokenId: Int32 = 0
                raw.enumerateLines { line, _ in
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty,
                          let data = trimmed.data(using: .utf8),
                          let arr = try? JSONSerialization.jsonObject(with: data) as? [Any],
                          arr.count >= 2,
                          let piece = arr[0] as? String,
                          let scoreNum = arr[1] as? NSNumber else {
                        return
                    }
                    let typeStr = arr.count >= 3 ? (arr[2] as? String ?? "") : ""
                    tokens.append(piece)

                    if typeStr == "BYTE" {
                        if let byteVal = parseByteToken(piece) {
                            byteTokenIds[Int(byteVal)] = tokenId
                        }
                    } else {
                        let scoreInt = Int64((scoreNum.doubleValue * 10000.0).rounded())
                        insert(piece: piece, tokenId: tokenId, scoreInt: scoreInt)
                    }
                    tokenId += 1
                }

                guard !tokens.isEmpty else {
                    throw Plamo3TokenizerError.invalidFormat("tokenizer.jsonl is empty")
                }

                insert(piece: boundaryString, tokenId: boundaryTokenId, scoreInt: 0)

                result = Plamo3Tokenizer(
                    tokens: tokens,
                    byteTokenIds: byteTokenIds,
                    children: children,
                    nodeToken: nodeToken,
                    nodeScore: nodeScore
                )
            } catch {
                loadError = error
            }
        }

        if let loadError {
            throw loadError
        }
        guard let result else {
            throw Plamo3TokenizerError.invalidFormat("Tokenizer initialization returned nil")
        }
        return result
    }

    func encode(_ input: String) -> [Int32] {
        guard !input.isEmpty else { return [] }

        var text = insertBoundaries(input, regex: spTokenRegex)
        text = insertBoundaries(text, regex: breakRegex)

        let scalars = text.unicodeScalars.map(\.value)
        let n = scalars.count
        guard n > 0 else { return [] }

        var scores = Array(repeating: Self.infinityScore, count: n + 1)
        scores[n] = 0
        var bestLen = Array(repeating: 1, count: n + 1)
        var bestTok = Array(repeating: Int32(-1), count: n + 1)

        var matches: [(length: Int, tokenId: Int32, score: Int64)] = []
        matches.reserveCapacity(32)

        for i in stride(from: n - 1, through: 0, by: -1) {
            matches.removeAll(keepingCapacity: true)
            var node = 0
            var j = i
            while j < n {
                guard let next = children[node][scalars[j]] else { break }
                node = Int(next)
                j += 1
                let sc = nodeScore[node]
                if sc > Self.invalidScore {
                    matches.append((length: j - i, tokenId: nodeToken[node], score: sc))
                }
            }

            // Iterate longest -> shortest so strict `<` picks longest piece on ties.
            for idx in stride(from: matches.count - 1, through: 0, by: -1) {
                let m = matches[idx]
                let cand = scores[i + m.length] - m.score
                if cand < scores[i] {
                    scores[i] = cand
                    bestLen[i] = m.length
                    bestTok[i] = m.tokenId
                }
            }

            // Single-scalar UTF-8 byte fallback.
            let candFallback = scores[i + 1] - Self.unknownScore
            if candFallback < scores[i] {
                scores[i] = candFallback
                bestLen[i] = 1
                bestTok[i] = -1
            }
        }

        var output: [Int32] = []
        output.reserveCapacity(n)
        var pos = 0
        while pos < n {
            let tid = bestTok[pos]
            if tid >= 0 {
                if tid != Self.boundaryTokenId {
                    output.append(tid)
                }
            } else {
                if let scalar = UnicodeScalar(scalars[pos]) {
                    for b in String(scalar).utf8 {
                        output.append(byteTokenIds[Int(b)])
                    }
                }
            }
            pos += bestLen[pos]
        }
        return output
    }

    func buildTranslationPromptTokens(
        text: String,
        sourceCode: String?,
        targetCode: String
    ) -> [Int32] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let dst = Self.normalizeLanguageCode(targetCode) ?? "ko"
        let src = Self.normalizeLanguageCode(sourceCode)

        var prompt = "<|plamo:bos|><|plamo:tag|>dataset<|plamo:msg|>translation<|plamo:tag|>input"
        if let src {
            prompt += "<|plamo:key|>lang<|plamo:val|>\(src)"
        }
        prompt += "<|plamo:msg|>\(trimmed)<|plamo:tag|>output<|plamo:key|>lang<|plamo:val|>\(dst)<|plamo:msg|>"
        return encode(prompt)
    }

    func decode(_ tokenIds: [Int32]) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(tokenIds.count * 3)

        for tid in tokenIds {
            if Self.stopTokenIds.contains(tid) {
                continue
            }
            let idx = Int(tid)
            guard idx >= 0, idx < tokens.count else { continue }
            let tok = tokens[idx]
            if tok.hasPrefix("<|plamo:") && tok.hasSuffix("|>") {
                continue
            }
            if let b = Self.parseByteToken(tok) {
                bytes.append(b)
            } else {
                bytes.append(contentsOf: tok.utf8)
            }
        }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func insertBoundaries(_ input: String, regex: NSRegularExpression) -> String {
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.stringByReplacingMatches(
            in: input,
            options: [],
            range: range,
            withTemplate: Self.boundaryString + "$1" + Self.boundaryString
        )
    }

    static func normalizeLanguageCode(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let lower = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
        if lower.isEmpty || lower == "auto" || lower == "off" || lower == "none" {
            return nil
        }
        switch lower {
        case "ko", "ko-kr", "korean": return "ko"
        case "en", "en-us", "en-gb", "english": return "en"
        case "ja", "ja-jp", "japanese": return "ja"
        case "zh", "zh-cn", "zh-hans", "zh-hans-cn", "chinese": return "zh-hans"
        case "zh-tw", "zh-hk", "zh-hant", "zh-hant-tw": return "zh-hant"
        case "es", "es-es", "spanish": return "es"
        case "fr", "fr-fr", "french": return "fr"
        case "de", "de-de", "german": return "de"
        case "it", "it-it", "italian": return "it"
        case "pt", "pt-br", "pt-pt", "portuguese": return "pt"
        case "ru", "ru-ru", "russian": return "ru"
        case "ar", "ar-sa", "arabic": return "ar"
        case "hi", "hi-in", "hindi": return "hi"
        case "vi", "vi-vn", "vietnamese": return "vi"
        case "th", "th-th", "thai": return "th"
        case "id", "id-id", "indonesian": return "id"
        case "nl", "nl-nl", "dutch": return "nl"
        case "pl", "pl-pl", "polish": return "pl"
        case "he", "he-il", "hebrew": return "he"
        default:
            // PLaMo 3 expects lowercase language code without region subtags.
            return lower.split(separator: "-").first.map(String.init)
        }
    }

    private static func parseByteToken(_ token: String) -> UInt8? {
        let utf8 = token.utf8
        guard utf8.count == 6 else { return nil }
        let bytes = Array(utf8)
        guard bytes[0] == UInt8(ascii: "<"),
              bytes[1] == UInt8(ascii: "0"),
              bytes[2] == UInt8(ascii: "x"),
              bytes[5] == UInt8(ascii: ">"),
              let hi = hexNibble(bytes[3]),
              let lo = hexNibble(bytes[4]) else {
            return nil
        }
        return (hi << 4) | lo
    }

    private static func hexNibble(_ ascii: UInt8) -> UInt8? {
        switch ascii {
        case UInt8(ascii: "0")...UInt8(ascii: "9"):
            return ascii - UInt8(ascii: "0")
        case UInt8(ascii: "A")...UInt8(ascii: "F"):
            return ascii - UInt8(ascii: "A") + 10
        case UInt8(ascii: "a")...UInt8(ascii: "f"):
            return ascii - UInt8(ascii: "a") + 10
        default:
            return nil
        }
    }
}
