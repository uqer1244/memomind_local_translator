import ActivityKit
import WidgetKit
import SwiftUI

struct MemoASRLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MemoASRActivityAttributes.self) { context in
            LockScreenLiveView(
                state: context.state,
                port: context.attributes.port
            )
            .widgetURL(URL(string: "memoasrspike://open"))
        } dynamicIsland: { context in
            let state = context.state
            let hasLive = !state.liveInterimTranslated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let tint = phaseColor(state.phase)
            let pair = resolvedLangPair(state)

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading, priority: 1) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Image(systemName: phaseIcon(state.phase))
                                .symbolRenderingMode(.hierarchical)
                                .font(.headline.weight(.semibold))
                                .foregroundStyle(tint)
                            Text(expandedStatusTitle(state))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }

                        HStack(spacing: 6) {
                            HStack(spacing: 3) {
                                Image(systemName: "location.fill")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(state.isGPSActive ? .green : .gray.opacity(0.55))
                                Text("GPS")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(state.isGPSActive ? .white.opacity(0.78) : .secondary)
                            }
                            if !state.isServerRunning {
                                Text("SRV OFF")
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 0.5)
                                    .background(Color.red.opacity(0.24), in: Capsule())
                                    .foregroundStyle(.red)
                            }
                            if state.thermalState != "nominal" {
                                Text(state.thermalState.uppercased())
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 0.5)
                                    .background(thermalColor(state.thermalState).opacity(0.24), in: Capsule())
                                    .foregroundStyle(thermalColor(state.thermalState))
                            }
                        }
                    }
                    .padding(.leading, 8)
                    .padding(.top, 4)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(primaryMetricText(state, hasLive: hasLive))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(tint)
                            .contentTransition(.numericText())
                            .lineLimit(1)
                        Text(secondaryMetricText(state, pair: pair))
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.trailing, 8)
                    .padding(.top, 4)
                }

                DynamicIslandExpandedRegion(.bottom, priority: 1) {
                    ExpandedCaptionCard(
                        state: state,
                        hasLive: hasLive,
                        tint: tint
                    )
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                }
            } compactLeading: {
                Image(systemName: phaseIcon(state.phase))
                    .symbolRenderingMode(.hierarchical)
                    .imageScale(.medium)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(tint)
            } compactTrailing: {
                Text(compactTrailingText(state, hasLive: hasLive))
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .allowsTightening(true)
                    .padding(.trailing, 2)
            } minimal: {
                Image(systemName: phaseIcon(state.phase))
                    .symbolRenderingMode(.hierarchical)
                    .imageScale(.medium)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(tint)
            }
            .keylineTint(tint.opacity(0.65))
            .widgetURL(URL(string: "memoasrspike://open"))
        }
    }

    // Strictly 2-4 chars to stay readable inside the 36pt Dynamic Island compact capsule.
    private func compactTrailingText(
        _ state: MemoASRActivityAttributes.ContentState,
        hasLive: Bool
    ) -> String {
        if hasLive || state.phase == "recording" {
            return "LIVE"
        }
        switch state.phase {
        case "unloaded": return "로딩전"
        case "loading": return "로딩"
        case "ready", "done": return "대기"
        case "processing", "transcribing": return "처리"
        case "error": return "오류"
        default: return "대기"
        }
    }
}

