import Foundation

@MainActor
extension GlassesHUDSimulator {
    // MARK: - Reply Assist (Closed-Loop Spoken Selection)

    func recordConversationTurn(speaker: String, text: String, translated: String, language: String) {
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTr = translated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty || !cleanTr.isEmpty else { return }

        conversationTurns.append(ConversationTurn(
            speaker: speaker,
            text: cleanText,
            translated: cleanTr,
            language: language
        ))
        if conversationTurns.count > 8 {
            conversationTurns.removeFirst(conversationTurns.count - 8)
        }
    }

    func requestReplySuggestions(manual: Bool = true) {
        guard conversationSupport.isEnabled else {
            if manual {
                setNotice("대화 지원이 꺼짐 · 홈 탭에서 켤 수 있습니다", isError: true)
            }
            return
        }
        if manual {
            cancelSpeculativeReply()
            if infoCardState.isBusy {
                dismissInfoCard(resetCooldown: false)
            }
        }
        var turns = conversationTurns
        if turns.isEmpty {
            let s = source.trimmingCharacters(in: .whitespacesAndNewlines)
            let t = translated.trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty || !t.isEmpty {
                turns = [ConversationTurn(speaker: "other", text: s, translated: t, language: sourceLanguage)]
            }
        }
        guard let lastOther = turns.last(where: { $0.speaker == "other" }) ?? turns.last else {
            if manual {
                setNotice("먼저 상대방 문장이 인식된 뒤 추천 답변을 생성할 수 있습니다.", isError: true)
            }
            return
        }

        let contextCue = lastOther.translated.isEmpty ? lastOther.text : lastOther.translated
        let replyLang = (lastOther.language.lowercased() == "auto" || lastOther.language.isEmpty)
            ? (sourceLanguage == "Auto" ? "en" : sourceLanguage)
            : lastOther.language
        let requestedCount = min(3, max(1, replyAssistCount))

        replyGenerationTask?.cancel()
        replyConfirmTimer?.invalidate()
        replyConfirmTimer = nil
        replyDismissTimer?.invalidate()
        replyDismissTimer = nil

        replyAssistState = HUDReplyAssistState(
            isLoading: true,
            contextPromptKo: contextCue,
            suggestions: [],
            selectedIndex: nil
        )

        replyGenerationTask = Task { [weak self] in
            guard let self else { return }
            do {
                let translator = self.translationService
                let currentAppState = NetworkUtils.appStateName()
                let res = try await self.localLLMService.suggestReplies(
                    recentTurns: turns,
                    replyLanguage: replyLang,
                    count: requestedCount,
                    tone: "polite",
                    appState: currentAppState,
                    translateBatchToKorean: { texts, sourceCode in
                        try? await translator.translateBatch(
                            texts: texts,
                            source: sourceCode,
                            target: "ko",
                            appState: currentAppState
                        )
                    }
                ) { [weak self] partial in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        guard self.replyAssistState.isLoading else { return }
                        self.replyAssistState = HUDReplyAssistState(
                            isLoading: true,
                            contextPromptKo: contextCue,
                            suggestions: partial,
                            selectedIndex: nil
                        )
                    }
                }
                guard !Task.isCancelled else { return }
                if res.suggestions.isEmpty {
                    self.replyAssistState = .empty
                    if manual {
                        self.setNotice("추천 답변 형식을 파싱하지 못했습니다.", isError: true)
                    }
                    return
                }
                self.replyAssistState = HUDReplyAssistState(
                    isLoading: false,
                    contextPromptKo: contextCue,
                    suggestions: res.suggestions,
                    selectedIndex: nil
                )
                self.scheduleReplyAutoDismiss()
                self.setNotice(
                    String(format: "추천 답변 %d개 준비 (%dms · %.1f tok/s) — 발음대로 말하면 자동 선택", res.suggestions.count, res.elapsedMs, res.tokensPerSec),
                    isError: false
                )
            } catch {
                guard !Task.isCancelled else { return }
                self.replyAssistState = .empty
                if manual {
                    self.setNotice("추천 생성 실패: \(error.localizedDescription)", isError: true)
                }
            }
        }
    }

    func selectSuggestedReply(index: Int) {
        guard let candidate = replyAssistState.suggestions.first(where: { $0.index == index }) else {
            return
        }
        confirmSelectedReply(candidate, byVoice: false, suppressSegmentKey: nil)
    }

    func confirmSelectedReply(
        _ candidate: SuggestedReply,
        byVoice: Bool,
        suppressSegmentKey: String?
    ) {
        if let suppressSegmentKey {
            suppressedReplySegmentKeys.insert(suppressSegmentKey)
        }
        cancelSpeculativeReply()
        replyGenerationTask?.cancel()
        replyGenerationTask = nil
        replyDismissTimer?.invalidate()
        replyDismissTimer = nil
        replyConfirmTimer?.invalidate()

        liveInterimSource = ""
        liveInterimTranslated = ""
        isInterim = false
        replyCooldownUntil = Date().addingTimeInterval(3.0)

        replyAssistState = HUDReplyAssistState(
            isLoading: false,
            contextPromptKo: replyAssistState.contextPromptKo,
            suggestions: replyAssistState.suggestions,
            selectedIndex: candidate.index
        )

        recordConversationTurn(
            speaker: "me",
            text: candidate.foreignText,
            translated: candidate.meaningKo,
            language: sourceLanguage
        )

        setNotice(
            byVoice
                ? "음성 자동 선택: #\(candidate.index) \(candidate.pronunciationKo)"
                : "답변 선택: #\(candidate.index) \(candidate.pronunciationKo)",
            isError: false
        )

        let timer = Timer(timeInterval: 1.3, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.replyConfirmTimer = nil
                self?.replyAssistState = .empty
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        replyConfirmTimer = timer
    }

    func dismissReplySuggestions(resetCooldown: Bool = false) {
        cancelSpeculativeReply()
        replyGenerationTask?.cancel()
        replyGenerationTask = nil
        replyDismissTimer?.invalidate()
        replyDismissTimer = nil
        replyConfirmTimer?.invalidate()
        replyConfirmTimer = nil
        replyAssistState = .empty
        if resetCooldown {
            replyCooldownUntil = .distantPast
        }
    }

    func cancelSpeculativeReply() {
        speculativeTimer?.invalidate()
        speculativeTimer = nil
        speculativeTask?.cancel()
        speculativeTask = nil
        speculativeSegmentKey = nil
        speculativeSourceText = ""
        speculativeCompletedResult = nil
    }

    func scheduleSpeculativeReplyIfNeeded(
        segmentKey: String,
        sourceText: String,
        translatedText: String,
        language: String
    ) {
        let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8,
              ReplyTriggerDetector.needsReply(source: trimmed, translated: translatedText, sourceLang: language) else {
            return
        }

        // Do not restart if already debouncing/generating for substantially the same utterance.
        if speculativeSegmentKey == segmentKey &&
            !speculativeSourceText.isEmpty &&
            SpokenReplyMatcher.scorePair(trimmed, speculativeSourceText) >= 0.80 {
            return
        }

        cancelSpeculativeReply()
        speculativeSegmentKey = segmentKey
        speculativeSourceText = trimmed

        let timer = Timer(timeInterval: 0.45, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.speculativeTimer = nil
                guard self.speculativeSegmentKey == segmentKey,
                      self.conversationSupport.isEnabled,
                      self.replyAssistEnabled,
                      self.speculativeReplyEnabled,
                      !self.replyMode,
                      !self.replyAssistState.hasVisibleOverlay,
                      !self.replyAssistState.isLoading else {
                    return
                }

                var turns = self.conversationTurns
                turns.append(ConversationTurn(
                    speaker: "other",
                    text: trimmed,
                    translated: translatedText,
                    language: language
                ))
                let replyLang = (language.lowercased() == "auto" || language.isEmpty)
                    ? (self.sourceLanguage == "Auto" ? "en" : self.sourceLanguage)
                    : language
                let requestedCount = min(3, max(1, self.replyAssistCount))
                let translator = self.translationService
                let currentAppState = NetworkUtils.appStateName()
                let llm = self.localLLMService

                self.speculativeTask = Task {
                    let res = try? await llm.suggestReplies(
                        recentTurns: turns,
                        replyLanguage: replyLang,
                        count: requestedCount,
                        tone: "polite",
                        appState: currentAppState,
                        translateBatchToKorean: { texts, sourceCode in
                            try? await translator.translateBatch(
                                texts: texts,
                                source: sourceCode,
                                target: "ko",
                                appState: currentAppState
                            )
                        }
                    )
                    guard !Task.isCancelled else { return nil }
                    await MainActor.run { [weak self] in
                        guard let self, self.speculativeSegmentKey == segmentKey else { return }
                        self.speculativeCompletedResult = res
                        self.speculativeTask = nil
                    }
                    return res
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        speculativeTimer = timer
    }

    func adoptInflightSpeculativeReply(
        task: Task<ReplySuggestResult?, Never>,
        contextCue: String
    ) {
        replyGenerationTask?.cancel()
        replyConfirmTimer?.invalidate()
        replyConfirmTimer = nil
        replyDismissTimer?.invalidate()
        replyDismissTimer = nil

        replyAssistState = HUDReplyAssistState(
            isLoading: true,
            contextPromptKo: contextCue,
            suggestions: [],
            selectedIndex: nil
        )

        replyGenerationTask = Task { [weak self] in
            guard let self else { return }
            let res = await task.value
            guard !Task.isCancelled else { return }
            guard let res, !res.suggestions.isEmpty else {
                self.replyAssistState = .empty
                return
            }
            self.replyAssistState = HUDReplyAssistState(
                isLoading: false,
                contextPromptKo: contextCue,
                suggestions: res.suggestions,
                selectedIndex: nil
            )
            self.scheduleReplyAutoDismiss()
            self.setNotice(
                String(format: "선행 생성 합류 (%d개 · %dms) — 발음대로 말하면 자동 선택", res.suggestions.count, res.elapsedMs),
                isError: false
            )
        }
    }

    func scheduleReplyAutoDismiss() {
        replyDismissTimer?.invalidate()
        let timer = Timer(timeInterval: 20.0, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.replyDismissTimer = nil
                if self.replyAssistState.isAwaitingSelection {
                    self.replyAssistState = .empty
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        replyDismissTimer = timer
    }
}
