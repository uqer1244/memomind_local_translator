import Foundation
import UIKit

enum GlassesHUDTextWrapper {
    static let logicalWidth: CGFloat = 600
    static let logicalHeight: CGFloat = 350
    static let padX: CGFloat = 28
    static let maxTextWidth: CGFloat = logicalWidth - padX * 2 // 544

    static func measureWidth(_ text: String, font: UIFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    static func ellipsize(_ text: String, font: UIFont, maxWidth: CGFloat) -> String {
        var out = text
        while out.count > 1 && measureWidth("\(out)…", font: font) > maxWidth {
            out.removeLast()
        }
        return "\(out)…"
    }

    static func wrapLines(
        text: String,
        font: UIFont,
        maxWidth: CGFloat,
        maxLines: Int? = nil
    ) -> [String] {
        let clean = text
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return [] }
        if let maxLines, maxLines <= 0 { return [] }

        var lines: [String] = []
        let hasSpaces = clean.contains(" ")
        let units = hasSpaces
            ? clean.split(separator: " ").map(String.init)
            : clean.map(String.init)

        func pushLine(_ line: String) -> Bool {
            lines.append(line)
            if let maxLines, lines.count == maxLines {
                lines[maxLines - 1] = ellipsize(lines[maxLines - 1], font: font, maxWidth: maxWidth)
                return true
            }
            return false
        }

        var current = ""
        for unit in units {
            let sep = (hasSpaces && !current.isEmpty) ? " " : ""
            let candidate = current + sep + unit
            if measureWidth(candidate, font: font) <= maxWidth {
                current = candidate
                continue
            }
            if !current.isEmpty, pushLine(current) {
                return lines
            }
            if measureWidth(unit, font: font) > maxWidth {
                var chunk = ""
                for ch in unit {
                    let next = chunk + String(ch)
                    if measureWidth(next, font: font) <= maxWidth {
                        chunk = next
                    } else {
                        if !chunk.isEmpty, pushLine(chunk) {
                            return lines
                        }
                        chunk = String(ch)
                    }
                }
                current = chunk
            } else {
                current = unit
            }
        }

        if !current.isEmpty && (maxLines == nil || lines.count < maxLines!) {
            lines.append(current)
        }
        return lines
    }

    static func wrapAllLines(text: String, font: UIFont, maxWidth: CGFloat) -> [String] {
        wrapLines(text: text, font: font, maxWidth: maxWidth, maxLines: nil)
    }

    static func wrapTextLines(text: String, font: UIFont, maxWidth: CGFloat, maxLines: Int) -> [String] {
        wrapLines(text: text, font: font, maxWidth: maxWidth, maxLines: maxLines)
    }

    static func wrapTranslatedLines(_ text: String, displayMode: HUDDisplayMode) -> [String] {
        let size: CGFloat = displayMode == .translation ? 34 : 31
        let font = UIFont.systemFont(ofSize: size, weight: .bold)
        return wrapAllLines(text: text, font: font, maxWidth: maxTextWidth)
    }
}