private struct LockScreenLiveView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    let state: MemoASRActivityAttributes.ContentState
    let port: Int

    var body: some View {
        let hasLive = !state.liveInterimTranslated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let tint = phaseColor(state.phase)
        let effectiveTint = isLuminanceReduced ? Color.primary.opacity(0.75) : tint
        let pair = resolvedLangPair(state)
        let fillOpacity: Double = isLuminanceReduced ? 0.04 : (colorScheme == .dark ? 0.09 : 0.05)
        let strokeOpacity: Double = isLuminanceReduced ? 0.04 : 0.06

        VStack(alignment: .leading, spacing: 10) {
            // Compact 1-line header (Apple HIG standard glanceable row)
            HStack(spacing: 6) {
                Image(systemName: phaseIcon(state.phase))
                    .symbolRenderingMode(.hierarchical)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(effectiveTint)
                Text(state.statusLabel)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Image(systemName: "location.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(state.isGPSActive
                                     ? (isLuminanceReduced ? Color.primary.opacity(0.6) : Color.green)
                                     : Color.secondary.opacity(0.45))
                    .accessibilityLabel(state.isGPSActive ? "GPS 활성" : "GPS 비활성")
                if !state.isServerRunning {
                    Text("SRV OFF")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.red.opacity(0.20), in: Capsule())
                        .foregroundStyle(.red)
                }
                if state.thermalState != "nominal" {
                    Text(state.thermalState.uppercased())
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(thermalColor(state.thermalState).opacity(0.20), in: Capsule())
                        .foregroundStyle(thermalColor(state.thermalState))
                }
                Spacer(minLength: 4)
                if !pair.isEmpty {
                    Text(pair)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if shouldShowLockScreenMetric(state, hasLive: hasLive) {
                    Text(primaryMetricText(state, hasLive: hasLive))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(effectiveTint)
                        .contentTransition(.numericText())
                        .lineLimit(1)
                }
            }

            // Confirmed-over-unconfirmed chronological caption card
            LockScreenCaptionCard(
                state: state,
                hasLive: hasLive,
                tint: tint,
                isLuminanceReduced: isLuminanceReduced,
                fillOpacity: fillOpacity,
                strokeOpacity: strokeOpacity
            )
        }
        .padding(14)
    }
}

private struct LockScreenCaptionCard: View {
    let state: MemoASRActivityAttributes.ContentState
    let hasLive: Bool
    let tint: Color
    let isLuminanceReduced: Bool
    let fillOpacity: Double
    let strokeOpacity: Double

