import Foundation

@MainActor
extension GlassesHUDSimulator {
    static let infoCardDemoFallback = InfoCard(
        kind: .info,
        title: "츠키지 장외시장",
        body: "일요일·공휴일은 대부분의 점포가 휴무입니다. 수요일도 일부 점포가 쉬므로 방문 전 영업 여부를 확인하세요.",
        sourceNote: "데모 예시"
    )

    // MARK: - Scripted Demo (No Mic / Simulator Friendly)

    func runScriptedDemo(scenario: HUDDemoScenario? = nil) {
        print("[InfoCardDemo] runScriptedDemo scenario=\(scenario?.rawValue ?? "nil") simulator=\(ObjectIdentifier(self))")
        if isLocalMicActive { stopLocalMic(cancel: true) }
        stopDemo()

        let resolved: HUDDemoScenario = scenario ?? (sourceLanguage.lowercased().hasPrefix("ja") ? .japanese : .english)
        isDemoPlaying = true
        demoLangPairOverride = resolved.langPair
        isMirroringExternal = false
        clearRollingQueue()
        eventLogs.removeAll()
        finalizedSegmentKeys.removeAll()
        suppressedReplySegmentKeys.removeAll()
        conversationTurns.removeAll()
        Task { await self.localLLMService.resetReplySession() }
        dismissReplySuggestions(resetCooldown: true)
        phase = "recording"
        statusLabel = "실시간 듣기"
        vadState = "speaking"
        rms = 0.08
        setNotice("\(resolved.label) 데모 재생 중", isError: false)

        let sid = "demo-\(resolved.rawValue)-\(Int(Date().timeIntervalSince1970))"
        let srcLang = resolved.sourceCode

        if resolved == .englishReply || resolved == .japaneseReply {
            demoTask = Task { [weak self] in
                guard let self else { return }
                let qSrc: String
                let qDst: String
                let fallbackReplies: [SuggestedReply]
                let spokenReplyText: String
                if resolved == .englishReply {
                    qSrc = "Would you like a bag or a receipt?"
                    qDst = "봉투나 영수증 필요하세요?"
                    fallbackReplies = [
                        SuggestedReply(index: 1, foreignText: "Just the receipt, please.", pronunciationKo: "저스트 더 리시트, 플리즈", meaningKo: "영수증만 주세요"),
                        SuggestedReply(index: 2, foreignText: "No thanks, I'm good.", pronunciationKo: "노 땡스, 아임 굿", meaningKo: "아니요, 괜찮습니다"),
                    ]
                    spokenReplyText = "Just the receipt please"
                } else {
                    qSrc = "この電車は原宿駅に停まりますか？"
                    qDst = "이 전철은 하라주쿠역에 정차하나요?"
                    fallbackReplies = [
                        SuggestedReply(index: 1, foreignText: "はい、停まります。", pronunciationKo: "하이, 토마리마스", meaningKo: "네, 정차합니다"),
                        SuggestedReply(index: 2, foreignText: "すみません、分かりません。", pronunciationKo: "스미마센, 와카리마센", meaningKo: "죄송하지만 잘 모릅니다"),
                    ]
                    spokenReplyText = "はいとまります"
                }

                self.rms = 0.075
                self.applyStreamEvent(self.makeDemoEvent(kind: "interim", seg: 1, src: qSrc, dst: qDst, lang: srcLang, ms: 220), sessionId: sid)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }

                self.rms = 0.09
                // Record question without auto-firing if we handle live/fallback explicitly below.
                self.applyStreamEvent(self.makeDemoEvent(kind: "final", seg: 1, src: qSrc, dst: qDst, lang: srcLang, ms: 420), sessionId: sid, allowAutoReply: false)

                // Use live Gemma 4 E2B if loaded; otherwise fall back to built-in demo replies.
                let llmState = await self.localLLMService.state(for: await self.localLLMService.currentModel())
                if case .ready = llmState {
                    self.requestReplySuggestions(manual: true)
                    for _ in 0..<40 {
                        if !self.replyAssistState.isLoading && self.replyAssistState.hasVisibleOverlay {
                            break
                        }
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        guard !Task.isCancelled else { return }
                    }
                } else {
                    self.setNotice("로컬 LLM 미로드 — 내장 예시 추천 답변으로 시뮬레이션 중", isError: false)
                    self.replyAssistState = HUDReplyAssistState(
                        isLoading: false,
                        contextPromptKo: qDst,
                        suggestions: Array(fallbackReplies.prefix(max(1, min(3, self.replyAssistCount)))),
                        selectedIndex: nil
                    )
                    self.scheduleReplyAutoDismiss()
                }

                try? await Task.sleep(nanoseconds: 2_600_000_000)
                guard !Task.isCancelled else { return }

                // Simulate user speaking reply #1 through the real SpokenReplyMatcher!
                self.rms = 0.085
                self.setNotice("사용자 발화 감지 테스트: \"\(spokenReplyText)\"", isError: false)
                self.applyStreamEvent(
                    self.makeDemoEvent(kind: "final", seg: 2, src: spokenReplyText, dst: "", lang: srcLang, ms: 0),
                    sessionId: sid,
                    allowAutoReply: false
                )

                try? await Task.sleep(nanoseconds: 1_800_000_000)
                guard !Task.isCancelled else { return }
                self.vadState = "silence"
                self.rms = 0
                self.isDemoPlaying = false
                self.demoLangPairOverride = nil
                self.phase = "ready"
                self.statusLabel = "대기중"
                self.setNotice("\(resolved.label) 완료 — 자동 음성 선택 및 문맥 반영됨", isError: false)
            }
            return
        }

