import Foundation

/// Makes text that a user approves in a permission card show what will actually run.
public enum VisibleText {
    public static func escape(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\n": out += "⏎\n"
            case "\t": out += "⇥"
            case _ where isInvisible(scalar): out += token(scalar)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// Escaped text cut to `limit` characters of the original, with an explicit count of what was left out.
    public static func preview(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return escape(text) }
        return escape(String(text.prefix(limit))) + "… (+\(text.count - limit) chars)"
    }

    /// Format characters cover bidi overrides/isolates and zero-width characters, which can reorder or hide what runs.
    private static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .format, .control, .lineSeparator, .paragraphSeparator: return true
        default: return false
        }
    }

    private static func token(_ scalar: Unicode.Scalar) -> String {
        let hex = String(scalar.value, radix: 16, uppercase: true)
        return "\\u{" + String(repeating: "0", count: max(0, 4 - hex.count)) + hex + "}"
    }
}
