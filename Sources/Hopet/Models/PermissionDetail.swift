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
        if let command = toolInput["command"] as? String {
            return [PermissionDetail(label: "Command", text: VisibleText.escape(command))]
        }
        if let path = toolInput["file_path"] as? String {
            return [PermissionDetail(label: "File", text: VisibleText.escape(path))]
        }
        return []
    }
}
