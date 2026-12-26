import Foundation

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
    ) -> SuggestedReply? {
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
            return ok ? top.candidate : nil
        } else {
            let ok = top.score >= 0.48 && (candidates.count == 1 || gap >= 0.10 || top.score >= 0.72)
            return ok ? top.candidate : nil
        }
    }
}

