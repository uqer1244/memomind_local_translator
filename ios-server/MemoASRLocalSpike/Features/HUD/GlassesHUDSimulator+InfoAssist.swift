import Foundation

@MainActor
extension GlassesHUDSimulator {
    // MARK: - Info Card Assist

    func isInfoCardCandidate(source: String, translated: String, sourceLang: String?) -> Bool {
        conversationSupport.isEnabled &&
            infoCardEnabled &&
            !replyMode &&
            InfoTriggerDetector.shouldInspect(source: source, translated: translated, sourceLang: sourceLang)
    }

    func triggerInfoCardIfNeeded(for turn: ConversationTurn) {
        guard conversationSupport.isEnabled, infoCardEnabled, !replyMode else { return }
        guard InfoTriggerDetector.shouldInspect(
            source: turn.text,
            translated: turn.translated,
            sourceLang: turn.language
        ) else {
            return
        }
        scheduleDebouncedInfoCard(for: turn)
    }

    private func scheduleDebouncedInfoCard(for turn: ConversationTurn) {
        infoCardDebounceTask?.cancel()
        infoCardDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                guard self.conversationSupport.isEnabled, self.infoCardEnabled else { return }
                guard Date() >= self.infoCardCooldownUntil else { return }
                guard !self.replyAssistState.isLoading, !self.replyAssistState.hasVisibleOverlay else { return }
                guard !self.infoCardState.isBusy else { return }
                self.requestInfoCard(manual: false, turn: turn)
            }
        }
    }

    func requestInfoCard(manual: Bool = false, turn: ConversationTurn? = nil) {
        print("[InfoCard] requestInfoCard manual=\(manual) cue=\(turn?.text ?? "last")")
        guard conversationSupport.isEnabled else {
            if manual {
                setNotice("대화 지원이 꺼짐 · 홈 탭에서 켤 수 있습니다", isError: true)
            }
            return
        }
        guard infoCardEnabled else {
            if manual {
                setNotice("정보 카드가 꺼져 있습니다.", isError: true)
            }
            return
        }
        if !manual && Date() < infoCardCooldownUntil { return }
        if !manual && (replyAssistState.isLoading || replyAssistState.hasVisibleOverlay) { return }
        if infoCardState.isLoading { return }

        let target: ConversationTurn?
        if let turn {
            target = turn
        } else {
            target = conversationTurns.last(where: { $0.speaker == "other" }) ?? conversationTurns.last
        }
        guard let target else {
            if manual {
                setNotice("먼저 대화 문장이 인식된 뒤 정보 카드를 만들 수 있습니다.", isError: true)
            }
            return
        }

        let cue = target.translated.isEmpty ? target.text : target.translated
        let turns = conversationTurns
        let query = InfoTriggerDetector.searchQuery(from: target)
        let allowWeb = webSearchEnabled
        let llm = localLLMService
        let searchClient = webSearchClient

        cancelInfoCard()
        infoCardState = HUDInfoCardState(isLoading: true, cueKo: cue, card: nil)

        infoCardTask = Task { [weak self] in
            guard let self else { return }
            var results: [WebSearchResult] = []
            if allowWeb {
                results = await searchClient.search(query: query, limit: 3)
            }
            guard !Task.isCancelled else { return }
            do {
                let res = try await llm.generateInfoCard(
                    recentTurns: turns,
                    query: query,
                    searchResults: results,
                    webSearchEnabled: allowWeb
                )
                guard !Task.isCancelled else { return }
                print("[InfoCard] query=\(query) webResults=\(results.count) card=\(res.card?.title ?? "nil") elapsed=\(res.elapsedMs)ms")

                if let card = res.card {
                    self.infoCardState = HUDInfoCardState(isLoading: false, cueKo: cue, card: card)
                    self.scheduleInfoCardAutoDismiss()
                    self.setNotice("정보 카드: \(card.title) · \(res.elapsedMs)ms", isError: false)
                } else {
                    self.infoCardState = .empty
                    self.infoCardCooldownUntil = Date().addingTimeInterval(2.0)
                    if self.replyAssistEnabled && !self.replyAssistState.isLoading && !self.replyAssistState.hasVisibleOverlay &&
                        ReplyTriggerDetector.needsReply(
                            source: target.text,
                            translated: target.translated,
                            sourceLang: target.language
                        ) {
                        self.requestReplySuggestions(manual: false)
                    } else if manual {
                        self.setNotice("추가 정보가 필요하지 않다고 판단했습니다.", isError: false)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                print("[InfoCard] failed: \(error.localizedDescription)")
                self.infoCardState = .empty
                if manual {
                    self.setNotice("정보 카드 생성 실패: \(error.localizedDescription)", isError: true)
                }
            }
        }
    }

    func dismissInfoCard(resetCooldown: Bool = false) {
        cancelInfoCard()
        infoCardState = .empty
        infoCardCooldownUntil = resetCooldown ? .distantPast : Date().addingTimeInterval(4.0)
    }

    func cancelInfoCard() {
        infoCardDebounceTask?.cancel()
        infoCardDebounceTask = nil
        infoCardTask?.cancel()
        infoCardTask = nil
        infoCardDismissTimer?.invalidate()
        infoCardDismissTimer = nil
    }

    func scheduleInfoCardAutoDismiss() {
        infoCardDismissTimer?.invalidate()
        let timer = Timer(timeInterval: 12.0, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.infoCardDismissTimer = nil
                if self.infoCardState.hasVisibleCard {
                    self.infoCardState = .empty
                    self.infoCardCooldownUntil = Date().addingTimeInterval(4.0)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        infoCardDismissTimer = timer
    }
}
