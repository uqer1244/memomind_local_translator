import SwiftUI
import UIKit

/// Pixel-faithful SwiftUI Canvas simulation of the MemoMind One 600x350 monochrome green GRAY_4 HUD.
/// Mirrors `web-plugin/glasses-renderer.js` coordinates, palette, typography, and 3-zone layout.
struct GlassesHUDCanvasView: View {
    let snapshot: HUDRenderSnapshot

    private static func green(_ g: Double) -> Color {
        Color(red: 0, green: g / 255.0, blue: 0)
    }

    private static func easeOutCubic(_ t: Double) -> Double {
        let clamped = max(0.0, min(1.0, t))
        return 1.0 - pow(1.0 - clamped, 3.0)
    }

    private static func greenLevelForAge(_ age: Int) -> Double {
        switch age {
        case ...0: return Double(0xFF)
        case 1: return Double(0xAA)
        default: return Double(0x66)
        }
    }

    var body: some View {
        Canvas { context, size in
            let w = GlassesHUDTextWrapper.logicalWidth
            let h = GlassesHUDTextWrapper.logicalHeight
            context.scaleBy(x: size.width / w, y: size.height / h)

            // Pure black waveguide canvas
            context.fill(Path(CGRect(x: 0, y: 0, width: w, height: h)), with: .color(.black))

            let padX = GlassesHUDTextWrapper.padX
            let maxTextWidth = GlassesHUDTextWrapper.maxTextWidth
            let isRecording = snapshot.phase == "recording"
            let isInterim = snapshot.isInterim
            let isSpeaking = snapshot.vadState == "speaking"

            let rawSource = snapshot.source.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawTranslated = snapshot.translated.trimmingCharacters(in: .whitespacesAndNewlines)
            let sourceText = isInterim && !rawSource.isEmpty && !rawSource.hasSuffix("…") ? "\(rawSource) …" : rawSource
            let translatedText = isInterim && !rawTranslated.isEmpty && !rawTranslated.hasSuffix("…") ? "\(rawTranslated) …" : rawTranslated
            let showBoth = snapshot.displayMode != .translation
            let mainColor = isInterim ? Self.green(0xCC) : Self.green(0xFF)
            let isRolling = snapshot.captionFlow == .rolling
            let rollingLines = isRolling ? snapshot.rollingLines : []
            let liveInterimSrc = snapshot.liveInterimSource.trimmingCharacters(in: .whitespacesAndNewlines)
            let liveInterimDst = snapshot.liveInterimTranslated.trimmingCharacters(in: .whitespacesAndNewlines)
            let replyAssist = snapshot.replyAssist

            if replyAssist.hasVisibleOverlay {
                // Top context cue (single dim line)
                if !replyAssist.contextPromptKo.isEmpty {
                    let cueFont = UIFont.systemFont(ofSize: 16, weight: .regular)
                    let cue = GlassesHUDTextWrapper.ellipsize(
                        replyAssist.contextPromptKo,
                        font: cueFont,
                        maxWidth: maxTextWidth
                    )
                    context.draw(
                        Text(cue)
                            .font(.system(size: 16, weight: .regular))
                            .foregroundColor(Self.green(0x66)),
                        at: CGPoint(x: padX, y: 24),
                        anchor: .leading
                    )
                }

                let shownReplies = Array(replyAssist.suggestions.prefix(3))
                let isThree = shownReplies.count >= 3
                let pronSize: CGFloat = isThree ? 24 : 28
                let meanSize: CGFloat = isThree ? 16 : 18
                let rowHeight: CGFloat = isThree ? 82 : 114
                let startY: CGFloat = isThree ? 72 : 96
                let pronFont = UIFont.systemFont(ofSize: pronSize, weight: .bold)
                let meanFont = UIFont.systemFont(ofSize: meanSize, weight: .medium)
                let textLeft = padX + 34
                let cardTextMaxW = maxTextWidth - 34

                for (idx, item) in shownReplies.enumerated() {
                    let baseY = startY + CGFloat(idx) * rowHeight
                    let isSelected = (replyAssist.selectedIndex == item.index)
                    let hasSelection = (replyAssist.selectedIndex != nil)

                    let pronG: Double
                    let meanG: Double
                    let markerText: String
                    if hasSelection {
                        if isSelected {
                            pronG = Double(0xFF)
                            meanG = Double(0xBB)
                            markerText = "✓"
                            let bar = Path(roundedRect: CGRect(x: padX - 11, y: baseY - 16, width: 4, height: 52), cornerRadius: 2)
                            context.fill(bar, with: .color(Self.green(0xFF)))
                        } else {
                            pronG = Double(0x44)
                            meanG = Double(0x33)
                            markerText = "\(item.index)"
                        }
                    } else {
                        pronG = Double(0xFF)
                        meanG = Double(0xAA)
                        markerText = "\(item.index)"
                    }

                    context.draw(
                        Text(markerText)
                            .font(.system(size: pronSize - 2, weight: .bold))
                            .foregroundColor(Self.green(pronG)),
                        at: CGPoint(x: padX, y: baseY),
                        anchor: .leading
                    )

                    let pronLine = GlassesHUDTextWrapper.ellipsize(
                        item.pronunciationKo,
                        font: pronFont,
                        maxWidth: cardTextMaxW
                    )
                    context.draw(
                        Text(pronLine)
                            .font(.system(size: pronSize, weight: .bold))
                            .foregroundColor(Self.green(pronG)),
                        at: CGPoint(x: textLeft, y: baseY),
                        anchor: .leading
                    )

                    let meanLine = GlassesHUDTextWrapper.ellipsize(
                        item.meaningKo,
                        font: meanFont,
                        maxWidth: cardTextMaxW
                    )
                    context.draw(
                        Text(meanLine)
                            .font(.system(size: meanSize, weight: .medium))
                            .foregroundColor(Self.green(meanG)),
                        at: CGPoint(x: textLeft, y: baseY + (isThree ? 26 : 32)),
                        anchor: .leading
                    )
                }
            } else if isRolling {
                // Optional trailing source strip (no divider)
                if showBoth && (!liveInterimSrc.isEmpty || !rawSource.isEmpty) {
                    let topSrc = liveInterimSrc.isEmpty ? rawSource : liveInterimSrc
                    let srcFont = UIFont.systemFont(ofSize: 18, weight: .regular)
                    let wrappedSrc = GlassesHUDTextWrapper.wrapAllLines(text: topSrc, font: srcFont, maxWidth: maxTextWidth)
                    if let latestSrcLine = wrappedSrc.last {
                        context.draw(
                            Text(latestSrcLine)
                                .font(.system(size: 18, weight: .regular))
                                .foregroundColor(Self.green(0x66)),
                            at: CGPoint(x: padX, y: 26),
                            anchor: .leading
                        )
                    }
                }

                // Confirmed 3-line deck with clipped slide-up & 3-tier age brightness
                if !rollingLines.isEmpty || (snapshot.scrollProgress < 1.0 && !snapshot.exitingLines.isEmpty) {
                    let fontSize: CGFloat = showBoth ? 31 : 34
                    let lineHeight: CGFloat = showBoth ? 56 : 64
                    let startY: CGFloat = showBoth ? 86 : 66
                    let zone2Top: CGFloat = showBoth ? 54 : 24
                    let zone2Bottom: CGFloat = 244
                    let sp = Self.easeOutCubic(snapshot.scrollProgress)
                    let ep = Self.easeOutCubic(snapshot.enterProgress)
                    let isScrolling = snapshot.scrollProgress < 1.0
                    let slideOffset = isScrolling ? CGFloat(1.0 - sp) * CGFloat(max(1, snapshot.scrollShiftCount)) * lineHeight : 0
                    let shownLines = Array(rollingLines.prefix(GlassesHUDSimulator.maxVisibleLines))
                    let shownCount = shownLines.count

                    context.drawLayer { layer in
                        layer.clip(to: Path(CGRect(x: 0, y: zone2Top, width: w, height: max(0, zone2Bottom - zone2Top))))

                        if isScrolling && !snapshot.exitingLines.isEmpty {
                            let exitCount = snapshot.exitingLines.count
                            let exitOpacity = max(0.0, 1.0 - sp)
                            for (eIdx, exiting) in snapshot.exitingLines.enumerated() {
                                let ey = startY - CGFloat(exitCount - eIdx) * lineHeight + slideOffset
                                let prevAge = snapshot.previousLineAges[exiting.id] ?? 2
                                layer.draw(
                                    Text(exiting.text)
                                        .font(.system(size: fontSize, weight: .bold))
                                        .foregroundColor(Self.green(Self.greenLevelForAge(prevAge)).opacity(exitOpacity)),
                                    at: CGPoint(x: padX, y: ey),
                                    anchor: .leading
                                )
                            }
                        }

                        for (i, item) in shownLines.enumerated() {
                            let targetAge = (shownCount - 1) - i
                            let targetG = Self.greenLevelForAge(targetAge)
                            let g: Double
                            if let prevAge = snapshot.previousLineAges[item.id] {
                                let prevG = Self.greenLevelForAge(prevAge)
                                let t = isScrolling ? sp : (snapshot.enterProgress < 1.0 ? ep : 1.0)
                                g = prevG + (targetG - prevG) * t
                            } else {
                                g = targetG
                            }

                            var y = startY + CGFloat(i) * lineHeight + slideOffset
                            let opacity: Double
                            if snapshot.enteringLineIds.contains(item.id) {
                                if isScrolling {
                                    opacity = 0.25 + 0.75 * sp
                                } else if snapshot.enterProgress < 1.0 {
                                    y += CGFloat(1.0 - ep) * 16.0
                                    opacity = 0.15 + 0.85 * ep
                                } else {
                                    opacity = 1.0
                                }
                            } else {
                                opacity = 1.0
                            }

                            if targetAge == 0 {
                                let bar = Path(roundedRect: CGRect(x: padX - 11, y: y - 14, width: 3.5, height: 28), cornerRadius: 1.5)
                                layer.fill(bar, with: .color(Self.green(0xFF).opacity(opacity)))
                            }
                            layer.draw(
                                Text(item.text)
                                    .font(.system(size: fontSize, weight: .bold))
                                    .foregroundColor(Self.green(g).opacity(opacity)),
                                at: CGPoint(x: padX, y: y),
                                anchor: .leading
                            )
                        }
                    }
                }

                // Live interim line (only when non-empty; no prefix, no divider, no placeholder)
                if !liveInterimDst.isEmpty {
                    let liveBody = liveInterimDst.hasSuffix("…") ? liveInterimDst : "\(liveInterimDst)…"
                    let liveFont = UIFont.systemFont(ofSize: 24, weight: .regular)
                    let wrapped = GlassesHUDTextWrapper.wrapAllLines(text: liveBody, font: liveFont, maxWidth: maxTextWidth)
                    if let tail = wrapped.last {
                        context.draw(
                            Text(tail)
                                .font(.system(size: 24, weight: .regular))
                                .foregroundColor(rollingLines.isEmpty ? Self.green(0xAA) : Self.green(0x88)),
                            at: CGPoint(x: padX, y: 294),
                            anchor: .leading
                        )
                    }
                }
            } else if showBoth && !sourceText.isEmpty && !translatedText.isEmpty {
                let srcFont = UIFont.systemFont(ofSize: 22, weight: .medium)
                let srcLines = GlassesHUDTextWrapper.wrapTextLines(text: sourceText, font: srcFont, maxWidth: maxTextWidth, maxLines: 2)
                var y: CGFloat = 66
                for line in srcLines {
                    context.draw(
                        Text(line)
                            .font(.system(size: 22, weight: .medium))
                            .foregroundColor(Self.green(0x66)),
                        at: CGPoint(x: padX, y: y),
                        anchor: .leading
                    )
                    y += 30
                }
                y += 28

                let dstFont = UIFont.systemFont(ofSize: 34, weight: .bold)
                let dstLines = GlassesHUDTextWrapper.wrapTextLines(text: translatedText, font: dstFont, maxWidth: maxTextWidth, maxLines: 4)
                for line in dstLines {
                    context.draw(
                        Text(line)
                            .font(.system(size: 34, weight: .bold))
                            .foregroundColor(mainColor),
                        at: CGPoint(x: padX, y: y),
                        anchor: .leading
                    )
                    y += 46
                }
            } else if !sourceText.isEmpty || !translatedText.isEmpty {
                let mainText = translatedText.isEmpty ? sourceText : translatedText
                let dstFont = UIFont.systemFont(ofSize: 36, weight: .bold)
                let lines = GlassesHUDTextWrapper.wrapTextLines(text: mainText, font: dstFont, maxWidth: maxTextWidth, maxLines: 5)
                let lineHeight: CGFloat = 50
                let totalH = CGFloat(lines.count) * lineHeight
                var y = max(44, (175 - totalH / 2 + lineHeight / 2).rounded())
                for line in lines {
                    context.draw(
                        Text(line)
                            .font(.system(size: 36, weight: .bold))
                            .foregroundColor(mainColor),
                        at: CGPoint(x: padX, y: y),
                        anchor: .leading
                    )
                    y += lineHeight
                }
            }

            // Subtle loading indicator while waiting for first streamed reply line
            if replyAssist.isLoading && !replyAssist.hasVisibleOverlay {
                context.draw(
                    Text("추천 답변 생성 중…")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(Self.green(0x77)),
                    at: CGPoint(x: padX, y: 294),
                    anchor: .leading
                )
            }

            // Bottom mic level bar (only while recording)
            if isRecording {
                let level = max(0.0, min(1.0, snapshot.rms * 9.0))
                let barY: CGFloat = 338
                let barH: CGFloat = 4
                context.fill(
                    Path(CGRect(x: padX, y: barY, width: maxTextWidth, height: barH)),
                    with: .color(Self.green(0x33))
                )
                let fillW = (maxTextWidth * level).rounded()
                if fillW > 0 {
                    context.fill(
                        Path(CGRect(x: padX, y: barY, width: fillW, height: barH)),
                        with: .color(isSpeaking ? Self.green(0xFF) : Self.green(0x77))
                    )
                }
            }
        }
        .aspectRatio(600.0 / 350.0, contentMode: .fit)
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color(red: 0, green: 0.45, blue: 0), lineWidth: 1.5)
        )
        .shadow(color: Color.green.opacity(0.18), radius: 10, y: 2)
    }
}

