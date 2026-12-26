import SwiftUI
import UIKit

// MARK: - Design tokens

enum DS {
    static let accent = Color.accentColor
    static let onAccent = Color.white
    static let canvas = Color(uiColor: .systemGroupedBackground)
    static let surface = Color(uiColor: .secondarySystemGroupedBackground)
    static let surfaceMuted = Color(uiColor: .tertiarySystemFill)
    static let textPrimary = Color(uiColor: .label)
    static let textSecondary = Color(uiColor: .secondaryLabel)
    static let textTertiary = Color(uiColor: .tertiaryLabel)
    static let hairline = Color(uiColor: .separator).opacity(0.45)
    static let success = Color.green
    static let warning = Color.orange
    static let danger = Color.red
    static let info = Color.accentColor
    static let live = Color.red
    static let dangerFilled = Color.red
    static let mapRoute = Color.blue
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { trait in
            let hex = trait.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255.0,
                green: CGFloat((hex >> 8) & 0xFF) / 255.0,
                blue: CGFloat(hex & 0xFF) / 255.0,
                alpha: 1.0
            )
        })
    }
}

// MARK: - Page scaffolding

struct PageScroll<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                content
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .background(DS.canvas.ignoresSafeArea())
    }
}

struct PageHeader: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 32, weight: .bold))
                .foregroundStyle(DS.textPrimary)
                .accessibilityAddTraits(.isHeader)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(DS.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }
}

struct SectionLabel: View {
    let title: String
    var trailing: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(DS.textSecondary)
            Spacer(minLength: 0)
            if let trailing {
                Text(trailing)
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(DS.textTertiary)
            }
        }
        .padding(.horizontal, 4)
    }
}

extension View {
    func dsPageChrome() -> some View {
        self
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(DS.canvas, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
    }
}

// MARK: - Surfaces

struct Card<Content: View>: View {
    private let padding: CGFloat
    private let content: Content

    init(padding: CGFloat = 16, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DS.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(DS.hairline, lineWidth: 0.75)
            }
    }
}

struct RowDivider: View {
    var inset: CGFloat = 0

    var body: some View {
        Rectangle()
            .fill(DS.hairline)
            .frame(height: 0.75)
            .padding(.leading, inset)
    }
}

struct SoftIcon: View {
    let systemName: String
    var tint: Color = DS.accent
    var size: CGFloat = 34

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
    }
}

struct Pill: View {
    let text: String
    var tint: Color = DS.accent

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(tint.opacity(0.12), in: Capsule())
            .foregroundStyle(tint)
    }
}

struct StatusDot: View {
    let color: Color
    var active: Bool = true

    var body: some View {
        Circle()
            .fill(active ? color : DS.textTertiary.opacity(0.45))
            .frame(width: 8, height: 8)
    }
}

struct EmptyStateCard: View {
    let systemImage: String
    let title: String
    var message: String = ""

    var body: some View {
        VStack(spacing: 10) {
            SoftIcon(systemName: systemImage, tint: DS.textSecondary, size: 44)
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(DS.textPrimary)
            if !message.isEmpty {
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(DS.textSecondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 18)
        .background(DS.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(DS.hairline, lineWidth: 0.75)
        }
    }
}

struct InfoRow: View {
    let title: String
    let value: String
    var valueColor: Color = DS.textSecondary

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(DS.textPrimary)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 14, weight: .semibold).monospacedDigit())
                .foregroundStyle(valueColor)
                .multilineTextAlignment(.trailing)
        }
        .frame(minHeight: 38)
    }
}

// MARK: - Controls

struct DSButtonStyle: ButtonStyle {
    enum Kind: Equatable {
        case primary
        case secondary
        case danger
        case dangerFilled
        case quiet
    }

    let kind: Kind
    var compact: Bool = false
    var expand: Bool = true

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let padH: CGFloat = compact ? 12 : 16
        let minH: CGFloat = compact ? 38 : 48
        let radius: CGFloat = compact ? 11 : 14

        configuration.label
            .font(.system(size: compact ? 13.5 : 15, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(foreground)
            .padding(.horizontal, padH)
            .frame(maxWidth: expand ? .infinity : nil, minHeight: minH)
            .background(background, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                if kind == .secondary {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(DS.hairline, lineWidth: 0.75)
                }
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1) : 0.4)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }

    private var foreground: Color {
        switch kind {
        case .primary: return DS.onAccent
        case .secondary: return DS.textPrimary
        case .danger, .quiet: return kind == .danger ? DS.danger : DS.accent
        case .dangerFilled: return .white
        }
    }

    private var background: Color {
        switch kind {
        case .primary: return DS.accent
        case .secondary: return DS.surfaceMuted
        case .danger: return DS.danger.opacity(0.12)
        case .dangerFilled: return DS.dangerFilled
        case .quiet: return .clear
        }
    }
}

struct ChipButton: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .background(isSelected ? DS.accent : DS.surface, in: Capsule())
                .foregroundStyle(isSelected ? DS.onAccent : DS.textPrimary)
                .overlay {
                    if !isSelected {
                        Capsule().strokeBorder(DS.hairline, lineWidth: 0.75)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct MetricCell: View {
    let title: String
    let value: String
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DS.accent)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DS.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Text(value)
                .font(.system(size: 19, weight: .bold).monospacedDigit())
                .foregroundStyle(DS.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
