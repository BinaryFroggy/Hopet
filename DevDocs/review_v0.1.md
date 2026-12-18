# Hopet v0.1 Documentation Review Notes

> Review scope: [architecture.md](./architecture.md), [features.md](./features.md)  
> Review date: 2026-04-26  
> Status: Draft review notes

---

## 1. Overall Conclusion

The product direction of both documents is clear: Hopet's core value is translating AI CLI session state into desktop pet and notch bar signals. But v0.1 currently has three main risks:

1. **State sources are not reliable enough**: especially permission requests, waiting for user answers, and the Codex lifecycle.
2. **MVP scope is inconsistent**: the core capabilities, feature matrix and roadmap do not fully agree on multi-session, theme import, and session injection.
3. **Implementation details need tightening**: hook script JSON generation, heartbeat timeout, theme manifest schema, distribution strategy etc. all need to be pinned down before implementation.

Recommended v0.1 definition:

- Claude Code first;
- Default theme first;
- Bubble input opening a new terminal first;
- Multi-session, fine-grained Codex, theme import and session injection all explicitly downgraded or deferred.

---

## 2. P0 Issues

P0 means it directly affects Hopet's core selling point and must be clarified before v0.1 implementation.

### P0-1: Permission request state will produce false positives or misses

Relevant locations:

- `architecture.md` 8.4 Claude Code hook example maps `Notification` to `permission_ask`
- `features.md` 3.1 treats `permission-prompt` as a key high-priority state

Current design:

```text
Claude Notification hook -> Hopet permission_ask -> pet shows "Permission required"
```

Problem:

Claude Code's `Notification` does not only represent permission requests; it can also represent an idle prompt, successful authentication, or other notifications. If Hopet maps every `Notification` to `permission_ask`, there will be false positives:

```text
Claude is only indicating it is waiting for input
Hopet shows a red "Permission required"
```

Suggested fix:

1. Prefer Claude Code's `PermissionRequest` hook for mapping to `permission_ask`.
2. If `Notification` continues to be used, a matcher must be added or the script must check:

```text
notification_type == "permission_prompt"
```

3. Keep the minimum necessary fields such as `tool_name`, `tool_input`, `message` in `StateEvent.payload`, so the notch bar can show "Confirm Bash / Edit / Write".

### P0-2: The `ask-user` state currently has no real entry point

Relevant locations:

- `architecture.md` 6.3 defines `PetState.askUser`
- `architecture.md` 7.1/7.2 define the `ask_user` state transition
- `features.md` 3.1 describes the `ask-user` animation and notification
- But no hook in the `architecture.md` 8.4 Claude hook example emits `ask_user`

Current problem:

The state machine draws:

```text
responding / thinking -> askUser: ask_user
```

But the hook install example only registers:

```text
UserPromptSubmit
PreToolUse
PostToolUse
Notification
Stop
SubagentStop
SessionStart
```

None of them explicitly produces:

```json
{ "event": "ask_user" }
```

The result: the `ask-user` animation and notification may never appear in real use.

Suggested fix:

1. Define the event source for `ask_user`, for example:
   - Claude `Elicitation` / `ElicitationResult`;
   - a specific tool or MCP interaction;
   - transcript parsing;
   - or a temporary mapping of `Notification`'s `idle_prompt`.
2. If v0.1 cannot reliably detect it, move `ask-user` from v0.1 to v0.2 and mark it in the features matrix.
3. If `idle_prompt` is temporarily mapped to `ask_user`, the docs need to state that this is a coarse-grained state, not equivalent to a real AskUserQuestion.

---

## 3. P1 Issues

P1 means it affects the deliverable quality of the MVP and needs to be handled in the implementation plan.

### P1-1: The Codex v0.1 "basic start/stop state" promise is optimistic

Relevant locations:

- `features.md` 2.1 says Codex v0.1 supports "basic (start/stop)"
- `architecture.md` 8.5 says Codex currently relies mainly on the `notify` field, with the initial version mapping the completion event to `stop`

Problem:

Codex's `notify` is closer to a "turn completed notification" than a full lifecycle hook. It can fairly reliably tell Hopet "a turn has completed", but from it alone it is hard to know:

- when the session starts;
- whether it is responding;
- whether it has entered tool-use;
- whether permission is needed;
- whether it is asking the user.

Suggested fix:

1. Change the v0.1 feature matrix to "experimental Codex completion notification support", rather than a full basic start/stop pipeline.
2. If start must be supported, an extra wrapper needs to be designed, for example:
   - Hopet actively creates the session when opening Codex from the bubble;
   - the user launches through a `hopet codex` wrapper;
   - fill the gap in the future via MCP or Codex hooks extensions.

### P1-2: v0.1 scope is inconsistent between the two documents

Relevant locations:

- `architecture.md` 1.2 lists multi-session, multiple pets, theme system and bubble input as core capabilities
- `architecture.md` 13 then puts full multi-session support, theme import and session injection in v0.2
- `features.md` 2.1 says v0.1 has basic multi-session ≤3, theme import in v0.2, and theme binding in v0.1 is global

Problem:

Readers will be unclear what v0.1 actually delivers:

- Is multi-session in v0.1 or v0.2?
- Is `.hopettheme` import a v0.1 non-goal or v0.2?
- Does the idle bubble only open a new terminal, or can it inject into a session?
- Is Codex basic support, or only fully supported in v0.2?

Suggested fix:

Make v0.1 explicit in a single "must deliver / explicitly not delivered / experimental support" table.

Suggested v0.1 must-have:

- Claude Code hooks;
- State display for a single session or up to 3 sessions;
- Default Hopi theme;
- PetWindow + NotchWindow;
- Bubble input opening a new terminal;
- Hook installation and diagnostics.

Suggested v0.1 explicitly out:

- Injecting into the current session;
- Custom theme import;
- Fine-grained Codex state;
- Sparkle;
- CLI companion.

### P1-3: 30-second heartbeat downgrade will hurt long tool calls

Relevant locations:

- `architecture.md` 7.3: if a session receives no events for 30s and is not idle, its state is downgraded to `idle`

Problem:

Long tool calls are common, for example:

- `npm install`
- `xcodebuild`
- `pytest`
- Long Bash commands
- Large file searches or generation

These can go several minutes after `pre_tool_use` without any events. If the state is downgraded to `idle` after 30 seconds without events, the pet will wrongly show "idle" and the core signal is distorted.

Suggested fix:

1. Do not auto-downgrade the `toolUse` state after 30 seconds.
2. Instead:
   - `responding` may switch to `thinking` after more than 8 seconds;
   - `toolUse` stays until `post_tool_use` / `error` / `stop`;
   - very long toolUse can show an elapsed timer or "Running for a while";
   - keep the 60-minute policy for orphan session cleanup.
3. If a heartbeat is needed, its source must be defined explicitly rather than assuming hooks will keep sending.

### P1-4: Hook script JSON concatenation is unsafe

Relevant locations:

- The `emit.sh` example in `architecture.md` 8.4

The current example builds JSON via heredoc concatenation:

```bash
PAYLOAD=$(cat <<JSON
{"schema":1,"sessionId":"$SESSION_ID","tool":"claude-code","event":"$EVENT","timestamp":"$(date -u +%FT%TZ)","cwd":"$PWD","payload":$CC_JSON}
JSON
)
```

Problem:

If `SESSION_ID`, `PWD` or the payload contains quotes, backslashes, newlines or invalid JSON, bad JSON may be produced. In worse cases, the payload field may break the outer structure.

Suggested fix:

Generate JSON with `jq`, or provide a small helper binary. Example direction:

```bash
PAYLOAD="$(jq -n \
  --arg sessionId "$SESSION_ID" \
  --arg event "$EVENT" \
  --arg timestamp "$(date -u +%FT%TZ)" \
  --arg cwd "$PWD" \
  --argjson payload "$CC_JSON" \
  '{schema:1, sessionId:$sessionId, tool:"claude-code", event:$event, timestamp:$timestamp, cwd:$cwd, payload:$payload}')"
```

If depending on `jq` is undesirable, HopetHookKit can install a small `hopet-emit` tool, with Swift handling JSON encoding and socket sending.

### P1-5: Theme manifest and Swift model are inconsistent

Relevant locations:

- `architecture.md` 6.6: `AnimationClip.frames` is defined as `[String]`
- `architecture.md` 9.2: in the manifest example `frames` is a glob string

Problem:

Swift model:

```swift
let frames: [String]
```

Manifest example:

```json
"frames": "sprites/idle/*.png"
```

This cannot be decoded directly with Codable.

Also:

```swift
let animations: [PetState: AnimationClip]
```

If the JSON keys are strings like `"tool-use"`, `"permission-prompt"`, it is best to state explicitly that a custom decoder is needed, or change the type to:

```swift
let animations: [String: AnimationClip]
```

Suggested fix:

1. Pick one:
   - make `frames` uniformly an array;
   - or change the model to support `framesGlob` / `frames`.
2. Document that `ThemeLoader` expands the glob at import time, and the runtime `ThemePackage` uses `[String]`.
3. Split the manifest schema and the Swift runtime model into two structures to avoid mixing concepts.

---

## 4. P2 Issues

P2 means it does not block the MVP but affects user expectations, security or later maintenance.

### P2-1: Homebrew / Gatekeeper distribution wording is inaccurate

Relevant locations:

- `architecture.md` 4.3 Build and release

Problem:

