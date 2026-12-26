import Foundation
import CoreMLLLM
import Tokenizers

extension LocalLLMService {
    func suggestReplies(
        recentTurns: [ConversationTurn],
        replyLanguage: String,
        count: Int = 2,
        tone: String = "polite",
        appState: String,
        translateBatchToKorean: (@Sendable ([String], String) async -> [String]?)? = nil,
        onPartial: (@Sendable ([SuggestedReply]) -> Void)? = nil
    ) async throws -> ReplySuggestResult {
        guard let loaded = loadedModel, statefulRunner != nil else {
            throw LocalLLMError.modelNotLoaded(activeModel.displayName)
        }

        let trimmedTurns = recentTurns.filter {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            !$0.translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !trimmedTurns.isEmpty else {
            throw LocalLLMError.emptyPrompt
        }

        let clampedCount = min(3, max(1, count))
        let targetLangName = Self.resolvedLanguageName(replyLanguage)
        let toneDesc = tone.lowercased() == "casual" ? "natural casual" : "natural polite"

        func turnPrimaryText(_ turn: ConversationTurn) -> String {
            let src = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !src.isEmpty { return src }
            return turn.translated.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func normalizeTurnText(_ s: String) -> String {
            s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }

        let isJaPrompt = (targetLangName == "Japanese")
        let meLabel = isJaPrompt ? "自分" : "Me"
        let otherLabel = isJaPrompt ? "相手" : "Other"

        // Omit redundant Korean parentheticals to shave ~18-25 prefill tokens (~600ms).
        var historyLines: [String] = []
        for turn in trimmedTurns.suffix(4) {
            let roleLabel = turn.speaker == "me" ? meLabel : otherLabel
            let primary = turnPrimaryText(turn)
            if !primary.isEmpty {
                historyLines.append("\(roleLabel): \(primary)")
            }
        }

        let lastTurnText = trimmedTurns.last.map(turnPrimaryText) ?? ""
        let normalizedLastTurnText = normalizeTurnText(lastTurnText)
        let sessionKey = "\(targetLangName)|\(clampedCount)|\(toneDesc)"

        let start = CFAbsoluteTimeGetCurrent()

        var canResume = false
        var deltaTurns: [ConversationTurn] = []
        if replySessionKey == sessionKey,
           !replySessionTokenIds.isEmpty,
           replySessionTurns < 6,
           replySessionTokenIds.count < 700,
           (start - replySessionLastUsedAt) < 90.0,
           !replySessionLastOtherText.isEmpty,
           trimmedTurns.count >= 2,
           normalizedLastTurnText != replySessionLastOtherText,
           let matchIdx = trimmedTurns.dropLast().lastIndex(where: {
               normalizeTurnText(turnPrimaryText($0)) == replySessionLastOtherText
           }) {
            canResume = true
            deltaTurns = Array(trimmedTurns[(matchIdx + 1)...])
        }

        // Build Turn-1 real-life context prompt (native JA when replying in Japanese) and Turn-2+ delta.
        let deltaLines = deltaTurns.compactMap { turn -> String? in
            let roleLabel = turn.speaker == "me" ? meLabel : otherLabel
            let primary = turnPrimaryText(turn)
            return primary.isEmpty ? nil : "\(roleLabel): \(primary)"
        }
        let initialPromptText: String
        let deltaTurnText: String
        if isJaPrompt {
            let jaTone = tone.lowercased() == "casual" ? "カジュアルな口語" : "丁寧な口語"
            initialPromptText = """
            あなたは実生活の会話（店・カフェ・ホテル・電車など）で声に出して返事をする本人です。相手の最後の発言に対する自然で実用的な日本語の返答を\(clampedCount)つ、異なる選択肢（例：肯定と否定、別の選び方）で番号付き（1.〜\(clampedCount).）で書いてください。\(jaTone)・短め・日本語のセリフのみ（太字・ローマ字・英語・括弧・説明なし）。
            \(historyLines.joined(separator: "\n"))
            """
            deltaTurnText = """
            \(deltaLines.joined(separator: "\n"))
            異なる短い日本語の返答を\(clampedCount)つ（1.〜\(clampedCount).、セリフのみ）:
            """
        } else {
            initialPromptText = """
            You are Me replying aloud in a real-life conversation (cafe, shop, hotel, transit). Write ONLY \(clampedCount) short, direct, distinct spoken \(targetLangName) replies (\(toneDesc), 2-5 words, e.g. yes/no or choice A/B) to Other's last line. Plain text numbered 1.-\(clampedCount) only: no bold, no quotes, no explanations.
            \(historyLines.joined(separator: "\n"))
            """
            deltaTurnText = """
            \(deltaLines.joined(separator: "\n"))
            Write \(clampedCount) short distinct spoken \(targetLangName) replies for Me (1.-\(clampedCount), plain text only):
            """
        }

        let step1MaxTokens = clampedCount <= 2 ? (isJaPrompt ? 34 : 30) : 52
        let isLocalPron = (targetLangName == "Japanese" || targetLangName == "English")
        var emittedEarlyCount = 0
        let earlyHandler: ((String) -> Void)? = (isLocalPron && onPartial != nil) ? { accumulated in
            guard accumulated.contains("\n") else { return }
            let lines = accumulated.components(separatedBy: "\n")
            guard lines.count >= 2 else { return }
            let completeText = lines.dropLast().joined(separator: "\n")
            let parsed = ReplySuggestionParser.parseNumberedLines(rawText: completeText, maxCount: clampedCount)
            if parsed.count > emittedEarlyCount {
                emittedEarlyCount = parsed.count
                let isJa = (targetLangName == "Japanese")
                let partialReplies = parsed.enumerated().map { idx, reply in
                    let pron = isJa ? JapanesePronouncer.toHangul(reply) : EnglishPronouncer.toHangul(reply)
                    return SuggestedReply(
                        index: idx + 1,
                        foreignText: reply,
                        pronunciationKo: pron.isEmpty ? reply : pron,
                        meaningKo: ""
                    )
                }
                onPartial?(partialReplies)
            }
        } : nil

        let step1Res = try await runReplyStep1Stateful(
            sessionKey: sessionKey,
            canResume: canResume,
            initialPromptText: initialPromptText,
            deltaTurnText: deltaTurnText,
            maxTokens: step1MaxTokens,
            onAccumulated: earlyHandler
        )
        let step1Raw = step1Res.text
        let step1PromptTok = step1Res.promptTokens
        let step1ResumedTok = step1Res.resumedPrefixTokens
        let step1GenTok = step1Res.generatedTokens
        let step1TokPerSec = step1Res.tokensPerSec
        let replies = ReplySuggestionParser.parseNumberedLines(rawText: step1Raw, maxCount: clampedCount)

        if replies.count < clampedCount {
            clearReplySession()
        } else {
            replySessionLastOtherText = normalizedLastTurnText
        }

        guard !replies.isEmpty else {
            clearReplySession()
            let elapsedMs = Int(((CFAbsoluteTimeGetCurrent() - start) * 1000.0).rounded())
            return ReplySuggestResult(
                ok: true,
                model: loaded.rawValue,
                replyLanguage: targetLangName,
                suggestions: [],
                rawOutput: "[Step1 resumed=\(step1ResumedTok) new=\(step1PromptTok)]\n\(step1Raw.trimmingCharacters(in: .whitespacesAndNewlines))",
                promptTokens: step1PromptTok,
                generatedTokens: step1GenTok,
                tokensPerSec: step1TokPerSec,
                elapsedMs: elapsedMs,
                appState: appState,
                availableMemoryMB: NetworkUtils.availableMemoryMB()
            )
        }

        var step2PromptTok = 0
        var step2GenTok = 0
        var step2TokPerSec = 0.0
        var step2Raw = ""
        let finalSuggestions: [SuggestedReply]

        if targetLangName == "Korean" {
            finalSuggestions = replies.enumerated().map { idx, reply in
                SuggestedReply(
                    index: idx + 1,
                    foreignText: reply,
                    pronunciationKo: reply,
                    meaningKo: reply
                )
            }
            onPartial?(finalSuggestions)
        } else if targetLangName == "Japanese" || targetLangName == "English" {
            let isJapanese = (targetLangName == "Japanese")
            let sourceCode = isJapanese ? "ja" : "en"

            // Instant local Hangul pronunciation (<1ms): CFStringTokenizer (JA) / CMUdict (EN).
            let pronunciations = replies.map {
                isJapanese ? JapanesePronouncer.toHangul($0) : EnglishPronouncer.toHangul($0)
            }
            if let onPartial {
                let immediate = replies.enumerated().map { idx, reply in
                    SuggestedReply(
                        index: idx + 1,
                        foreignText: reply,
                        pronunciationKo: pronunciations[idx].isEmpty ? reply : pronunciations[idx],
                        meaningKo: ""
                    )
                }
                onPartial(immediate)
            }

            // Prefer a single batch local translation call (Apple Translation / PLaMo 3).
            var meanings = Array(repeating: "", count: replies.count)
            var translatedAny = false
            if let translateBatchToKorean,
               let batch = await translateBatchToKorean(replies, sourceCode) {
                for idx in 0..<min(batch.count, meanings.count) {
                    let cleaned = batch[idx].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleaned.isEmpty {
                        meanings[idx] = cleaned
                        translatedAny = true
                    }
                }
            }

            // Fallback to a tiny meaning-only LLM call only if translator was unavailable/empty.
            if !translatedAny {
                clearReplySession()
                let numbered = replies.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
                let step2Prompt = """
                Translate each numbered \(targetLangName) reply into very short natural Korean. Output ONLY numbered lines.
                \(numbered)
                """
                let step2MaxTokens = clampedCount <= 2 ? 48 : 72
                let step2Res = try await runSingleTurnText(userPrompt: step2Prompt, maxTokens: step2MaxTokens)
                step2Raw = step2Res.text
                step2PromptTok = step2Res.promptTokens
                step2GenTok = step2Res.generatedTokens
                step2TokPerSec = step2Res.tokensPerSec

                let parsedMeanings = ReplySuggestionParser.parseNumberedLines(rawText: step2Raw, maxCount: replies.count)
                for idx in 0..<min(parsedMeanings.count, meanings.count) {
                    meanings[idx] = parsedMeanings[idx]
                }
            }

            finalSuggestions = replies.enumerated().map { idx, reply in
                let pron = pronunciations[idx].isEmpty ? reply : pronunciations[idx]
                return SuggestedReply(
                    index: idx + 1,
                    foreignText: reply,
                    pronunciationKo: pron,
                    meaningKo: meanings[idx]
                )
            }
            onPartial?(finalSuggestions)
        } else {
            // Other languages (e.g. French/Spanish/Chinese): Step 2 Hangul pronunciation + Korean meaning
            clearReplySession()
            let numbered = replies.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
            let step2Prompt = """
            For each \(targetLangName) phrase, write ONLY:
            1. <소리나는 대로 한글 발음> / <짧은 한국어 뜻>
            Example:
            Input:
            1. For here, please.
            2. To go, please.
            Output:
            1. 포 히어, 플리즈. / 여기서 먹을게요.
            2. 투 고, 플리즈. / 포장해 주세요.

            Input:
            \(numbered)
            Output:
            """
            let step2MaxTokens = clampedCount <= 2 ? 72 : 110
            let step2Res = try await runSingleTurnText(userPrompt: step2Prompt, maxTokens: step2MaxTokens)
            step2Raw = step2Res.text
            step2PromptTok = step2Res.promptTokens
            step2GenTok = step2Res.generatedTokens
            step2TokPerSec = step2Res.tokensPerSec

            let parsedMeta = ReplySuggestionParser.parsePronunciationAndMeaning(
                rawText: step2Raw,
                expectedCount: replies.count
            )
            finalSuggestions = replies.enumerated().map { idx, reply in
                let meta = idx < parsedMeta.count ? parsedMeta[idx] : (pronunciation: "", meaning: "")
                let pron = ReplySuggestionParser.containsHangul(meta.pronunciation) ? meta.pronunciation : reply
                return SuggestedReply(
                    index: idx + 1,
                    foreignText: reply,
                    pronunciationKo: pron,
                    meaningKo: meta.meaning
                )
            }
            onPartial?(finalSuggestions)
        }

        let elapsedMs = Int(((CFAbsoluteTimeGetCurrent() - start) * 1000.0).rounded())
        let step1Tag = "[Step1 resumed=\(step1ResumedTok) new=\(step1PromptTok)]"
        let combinedRaw = step2Raw.isEmpty
            ? "\(step1Tag)\n\(step1Raw.trimmingCharacters(in: .whitespacesAndNewlines))"
            : "\(step1Tag)\n\(step1Raw.trimmingCharacters(in: .whitespacesAndNewlines))\n[Step2]\n\(step2Raw.trimmingCharacters(in: .whitespacesAndNewlines))"

        return ReplySuggestResult(
            ok: true,
            model: loaded.rawValue,
            replyLanguage: targetLangName,
            suggestions: finalSuggestions,
            rawOutput: combinedRaw,
            promptTokens: step1PromptTok + step2PromptTok,
            generatedTokens: step1GenTok + step2GenTok,
            tokensPerSec: step2TokPerSec > 0 ? step2TokPerSec : step1TokPerSec,
            elapsedMs: elapsedMs,
            appState: appState,
            availableMemoryMB: NetworkUtils.availableMemoryMB()
        )
    }

    private static func resolvedLanguageName(_ raw: String) -> String {
        let lower = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
        switch lower {
        case "ja", "ja-jp", "japanese": return "Japanese"
        case "en", "en-us", "en-gb", "english": return "English"
        case "zh", "zh-cn", "zh-hans", "zh-hant", "zh-tw", "chinese": return "Chinese"
        case "ko", "ko-kr", "korean": return "Korean"
        case "es", "es-es", "spanish": return "Spanish"
        case "fr", "fr-fr", "french": return "French"
        case "de", "de-de", "german": return "German"
        default: return raw.isEmpty ? "English" : raw
        }
    }
}