struct GlassesHUDSimulatorView: View {
    @ObservedObject var simulator: GlassesHUDSimulator
    @State private var showFullScreen: Bool = false
    @State private var showEventLogs: Bool = true

    private static let timeFmt: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()

    var body: some View {
        NavigationStack {
            List {
                previewSection
                controlsSection
                settingsSection
                eventInspectorSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("안경 HUD")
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
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("600×350 GRAY_4 시뮬레이터")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(simulator.activeSourceBadge)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(badgeColor.opacity(0.16), in: Capsule())
                        .foregroundStyle(badgeColor)
                }

                GlassesHUDCanvasView(snapshot: simulator.makeSnapshot())

                // VAD meter
                HStack(spacing: 10) {
                    Text(vadStatusLabel)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(simulator.vadState == "speaking" ? .green : .secondary)
                        .frame(width: 78, alignment: .leading)

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color(.tertiarySystemFill))
                            Capsule()
                                .fill(simulator.vadState == "speaking" ? Color.green : Color.secondary.opacity(0.5))
                                .frame(width: max(0, min(1, simulator.rms * 9.0)) * geo.size.width)
                                .animation(.linear(duration: 0.1), value: simulator.rms)
                        }
                    }
                    .frame(height: 6)

                    Text("표시 \(simulator.rollingQueue.count)/3")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                if !simulator.notice.isEmpty {
                    Text(simulator.notice)
                        .font(.caption)
                        .foregroundStyle(simulator.noticeIsError ? .red : .secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Section 2: Action & Temple Button Controls

    private var controlsSection: some View {
        Section("조작") {
            HStack(spacing: 10) {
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
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(simulator.isLocalMicActive ? .red : .green)
                .disabled(simulator.isStartingOrStopping)

                if simulator.isLocalMicActive {
                    Button("취소", role: .destructive) {
                        simulator.stopLocalMic(cancel: true)
                    }
                    .buttonStyle(.bordered)
                    .disabled(simulator.isStartingOrStopping)
                }
            }

            Button {
                simulator.toggleReplyMode()
            } label: {
                Label(
                    simulator.replyMode
                        ? "내 답변 모드 · \(simulator.langPair) (해제)"
                        : "내 답변 전환 · 꺼짐",
                    systemImage: "arrow.left.arrow.right"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(simulator.replyMode ? .orange : .accentColor)

            // Conversation reply-suggestion controls
            HStack(spacing: 8) {
                Button {
                    simulator.requestReplySuggestions(manual: true)
                } label: {
                    Label(
                        simulator.replyAssistState.isLoading ? "추천 생성 중…" : "추천 답변 생성",
                        systemImage: "sparkles"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.green)
                .disabled(simulator.replyAssistState.isLoading)

                if simulator.replyAssistState.hasVisibleOverlay {
                    Button("닫기") {
                        simulator.dismissReplySuggestions()
                    }
                    .buttonStyle(.bordered)
                }
            }

            if simulator.replyAssistState.hasVisibleOverlay {
                VStack(alignment: .leading, spacing: 6) {
                    Text("추천 후보 (눌러서 선택 테스트 · 발음대로 말하면 자동 선택)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    ForEach(simulator.replyAssistState.suggestions) { item in
                        let isSelected = simulator.replyAssistState.selectedIndex == item.index
                        Button {
                            simulator.selectSuggestedReply(index: item.index)
                        } label: {
                            HStack(spacing: 8) {
                                Text(isSelected ? "✓" : "#\(item.index)")
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(isSelected ? .green : .secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.pronunciationKo)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text("\(item.foreignText) · \(item.meaningKo)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 4)
                            .padding(.horizontal, 8)
                            .background(
                                (isSelected ? Color.green : Color(.tertiarySystemFill)).opacity(isSelected ? 0.16 : 0.6),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }

            // Temple gesture buttons
            VStack(alignment: .leading, spacing: 6) {
                Text("안경 버튼 시뮬레이션")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button { simulator.simulateSinglePress() } label: {
                        Text("1회")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    Button { simulator.simulateDoublePress() } label: {
                        Text("2회")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    Button { simulator.simulateLongPress() } label: {
                        Text("길게")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(.vertical, 2)

            HStack(spacing: 8) {
                if simulator.isDemoPlaying {
                    Button {
                        simulator.stopDemo()
                    } label: {
                        Label("정지", systemImage: "stop.circle")
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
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
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }

                Button {
                    simulator.clearDisplay()
                } label: {
                    Label("비우기", systemImage: "trash")
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button {
                    showFullScreen = true
                } label: {
                    Label("전체 화면", systemImage: "arrow.up.left.and.arrow.down.right")
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .font(.caption)
        }
    }

    // MARK: - Section 3: Engine / Language / Pacing Settings

    private var settingsSection: some View {
        Section("엔진 및 자막 설정") {
            Picker("음성 엔진", selection: $simulator.selectedBackend) {
                ForEach(ASRBackend.allCases) { backend in
                    Text(backend.displayName).tag(backend)
                }
            }

            if simulator.selectedBackend == .apple {
                Picker("Apple 모드", selection: $simulator.appleMode) {
                    Text("반응 우선 (Dictation)").tag(AppleLiveMode.dictation)
                    Text("정확 우선 (Speech)").tag(AppleLiveMode.speech)
                }
            }

            Picker("입력 언어", selection: $simulator.sourceLanguage) {
                ForEach(GlassesHUDSimulator.sourceLanguageOptions, id: \.self) { lang in
                    Text(lang).tag(lang)
                }
            }

            Picker("번역 언어", selection: $simulator.targetLanguage) {
                ForEach(GlassesHUDSimulator.targetLanguageOptions, id: \.self) { lang in
                    Text(lang).tag(lang)
                }
            }

            Picker("발화 호흡", selection: $simulator.profile) {
                Text("대화 (권장)").tag(StreamProfile.conversation)
                Text("강의·회의").tag(StreamProfile.lecture)
                Text("영상·연속").tag(StreamProfile.media)
            }

            Picker("자막 방식", selection: $simulator.captionFlow) {
                ForEach(HUDCaptionFlow.allCases) { flow in
                    Text(flow.label).tag(flow)
                }
            }

            Picker("자막 유지", selection: $simulator.captionHoldSec) {
                Text("계속 표시").tag(0)
                Text("5초 후 숨김").tag(5)
                Text("8초 후 숨김").tag(8)
                Text("15초 후 숨김").tag(15)
                Text("30초 후 숨김").tag(30)
            }

            Picker("안경 표시", selection: $simulator.displayMode) {
                ForEach(HUDDisplayMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("전환 속도")
                    Spacer()
                    Text(String(format: "%.1fx", simulator.readingSpeed))
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Slider(value: $simulator.readingSpeed, in: 0.5...4.0, step: 0.1)
            }

            Toggle("임시 자막 (Zone 3)", isOn: $simulator.interimEnabled)

            Toggle("질문 시 추천 답변 자동 표시", isOn: $simulator.replyAssistEnabled)

            if simulator.replyAssistEnabled {
                Toggle("질문 중간자막 선행 생성", isOn: $simulator.speculativeReplyEnabled)
            }

            Picker("추천 개수", selection: $simulator.replyAssistCount) {
                Text("2개 (빠름)").tag(2)
                Text("3개").tag(3)
            }
        }
    }

    // MARK: - Section 4: Segmentation & Event Inspector

    private var eventInspectorSection: some View {
        Section {
            DisclosureGroup("실시간 이벤트 기록 (\(simulator.eventLogs.count))", isExpanded: $showEventLogs) {
                if simulator.eventLogs.isEmpty {
                    Text("아직 수신된 interim / final 이벤트가 없습니다.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                } else {
                    ForEach(simulator.eventLogs.prefix(20)) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(item.kind == "final" ? "FINAL" : "INTERIM")
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        (item.kind == "final" ? Color.green : Color.orange).opacity(0.16),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(item.kind == "final" ? .green : .orange)
                                Text("#\(item.segmentId)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                if let ms = item.translateMs {
                                    Text("\(ms)ms")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Text("\(item.source.count)자")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(Self.timeFmt.string(from: item.timestamp))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }
                            if !item.source.isEmpty {
                                Text(item.source)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            if !item.translated.isEmpty {
                                Text(item.translated)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(2)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    private var badgeColor: Color {
        if simulator.isLocalMicActive { return .green }
        if simulator.isDemoPlaying { return .blue }
        if simulator.isMirroringExternal { return .purple }
        return .secondary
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
