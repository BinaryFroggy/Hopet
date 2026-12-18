import Foundation

/// Hook registrations as given in architecture doc §8.4.2 / §8.5. All paths go through ~/.hopet/bin/hopet-emit.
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

    /// All entries Hopet injects into the `hooks` dictionary of ~/.codex/hooks.json (architecture doc §8.5).
    ///
    /// Since 0.129.0-alpha, Codex CLI exposes fine-grained lifecycle hooks nearly identical to Claude Code's
    /// (enabled via `[features] codex_hooks = true`, file `~/.codex/hooks.json`). There are 6 events in total,
    /// with no SessionEnd / AskUserQuestion / PostToolUseFailure / StopFailure, so the mapping is leaner than Claude's.
    static func codexHooks(emitPath: String) -> [String: [[String: Any]]] {
        func entry(_ command: String, timeout: Int) -> [String: Any] {
            ["hooks": [["type": "command", "command": command, "timeout": timeout]]]
        }
        // PermissionRequest uses a bidirectional synchronous reply, and the user may not click for a long time. Like Claude, Codex
        // treats the hook timeout as an upper bound - give it a large value so the user can decide freely; 30s is enough for other non-blocking hooks.
        let permissionTimeout = 590
        let stateTimeout = 30
        return [
            "SessionStart": [
                entry("\(emitPath) --tool codex --event session_start", timeout: stateTimeout)
            ],
            "UserPromptSubmit": [
                entry("\(emitPath) --tool codex --event user_prompt", timeout: stateTimeout)
            ],
            "PreToolUse": [
                entry("\(emitPath) --tool codex --event pre_tool_use", timeout: stateTimeout)
            ],
            "PostToolUse": [
                entry("\(emitPath) --tool codex --event post_tool_use", timeout: stateTimeout)
            ],
            "PermissionRequest": [
                entry("\(emitPath) --tool codex --event permission_ask", timeout: permissionTimeout)
            ],
            "Stop": [
                entry("\(emitPath) --tool codex --event stop", timeout: stateTimeout)
            ]
        ]
    }

    /// Marker string distinguishing "written by Hopet" from "written by the user". Used to filter hopet-emit commands on uninstall.
    static let hopetMarker = "/.hopet/bin/hopet-emit"

    /// Start/end markers of the legacy `[notify]` block in `~/.codex/config.toml`. Since v0.2 Codex uses hooks.json;
    /// install also removes the old notify injection so a stop event isn't sent twice via notify + hooks.json.
    static let codexNotifyBlockBegin = "# >>> hopet-managed >>>"
    static let codexNotifyBlockEnd = "# <<< hopet-managed <<<"
}
