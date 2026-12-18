import Foundation

/// Hook registrations as given in architecture doc §8.4.2. All paths go through ~/.hopet/bin/hopet-emit.
enum HookScriptTemplates {
    /// All entries Hopet injects into the `hooks` dictionary of ~/.claude/settings.json.
    /// Each key maps to a list of [{ "hooks": [{ "type": "command", "command": "..." }] }].
    static func claudeHooks(emitPath: String) -> [String: [[String: Any]]] {
        func entry(_ command: String) -> [String: Any] {
            ["hooks": [["type": "command", "command": command]]]
        }
        return [
            "SessionStart": [
                entry("\(emitPath) --tool claude-code --event session_start")
            ],
            "SessionEnd": [
                entry("\(emitPath) --tool claude-code --event session_end")
            ],
            "UserPromptSubmit": [
                entry("\(emitPath) --tool claude-code --event user_prompt")
            ],
            "PreToolUse": [
                entry("\(emitPath) --tool claude-code --event ask_user --require tool_name=AskUserQuestion"),
                entry("\(emitPath) --tool claude-code --event pre_tool_use --exclude tool_name=AskUserQuestion")
            ],
            "PostToolUse": [
                entry("\(emitPath) --tool claude-code --event ask_user_resolved --require tool_name=AskUserQuestion"),
                entry("\(emitPath) --tool claude-code --event post_tool_use --exclude tool_name=AskUserQuestion")
            ],
            "PostToolUseFailure": [
                entry("\(emitPath) --tool claude-code --event error")
            ],
            // Permission requests go only through PermissionRequest; don't also send permission_ask on Notification,
            // or one permission event triggers two popups (and Notification output isn't treated by Claude as a decision write-back).
            "PermissionRequest": [
                entry("\(emitPath) --tool claude-code --event permission_ask")
            ],
            "Stop": [
                entry("\(emitPath) --tool claude-code --event stop")
            ],
            "StopFailure": [
                entry("\(emitPath) --tool claude-code --event error")
            ]
        ]
    }

    /// Marker string distinguishing "written by Hopet" from "written by the user". Used to filter hopet-emit commands on uninstall.
    static let hopetMarker = "/.hopet/bin/hopet-emit"

}
