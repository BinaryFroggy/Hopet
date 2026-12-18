import Foundation

/// One labeled block of a permission card. `text` is already escaped for display.
public struct PermissionDetail: Codable, Sendable, Hashable {
    public let label: String
    public let text: String

    public init(label: String, text: String) {
        self.label = label
        self.text = text
    }
}

/// Builds what the user reads before clicking Allow, from the full (untruncated) tool_input.
public enum PermissionDetails {
    public static func make(toolName: String, toolInput: [String: Any]) -> [PermissionDetail] {
        // Only Bash is known to carry nothing else that matters; any other tool with a `command`
        // falls through to the JSON view so its remaining fields aren't approved unseen.
        if toolName == "Bash", let command = toolInput["command"] as? String {
            return [PermissionDetail(label: "Command", text: VisibleText.escape(command))]
        }
        if toolName == "WebFetch", let url = toolInput["url"] as? String {
            return [PermissionDetail(label: "URL", text: VisibleText.escape(url))]
        }
        if toolName == "Write",
           let path = toolInput["file_path"] as? String,
           let content = toolInput["content"] as? String {
            return [
                PermissionDetail(label: "File", text: VisibleText.escape(path)),
                PermissionDetail(
                    label: "Content · \(lineCount(content)) lines, \(content.utf8.count) bytes",
                    text: VisibleText.preview(content, limit: previewLimit)
                ),
            ]
        }
        if toolName == "Edit",
           let path = toolInput["file_path"] as? String,
           let old = toolInput["old_string"] as? String,
           let new = toolInput["new_string"] as? String {
            let replaceLabel = toolInput["replace_all"] as? Bool == true ? "Replace all" : "Replace"
            return [
                PermissionDetail(label: "File", text: VisibleText.escape(path)),
                PermissionDetail(label: replaceLabel, text: VisibleText.preview(old, limit: previewLimit)),
                PermissionDetail(label: "With", text: VisibleText.preview(new, limit: previewLimit)),
            ]
        }
        guard !toolInput.isEmpty else { return [] }
        return [PermissionDetail(label: "Input", text: prettyJSON(toolInput))]
    }

    /// JSON already escapes newlines inside strings, so its line breaks are structural:
    /// escape line by line to make invisible characters visible without a ⏎ on every line.
    private static func prettyJSON(_ object: [String: Any]) -> String {
        let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: options),
              let json = String(data: data, encoding: .utf8) else { return "" }
        let shown = json.count > previewLimit ? String(json.prefix(previewLimit)) : json
        let escaped = shown.split(separator: "\n", omittingEmptySubsequences: false)
            .map { VisibleText.escape(String($0)) }
            .joined(separator: "\n")
        return json.count > previewLimit ? escaped + "… (+\(json.count - previewLimit) chars)" : escaped
    }

    /// Previews of file content and generic input stay readable in the card; the command is never cut.
    static let previewLimit = 4_000

    private static func lineCount(_ text: String) -> Int {
        let newlines = text.reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
        return text.isEmpty || text.hasSuffix("\n") ? newlines : newlines + 1
    }
}