        if resolved == .infoCard {
            demoTask = Task { [weak self] in
                guard let self else { return }
                if !self.conversationSupport.isEnabled {
                    self.conversationSupport.isEnabled = true
                    self.setNotice("대화 지원을 켜고 정보 카드 데모를 시작합니다.", isError: false)
                }
                self.infoCardEnabled = true

                let qSrc = "Is the Tsukiji market open on Sundays?"
                let qDst = "츠키지 시장 일요일에 영업해?"
                self.rms = 0.075
                self.applyStreamEvent(
                    self.makeDemoEvent(kind: "interim", seg: 1, src: qSrc, dst: qDst, lang: srcLang, ms: 240),
                    sessionId: sid
                )
                try? await Task.sleep(nanoseconds: 900_000_000)
                guard !Task.isCancelled else { return }

                let model = await self.localLLMService.currentModel()
                var llmState = await self.localLLMService.state(for: model)
                if case .ready = llmState {
                } else if await self.localLLMService.isDownloaded(model) {
                    self.setNotice("로컬 LLM 준비 중 — 잠시만 기다려 주세요", isError: false)
                    try? await self.localLLMService.loadModel(model) { _, _ in }
                    llmState = await self.localLLMService.state(for: model)
                }
                var llmReady = false
                if case .ready = llmState { llmReady = true }
                print("[InfoCardDemo] llmReady=\(llmReady) webSearch=\(self.webSearchEnabled) cached=\(await self.localLLMService.isDownloaded(model))")

                self.rms = 0.09
                self.applyStreamEvent(
                    self.makeDemoEvent(kind: "final", seg: 1, src: qSrc, dst: qDst, lang: srcLang, ms: 380),
                    sessionId: sid,
                    allowAutoReply: llmReady
                )

                if llmReady {
                    // debounce 0.45s + search + LLM 추론 대기
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    guard !Task.isCancelled else { return }
                    for _ in 0..<80 {
                        if self.infoCardState.card != nil || !self.infoCardState.isLoading { break }
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        guard !Task.isCancelled else { return }
                    }
                    print("[InfoCardDemo] card=\(self.infoCardState.card?.title ?? "nil") loading=\(self.infoCardState.isLoading)")
                    if self.infoCardState.card == nil {
                        self.setNotice("정보 카드 없음/실패 — 내장 예시 카드로 시뮬레이션합니다.", isError: false)
                        self.infoCardState = HUDInfoCardState(
                            isLoading: false,
                            cueKo: qDst,
                            card: Self.infoCardDemoFallback
                        )
                        self.scheduleInfoCardAutoDismiss()
                    }
                } else {
                    self.setNotice("로컬 LLM 미로드 — 내장 예시 정보 카드로 시뮬레이션 중", isError: false)
                    self.infoCardState = HUDInfoCardState(
                        isLoading: false,
                        cueKo: qDst,
                        card: Self.infoCardDemoFallback
                    )
                    self.scheduleInfoCardAutoDismiss()
                }

                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard !Task.isCancelled else { return }
                self.vadState = "silence"
                self.rms = 0
                self.isDemoPlaying = false
                self.demoLangPairOverride = nil
                self.phase = "ready"
                self.statusLabel = "대기중"
                self.setNotice("\(resolved.label) 완료 — 안경 화면에 카드를 확인하세요.", isError: false)
            }
            return
        }