The doc says "Homebrew will automatically `xattr -d com.apple.quarantine` to bypass Gatekeeper"; this wording is risky. Homebrew Cask has its own quarantine handling logic, and the official casks may not accept unsigned apps that Gatekeeper refuses to launch.

Suggested fix:

1. Change to more conservative wording:

```text
Unnotarized builds require the user to manually allow opening them, or distribution via a custom tap; whether it can enter the official Homebrew cask depends on signing, notarization and Homebrew rules.
```

2. The v0.1 README should clearly state:
   - Gatekeeper restrictions for unsigned / ad-hoc signed apps;
   - TCC permissions may be lost after upgrades;
   - the recommended way to open the app.

### P2-2: Privacy boundary needs a "full payload is not persisted" rule

Relevant locations:

- `architecture.md` 8.4 hook payload puts Claude's input JSON into `payload`
- `architecture.md` 10.3 says only a 256-character summary of the most recent user prompt is stored

Problem:

Hook input may contain:

- the full prompt;
- tool input;
- file paths;
- cwd;
- tool response;
- transcript path.

Although the doc says only a 256-character summary is stored, it does not state whether logs, state or error reports record the full payload.

Suggested fix:

1. Add a rule to the privacy section:

```text
Core may process the full hook payload in memory, but by default must not write the full prompt, tool_input or tool_response to logs or persistent files.
```

2. Logs only record:
   - event kind;
   - sessionId hash or short id;
   - tool name;
   - timestamp;
   - error type.
3. If debug mode needs to record the payload, it must be a separate switch clearly indicated in the UI.

### P2-3: Global shortcuts need a permission and conflict strategy

Relevant locations:

- `features.md` 7: `⌘⇧Space`, `⌘⇧H` are global shortcuts

Problem:

Global shortcuts may conflict with the system, input methods or other tools. The doc only says they can be customized or disabled, but does not say what happens when registration fails.

Suggested fix:

1. Add shortcut recording / conflict hints to the Behavior tab.
2. When registration fails:
   - a red dot or warning on the menu bar;
   - automatically disable that shortcut;
   - provide an entry point to re-record it.

### P2-4: Theme import needs zip safety checks

Relevant locations:

- `architecture.md` 9.3 theme validation rules
- `features.md` 3.6.2 importing `.hopettheme`

Problem:

Current validation covers schema, file existence and size, but does not explicitly prevent zip slip:

```text
../../somewhere
/absolute/path
symlink escape
```

Suggested fix:

Add to the v0.2 theme import rules:

- check entry paths before extraction;
- forbid absolute paths;
- forbid `..` path traversal;
- forbid or safely handle symlinks;
- use a random uuid for the staging directory;
- before moving, re-check that the final path is still inside `~/.hopet/themes`.

---

## 5. Suggested Change List

### architecture.md

- Fix the Claude hook example: `Notification` no longer maps unconditionally to `permission_ask`.
- Add mapping notes for events such as `PermissionRequest` / `Elicitation`.
- Define the real event source for `ask_user`, or move it out of v0.1.
- Tighten the Codex v0.1 description to experimental completion notification.
- Change the heartbeat policy so long toolUse is not misjudged as idle.
- Rewrite the `emit.sh` JSON generation.
- Split the manifest schema from the runtime model.
- Adjust the Homebrew / Gatekeeper distribution notes.
- Add the payload-not-persisted rule to the privacy section.

### features.md

- Adjust the feature matrix to make the v0.1 / v0.2 boundary explicit.
- If `ask-user` does not make v0.1, move it to v0.2 or mark it experimental.
- Change Codex v0.1 to "experimental completion notification support".
- For multi-session in v0.1, state clearly whether it is "basic display of up to 3" or fully deferred.
- Add conflict and registration-failure strategy to the shortcuts section.

---

## 6. Open Decisions

1. Does v0.1 officially support multi-session?
2. Does v0.1 keep `ask-user`, or only `permission-prompt`?
3. Does Codex v0.1 only do completion notifications?
4. Does bubble input in v0.1 only allow opening a new terminal?
5. Is custom theme import fully deferred to v0.2?

Settling these questions first will make it easier to keep the architecture and feature documents consistent.

---

## 7. External References

- Claude Code hooks reference: event semantics of hooks such as `Notification`, `PermissionRequest`, `Elicitation`, `UserPromptSubmit`.
- OpenAI Codex config reference: `notify` in the current Codex config is better suited as a completion notification and is not equivalent to a full lifecycle hook.
- Apple `NSScreen` documentation: notch-related areas should be designed around capabilities such as `safeAreaInsets`, `auxiliaryTopLeftArea`, `auxiliaryTopRightArea`.
- Homebrew Cask documentation and rules: Gatekeeper and quarantine behavior for unsigned / unnotarized apps needs conservative wording.
