# Hopet Hook Mapping and State Priority v0.1

> Version: 0.1 (initial draft)
> Last updated: 2026-04-26
> Data source: [Claude Code Hooks official documentation](https://code.claude.com/docs/en/hooks) (fetched 2026-04-26)

This file is an extended appendix to [architecture.md](./architecture.md) §7 (state machine) and §8 (IPC protocol), and covers in one place:

1. The full list of Claude Code hook events and their semantics
2. Hopet's handling strategy for each hook (subscribe / ignore / which `EventKind` it routes to)
3. The priority ordering of `PetState` (used to aggregate multiple sessions → single pet state)
4. The concrete rules and edge cases of the state aggregation algorithm

---

## 1. Complete Set of Claude Code Hooks

The table below lists every hook Claude Code currently publishes, per the official docs, and marks Hopet's v0.1 / v0.2 handling strategy.

| # | Hook name | When it fires | Key stdin fields | Can block? | Hopet v0.1 |
| -- | --- | --- | --- | --- | --- |
| 1 | `SessionStart` | Session starts or resumes | `source` (startup/resume/clear/compact), `model` | No | ✅ registered → `session_start` |
| 2 | `SessionEnd` | Session terminates | `reason` (clear/resume/logout/prompt_input_exit/...) | No | ✅ registered → `session_end` (evicts the corresponding bubble) |
| 3 | `UserPromptSubmit` | User submits a prompt | `prompt` text | ✅ can block | ✅ registered → `user_prompt` (does not block, observe only) |
| 4 | `UserPromptExpansion` | Slash command expansion | `command_name`, `expansion_type`, `command_args` | ✅ | ⛔ not subscribed in v0.1 |
| 5 | `PreToolUse` | Before a tool call | `tool_name`, `tool_input`, `tool_use_id` | ✅ allow/deny/ask/defer | ✅ registered (routes AskUserQuestion → `ask_user`, others → `pre_tool_use`) |
| 6 | `PermissionRequest` | Permission dialog appears | `tool_name`, `tool_input`, `permission_suggestions` | ✅ allow/deny | ✅ registered → `permission_ask` |
| 7 | `PermissionDenied` | Auto-denied in auto mode | `tool_name`, `tool_input` | No | ⛔ not subscribed in v0.1 (v0.2 may consider a separate animation) |
| 8 | `PostToolUse` | Tool succeeded | `tool_name`, `tool_input`, `tool_response`, `duration_ms` | ✅ block/feedback | ✅ registered (routes AskUserQuestion → `ask_user_resolved`, others → `post_tool_use`) |
| 9 | `PostToolUseFailure` | Tool failed | `tool_name`, `tool_input`, `error`, `is_interrupt`, `duration_ms` | No | ✅ registered → `error` (carries `is_interrupt` to distinguish user interruption vs. failure) |
| 10 | `PostToolBatch` | A batch of parallel tools completed | (batch metadata) | ✅ | ⛔ not subscribed in v0.1 |
| 11 | `Notification` | A notification is sent | `notification_type` | No | ⛔ not subscribed. Formerly used as a compatibility fallback for `PermissionRequest`, but in actual Claude versions both hooks fire concurrently, delivering the same permission event twice; now only `PermissionRequest` is trusted, and without it we degrade to no bubble. |
| 12 | `SubagentStart` | Subagent starts | `agent_type` | No | ⛔ not subscribed in v0.1 (aggregated into the main session's toolUse) |
| 13 | `SubagentStop` | Subagent finishes | `agent_type` | ✅ | ⛔ not subscribed in v0.1 |
| 14 | `TaskCreated` | TaskCreate creates a task | (task metadata) | ✅ | ⛔ not subscribed in v0.1 |
| 15 | `TaskCompleted` | Task marked complete | (task metadata) | ✅ | ⛔ not subscribed in v0.1 |
| 16 | `Stop` | Claude finishes its reply | `transcript_path` (always present); some versions include an `assistant_message` field | ✅ | ✅ registered → `stop`. hopet-emit scans `transcript_path` backward and stops when it reaches this turn's user prompt (to avoid picking up a leftover end_turn from the previous turn), accepting only `stop_reason=="end_turn"` assistant text that comes after it; it also skips transitional text from intermediate `tool_use` turns. If the end_turn line has not been flushed yet, it uses `DispatchSource` to watch transcript write/extend and rereads on each event, with a 5s timeout fallback (the hook is fire-and-forget and does not block Claude). The text is truncated to 120 characters and sent upstream with the payload (field name `assistant_message`). EventRouter writes it to `Session.lastAssistantMessage` for display on the second line of the default bubble; it is cleared by the next `UserPromptSubmit` |
| 17 | `StopFailure` | Turn terminated by an API error | `error_type` (rate_limit/auth_failed/billing_error/...) | No | ✅ registered → `error` (carries error_type) |
| 18 | `TeammateIdle` | Agent team teammate goes idle | (team metadata) | ✅ | ⛔ not subscribed in v0.1 |
| 19 | `InstructionsLoaded` | CLAUDE.md / .claude/rules/*.md loaded | `file_path`, `load_reason`, `memory_type` | No | ⛔ not subscribed |
| 20 | `ConfigChange` | Config file changed | `source` (user_settings/project_settings/...) | ✅ (except policy) | ⛔ not subscribed |
| 21 | `CwdChanged` | Working directory changed | (directory info) | No | ⚠️ not subscribed in v0.1; v0.2 could use it to update the bubble display |
| 22 | `FileChanged` | A watched file changed | `file_path` | No | ⛔ not subscribed |
| 23 | `WorktreeCreate` | Worktree created | (worktree metadata) | ✅ (any non-zero exit blocks) | ⛔ not subscribed |
| 24 | `WorktreeRemove` | Worktree removed | (worktree metadata) | No | ⛔ not subscribed |
| 25 | `PreCompact` | Before context compaction | `trigger` (manual/auto) | ✅ | ⛔ not subscribed in v0.1 (v0.2 may consider a brief "tidying up" animation) |
| 26 | `PostCompact` | Compaction finished | (compaction metadata) | No | ⛔ not subscribed |
| 27 | `Elicitation` | MCP server requests user input | `server` name | ✅ accept/decline/cancel | ⚠️ not subscribed in v0.1 (routing only covers AskUserQuestion); v0.2 will also route to `ask_user` |
| 28 | `ElicitationResult` | User responds to an MCP elicitation | `server`, `content` | ✅ override/block | ⚠️ not subscribed in v0.1; v0.2 routes to `ask_user_resolved` |

### 1.1 Subscribed Claude Code Hooks

```
SessionStart → session_start
SessionEnd → session_end
UserPromptSubmit → user_prompt
PreToolUse → ask_user (when tool_name=AskUserQuestion) | pre_tool_use (otherwise)
PostToolUse → ask_user_resolved (when tool_name=AskUserQuestion) | post_tool_use (otherwise)
PostToolUseFailure → error
PermissionRequest → permission_ask
Stop → stop
StopFailure → error
```

> Authoritative source: `claudeHooks(emitPath:)` in `Sources/Hopet/HookKit/HookScriptTemplates.swift`.
>
> Note 1: Earlier versions also registered `Notification --require notification_type=permission_prompt` as a compatibility fallback for `PermissionRequest`; in practice it fired concurrently with `PermissionRequest`, delivering the same permission request twice, so it was removed entirely.
>
> Note 2: `error` events **no longer change** `PetState`. In real Claude usage, `PostToolUseFailure` includes non-zero exits from commands like `grep`/`head` and fires far too often; switching the seal to `error-interrupted` every time would make users think the session had failed. The code now makes `error` only trigger `cancelPending` (clearing any pending permission/answer bubble) while leaving the current `PetState` unchanged (see the comments in `SessionStateMachine.swift`). The `errorInterrupted` state value is kept, to be re-enabled once a real "session-level error" event source appears.

### 1.2 Codex CLI: The 6 Subscribed Hooks (v0.2+)

Starting with Codex CLI 0.129.0-alpha, Codex exposes a fine-grained lifecycle hook system nearly identical to Claude's (enable it with `[features] codex_hooks = true` in `~/.codex/config.toml`; config file `~/.codex/hooks.json`, with the same shape as Claude's `hooks` dictionary). Starting with v0.2, Hopet hooks into this system directly, replacing the `[notify]` completion notification that was all v0.1 had.

```
SessionStart → session_start
UserPromptSubmit → user_prompt
PreToolUse → pre_tool_use
PostToolUse → post_tool_use
PermissionRequest → permission_ask
Stop → stop
```

Codex currently **does not expose** these events that Claude has, so Hopet does not subscribe to them and relies on other paths on the IPC side as a fallback:

- `SessionEnd` — replaced by the "reclaim after 60 minutes with no events" path in architecture §7.3
- `AskUserQuestion` — Codex has no such built-in tool; question scenarios are carried by `PermissionRequest`
- `PostToolUseFailure` / `StopFailure` — Codex does not split out error events
- `Notification` / `Compact` / `Subagent*` / `Task*` — Codex does not emit these

**Payload naming differences**:

| Field | Claude | Codex | hopet-emit handling |
| --- | --- | --- | --- |
| Event name | `hookEventName` (camelCase) | `hook_event_name` (snake_case) | Not read (not in the allowlist) |
| session id | `session_id` | `session_id` (**often an empty string**) | On the Codex path, when empty, falls back to extracting the uuid from the `transcript_path`'s `rollout-<date>-<uuid>.jsonl` as `codex-<uuid>` |
| Tool-related | `tool_name` / `tool_input` / `tool_use_id` | Same | Reuses the allowlist directly |
| Stop recursion guard | — | `stop_hook_active` (when true, must exit silently, otherwise it recurses) | On the Codex path, `exit 0` once detected |

**Permission reply format**: Codex matches Claude, outputting `{ hookSpecificOutput: { hookEventName: "PermissionRequest", decision: { behavior: "allow"|"deny", message? } } }`; `hopet-emit.emitDecision()` works as-is.

> Known UX caveat: if, on the same machine, Codex `hooks.json` has `PermissionRequest` registered by multiple tools (e.g., clawd-on-desk), multiple hooks receive the event concurrently and each requests a decision. Hopet's merge strategy keeps other tools' entries (it only appends/uninstalls its own marker lines) and does not proactively clean up others — the priority among multiple deciders is determined by Codex's internal rules.

### 1.3 Local Session Watching for the Codex VSCode / Cursor Extension

The Codex VSCode / Cursor extension does not go through `~/.codex/hooks.json`, so the CLI hook chain does not receive lifecycle events from the extension's main sessions. After launch, the Hopet app additionally watches `~/.codex/sessions/**/rollout-*.jsonl` read-only, filters for main sessions where `session_meta.originator == "codex_vscode"` or `source == "vscode"` and `thread_source != "subagent"`, and bridges the local JSONL events into the same `EventRouter`:

```
task_started → user_prompt
user_message → user_prompt (refreshes prompt/title)
function_call / custom_tool_call → pre_tool_use
last function_call_output / custom_tool_call_output → post_tool_use
task_complete → stop
turn_aborted → stop (assistant_message = "Turn aborted")
```

This path is not a synchronous hook: permission approvals inside the extension are still handled by Codex VSCode / Cursor itself; Hopet does not show an interactive approval card, nor does it write back an Allow / Deny / Handoff decision; `permission_ask` continues to come only from Codex CLI hooks. Even if the rollout shows `sandbox_permissions = "require_escalated"` on an `exec_command`, Hopet treats it as ordinary `tool-use`.

---

## 2. PetState Priority

In the new design the pet is a **single global instance**: all active sessions of all AI tools share one pet, and the pet's displayed `aggregatedState` equals the state of the **highest-priority** session among all active sessions.

| Priority | PetState | Meaning | Rationale |
| --- | --- | --- | --- |
| **P0** | `askUser` | Claude called AskUserQuestion and is waiting for the user's answer | User action directly blocks session progress; must be highest |
| **P1** | `permissionPrompt` | Claude raised a permission request | Also blocking, but slightly lower than askUser since the user can occasionally "skip" it |
| **P2** | `errorInterrupted` | Tool / turn failure (enum value kept, but since v0.1 no event source switches to this state — see §1.1 note 2) | The user needs to notice, but it is already terminal and does not block the next action |
| **P3** | `toolUse` | Running a tool | Actively doing work; needs a clear "busy" signal |
| **P4** | `thinking` | Extended thinking (`responding` lasting ≥ 8s) | "Heavier" than a normal reply; should outrank responding |
| **P5** | `responding` | Normal reply in progress | — |
| **P6** | `completed` | Just finished (returns to idle after 2s) | Transient state; should not suppress real activity in other sessions |
| **P7** | `idle` | Idle | Fallback |

Lower number = higher priority. Hopet internally defines `func priority(_ state: PetState) -> Int` returning 0–7.

### 2.1 Design Tradeoffs

- **askUser > permissionPrompt**: both block, but AskUserQuestion is usually a Claude-initiated conversational question that the user must answer before work can continue; a permission request also blocks, but the user can at least quickly approve with "allow all" in the terminal. askUser is more urgent.
- **errorInterrupted > toolUse**: an error is a terminal signal the user needs to notice; if another session is still in toolUse at the same time, showing the error on the pet matters more (the user immediately realizes "a session failed, go check it"), and the other session's progress signal can wait until the error is handled.
- **completed < toolUse / responding**: when session A just finished and session B is still running, the pet should show B's active state; ranking completed higher would produce the misleading effect of "one session finishing turns the whole pet into a celebration".
- **error-interrupted vs completed**: both mean "just ended", but the former needs a warning, hence P2; the latter is just a closing celebration, hence P6.

### 2.2 Tie-Break at Equal Priority

When multiple sessions (from any AI tool) are in states of the same priority:

1. First by `stateSince` descending (most recently changed first)
2. Then by `sessionId` alphabetically (deterministic)

The pet animation always shows the state of the first session after the tie-break. **That session's bubble**, however, is marked with a "highlighted border" to indicate that it is currently driving the pet animation.

---

## 3. Aggregation Algorithm

### 3.1 Trigger Conditions

Pet re-aggregation is triggered whenever any session's `currentState` changes, any session is added or removed, or the Core timer upgrades `responding` to `thinking`.

### 3.2 Algorithm

```swift
func recomputeAggregatedState() {
    let sessions = registry.activeSessions     // active sessions across all AI tools
    guard !sessions.isEmpty else {
        pet.aggregatedState = .idle             // no active sessions → idle
        pet.drivenBySessionId = nil
        return
    }

    let sorted = sessions.sorted { a, b in
        let pa = priority(a.currentState)
        let pb = priority(b.currentState)
        if pa != pb { return pa < pb }
        if a.stateSince != b.stateSince { return a.stateSince > b.stateSince }
        return a.id < b.id
    }
    let leader = sorted.first!
    pet.aggregatedState = leader.currentState
    pet.drivenBySessionId = leader.id
}
```

### 3.3 Edge Cases

| Scenario | Behavior |
| --- | --- |
| All sessions evicted | Pet → `idle` (keeps its position, does not disappear), but all bubbles are removed along with their sessions |
| A single session briefly flashes `completed` (2s timer) | The pet shows the completed celebration only if that session is the leader; otherwise the pet keeps the leader's state and that session's bubble plays its own completion animation |
| A new session is `idle` at the moment it connects (session_start) | Does not affect pet aggregation (idle has the lowest priority) |
| Another session completes (completed) while the pet is in P0 askUser | The pet stays in askUser; the completed session's bubble plays its own small celebration and returns to idle after 2s |
| When AskUserQuestion fires | That session's bubble auto-expands into an answer card; after the user answers, `updatedInput.answers` is returned synchronously through the suspended PermissionRequest hook, working across all terminal hosts (see [features.md §3.4.2](./features.md)) |
| A subagent triggers a synchronous hook (permission_ask / ask_user) | `hopet-emit` recognizes subagent markers such as `parent_session_id` / `agent_id` and tags the event with `isSubagent=true`; `EventRouter` finds the main session with the same `transcript_path` and reroutes the event to it — the bubble always stays on the main session the user can see, and the subagent never creates its own bubble |

### 3.4 Anti-Patterns (Explicitly Not Done)

- ❌ No "weighted / averaged" states: states are discrete, and averaging is meaningless
- ❌ No "rotating display of all sessions": the pet plays only one animation; differences between sessions are carried by the bubbles
- ❌ No "time-decayed priority": an error state is not downgraded just because time passes; it must be overridden by a subsequent event

---

## 4. Synchronization and Versioning

- This file, `architecture.md` §7, and `features.md` §3.1 all describe priority and must stay consistent. Any adjustment must be made in all three places.
- Additions or removals in `EventKind` (`architecture.md` §6.4) must be reflected with v0.1 / v0.2 marks in the §1 table of this file.
- When Claude Code officially releases a new hook, update the §1 table in this file and plan in the architecture §13 milestones whether to include it in the next release.
