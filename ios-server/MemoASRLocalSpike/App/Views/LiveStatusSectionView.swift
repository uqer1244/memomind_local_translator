import SwiftUI

struct LiveStatusSectionView: View {
    @ObservedObject var vm: SpikeViewModel
    @ObservedObject var keepAlive: BackgroundKeepAlive
    @ObservedObject var liveActivity: LiveActivityManager

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title: "실시간 현황")

            liveCaptionCard
            statusCard

            if let err = liveActivity.lastError {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DS.danger)
                    .padding(.horizontal, 4)
            }
        }
    }

    // MARK: - Live caption card

    private var liveCaptionCard: some View {
        let liveTr = vm.liveInterimTranslated.trimmingCharacters(in: .whitespacesAndNewlines)
        let liveSrc = vm.liveInterimSource.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasLive = !liveTr.isEmpty
        let confirmed = Array(vm.recentCaptions.prefix(hasLive ? 1 : 2).reversed())
        let pair = vm.resolvedMonitorLangPair

        return Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    StatusDot(color: statusPhaseColor)
                    Text(vm.currentStatusLabel)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(statusPhaseColor)
                    if !pair.isEmpty {
                        Pill(text: pair)
                    }
                    Spacer(minLength: 4)
                    if vm.lastLatencyMs > 0 {
                        Text("\(vm.lastLatencyMs)ms")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(DS.textSecondary)
                    } else if vm.requestCount > 0 {
                        Text("캐시 0ms")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(DS.success)
                    }
                }

                if !confirmed.isEmpty || hasLive {
                    let topSrc = !liveSrc.isEmpty ? liveSrc : (confirmed.last?.source ?? "")
                    if !topSrc.isEmpty {
                        Text(topSrc)
                            .font(.system(size: 13))
                            .foregroundStyle(DS.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }

                    ForEach(confirmed) { item in
                        Text(item.translated.isEmpty ? item.source : item.translated)
                            .font(.system(size: 21, weight: .semibold))
                            .foregroundStyle(DS.textPrimary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if hasLive {
                        if !confirmed.isEmpty {
                            RowDivider()
                        }
                        HStack(alignment: .top, spacing: 8) {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(DS.live)
                                    .frame(width: 6, height: 6)
                                Text("LIVE")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(DS.live)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(DS.live.opacity(0.12), in: Capsule())

                            Text(liveTr.hasSuffix("…") ? liveTr : "\(liveTr)…")
                                .font(.system(size: 17, weight: .medium))
                                .foregroundStyle(DS.textPrimary.opacity(0.85))
                                .lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else if !vm.lastTranslation.isEmpty || !vm.lastTranscript.isEmpty {
                    Text(vm.lastTranslation.isEmpty ? vm.lastTranscript : vm.lastTranslation)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(DS.textPrimary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("아직 자막이 없습니다")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DS.textPrimary)
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                }
            }
        }
    }

    // MARK: - Status card

    private var statusCard: some View {
        Card(padding: 0) {
            VStack(spacing: 0) {
                statusRow(
                    icon: "cpu",
                    title: "음성 엔진",
                    value: engineTileValue,
                    tint: engineTileTint,
                    isActive: vm.isModelReady
                ) {
                    if !vm.isModelReady {
                        vm.loadModel()
                    }
                }
                RowDivider(inset: 62)
                statusRow(
                    icon: "location.fill",
                    title: "GPS 경로",
                    value: keepAlive.isRunning ? keepAlive.precisionMode.shortTitle : "꺼짐",
                    tint: keepAlive.isRunning ? (keepAlive.precisionMode == .travel ? DS.success : DS.warning) : DS.textTertiary,
                    isActive: keepAlive.isRunning
                ) {
                    vm.toggleGPS()
                }
                RowDivider(inset: 62)
                statusRow(
                    icon: "rectangle.topthird.inset.filled",
                    title: "아일랜드",
                    value: liveActivity.isActive ? "활성" : "비활성",
                    tint: DS.info,
                    isActive: liveActivity.isActive
                ) {
                    vm.toggleLiveActivity()
                }
                RowDivider(inset: 16)
                HStack(spacing: 14) {
                    telemetryItem(label: "여유 RAM", value: formattedRAM(vm.availableMemoryMB), tint: DS.textPrimary)
                    Rectangle()
                        .fill(DS.hairline)
                        .frame(width: 0.75, height: 22)
                    telemetryItem(label: "발열", value: localizedThermalState(vm.thermalState), tint: thermalColor(vm.thermalState))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
    }

    private func statusRow(
        icon: String,
        title: String,
        value: String,
        tint: Color,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                SoftIcon(systemName: icon, tint: isActive ? tint : DS.textSecondary, size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(DS.textSecondary)
                    Text(value)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DS.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 6)
                StatusDot(color: tint, active: isActive)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(value)")
        .accessibilityHint("눌러서 전환")
    }

    private func telemetryItem(label: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(DS.textTertiary)
            Text(value)
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(tint)
        }
    }

    // MARK: - Values

    private var engineTileValue: String {
        let name: String = {
            switch vm.selectedBackend {
            case .apple: return "Apple"
            case .sensevoice: return "SenseVoice"
            case .qwen: return "Qwen3"
            }
        }()
        switch vm.modelState {
        case .idle: return "\(name) · 미로드"
        case .loading(let pct, _): return String(format: "%@ · %.0f%%", name, pct * 100)
        case .ready: return "\(name) · 준비"
        case .failed: return "\(name) · 오류"
        }
    }

    private var engineTileTint: Color {
        switch vm.modelState {
        case .idle: return DS.textSecondary
        case .loading: return DS.warning
        case .ready: return DS.accent
        case .failed: return DS.danger
        }
    }

    private var statusPhaseColor: Color {
        switch vm.currentPhase {
        case "recording": return DS.live
        case "processing", "transcribing": return DS.info
        case "done": return DS.success
        case "ready": return DS.accent
        case "loading": return DS.warning
        case "error": return DS.danger
        default: return DS.textSecondary
        }
    }

    private func formattedRAM(_ mb: Int) -> String {
        guard mb > 0 else { return "—" }
        if mb >= 1024 {
            return String(format: "%.1f GB", Double(mb) / 1024.0)
        }
        return "\(mb) MB"
    }

    private func localizedThermalState(_ raw: String) -> String {
        switch raw.lowercased() {
        case "nominal": return "정상"
        case "fair": return "보통"
        case "serious": return "주의"
        case "critical": return "위험"
        default: return raw
        }
    }

    private func thermalColor(_ raw: String) -> Color {
        switch raw.lowercased() {
        case "fair": return DS.warning
        case "serious", "critical": return DS.danger
        default: return DS.textPrimary
        }
    }
}
