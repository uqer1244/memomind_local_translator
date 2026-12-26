import Foundation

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
                    if !HangulJamoUtils.attachBatchim(&result, jong: 4) {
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
                    if !HangulJamoUtils.attachBatchim(&out, jong: 19) {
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
                    if !HangulJamoUtils.attachBatchim(&out, jong: 4) {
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
}

