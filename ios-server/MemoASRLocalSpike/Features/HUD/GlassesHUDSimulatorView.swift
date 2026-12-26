import SwiftUI

struct GlassesHUDSimulatorView: View {
    @ObservedObject var simulator: GlassesHUDSimulator
    @ObservedObject var conversationSupport: ConversationSupportSettings
    @State private var showFullScreen: Bool = false
    @State private var showEventLogs: Bool = false

    private static let timeFmt: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()

    var body: some View {
        NavigationStack {
            PageScroll {
                PageHeader(title: "안경 HUD")
                previewSection
                controlsSection
                settingsSection
                eventInspectorSection
            }
            .dsPageChrome()
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if simulator.isDemoPlaying {
                        Button {
                            simulator.stopDemo()
                        } label: {
                            Image(systemName: "stop.circle.fill")
                        }
                        .accessibilityLabel("데모 정지")
                    } else {
                        Menu {
                            ForEach(HUDDemoScenario.allCases) { scenario in
                                Button {
                                    simulator.runScriptedDemo(scenario: scenario)
                                } label: {
                                    Label("\(scenario.label) 데모", systemImage: "play.circle")
                                }
                            }
                        } label: {
                            Image(systemName: "play.circle")
                        }
                        .accessibilityLabel("자막 흐름 데모")
                    }

                    Button {
                        showFullScreen = true
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }
                    .accessibilityLabel("전체 화면 보기")
                }
            }
            .fullScreenCover(isPresented: $showFullScreen) {
                GlassesHUDFullScreenModal(simulator: simulator)
            }
        }
    }

    // MARK: - Section 1: 600x350 Live Preview

    private var previewSection: some View {
        Card(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text("600×350")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DS.textSecondary)
                    Spacer(minLength: 6)
                    Pill(text: simulator.activeSourceBadge, tint: badgeColor)
                }

                GlassesHUDCanvasView(snapshot: simulator.makeSnapshot())

                // VAD meter
                HStack(spacing: 10) {
                    Text(vadStatusLabel)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(simulator.vadState == "speaking" ? DS.success : DS.textSecondary)
                        .frame(width: 68, alignment: .leading)

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(DS.surfaceMuted)
                            Capsule()
                                .fill(simulator.vadState == "speaking" ? DS.success : DS.textTertiary.opacity(0.5))
                                .frame(width: max(0, min(1, simulator.rms * 9.0)) * geo.size.width)
                                .animation(.linear(duration: 0.1), value: simulator.rms)
                        }
                    }
                    .frame(height: 6)

                    Text("표시 \(simulator.rollingQueue.count)/3")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(DS.textTertiary)
                }

                if !simulator.notice.isEmpty {
                    Text(simulator.notice)
                        .font(.system(size: 12))
                        .foregroundStyle(simulator.noticeIsError ? DS.danger : DS.textSecondary)
                }
            }
        }
    }

    // MARK: - Section 2: Action & Temple Button Controls

    private var controlsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title: "조작")

            Card(padding: 0) {
                VStack(spacing: 0) {
                    VStack(spacing: 10) {
                        HStack(spacing: 8) {
                            Button {
                                simulator.toggleLocalMic()
                            } label: {
                                HStack(spacing: 6) {
                                    if simulator.isStartingOrStopping {
                                        ProgressView()
                                            .controlSize(.small)
                                    } else {
                                        Image(systemName: simulator.isLocalMicActive ? "stop.fill" : "mic.fill")
                                    }
                                    Text(simulator.isLocalMicActive ? "듣기 종료" : "실시간 마이크 듣기")
                                }
                            }
                            .buttonStyle(DSButtonStyle(kind: simulator.isLocalMicActive ? .dangerFilled : .primary))
                            .disabled(simulator.isStartingOrStopping)

                            if simulator.isLocalMicActive {
                                Button("취소") {
                                    simulator.stopLocalMic(cancel: true)
                                }
                                .buttonStyle(DSButtonStyle(kind: .secondary, expand: false))
                                .disabled(simulator.isStartingOrStopping)
                            }
                        }

                        if conversationSupport.isEnabled {
                            conversationControls
                        } else {
                            Text("대화 지원 꺼짐")
                                .font(.system(size: 12))
                                .foregroundStyle(DS.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(16)

                    RowDivider()

                    // Temple gesture buttons
                    VStack(alignment: .leading, spacing: 8) {
                        Text("안경 버튼")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(DS.textSecondary)
                        HStack(spacing: 8) {
                            Button("1회") { simulator.simulateSinglePress() }
                                .buttonStyle(DSButtonStyle(kind: .secondary, compact: true))
                            Button("2회") { simulator.simulateDoublePress() }
                                .buttonStyle(DSButtonStyle(kind: .secondary, compact: true))
                            Button("길게") { simulator.simulateLongPress() }
                                .buttonStyle(DSButtonStyle(kind: .secondary, compact: true))
                        }
                    }
                    .padding(16)

                    RowDivider()

                    HStack(spacing: 8) {
                        if simulator.isDemoPlaying {
                            Button {
                                simulator.stopDemo()
                            } label: {
                                Label("정지", systemImage: "stop.circle")
                            }
                            .buttonStyle(DSButtonStyle(kind: .secondary, compact: true))
                        } else {
                            Menu {
                                ForEach(HUDDemoScenario.allCases) { scenario in
                                    Button {
                                        simulator.runScriptedDemo(scenario: scenario)
                                    } label: {
                                        Label(scenario.label, systemImage: "play.circle")
                                    }
                                }
                            } label: {
                                Label("흐름 데모", systemImage: "play.circle")
                            }
                            .buttonStyle(DSButtonStyle(kind: .secondary, compact: true))
                        }

                        Button {
                            simulator.clearDisplay()
                        } label: {
                            Label("비우기", systemImage: "trash")
                        }
                        .buttonStyle(DSButtonStyle(kind: .secondary, compact: true))

                        Button {
                            showFullScreen = true
                        } label: {
                            Label("전체 화면", systemImage: "arrow.up.left.and.arrow.down.right")
                        }
                        .buttonStyle(DSButtonStyle(kind: .secondary, compact: true))
                    }
                    .padding(16)
                }
            }
        }
    }

    @ViewBuilder
    private var conversationControls: some View {
        RowDivider()

        VStack(alignment: .leading, spacing: 10) {
            Button {
                simulator.toggleReplyMode()
            } label: {
                Label(
                    simulator.replyMode
                        ? "내 답변 · \(simulator.langPair)"
                        : "내 답변", 
                    systemImage: "arrow.left.arrow.right"
                )
            }
            .buttonStyle(DSButtonStyle(kind: simulator.replyMode ? .primary : .secondary))

            HStack(spacing: 8) {
                Button {
                    simulator.requestReplySuggestions(manual: true)
                } label: {
                    Label(
                        simulator.replyAssistState.isLoading ? "생성 중…" : "추천 답변",
                        systemImage: "sparkles"
                    )
                }
                .buttonStyle(DSButtonStyle(kind: .secondary))
                .disabled(simulator.replyAssistState.isLoading)

                if simulator.replyAssistState.hasVisibleOverlay {
                    Button("닫기") {
                        simulator.dismissReplySuggestions()
                    }
                    .buttonStyle(DSButtonStyle(kind: .secondary, expand: false))
                }
            }

            HStack(spacing: 8) {
                Button {
                    simulator.requestInfoCard(manual: true)
                } label: {
                    Label(
                        simulator.infoCardState.isLoading ? "확인 중…" : "정보 카드",
                        systemImage: "info.bubble"
                    )
                }
                .buttonStyle(DSButtonStyle(kind: .secondary))
                .disabled(simulator.infoCardState.isLoading || !simulator.infoCardEnabled)

                if simulator.infoCardState.hasVisibleCard {
                    Button("닫기") {
                        simulator.dismissInfoCard()
                    }
                    .buttonStyle(DSButtonStyle(kind: .secondary, expand: false))
                }
            }

            if let card = simulator.infoCardState.card {
                VStack(alignment: .leading, spacing: 3) {
                    Text(card.sourceNote.isEmpty ? card.kind.label : "\(card.kind.label) · \(card.sourceNote)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(DS.textSecondary)
                    Text(card.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(DS.textPrimary)
                    Text(card.body)
                        .font(.system(size: 12))
                        .foregroundStyle(DS.textSecondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DS.surfaceMuted, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            if simulator.replyAssistState.hasVisibleOverlay {
                VStack(alignment: .leading, spacing: 6) {
                    Text("추천 답변")
                        .font(.system(size: 11.5))
                        .foregroundStyle(DS.textSecondary)
                    ForEach(simulator.replyAssistState.suggestions) { item in
                        let isSelected = simulator.replyAssistState.selectedIndex == item.index
                        Button {
                            simulator.selectSuggestedReply(index: item.index)
                        } label: {
                            HStack(spacing: 10) {
                                Text(isSelected ? "✓" : "#\(item.index)")
                                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                                    .foregroundStyle(isSelected ? DS.accent : DS.textTertiary)
                                    .frame(width: 22, alignment: .leading)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.pronunciationKo)
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(DS.textPrimary)
                                    Text("\(item.foreignText) · \(item.meaningKo)")
                                        .font(.system(size: 12))
                                        .foregroundStyle(DS.textSecondary)
                                        .lineLimit(2)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(
                                isSelected ? DS.accent.opacity(0.10) : DS.surfaceMuted,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .overlay {
                                if isSelected {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(DS.accent.opacity(0.4), lineWidth: 1)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }

    // MARK: - Section 3: Engine / Language / Pacing Settings

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title: "엔진 및 자막 설정")

            Card(padding: 0) {
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("음성 엔진")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(DS.textSecondary)
                        Picker("음성 엔진", selection: $simulator.selectedBackend) {
                            ForEach(ASRBackend.allCases) { backend in
                                Text(backend.displayName).tag(backend)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 10)

                    if simulator.selectedBackend == .apple {
                        RowDivider()
                        menuPickerRow("Apple 모드", selection: $simulator.appleMode) {
                            Text("반응 우선 (Dictation)").tag(AppleLiveMode.dictation)
                            Text("정확 우선 (Speech)").tag(AppleLiveMode.speech)
                        }
                    }

                    RowDivider()
                    menuPickerRow("입력 언어", selection: $simulator.sourceLanguage) {
                        ForEach(GlassesHUDSimulator.sourceLanguageOptions, id: \.self) { lang in
                            Text(lang).tag(lang)
                        }
                    }

                    RowDivider()
                    menuPickerRow("번역 언어", selection: $simulator.targetLanguage) {
                        ForEach(GlassesHUDSimulator.targetLanguageOptions, id: \.self) { lang in
                            Text(lang).tag(lang)
                        }
                    }

                    RowDivider()
                    menuPickerRow("발화 호흡", selection: $simulator.profile) {
                        Text("대화 (권장)").tag(StreamProfile.conversation)
                        Text("강의·회의").tag(StreamProfile.lecture)
                        Text("영상·연속").tag(StreamProfile.media)
                    }

                    RowDivider()
                    menuPickerRow("자막 방식", selection: $simulator.captionFlow) {
                        ForEach(HUDCaptionFlow.allCases) { flow in
                            Text(flow.label).tag(flow)
                        }
                    }

                    RowDivider()
                    menuPickerRow("자막 유지", selection: $simulator.captionHoldSec) {
                        Text("계속 표시").tag(0)
                        Text("5초 후 숨김").tag(5)
                        Text("8초 후 숨김").tag(8)
                        Text("15초 후 숨김").tag(15)
                        Text("30초 후 숨김").tag(30)
                    }

                    RowDivider()
                    menuPickerRow("안경 표시", selection: $simulator.displayMode) {
                        ForEach(HUDDisplayMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }

                    RowDivider()
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("전환 속도")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(DS.textPrimary)
                            Spacer()
                            Text(String(format: "%.1fx", simulator.readingSpeed))
                                .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(DS.textSecondary)
                        }
                        Slider(value: $simulator.readingSpeed, in: 0.5...4.0, step: 0.1)
                            .tint(DS.accent)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)

                    RowDivider()
                    toggleRow("임시 자막", isOn: $simulator.interimEnabled)

                    if conversationSupport.isEnabled {
                        RowDivider()
                        toggleRow("추천 답변 자동 표시", isOn: $simulator.replyAssistEnabled)

                        if simulator.replyAssistEnabled {
                            RowDivider()
                            toggleRow("중간자막 선행 생성", isOn: $simulator.speculativeReplyEnabled)

                            RowDivider()
                            menuPickerRow("추천 개수", selection: $simulator.replyAssistCount) {
                                Text("2개 (빠름)").tag(2)
                                Text("3개").tag(3)
                            }
                        }

                        RowDivider()
                        toggleRow("정보 카드 자동 표시", isOn: $simulator.infoCardEnabled)

                        if simulator.infoCardEnabled {
                            RowDivider()
                            toggleRow("웹 검색", isOn: $simulator.webSearchEnabled)
                        }
                    }
                }
            }
        }
    }

    private func menuPickerRow<SelectionValue: Hashable, Content: View>(
        _ title: String,
        selection: Binding<SelectionValue>,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(DS.textPrimary)
            Spacer(minLength: 8)
            Picker(title, selection: selection) {
                content()
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .tint(DS.accent)
        }
        .frame(minHeight: 48)
        .padding(.horizontal, 16)
    }

    private func toggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(DS.textPrimary)
            Spacer(minLength: 8)
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .tint(DS.accent)
        }
        .frame(minHeight: 48)
        .padding(.horizontal, 16)
    }

    // MARK: - Section 4: Segmentation & Event Inspector

    private var eventInspectorSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title: "이벤트")
            Card {
                DisclosureGroup(isExpanded: $showEventLogs) {
                    VStack(alignment: .leading, spacing: 0) {
                        if simulator.eventLogs.isEmpty {
                            Text("이벤트 없음")
                                .font(.system(size: 12))
                                .foregroundStyle(DS.textSecondary)
                                .padding(.vertical, 8)
                        } else {
                            ForEach(Array(simulator.eventLogs.prefix(20).enumerated()), id: \.element.id) { index, item in
                                if index > 0 {
                                    RowDivider()
                                }
                                eventLogRow(item)
                                    .padding(.vertical, 9)
                            }
                        }
                    }
                    .padding(.top, 10)
                } label: {
                    HStack(spacing: 6) {
                        Text("이벤트 기록")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(DS.textPrimary)
                        Text("\(simulator.eventLogs.count)")
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(DS.textTertiary)
                    }
                }
                .tint(DS.textSecondary)
            }
        }
    }

    private func eventLogRow(_ item: HUDEventLogItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Pill(text: item.kind == "final" ? "FINAL" : "INTERIM", tint: item.kind == "final" ? DS.success : DS.warning)
                Text("#\(item.segmentId)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(DS.textSecondary)
                if let ms = item.translateMs {
                    Text("\(ms)ms")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(DS.textSecondary)
                }
                Text("\(item.source.count)자")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(DS.textSecondary)
                Spacer(minLength: 4)
                Text(Self.timeFmt.string(from: item.timestamp))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(DS.textTertiary)
            }
            if !item.source.isEmpty {
                Text(item.source)
                    .font(.system(size: 12))
                    .foregroundStyle(DS.textSecondary)
                    .lineLimit(2)
            }
            if !item.translated.isEmpty {
                Text(item.translated)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(DS.textPrimary)
                    .lineLimit(2)
            }
        }
    }

    private var badgeColor: Color {
        if simulator.isLocalMicActive { return DS.success }
        if simulator.isDemoPlaying { return DS.info }
        if simulator.isMirroringExternal { return DS.accent }
        return DS.textSecondary
    }

    private var vadStatusLabel: String {
        if !simulator.isRealtimeActive {
            return simulator.isInterim ? "임시 자막" : "대기중"
        }
        if simulator.isInterim { return "임시 갱신" }
        return simulator.vadState == "speaking" ? "발화 감지" : "무음 대기"
    }
}

private struct GlassesHUDFullScreenModal: View {
    @ObservedObject var simulator: GlassesHUDSimulator
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 18) {
                HStack {
                    Text("MemoMind One · 600×350")
                        .font(.caption.monospaced())
                        .foregroundStyle(.green.opacity(0.75))
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .accessibilityLabel("닫기")
                }

                Spacer(minLength: 0)

                GlassesHUDCanvasView(snapshot: simulator.makeSnapshot())

                Spacer(minLength: 0)

                VStack(spacing: 12) {
                    HStack(spacing: 12) {
                        Button {
                            simulator.toggleLocalMic()
                        } label: {
                            Label(
                                simulator.isLocalMicActive ? "종료" : "마이크 듣기",
                                systemImage: simulator.isLocalMicActive ? "stop.fill" : "mic.fill"
                            )
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(simulator.isLocalMicActive ? .red : .green)

                        if simulator.isDemoPlaying {
                            Button {
                                simulator.stopDemo()
                            } label: {
                                Label("데모 정지", systemImage: "stop.circle")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .tint(.green)
                        } else {
                            Menu {
                                ForEach(HUDDemoScenario.allCases) { scenario in
                                    Button {
                                        simulator.runScriptedDemo(scenario: scenario)
                                    } label: {
                                        Label(scenario.label, systemImage: "play.circle")
                                    }
                                }
                            } label: {
                                Label("데모 재생", systemImage: "play.circle")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .tint(.green)
                        }

                        Button {
                            simulator.simulateDoublePress()
                        } label: {
                            Text(simulator.displayMode == .both ? "번역만" : "원문+번역")
                        }
                        .buttonStyle(.bordered)
                        .tint(.green)
                    }

                    HStack(spacing: 10) {
                        Text(String(format: "전환 %.1fx", simulator.readingSpeed))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.green.opacity(0.85))
                            .frame(width: 68, alignment: .leading)
                        Slider(value: $simulator.readingSpeed, in: 0.5...4.0, step: 0.1)
                            .tint(.green)
                        Text("표시 \(simulator.rollingQueue.count)/3")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.green.opacity(0.75))
                    }
                }
            }
            .padding()
        }
        .preferredColorScheme(.dark)
    }
}