    var body: some View {
        let liveSrc = state.liveInterimSource.trimmingCharacters(in: .whitespacesAndNewlines)
        let liveTr = state.liveInterimTranslated.trimmingCharacters(in: .whitespacesAndNewlines)
        let liveDisplay = liveTr.hasSuffix("…") ? liveTr : "\(liveTr)…"
        let confirmed = Array(state.recentCaptions.prefix(hasLive ? 2 : 3).reversed())
        let fallbackSrc = state.recentCaptions.first?.source.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? state.lastTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        let topSource = !liveSrc.isEmpty ? liveSrc : fallbackSrc
        let fallbackTr = state.lastTranslation.trimmingCharacters(in: .whitespacesAndNewlines)

        VStack(alignment: .leading, spacing: 4) {
            if !topSource.isEmpty && (!confirmed.isEmpty || hasLive || !fallbackTr.isEmpty) {
                Text(topSource)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !confirmed.isEmpty || hasLive {
                ForEach(Array(confirmed.enumerated()), id: \.element.id) { idx, item in
                    let isLatestConfirmed = idx == confirmed.count - 1
                    let text = item.translated.isEmpty ? item.source : item.translated
                    Text(text)
                        .font(isLatestConfirmed ? .callout.weight(.semibold) : .subheadline.weight(.medium))
                        .foregroundStyle(isLatestConfirmed
                                         ? Color.primary
                                         : Color.primary.opacity(isLuminanceReduced ? 0.55 : 0.72))
                        .lineLimit(isLatestConfirmed && !hasLive && confirmed.count <= 2 ? 2 : 1)
                        .lineSpacing(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if hasLive {
                    if !confirmed.isEmpty {
                        Rectangle()
                            .fill(Color.primary.opacity(isLuminanceReduced ? 0.08 : 0.14))
                            .frame(height: 0.5)
                            .padding(.vertical, 1)
                    }
                    HStack(alignment: .center, spacing: 6) {
                        Text("LIVE")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                isLuminanceReduced ? Color.primary.opacity(0.14) : tint.opacity(0.18),
                                in: Capsule()
                            )
                            .foregroundStyle(isLuminanceReduced ? Color.primary.opacity(0.75) : tint)
                        Text(liveDisplay)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color.primary.opacity(isLuminanceReduced ? 0.65 : 0.84))
                            .lineLimit(2)
                            .lineSpacing(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else if !fallbackTr.isEmpty || !fallbackSrc.isEmpty {
                Text(!fallbackTr.isEmpty ? fallbackTr : fallbackSrc)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                let emptyText: String = {
                    if state.phase == "recording" { return "말씀을 인식하는 중…" }
                    if state.modelReady { return "실시간 번역 대기 중" }
                    return "모델 로드 대기 중"
                }()
                Text(emptyText)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(fillOpacity))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(strokeOpacity), lineWidth: 0.5)
                }
        }
    }
}

private struct ExpandedCaptionCard: View {
    let state: MemoASRActivityAttributes.ContentState
    let hasLive: Bool
    let tint: Color

    var body: some View {
        let liveSrc = state.liveInterimSource.trimmingCharacters(in: .whitespacesAndNewlines)
        let liveTr = state.liveInterimTranslated.trimmingCharacters(in: .whitespacesAndNewlines)
        let liveDisplay = liveTr.hasSuffix("…") ? liveTr : "\(liveTr)…"
        // Strictly budget lines to fit within Apple's 144pt Expanded Dynamic Island height.
        let confirmed = Array(state.recentCaptions.prefix(hasLive ? 1 : 2).reversed())
        let fallbackSrc = state.recentCaptions.first?.source.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? state.lastTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        let topSource = !liveSrc.isEmpty ? liveSrc : fallbackSrc
        let fallbackTr = state.lastTranslation.trimmingCharacters(in: .whitespacesAndNewlines)

        VStack(alignment: .leading, spacing: 3) {
            if !topSource.isEmpty && (!confirmed.isEmpty || hasLive || !fallbackTr.isEmpty) {
                Text(topSource)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !confirmed.isEmpty || hasLive {
                ForEach(Array(confirmed.enumerated()), id: \.element.id) { idx, item in
                    let isLatestConfirmed = idx == confirmed.count - 1
                    let text = item.translated.isEmpty ? item.source : item.translated
                    Text(text)
                        .font(isLatestConfirmed ? .callout.weight(.semibold) : .subheadline.weight(.medium))
                        .foregroundStyle(isLatestConfirmed ? Color.white : Color.white.opacity(0.72))
                        .lineLimit(isLatestConfirmed && !hasLive && confirmed.count == 1 ? 2 : 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if hasLive {
                    if !confirmed.isEmpty {
                        Rectangle()
                            .fill(Color.white.opacity(0.14))
                            .frame(height: 0.5)
                            .padding(.vertical, 1)
                    }
                    HStack(alignment: .center, spacing: 6) {
                        Text("LIVE")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(tint.opacity(0.22), in: Capsule())
                            .foregroundStyle(tint)
                        Text(liveDisplay)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color.white.opacity(0.84))
                            .lineLimit(confirmed.isEmpty ? 2 : 1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else if !fallbackTr.isEmpty || !fallbackSrc.isEmpty {
                Text(!fallbackTr.isEmpty ? fallbackTr : fallbackSrc)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                let emptyText: String = {
                    if state.phase == "recording" { return "말씀을 인식하는 중…" }
                    if state.modelReady { return "실시간 번역 대기 중" }
                    return "모델 로드 대기 중"
                }()
                Text(emptyText)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(0.09))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
                }
        }
    }
}

private func shouldShowLockScreenMetric(_ state: MemoASRActivityAttributes.ContentState, hasLive: Bool) -> Bool {
    hasLive
        || state.phase == "recording"
        || state.lastLatencyMs > 0
        || (state.phase == "done" && state.requestCount > 0)
}

private func resolvedLangPair(_ state: MemoASRActivityAttributes.ContentState) -> String {
    if !state.liveLangPair.isEmpty {
        return state.liveLangPair
    }
    if let pair = state.recentCaptions.first?.langPair, !pair.isEmpty {
        return pair
    }
    let src = shortLangTag(state.language)
    let dst = shortLangTag(state.targetLanguage)
    if !dst.isEmpty && dst != src {
        return "\(src.isEmpty ? "AUTO" : src)→\(dst)"
    }
    return src
}

private func shortLangTag(_ raw: String) -> String {
    switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "korean", "ko", "ko-kr": return "KO"
    case "english", "en", "en-us", "en-gb": return "EN"
    case "japanese", "ja", "ja-jp": return "JA"
    case "chinese", "zh", "zh-cn", "zh-hans": return "ZH"
    case "spanish", "es": return "ES"
    case "french", "fr": return "FR"
    case "german", "de": return "DE"
    case "auto": return "AUTO"
    case "off", "none", "": return ""
    default: return String(raw.prefix(4)).uppercased()
    }
}

private func phaseColor(_ phase: String) -> Color {
    switch phase {
    case "unloaded": return .secondary
    case "loading": return .orange
    case "ready": return .cyan
    case "recording": return .red
    case "processing", "transcribing": return .purple
    case "done": return .green
    case "error": return .red
    default: return .cyan
    }
}

private func thermalColor(_ thermal: String) -> Color {
    switch thermal {
    case "fair": return .yellow
    case "serious": return .orange
    case "critical": return .red
    default: return .secondary
    }
}

private func phaseIcon(_ phase: String) -> String {
    switch phase {
    case "unloaded": return "cpu"
    case "loading": return "arrow.down.circle.fill"
    case "ready": return "cpu"
    case "recording": return "mic.circle.fill"
    case "processing", "transcribing": return "waveform.circle.fill"
    case "done": return "checkmark.circle.fill"
    case "error": return "exclamationmark.triangle.fill"
    default: return "cpu"
    }
}

private func formatRAM(_ mb: Int) -> String {
    String(format: "%.1fG", Double(mb) / 1024.0)
}

private func primaryMetricText(_ state: MemoASRActivityAttributes.ContentState, hasLive: Bool) -> String {
    if hasLive && state.lastLatencyMs <= 0 {
        return "LIVE"
    }
    if state.lastLatencyMs > 0 {
        if state.lastLatencyMs >= 1000 {
            return String(format: "%.1fs", Double(state.lastLatencyMs) / 1000.0)
        }
        return "\(state.lastLatencyMs)ms"
    }
    if state.phase == "done" && state.requestCount > 0 {
        return "0ms"
    }
    if state.phase == "recording" {
        return "LIVE"
    }
    return state.modelReady ? "대기" : "로딩전"
}

private func expandedStatusTitle(_ state: MemoASRActivityAttributes.ContentState) -> String {
    switch state.phase {
    case "recording": return "실시간 듣기"
    case "done": return "처리 완료"
    case "processing", "transcribing": return "처리중"
    case "ready": return "대기중"
    case "loading": return "로딩중"
    case "unloaded": return "로딩전"
    case "error": return "오류"
    default:
        let raw = state.statusLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? "대기중" : String(raw.prefix(6))
    }
}

private func secondaryMetricText(_ state: MemoASRActivityAttributes.ContentState, pair: String) -> String {
    if !pair.isEmpty {
        return "\(pair) · \(formatRAM(state.availableMemoryMB))"
    }
    return formatRAM(state.availableMemoryMB)
}

#if DEBUG
private extension MemoASRActivityAttributes {
    static var preview: MemoASRActivityAttributes {
        MemoASRActivityAttributes(port: 18649)
    }
}

private extension MemoASRActivityAttributes.ContentState {
    static var liveStreaming: MemoASRActivityAttributes.ContentState {
        MemoASRActivityAttributes.ContentState(
            phase: "recording",
            statusLabel: "실시간 듣기",
            isServerRunning: true,
            isGPSActive: true,
            modelReady: true,
            language: "Japanese",
            heartbeatCount: 42,
            requestCount: 12,
            lastLatencyMs: 820,
            lastRTFx: 4.2,
            availableMemoryMB: 3174,
            thermalState: "nominal",
            lastTranscript: "明日の会議は午後3時から始まります。",
            tailscaleIP: "100.64.0.1",
            targetLanguage: "Korean",
            lastTranslation: "내일 회의는 오후 3시에 시작합니다.",
            recentCaptions: [
                .init(
                    id: 2,
                    source: "Please join on time.",
                    translated: "제시간에 참석해 주세요.",
                    langPair: "EN→KO"
                ),
                .init(
                    id: 1,
                    source: "明日の会議は午後3時から始まります。",
                    translated: "내일 회의는 오후 3시에 시작합니다.",
                    langPair: "JA→KO"
                ),
            ],
            liveInterimSource: "The next train arrives in five",
            liveInterimTranslated: "다음 열차는 5분 후에 도착합",
            liveLangPair: "EN→KO"
        )
    }

    static var completed: MemoASRActivityAttributes.ContentState {
        MemoASRActivityAttributes.ContentState(
            phase: "done",
            statusLabel: "처리완료 · 대기중",
            isServerRunning: true,
            isGPSActive: true,
            modelReady: true,
            language: "Japanese",
            heartbeatCount: 88,
            requestCount: 27,
            lastLatencyMs: 1258,
            lastRTFx: 2.5,
            availableMemoryMB: 3174,
            thermalState: "nominal",
            lastTranscript: "明日の会議は午後3時から始まります。",
            tailscaleIP: "100.64.0.1",
            targetLanguage: "Korean",
            lastTranslation: "내일 회의는 오후 3시에 시작합니다.",
            recentCaptions: [
                .init(
                    id: 3,
                    source: "明日の会議は午後3時から始まります。",
                    translated: "내일 회의는 오후 3시에 시작합니다.",
                    langPair: "JA→KO"
                ),
            ],
            liveLangPair: "JA→KO"
        )
    }

    static var loading: MemoASRActivityAttributes.ContentState {
        MemoASRActivityAttributes.ContentState(
            phase: "loading",
            statusLabel: "로딩중 64%",
            isServerRunning: true,
            isGPSActive: false,
            modelReady: false,
            language: "Auto",
            heartbeatCount: 3,
            requestCount: 0,
            lastLatencyMs: 0,
            lastRTFx: 0,
            availableMemoryMB: 2840,
            thermalState: "nominal",
            lastTranscript: "",
            tailscaleIP: "100.64.0.1",
            targetLanguage: "Korean"
        )
    }

    static var error: MemoASRActivityAttributes.ContentState {
        MemoASRActivityAttributes.ContentState(
            phase: "error",
            statusLabel: "오류",
            isServerRunning: false,
            isGPSActive: true,
            modelReady: false,
            language: "English",
            heartbeatCount: 14,
            requestCount: 4,
            lastLatencyMs: 0,
            lastRTFx: 0,
            availableMemoryMB: 1920,
            thermalState: "serious",
            lastTranscript: "",
            tailscaleIP: "100.64.0.1",
            targetLanguage: "Korean"
        )
    }
}

#Preview("Lock Screen", as: .content, using: MemoASRActivityAttributes.preview) {
    MemoASRLiveActivity()
} contentStates: {
    MemoASRActivityAttributes.ContentState.liveStreaming
    MemoASRActivityAttributes.ContentState.completed
    MemoASRActivityAttributes.ContentState.loading
    MemoASRActivityAttributes.ContentState.error
}

#Preview("Dynamic Island Expanded", as: .dynamicIsland(.expanded), using: MemoASRActivityAttributes.preview) {
    MemoASRLiveActivity()
} contentStates: {
    MemoASRActivityAttributes.ContentState.liveStreaming
    MemoASRActivityAttributes.ContentState.completed
    MemoASRActivityAttributes.ContentState.error
}

#Preview("Dynamic Island Compact", as: .dynamicIsland(.compact), using: MemoASRActivityAttributes.preview) {
    MemoASRLiveActivity()
} contentStates: {
    MemoASRActivityAttributes.ContentState.liveStreaming
    MemoASRActivityAttributes.ContentState.completed
    MemoASRActivityAttributes.ContentState.loading
}

#Preview("Dynamic Island Minimal", as: .dynamicIsland(.minimal), using: MemoASRActivityAttributes.preview) {
    MemoASRLiveActivity()
} contentStates: {
    MemoASRActivityAttributes.ContentState.liveStreaming
    MemoASRActivityAttributes.ContentState.completed
}
#endif