        let steps: [(delayMs: UInt64, event: StreamCaptionEvent)]
        switch resolved {
        case .english:
            steps = [
                (250, makeDemoEvent(kind: "interim", seg: 1, src: "I went to the station", dst: "역에 갔는데", lang: srcLang, ms: 240)),
                (1100, makeDemoEvent(kind: "final", seg: 1, src: "I went to the station yesterday,", dst: "어제 역에 갔는데", lang: srcLang, ms: 310)),
                (550, makeDemoEvent(kind: "interim", seg: 2, src: "and the train leaves at six", dst: "기차가 여섯 시에 출발", lang: srcLang, ms: 220)),
                (1200, makeDemoEvent(kind: "final", seg: 2, src: "and the train leaves at six o'clock.", dst: "기차가 여섯 시에 출발한다고 하더라고요.", lang: srcLang, ms: 360)),
                (950, makeDemoEvent(kind: "interim", seg: 3, src: "So please check platform four", dst: "그러니 4번 승강장을", lang: srcLang, ms: 210)),
                (1150, makeDemoEvent(kind: "final", seg: 3, src: "So please check platform four right away.", dst: "그러니 4번 승강장을 바로 확인해 주세요.", lang: srcLang, ms: 340)),
                (1050, makeDemoEvent(kind: "interim", seg: 4, src: "After we arrive we will meet", dst: "도착하면 북쪽 출구", lang: srcLang, ms: 230)),
                (1250, makeDemoEvent(kind: "final", seg: 4, src: "After we arrive, we will meet near the north exit.", dst: "도착하면 북쪽 출구 근처에서 만나겠습니다.", lang: srcLang, ms: 390)),
            ]
        case .japanese:
            steps = [
                (250, makeDemoEvent(kind: "interim", seg: 1, src: "昨日、駅に行ったんです", dst: "어제 역에 갔는데", lang: srcLang, ms: 250)),
                (1100, makeDemoEvent(kind: "final", seg: 1, src: "昨日、駅に行ったんですけど、", dst: "어제 역에 갔는데", lang: srcLang, ms: 320)),
                (550, makeDemoEvent(kind: "interim", seg: 2, src: "電車は六時に出発すると", dst: "전철은 6시에 출발한다고", lang: srcLang, ms: 240)),
                (1200, makeDemoEvent(kind: "final", seg: 2, src: "電車は六時に出発すると言われました。", dst: "전철은 6시에 출발한다고 들었습니다.", lang: srcLang, ms: 350)),
                (950, makeDemoEvent(kind: "interim", seg: 3, src: "四番ホームをすぐ確認して", dst: "4번 승강장을 바로 확인", lang: srcLang, ms: 220)),
                (1150, makeDemoEvent(kind: "final", seg: 3, src: "四番ホームをすぐ確認してください。", dst: "4번 승강장을 바로 확인해 주세요.", lang: srcLang, ms: 340)),
                (1050, makeDemoEvent(kind: "interim", seg: 4, src: "到着したら北口の近くで", dst: "도착하면 북쪽 출구 근처에서", lang: srcLang, ms: 230)),
                (1250, makeDemoEvent(kind: "final", seg: 4, src: "到着したら北口の近くで会いましょう。", dst: "도착하면 북쪽 출구 근처에서 만나요.", lang: srcLang, ms: 360)),
            ]
        default:
            return
        }

        demoTask = Task { [weak self] in
            let demoRmsLevels: [Double] = [0.06, 0.085, 0.055, 0.095, 0.07, 0.09, 0.065, 0.08]
            for (idx, step) in steps.enumerated() {
                try? await Task.sleep(nanoseconds: step.delayMs * 1_000_000)
                guard let self, !Task.isCancelled else { return }
                self.rms = demoRmsLevels[idx % demoRmsLevels.count]
                self.applyStreamEvent(step.event, sessionId: sid)
            }
            guard let self, !Task.isCancelled else { return }
            self.vadState = "silence"
            self.rms = 0
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            self.isDemoPlaying = false
            self.demoLangPairOverride = nil
            self.liveInterimSource = ""
            self.liveInterimTranslated = ""
            self.phase = "ready"
            self.statusLabel = "대기중"
            self.setNotice("\(resolved.label) 데모 완료 — 최신 3줄 밝기 단계를 확인하세요.", isError: false)
        }
    }

    func stopDemo() {
        cancelSpeculativeReply()
        demoTask?.cancel()
        demoTask = nil
        demoLangPairOverride = nil
        if isDemoPlaying {
            isDemoPlaying = false
            vadState = nil
            rms = 0
            liveInterimSource = ""
            liveInterimTranslated = ""
            phase = "ready"
            statusLabel = "대기중"
        }
    }

    private func makeDemoEvent(kind: String, seg: Int, src: String, dst: String, lang: String, ms: Int) -> StreamCaptionEvent {
        StreamCaptionEvent(
            kind: kind,
            engine: "apple",
            segmentId: seg,
            revision: 1,
            text: src,
            translatedText: dst,
            language: lang,
            targetLanguage: "ko",
            asrMs: 0,
            translateMs: ms,
            elapsedMs: ms,
            audioSec: 0,
            rtfx: 0,
            translationError: nil
        )
    }

}
