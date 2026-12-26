import SwiftUI

struct GPSSectionView: View {
    @ObservedObject var keepAlive: BackgroundKeepAlive
    let toggleGPS: () -> Void
    let openSettings: () -> Void

    @State private var showDetails: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title: "GPS")

            Card {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("정밀도", selection: $keepAlive.precisionMode) {
                        ForEach(GPSPrecisionMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack(spacing: 12) {
                        Text("백그라운드 GPS")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(DS.textPrimary)
                        Spacer(minLength: 8)
                        Toggle("백그라운드 GPS 유지", isOn: Binding(
                            get: { keepAlive.isRunning },
                            set: { newValue in
                                if newValue != keepAlive.isRunning {
                                    toggleGPS()
                                }
                            }
                        ))
                        .labelsHidden()
                        .tint(DS.accent)
                    }

                    if let err = keepAlive.lastError {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(DS.warning)
                    }

                    RowDivider()

                    DisclosureGroup(isExpanded: $showDetails) {
                        VStack(spacing: 0) {
                            InfoRow(title: "권한 상태", value: keepAlive.authStatusText)
                            RowDivider()
                            InfoRow(title: "최근 위치", value: keepAlive.lastLocationText)
                            RowDivider()
                            InfoRow(title: "가동 시간", value: formattedUptime)
                        }
                        .padding(.top, 6)
                    } label: {
                        Text("상태 상세")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(DS.textPrimary)
                    }
                    .tint(DS.textSecondary)

                    if keepAlive.authStatus != .authorizedAlways {
                        VStack(spacing: 8) {
                            Button("위치 권한 요청") {
                                keepAlive.requestAuthorization()
                            }
                            .buttonStyle(DSButtonStyle(kind: .primary))

                            Button("설정 열기") {
                                openSettings()
                            }
                            .buttonStyle(DSButtonStyle(kind: .secondary))
                        }
                    }
                }
            }
        }
    }

    private var formattedUptime: String {
        let secs = keepAlive.uptimeSeconds
        if secs >= 60 {
            return String(format: "%02d:%02d · %d회", secs / 60, secs % 60, keepAlive.heartbeatCount)
        }
        return "\(secs)초 · \(keepAlive.heartbeatCount)회"
    }
}
