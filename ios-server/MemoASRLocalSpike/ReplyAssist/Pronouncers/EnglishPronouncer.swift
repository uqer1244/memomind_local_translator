import Foundation
import Compression

enum EnglishPronouncer {
    private static let lock = NSLock()
    private static var cachedDict: [String: String]? = nil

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
        let url = Bundle.main.url(forResource: "cmudict_en", withExtension: "zlib")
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
        HangulJamoUtils.compose(cho: cho, jung: jung, jong: jong)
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
        HangulJamoUtils.attachBatchim(&s, jong: jong)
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
