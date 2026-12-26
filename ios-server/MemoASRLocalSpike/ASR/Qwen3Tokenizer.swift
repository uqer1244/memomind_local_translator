import Foundation

enum Qwen3ASRTokens {
    static let audioStartTokenId: Int32 = 151669   // <|audio_start|>
    static let audioEndTokenId: Int32 = 151670     // <|audio_end|>
    static let imStartTokenId: Int32 = 151644      // <|im_start|>
    static let imEndTokenId: Int32 = 151645        // <|im_end|>
    static let asrTextTokenId: Int32 = 151704      // <asr_text>
    static let newlineTokenId: Int32 = 198         // \n
    static let systemTokenId: Int32 = 8948         // system
    static let userTokenId: Int32 = 872            // user
    static let assistantTokenId: Int32 = 77091     // assistant
}

enum Qwen3TokenizerError: LocalizedError {
    case invalidFormat(String)

    var errorDescription: String? {
        switch self {
        case .invalidFormat(let reason):
            return "토크나이저 형식 오류: \(reason)"
        }
    }
}

/// Lightweight GPT-2 byte-level BPE tokenizer for Qwen3-ASR (zero external dependencies).
final class Qwen3Tokenizer {
    private var idToToken: [Int: String] = [:]
    private var tokenToId: [String: Int] = [:]
    private var bpeMergeRanks: [String: Int] = [:]

    private static let byteToUnicode: [UInt8: Character] = {
        var mapping: [UInt8: Character] = [:]
        var n = 0
        let ranges: [ClosedRange<UInt8>] = [
            UInt8(ascii: "!")...UInt8(ascii: "~"),
            0xA1...0xAC,
            0xAE...0xFF,
        ]
        for range in ranges {
            for b in range {
                mapping[b] = Character(UnicodeScalar(b))
            }
        }
        for b: UInt8 in 0...255 {
            if mapping[b] == nil {
                mapping[b] = Character(UnicodeScalar(0x100 + n)!)
                n += 1
            }
        }
        return mapping
    }()

    private static let unicodeToByte: [Character: UInt8] = {
        var inverse: [Character: UInt8] = [:]
        for (byte, char) in byteToUnicode {
            inverse[char] = byte
        }
        return inverse
    }()

    func load(fromDirectory directory: URL) throws {
        let vocabURL = directory.appendingPathComponent("vocab.json")
        let data = try Data(contentsOf: vocabURL)
        guard let vocab = try JSONSerialization.jsonObject(with: data) as? [String: Int] else {
            throw Qwen3TokenizerError.invalidFormat("Expected {token: id} dictionary in vocab.json")
        }

        idToToken.removeAll(keepingCapacity: true)
        tokenToId.removeAll(keepingCapacity: true)
        bpeMergeRanks.removeAll(keepingCapacity: true)

        for (token, id) in vocab {
            idToToken[id] = token
            tokenToId[token] = id
        }

        let configURL = directory.appendingPathComponent("tokenizer_config.json")
        if FileManager.default.fileExists(atPath: configURL.path),
           let cfgData = try? Data(contentsOf: configURL),
           let config = try? JSONSerialization.jsonObject(with: cfgData) as? [String: Any],
           let addedDecoder = config["added_tokens_decoder"] as? [String: [String: Any]] {
            for (idString, tokenInfo) in addedDecoder {
                guard let id = Int(idString),
                      let content = tokenInfo["content"] as? String else { continue }
                idToToken[id] = content
                tokenToId[content] = id
            }
        }

        let mergesURL = directory.appendingPathComponent("merges.txt")
        if FileManager.default.fileExists(atPath: mergesURL.path),
           let content = try? String(contentsOf: mergesURL, encoding: .utf8) {
            let lines = content.components(separatedBy: .newlines)
            var rank = 0
            for line in lines {
                if line.isEmpty || line.hasPrefix("#") { continue }
                let parts = line.components(separatedBy: " ")
                guard parts.count == 2 else { continue }
                bpeMergeRanks["\(parts[0]) \(parts[1])"] = rank
                rank += 1
            }
        }
    }

    func encode(_ text: String) -> [Int] {
        guard !text.isEmpty else { return [] }
        if let specialId = tokenToId[text] {
            return [specialId]
        }

        // Convert UTF-8 bytes to GPT-2 byte-unicode symbols.
        var symbols: [String] = []
        symbols.reserveCapacity(text.utf8.count)
        for byte in text.utf8 {
            if let ch = Self.byteToUnicode[byte] {
                symbols.append(String(ch))
            }
        }

        // Greedy BPE merges for short prompt hints (e.g. "language Korean").
        if !bpeMergeRanks.isEmpty {
            while symbols.count >= 2 {
                var bestRank = Int.max
                var bestIndex = -1
                for i in 0..<(symbols.count - 1) {
                    let pairKey = "\(symbols[i]) \(symbols[i + 1])"
                    if let rank = bpeMergeRanks[pairKey], rank < bestRank {
                        bestRank = rank
                        bestIndex = i
                    }
                }
                guard bestIndex >= 0 else { break }
                let merged = symbols[bestIndex] + symbols[bestIndex + 1]
                symbols.replaceSubrange(bestIndex...(bestIndex + 1), with: [merged])
            }
        }

        var ids: [Int] = []
        ids.reserveCapacity(symbols.count)
        for sym in symbols {
            if let id = tokenToId[sym] {
                ids.append(id)
            }
        }
        return ids
    }

    func decode(tokens: [Int]) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(tokens.count * 4)

        for tokenId in tokens {
            guard let token = idToToken[tokenId] else { continue }
            if token.hasPrefix("<|") && token.hasSuffix("|>") {
                continue
            }
            if token.hasPrefix("<") && token.hasSuffix(">") && !token.contains("|") {
                bytes.append(contentsOf: token.utf8)
                continue
            }
            for ch in token {
                if let b = Self.unicodeToByte[ch] {
                    bytes.append(b)
                } else {
                    bytes.append(contentsOf: String(ch).utf8)
                }
            }
        }

        return String(decoding: bytes, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
