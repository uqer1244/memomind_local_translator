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
            let tint = phaseColor(state.phase)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading, priority: 1) {
                    HStack(spacing: 7) {
                        Image(systemName: phaseIcon(state.phase))
                            .symbolRenderingMode(.hierarchical)
                            .font(.system(size: 21, weight: .semibold))
                            .foregroundStyle(tint)
                        Text(state.statusLabel)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    .padding(.leading, 8)
                    .padding(.top, 4)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(primaryMetricText(state))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(tint)
                            .contentTransition(.numericText())
                            .lineLimit(1)
                        Text(secondaryMetricText(state))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.trailing, 8)
                    .padding(.top, 4)
                }

                DynamicIslandExpandedRegion(.bottom, priority: 1) {
                    VStack(alignment: .leading, spacing: 7) {
                        VStack(alignment: .leading, spacing: 6) {
                            if let latest = state.recentCaptions.first {
                                ExpandedLatestCaptionBlock(source: latest.source, translated: latest.translated)
                                if state.recentCaptions.count > 1 {
                                    let prev = state.recentCaptions[1]
                                    Divider().overlay(Color.white.opacity(0.12))
                                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                                        if !prev.langPair.isEmpty {
                                            Text(prev.langPair)
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(.cyan.opacity(0.85))
                                                .lineLimit(1)
                                        }
                                        Text(prev.translated.isEmpty ? prev.source : prev.translated)
                                            .font(.caption)
                                            .foregroundStyle(.white.opacity(0.72))
                                            .lineLimit(1)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            } else if !state.lastTranslation.isEmpty || !state.lastTranscript.isEmpty {
                                ExpandedLatestCaptionBlock(source: state.lastTranscript, translated: state.lastTranslation)
                            } else {
                                Text(state.modelReady ? "요청 대기 중" : "CoreML 모델 로드 대기 중")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background {
                            ContainerRelativeShape()
                                .fill(Color.white.opacity(0.09))
                                .overlay {
                                    ContainerRelativeShape()
                                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
                                }
                        }

                        HStack(spacing: 10) {
                            StatusDotLabel(
                                text: "GPS",
                                color: state.isGPSActive ? .green : .gray,
                                textColor: state.isGPSActive ? .white.opacity(0.82) : .secondary
                            )
                            Text(formatRAM(state.availableMemoryMB))
                                .font(.caption2.monospacedDigit().weight(.medium))
                                .foregroundStyle(.secondary)
                            if state.lastRTFx > 0 {
                                Text(String(format: "%.1fx", state.lastRTFx))
                                    .font(.caption2.monospacedDigit().weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                            if !state.isServerRunning {
                                Text("SRV OFF")
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.red.opacity(0.24), in: Capsule())
                                    .foregroundStyle(.red)
                            }
                            if state.thermalState != "nominal" {
                                Text(state.thermalState.uppercased())
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(thermalColor(state.thermalState).opacity(0.24), in: Capsule())
                                    .foregroundStyle(thermalColor(state.thermalState))
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14)
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
                }
            } compactLeading: {
                Image(systemName: phaseIcon(state.phase))
                    .symbolRenderingMode(.hierarchical)
                    .imageScale(.medium)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(tint)
            } compactTrailing: {
                Text(compactTrailingText(state))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(tint)
                    .lineLimit(1)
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

    private func compactTrailingText(_ state: MemoASRActivityAttributes.ContentState) -> String {
        switch state.phase {
        case "unloaded":
            return "로딩전"
        case "loading":
            return "로딩중"
        case "ready", "done":
            return "대기중"
        case "recording":
            return "녹음중"
        case "processing", "transcribing":
            return "처리중"
        case "error":
            return "오류"
        default:
            return "대기중"
        }
    }
}

private struct ExpandedLatestCaptionBlock: View {
    let source: String
    let translated: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if !translated.isEmpty {
                if !source.isEmpty {
                    Text(source)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text(translated)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineSpacing(2)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(source)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineSpacing(2)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

private struct LockScreenLiveView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    let state: MemoASRActivityAttributes.ContentState
    let port: Int

    var body: some View {
        let tint = phaseColor(state.phase)
        let cardFillOpacity: Double = isLuminanceReduced ? 0.04 : (colorScheme == .dark ? 0.10 : 0.06)
        let cardStrokeOpacity: Double = isLuminanceReduced ? 0.05 : (colorScheme == .dark ? 0.08 : 0.07)

        VStack(alignment: .leading, spacing: 10) {
            // Compact 1-line top bar
            HStack(spacing: 7) {
                Image(systemName: phaseIcon(state.phase))
                    .symbolRenderingMode(.hierarchical)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isLuminanceReduced ? Color.primary.opacity(0.75) : tint)
                Text(state.statusLabel)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Circle()
                    .fill(state.isGPSActive ? (isLuminanceReduced ? Color.green.opacity(0.55) : Color.green) : Color.gray.opacity(0.6))
                    .frame(width: 6, height: 6)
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
                if state.lastLatencyMs > 0 {
                    Text(primaryMetricText(state))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(isLuminanceReduced ? Color.primary.opacity(0.75) : tint)
                        .contentTransition(.numericText())
                }
                Text(formatRAM(state.availableMemoryMB))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            // Recent translations list (up to 3 items)
            VStack(alignment: .leading, spacing: 6) {
                if let latest = state.recentCaptions.first {
                    HighlightedCaptionCard(
                        source: latest.source,
                        translated: latest.translated,
                        fillOpacity: cardFillOpacity,
                        strokeOpacity: cardStrokeOpacity
                    )
                    ForEach(Array(state.recentCaptions.dropFirst().prefix(2))) { item in
                        HistoryCaptionRow(
                            item: item,
                            isLuminanceReduced: isLuminanceReduced,
                            accent: tint
                        )
                    }
                } else if !state.lastTranslation.isEmpty || !state.lastTranscript.isEmpty {
                    HighlightedCaptionCard(
                        source: state.lastTranscript,
                        translated: state.lastTranslation,
                        fillOpacity: cardFillOpacity,
                        strokeOpacity: cardStrokeOpacity
                    )
                } else {
                    Text(state.modelReady ? "요청 대기 중" : "CoreML 모델 로드 대기 중")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.primary.opacity(cardFillOpacity))
                        }
                }
            }
        }
        .padding(14)
    }
}

private struct HighlightedCaptionCard: View {
    let source: String
    let translated: String
    let fillOpacity: Double
    let strokeOpacity: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if !translated.isEmpty {
                if !source.isEmpty {
                    Text(source)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text(translated)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineSpacing(2)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(source)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineSpacing(2)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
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

private struct HistoryCaptionRow: View {
    let item: MemoASRActivityAttributes.CaptionItem
    let isLuminanceReduced: Bool
    let accent: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if !item.langPair.isEmpty {
                Text(item.langPair)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isLuminanceReduced ? Color.secondary : accent.opacity(0.9))
                    .lineLimit(1)
            }
            Text(item.translated.isEmpty ? item.source : item.translated)
                .font(.subheadline)
                .foregroundStyle(.primary.opacity(isLuminanceReduced ? 0.65 : 0.78))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 4)
    }
}

private struct StatusDotLabel: View {
    let text: String
    let color: Color
    let textColor: Color

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.caption2.weight(.medium))
                .foregroundStyle(textColor)
        }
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

private func primaryMetricText(_ state: MemoASRActivityAttributes.ContentState) -> String {
    if state.lastLatencyMs > 0 {
        if state.lastLatencyMs >= 1000 {
            return String(format: "%.2fs", Double(state.lastLatencyMs) / 1000.0)
        }
        return "\(String(state.lastLatencyMs))ms"
    }
    return state.modelReady ? "대기중" : "로딩전"
}

private func secondaryMetricText(_ state: MemoASRActivityAttributes.ContentState) -> String {
    if state.lastRTFx > 0 {
        return String(format: "%@ · %.1fx", formatRAM(state.availableMemoryMB), state.lastRTFx)
    }
    return "RAM \(formatRAM(state.availableMemoryMB))"
}
