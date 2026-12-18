# Hopet Detailed Feature Specification v0.1

> Version: 0.1 (initial draft)
> Last updated: 2026-04-24
> Status: Draft — delivered together with [architecture.md](./architecture.md)

---

## 1. User Personas and Use Cases

### 1.1 Core Users

- **AI Pair Programmer**: developers who work with Claude Code / Codex for long stretches, often with multiple terminals and multiple sessions open.
- **Side-by-Side Worker**: while working in an IDE or browser, the AI session window is hidden; they want to know the AI's status without switching windows.
- **Ritual Enthusiast**: developers who enjoy desktop companions and treat decorating their tools as part of their work ritual.

### 1.2 Typical Scenarios

| Scenario | Current pain point | How Hopet solves it |
| --- | --- | --- |
| The AI is running a long task while the user reads docs | Keeps switching back to the terminal to check progress | The pet keeps playing the "responding" animation; on completion it plays the "completed" animation and can show a notification |
| The AI asks the user via AskUserQuestion | The user doesn't notice the terminal has stopped and is waiting | The pet switches to the dedicated "asking" animation + notch bar text reminder + (optional) notification |
| Permission confirmation needed (Bash/Edit) | Long tasks interleave many permission prompts that are easy to miss | Hook-backed CLI sessions switch to the "permission request" animation and show a decision card; Codex VSCode / Cursor extension approvals still use the extension's own UI |
| Multiple concurrent sessions (`cc-1` / `cc-2` / codex) | Unclear which one is running and which one is stuck | Each session gets its own bubble, positioned without overlap |

---

## 2. Feature Overview

### 2.1 Feature Matrix

| Module | v0.1 | v0.2 | v0.3 |
| --- | --- | --- | --- |
| State-aware animations (Claude Code, idle / responding / thinking / tool-use / permission-prompt / ask-user / completed) | ✅ including ask-user (routed via the AskUserQuestion tool) | ✅ | ✅ |
| State-aware animations (Codex CLI 0.129+, no ask-user or error-interrupted) | ✅ full lifecycle via 6 hooks (`~/.codex/hooks.json`) | ✅ | ✅ |
| State-aware animations (Codex VSCode / Cursor extension) | ✅ read-only local rollout; session / responding / tool / completed states; does not take over extension permission approvals | ✅ | ✅ |
| Event source for the `error-interrupted` state | ⛔ enum value kept, but `PostToolUseFailure` is too routine and has been disabled; see [hooks-and-priority.md §1.1 note 2](./hooks-and-priority.md#11-subscribed-claude-code-hooks) | Depends on a real "session-level error" event appearing in the future | TBD |
| Notch display Dynamic Notch | ✅ three states: collapsed / expanded / fullBubble | ✅ | ✅ |
| Top floating bar fallback (Macs without a notch, `notch.fallbackBarEnabled`) | ✅ | ✅ | ✅ |
| Desktop pet (**single global instance**, aggregating all AI tools and all sessions) | ✅ | ✅ | ✅ |
| Session bubbles (**vertical stack pinned above the pet's head + ScrollView scrolling**, one bubble = one active session) | ✅ shows last cwd component / title / latest reply summary / status badge / state duration | ✅ | ✅ |
| State aggregation (multiple sessions → single pet, by priority) | ✅ see [hooks-and-priority.md](./hooks-and-priority.md) | ✅ | ✅ |
| Subagent synchronous hooks rerouted to the main session | ✅ `EventRouter` finds the main session via `transcript_path`; subagents do not create bubbles | ✅ | ✅ |
| Click the pet itself → start a new session | ⛔ explicitly out of scope (see [architecture.md §12.5](./architecture.md#125-about-free-form-message-input-in-bubbles--a-feature-not-done-in-v01)) | TBD | TBD |
| PermissionRequest decisions in the bubble (Allow / Deny / Ask) | ✅ synchronous reply over the hook socket, works across all hosts | ✅ | ✅ |
| AskUserQuestion auto-expanding answer form (options + custom text + multiSelect) | ✅ hook replies with `updatedInput.answers`, works across all hosts | ✅ | ✅ |
| ExitPlanMode plan-approval card (plan markdown + keep-planning feedback) | ✅ | ✅ | ✅ |
| **Free-form typing in the bubble to inject messages** (on idle / any-state sessions) | ⛔ macOS has no clean, general injection path; see [architecture.md §12.5](./architecture.md#125-about-free-form-message-input-in-bubbles--a-feature-not-done-in-v01) | Evaluate PTY wrapper / IDE extension | TBD |
| Preferences panel with 8 tabs (Overview / Themes / Appearance / Bindings / Hooks / Behavior / Notifs / About) | ✅ all implemented | ✅ | ✅ |
| Theme system — built-in Hopi theme | ✅ | ✅ | ✅ |
| Theme system — user custom themes (8 GIFs + manifest, automatic folder / `.zip` scan) | ✅ | ✅ | ✅ |
| Theme system — `.hopettheme` zip distribution | ⛔ | ⛔ | ✅ with zip slip protection |
| Theme switching (single global theme) | ✅ `HopetConfig.activeThemeId` | ✅ | ✅ |
| Hook installation wizard + Doctor | ✅ | ✅ | ✅ |
| Listener soft-mute toggle (hook files untouched, events dropped at runtime) | ✅ | ✅ | ✅ |
| Notification Center banners | ⚠️ NotificationsTab only has placeholder toggles; UserNotifications not actually registered | ✅ wired up | ✅ + theme sounds |
| Onboarding wizard + permission guidance | ⛔ | ✅ | ✅ |
| Shortcut recording / global shortcuts | ⛔ | TBD | ✅ |
| `hopet` CLI | ⛔ | ✅ | ✅ |
| Auto-update (Sparkle + EdDSA) | ⛔ | ✅ | ✅ |

> Legend: `✅` = delivered; `⚠️` = in progress / limited; `⛔` = explicitly not delivered in this release (aligned with architecture.md §1.2 / §13).

### 2.2 Non-Functional Requirements

- **Startup time** ≤ 1.5s until the pet is visible
- **Single pet idle CPU** ≤ 1% (Apple Silicon M1)
- **Single pet idle memory** ≤ 80 MB
- **Animation frame rate**: 60 fps; automatically drops to 30 fps in Low Power Mode
- **IPC end-to-end latency** ≤ 50ms (from hook script exec to animation switch)

---

## 3. Core Features in Detail

### 3.1 State Awareness and Animation Mapping

Complete mapping of the eight states (using the built-in "Hopi" baby seal theme as the example). The **Priority** column decides which state is shown when multiple sessions are aggregated into the single pet (lower number = higher priority; see [hooks-and-priority.md §2](./hooks-and-priority.md#2-petstate-priority)):

| Priority | PetState | Trigger event | Pet animation (Hopi) | Notch bar text | Notification | v0.1 |
| --- | --- | --- | --- | --- | --- | --- |
| **P0** | `ask-user` | Claude `PreToolUse` hook (`tool_name == AskUserQuestion`, fire-and-forget so the UI can show early) + `PermissionRequest` hook (same call, carries `requestId`, held until the user answers) | Tilts head + holds up a question-mark sign with both flippers | `❓ Waiting for your answer` | ⛔ banner placeholder | ✅ + that session's bubble auto-expands into a dialog bubble |
| **P1** | `permission-prompt` | Claude `PermissionRequest` hook (the Notification compatibility fallback was removed to avoid double delivery) | Rears up alertly, eyes wide + flashing red exclamation mark | `⚠️ Permission needed` | ⛔ banner placeholder | ✅ |
| **P2** | `error-interrupted` | **Currently no event source** — on Claude, `PostToolUseFailure` is too routine (non-zero exits from commands like `grep` / `head`), so it now only triggers `cancelPending` without changing state. The enum value is kept | Slumps into a limp mochi blob + small lightning bolt | `Interrupted` | Configurable | ⛔ (enum usable, but never triggered) |
| **P3** | `tool-use` | Claude `PreToolUse` hook (`tool_name != AskUserQuestion`), same for Codex | Wears round glasses and flips through a book / tool icons float beside its flipper | `Running tool…` | — | ✅ |
| **P4** | `thinking` | responding lasts ≥ 8 s (actively decided by `ThinkingTimer`, no corresponding hook) | Rests chin on a front flipper, ellipsis bubble blinking above its head | `Thinking deeply…` | — | ✅ |
| **P5** | `responding` | Claude `UserPromptSubmit` hook, same for Codex | Both front flippers alternately tap a tiny keyboard | `Responding…` | — | ✅ |
| **P6** | `completed` | Claude `Stop` hook, same for Codex | Happily claps flippers + small hop (non-looping, 1 s) | `Done ✓` | Configurable | ✅ |
| **P7** | `idle` | No active session / 2 s after completed (`CompletedDecayTimer`) | Lies propped up, blinking, body rising and falling with its breath, occasionally flapping its short tail flipper | `Idle` | — | ✅ |

**Aggregation rule**: the pet shows the **highest-priority** state among all active sessions (across all AI tools) (authoritative definition in [hooks-and-priority.md §2](./hooks-and-priority.md#2-petstate-priority)). Hopet has exactly one pet globally; it does not multiply with the number of sessions or tools. **The leader session's bubble border is highlighted**, so users can see at a glance which session the current pet state comes from.

Animation switching is handled directly by `withAnimation` in the SwiftUI view layer; there is no separate `AnimationController`.

**Priority**: when several candidate states exist at the same moment, selection follows the priority `ask-user > permission-prompt > error-interrupted > tool-use > thinking > responding > completed > idle`, and the notch bar always shows only the highest-priority one.

### 3.2 Notch Display Dynamic Notch

#### 3.2.1 Three-State Design

```mermaid
stateDiagram-v2
    [*] --> collapsed
    collapsed --> expanded: click after hover shows ↓ / high-priority state
    expanded --> collapsed: click ↑ / completed summary 3s timeout / pending cleared
```

Visual presentation of each state:

| State | Size | Content | Trigger |
| --- | --- | --- | --- |
| **collapsed** | A black area close to the physical notch width (about 160–220 pt on notched Macs, 184 pt for the no-notch fallback); height = top notch safe area + 26 pt status strip | The bottom status strip shows a small colored dot + the highest-priority state text (`Idle` / `Thinking…` / `Responding…`, etc.); on hover a ↓ appears on the right | Default state |
| **expanded** | Max width 560 pt; height wraps content and never exceeds 1/4 of the screen height; the completed summary stays for 3s on its own before collapsing (unaffected by the 2s completed→idle decay) | A ↑ collapse control area is reserved at the top, with the body starting below it; permission / AskUser / completion summary cards; when expanded manually, shows current session details (state / cwd / latest prompt / latest reply, elapsed time refreshed every second); no separate close button anymore | Clicking ↓ in collapsed, or permission-prompt / ask-user / completed occurring |
| **fullBubble** | Adapts to the bubble content | Embeds the active bubble content directly beneath the notch (experimental, contained only in `NotchView.swift`) | Internal use |

#### 3.2.2 Anchoring and Motion

- Positioning: uses `NSScreen.safeAreaInsets` and `auxiliaryTopLeftArea / auxiliaryTopRightArea` (macOS 14+) to derive the main screen's notch gap; on notched screens a pure black area is rendered from the very top of the screen, its height covering the top safe area with a 26 pt status strip appended at the bottom, and the state text placed only in that bottom strip. The no-notch fallback bar anchors to the bottom edge of the menu bar.
- Expansion motion: the window is anchored at the top; expanded and collapsed share the same screen center point; width grows outward from the center to a maximum of 560, and height expands downward to fit the content; `spring(response: 0.44, damping: 0.92)`, with the window frame using a 0.42s ease-in-out.
- Level: `.statusBar + 1`, ensuring the menu bar never covers the black fill below the notch; window width is constrained to the notch's center gap; it spans all Spaces and does not enter Mission Control.
- Multiple displays: the notch bar is preferentially rendered on the built-in notched screen; the main-screen fallback bar is used only when there is no notched screen. The pet itself displays normally on external monitors.

#### 3.2.3 Fallback Strategy (Macs Without a Notch)

- Macs without `safeAreaInsets.top > 0` → enable `FallbackTopBarWindow`:
  - A 184×26 black strip floats at the top center of the screen
  - Same three-state capabilities as the notch bar
  - Off by default; can be turned on in Preferences (to avoid covering the menu bar)
- Users can also force "pet only, no top bar" in Preferences.

---

### 3.3 The Desktop Pet Itself

Hopet has **exactly one pet globally**, shared by all active sessions of all AI tools (Claude / Codex / others in the future). Pet state = the state of the highest-priority session among all active sessions (see [hooks-and-priority.md §2-3](./hooks-and-priority.md#2-petstate-priority) for the aggregation rules).

#### 3.3.1 Window Behavior

- `NSPanel` + `.nonactivatingPanel` + `.fullSizeContentView`: clicking the pet does not steal focus from the current app
- `collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]`: spans all Spaces and does not appear in `⌘Tab`
- `level = .floating + 1`: floats above normal windows but below system alerts
- Fully transparent background; the pet and the bubbles respond to clicks separately (HitTestProxy decides by alpha > 0.1)

#### 3.3.2 Position and Dragging

- On launch, reads `lastPosition` from `config.json`; on first launch the pet defaults to the bottom right of the main screen
- Long press for 0.2s to enter drag mode; on release it snaps to the nearest screen edge (snapping can be disabled)
- When the pet is dragged, **the session bubbles follow** (keeping the surrounding geometry)
- When dragged off-screen it is automatically clamped back into the visible area

#### 3.3.3 When There Are No Active Sessions

The pet stays visible as idle (serving as a window to "glance at the current state"); it can be set to "hide when there are no sessions" in Preferences.

#### 3.3.4 Interaction Feedback

| Action | Feedback |
| --- | --- |
| Mouse hover | The view layer has no tooltip yet (planned) |
| Left-click the pet itself | No action in v0.1 (formerly used for "start new session", removed) |
| Right-click the pet | The view layer has no context menu yet (planned; the menu bar icon serves as the fallback entry point) |
| Long press (≥ 0.2 s) | Enters dragging (window position follows, bubble ScrollView moves in sync) |
| **Left-click a bubble** | Does not "expand into a large card" — a bubble's expanded state is driven entirely by `Session.pendingKind` (Permission / AskUserQuestion / ExitPlanMode); with no pending item it is the fixed default card (title / cwd / latest reply / status badge / state duration) |
| ✕ in the bubble's top right | Manually dismisses this session bubble (if a genuinely live session is closed by mistake, it is cold-rebuilt on its next state event) |

---

### 3.4 Input Entry Points

v0.1 has only two user input entry points, both built on the premise of **Claude speaking first** (the hook waits synchronously). It does **not** offer "type to Claude in an idle bubble", nor "click the pet itself to start a new session" — the latter is essentially the same class of problem (see [architecture.md §12.5](./architecture.md#125-about-free-form-message-input-in-bubbles--a-feature-not-done-in-v01)).

| Trigger | Meaning | Path taken |
| --- | --- | --- |
| **PermissionRequest auto-expand** (Claude-initiated) | Answer whether a tool call is allowed | §3.4.1 |
| **AskUserQuestion auto-expand** (Claude-initiated) | Answer Claude's question | §3.4.2 |

How to start a new session: users run `claude` / `codex` as usual in their own terminal / Cursor / VS Code / IDE-embedded terminal; Hopet detects it automatically via hooks, and a new bubble appears with the SessionStart event.

Main sessions of the Codex VSCode / Cursor extension do not trigger `~/.codex/hooks.json`; Hopet detects their state read-only through a local rollout watcher. This path has no synchronous approval reply, so permission approvals raised by the extension do not show a Hopet decision card.

#### 3.4.1 PermissionRequest Auto-Expand

When Claude triggers the `PermissionRequest` hook (e.g., to run a tool that needs permission, such as Bash/Edit):

1. hopet-emit forwards the request to Hopet over the socket; **the Claude process is suspended waiting for the response** (30s timeout)
2. That session's bubble **automatically expands from its surrounding state** into a decision card showing the tool name + the tool input. The input is read from the full nested `tool_input` (never the 256-char flat keys), is not line-limited or truncated, and scrolls inside a capped, selectable monospaced block. Control characters are made visible: newline → `⏎` + line break, tab → `⇥`, and other control / invisible format characters (bidi overrides and isolates, zero-width characters, BOM) → `\u{XXXX}` tokens (`VisibleText.escape`). What is shown depends on the tool (`PermissionDetails.make`): Bash the full `command`; WebFetch the URL; Write the path plus a content preview with line and byte counts; Edit the path plus the replaced and replacement strings (labelled "Replace all" when `replace_all` is set); every other tool (including MCP tools) the whole `tool_input` as pretty-printed JSON. Previews other than the command are capped at 4,000 characters with an explicit `… (+N chars)` marker
3. The user clicks **Allow** / **Deny** / **Handoff**
4. The decision is written back over the same suspended socket: `{ "hookSpecificOutput": { "hookEventName": "PermissionRequest", "decision": { "behavior": "allow"|"deny" } } }`
5. Claude receives the decision and continues its tool-call loop; if "hand off to terminal" is chosen, `{}` is returned and Claude falls back to its own TUI prompt

Works across all hosts — iTerm / Apple Terminal / VS Code / Cursor embedded terminals / Ghostty / Warp, etc. — because this path is protocol-level and unrelated to terminal injection.

Approval prompts from the Codex VSCode / Cursor extension itself do not go through this hook socket; Hopet does not take over their Allow / Deny / Handoff, and during approval it shows at most the ordinary tool execution state.

#### 3.4.2 AskUserQuestion Auto-Expand

`AskUserQuestion` is a built-in Claude Code tool; every call goes through the standard `PermissionRequest` hook (Hopet branches on that hook via `tool_name=="AskUserQuestion"`).

1. hopet-emit passes `tool_input.questions` through to Hopet
2. The bubble **auto-expands** into a 360×220 answer card: title/index + question + option buttons (from `tool_input.options`) + a custom text field
3. With multiple questions, they are answered page by page; each question requires an answer before moving to the next page
4. On submitting the last page, a single reply is sent:

   ```json
   {
     "hookSpecificOutput": {
       "hookEventName": "PermissionRequest",
       "decision": {
         "behavior": "allow",
         "updatedInput": {
           "questions": [...original questions],
           "answers": { "Question text A": "Answer A", "Question text B": "Answer B" }
         }
       }
     }
   }
   ```

5. Claude reruns the AskUserQuestion tool with `updatedInput`; the tool recognizes the `answers` field and returns it directly as the result

The pet animation switches to the `ask-user` state in sync. **This path also works across all hosts** — it does not depend on PTY injection or terminal automation.

#### 3.4.3 About "Free-Form Typing to Claude" and "Click the Pet to Start a New Session"

Two features that might seem obvious are both out of scope for v0.1:

- **Free-form typing to Claude in a bubble**: macOS has no reliable reverse stdin injection path (see [architecture.md §12.5](./architecture.md#125-about-free-form-message-input-in-bubbles--a-feature-not-done-in-v01))
- **Click the pet itself to start a new session**: essentially the same class of problem — even with a directory picker + input field, the command could only be copied to the clipboard for the user to paste themselves; Hopet does not hold the new session's stdin. This "looks guided but is actually disconnected" experience was removed from v0.1

Neither will be brute-forced with a PTY wrapper / IDE extension — the former requires changing how sessions are launched, the latter requires installing extra components, and both stray from Hopet's positioning as a "perception layer + protocol layer".

To send Claude a new message: type as usual in your own terminal / Cursor / VS Code / IDE-embedded terminal. Hopet only maps state changes to desktop animations via hooks; it does not replace the input UI.

---

### 3.5 Session Bubbles

Bubbles are **stacked vertically above the pet's head + scroll in a ScrollView**; each bubble = one active session (across AI tools). A bubble is the minimal carrier of the pet's identity information, providing key metadata such as cwd / title / latest reply summary / status badge / state duration.

> The old design arranged bubbles in a ring around the pet. Problems: bubbles went off-screen when the pet was near a screen edge, the Leader arc's visual pointer could not be hit-tested, and 6+ bubbles looked crowded. The vertical stack gives bubbles a clear order by `startedAt` descending (newest on top), is scrollable, and can host tall cards such as plan-approval / askUser.

#### 3.5.1 Default Content

The default card (with no pending item) is laid out in rows:

```
┌────────────────────────────────────────┐
│ Title                          [×]     │  ← session title (≤ 40 chars); row not rendered when there is no title (avoids duplicating the cwd row below)
│ 📁 Hopet · Responding · running 3s     │  ← last cwd component / status badge / stateDurationPhrase
│ "Looking at PetStageView.swift…"       │  ← lastAssistantMessage (start of this turn's reply extracted by the Stop hook, ≤ 120 chars)
└────────────────────────────────────────┘
```

`stateDurationPhrase` shows `running 5m` in running states and `5m ago` in terminal states (idle / completed / errorInterrupted).

Bubble border color = that session's current state color (bold for the leader, regular for others).

#### 3.5.2 Visual Specs

| Element | Estimated value |
| --- | --- |
| Default card height | 76 pt |
| Permission decision card | 260 pt |
| Plan-approval card (ExitPlanMode) | 430 pt |
| AskUserQuestion answer card | 390 pt |
| Legacy fire-and-forget question card (legacyQuestion) | 120 pt |
| Visible default cards (more scroll) | 5 |
| Bubble spacing | 6 pt |
| Bubble-to-pet spacing | 6 pt |
| Font | System monospaced, per preferences.md §11.4 |
| Stroke | Hard black 1.5 pt (normal) / 2.5 pt (leader) |
| Shadow | Blocky offset (no blur), same visual language as the bubble PixelChrome |

See [architecture.md §12.4](./architecture.md#124-session-bubble-layout-algorithm) for the layout algorithm.

#### 3.5.3 Leader Highlight

The pet's aggregated state is driven by the "highest-priority session" (see [hooks-and-priority.md §3](./hooks-and-priority.md#3-aggregation-algorithm)). The bubble corresponding to `PetInstance.drivenBySessionId`:

- Has a bold stroke
- Stroke color = current pet state color

This lets users see at a glance "which session is the source of the current pet state".

#### 3.5.4 Expansion Behavior (Driven by pendingKind)

A bubble's form is determined entirely by `Session.pendingKind`; no user click is needed:

| pendingKind | Form | Trigger |
| --- | --- | --- |
| `nil` | Default card | No pending synchronous hook |
| `permission` | Permission decision card (Allow / Deny / Ask) | `PermissionRequest` hook (see [§3.4.1](#341-permissionrequest-auto-expand)) |
| `planApproval` | Plan-approval card (plan markdown + keep-planning feedback) | `PermissionRequest` hook with `tool_name == ExitPlanMode` |
| `askUser` | AskUserQuestion answer card (option buttons + custom text + multiSelect) | `PermissionRequest` hook with `tool_name == AskUserQuestion` (see [§3.4.2](#342-askuserquestion-auto-expand)) |
| `legacyQuestion` | Legacy fire-and-forget question card (shows the question only, no answer input) | `tool_name == AskUserQuestion` on the `PreToolUse` path (lets the UI enter the answering state early; the actual synchronous answer goes through the `PermissionRequest` path) |

Each bubble has a ✕ in its top right for manual dismissal.

#### 3.5.5 Adapting to Screen Edges

The pet window height is bounded by `PetWindow.stageSize.height`; the bubble ScrollView viewport is capped to the window's available space. When the pet is near the bottom of the screen it is `clamp`ed back into the visible area, and the bubbles stay pinned above its head.

#### 3.5.6 Number of Bubbles

No hard limit — anything beyond the visible area scrolls. In practice more than 5 active sessions at once is rare; any extras are handled by the ScrollView.

---

### 3.6 Preferences Panel

A custom-drawn `PixelTabBar` segmented control at the top (not the system `TabView`), with everything rendered on `PixelGridBackground`, in the same visual language as the pet bubbles / notch bar. See [preferences.md §11](./preferences.md) for the detailed pixel-art design.

Tab order: **Overview · Themes · Appearance · Bindings · Hooks · Behavior · Notifs · About**.

#### 3.6.1 Overview

- Global pet card: state glyph + active session count + Locate button (makes the pet flash so you can find it)
- Display quick card: `Show notch bar` writes `UserDefaults notch.enabled` and shows / hides the notch bar in real time; `Show pet` writes `UserDefaults pet.visible` and shows / hides the pet window in real time
- Sessions list: one row per session (tool name / title / state / badgeLabel / elapsed time / `×` delete button)
- Empty-state hint

#### 3.6.2 Themes

- List of installed themes; each `PixelCard` shows a 56×56 first-frame preview + name + description + Apply / Delete buttons
- "Import Theme…" button at the top: opens a sheet
  - Theme name field + 8 `PixelDropSlot`s (ordered by `PetState.allCases`)
  - Or drag in a folder / `.zip`; `UserThemeImporter.DirectoryScan` automatically matches PetStates by filename and reports missing / duplicate / unrecognized files
- User themes show a `[user]` badge; the built-in `hopi.default` has no Delete button

#### 3.6.3 Appearance

- Three-way `PixelSegmentedControl`: Light / Dark / System
- Takes effect immediately (`NSApp.appearance = NSAppearance(named: ...)`), with the preference also written to `HopetConfig.appearance`

#### 3.6.4 Bindings (Global Theme)

- A single `PixelCard`: global theme `Picker(.menu)`, written to `HopetConfig.activeThemeId`
- Since v0.x the pet is a single global instance, so there is only one global theme value — the table-style "bind per AI" has been dropped; if per-cwd / per-session theme switching is introduced in the future it will be modeled separately

#### 3.6.5 Hooks

- One `PixelCard` per recognized AI tool: tool name + `Listening on/off` status + `PixelToggle` (soft mute)
- The toggle does not touch hook files — they are written unconditionally at launch; off only makes EventRouter silently drop events and clears bubbles with no pending item
- Bottom `PixelCard`: Doctor "Run" button + monospaced ScrollView showing the diagnostic output

#### 3.6.6 Behavior

Four `PixelCard`s (General / Notch / Terminal / Diagnostics). The Notch section's `Show notch bar` shares `UserDefaults notch.enabled` with the identically named toggle in Overview and controls notch bar visibility in real time; `Show top bar on non-notch displays` writes `UserDefaults notch.fallbackBarEnabled` and only affects the fallback top bar on screens without a physical notch. The other Behavior items are still a preferences UI skeleton and are not all wired into the runtime.

#### 3.6.7 Notifications

Two `PixelCard`s (Banners category toggles / Sound placeholder note). Currently only a UI placeholder; UserNotifications is not actually registered (to be wired up in v0.2).

#### 3.6.8 About

A centered `PixelCard`: project title + version + one-line description + feedback link.

---

### 3.7 Theme System

#### 3.7.1 Theme Loading Flow

```mermaid
flowchart TD
    Start["App launch"] --> Builtin["DefaultTheme.hopi hardcoded construction"]
    Builtin --> Scan["Scan ~/.hopet/themes/*/manifest.json"]
    Scan --> Decode{"Decode manifest.json"}
    Decode -->|GIF theme| BuildGIF["Collect 8 GIFs by PetState.rawValue<br/>build FrameAnimation.gifFile(url:)"]
    Decode -->|Codex pet| BuildCodex["Keep spritesheet.png / webp<br/>build atlas animations from fixed mapping"]
    Decode -->|Failure| Skip["Skip and warn"]
    BuildGIF --> Store["ThemeStore holds the list"]
    BuildCodex --> Store
    Store --> Active["activeThemeId taken from HopetConfig,<br/>falls back to hopi.default if missing"]
```

GIF rendering goes through `GIFAnimationView`: `ImageIO` decodes all frames, preserving the GIF's embedded variable frame delays, and `TimelineView` binary-searches the current frame by `(elapsed % totalDuration)`; the frame image cache key = `(URL.path, mtime)`, so deleting / re-importing a theme changes the mtime and invalidates the cache automatically. Codex pets are decoded directly from the v1 1536×1872 or current v2 1536×2288 PNG / WebP atlas, with frames cropped from the first 9 standard action rows; no intermediate GIF files are generated.

#### 3.7.2 Importing User Themes

See [preferences.md §5.3](./preferences.md). Entry point: the "Import Theme…" button in ThemesTab. Three ways to fill it in:

- **Fill 8 slots manually**: drag in or select one GIF for each `PetState`
- **Automatic folder / .zip scan**: drag in a whole directory or `.zip`; `UserThemeImporter.DirectoryScan` matches PetStates by filename (case-insensitive, ignoring `-` / `_` / spaces)
- **Codex pet package**: select a folder or `.zip` containing `pet.json` and `spritesheet.png` or `spritesheet.webp`; the original atlas is kept, not transcoded to GIF

Validation:
1. UTI must be `public.gif` (prevents bypass by renaming to `.gif`)
2. `CGImageSourceCreateWithURL` must succeed with frame count ≥ 1
3. Any validation failure → delete the partial directory, show the error in red, keep the sheet open for correction

Codex pet validation: `pet.json.spritesheetPath` must be `spritesheet.png` or `spritesheet.webp`; v1 packages are 1536×1872 (8×9), v2 packages are identified by `spriteVersionNumber: 2` and are 1536×2288 (8×11), each cell 192×208. Both generations require `id` / `displayName` / `description`; `kind` is an optional field only in the old v1. The importer checks alpha cell by cell and only accepts visible frames that are contiguous from left to right; content reappearing after an empty frame, or a v2 frame count that violates the contract, is rejected to avoid playing blank frames. Exactly one package is allowed, either at the root or in a single-level subdirectory.

> v0.1 does not support `.hopettheme` zip distribution (with zip slip protection, deferred to v0.3+). Currently a zip is only used as a "one-shot import container": once import completes it is extracted to `~/.hopet/themes/<id>/` immediately and the staging area is discarded.

#### 3.7.3 Quick Guide to Custom Themes

1. Prepare 8 GIFs named by `PetState.rawValue`: `idle.gif` / `responding.gif` / `thinking.gif` / `tool-use.gif` / `permission-prompt.gif` / `ask-user.gif` / `completed.gif` / `error-interrupted.gif`
2. Put them in a folder or pack them into a `.zip`
3. In ThemesTab click Import Theme…, enter a theme name, and drag in the folder / zip
4. Click Apply to activate it

**Frame specs**:
- Transparent-background GIFs; 8–24 frames per state recommended; loops should join seamlessly
- All 8 files **are required** — if any one is missing, the whole theme is invalid

**Codex pet state mapping**: Hopet's session states emphasize "what is needed right now" more than the Codex atlas action rows do. The default mapping is fixed as follows; state colors, bubbles, and permission interactions are still rendered by Hopet itself:

| Hopet state | Codex atlas row | Design rationale |
| --- | --- | --- |
| `idle` | `idle` | No active session |
| `thinking` | `review` | Reviewing/deliberating visually fits deep thinking best |
| `responding` | `running` | Continuously advancing the main task |
| `tool-use` | `run right` | Tool execution uses a clear forward motion |
| `permission-prompt` | `waiting` | The pet waits for the user's decision |
| `ask-user` | `waving` | Actively hails the user for an answer |
| `completed` | `jumping` | Positive feedback after completion |
| `error-interrupted` | `failed` | Failure/interruption feedback |

`run left` is a Codex facing-direction animation and does not represent a distinct session state. Hopet's pet does not move around the desktop per session, so it is not mapped.

---

## 4. Built-in Themes (v0.1)

### 4.1 Hopi — The Chubby Baby Seal

- `id`: `hopi.default`
- Style: pixel art + slight anti-aliasing, cute-leaning; the subject is a chubby baby seal with a teardrop-shaped body and a short tail flipper
- Total animation count: 8 states × about 12 frames on average ≈ 96 PNGs
- Total texture size per pet ≤ 3 MB (after packaging)
- Palette: primary `#B8C7D4` (seal blue-gray), belly white `#F5F7FA`, outline `#2A3A4A`, accent `#F4A258` (used for eye highlights and the completion animation)
- Animation design notes:
  - `idle`: lying propped up, body rising and falling slightly with each breath, blinking its big eyes every 3s, occasionally flapping its short tail flipper
  - `responding`: both front flippers alternately tap a virtual keyboard, one cycle per 1s, head swaying slightly left and right
  - `thinking`: one front flipper propped against its chin in a pondering pose, a question-mark/ellipsis bubble flickering above its head
  - `tool-use`: puts on small round glasses, with tool icons like a wrench/book floating beside its flipper
  - `permission-prompt`: rears up alertly, eyes wide, a red exclamation mark flashing above its head
  - `ask-user`: tilts its head, holding up a yellow question-mark sign with both front flippers
  - `completed`: happily claps its flippers + does a small hop in place, sprinkling little stars above its head (non-looping, 1s)
  - `error-interrupted`: the whole seal slumps into a limp mochi blob, with a small dark lightning bolt floating above

### 4.2 Design File Organization

- Source files: Figma (the theme package ships with a README linking to the `.fig` at delivery)
- Export: per-frame PNGs + `manifest.json`, generated automatically by `scripts/build-theme.sh`

---

## 5. Hook Installation and Uninstallation Flow

### 5.1 First-Time Installation (Claude Code)

When clicking "Hooks → Claude Code → Install" in the panel:

1. Check whether `~/.claude/settings.json` exists; if not, create an empty `{}`
2. Back it up to `~/.claude/settings.json.hopet.bak` (with timestamp)
3. Merge the hook entries listed in architecture doc 8.4; when a hook with the same name already exists, **append** (keeping the user's existing hooks)
4. Copy `hopet-emit` from the bundle resources to `~/.hopet/bin/hopet-emit` and `chmod +x`
5. Call `HookDoctor`:
   - settings.json syntax is valid
   - `~/.hopet/bin/hopet-emit` exists and is executable
   - The socket path is reachable (the app is running)
6. The UI shows a Healthy check mark

### 5.2 Uninstallation

- Removes the entries Hopet added, keeping the user's other hooks
- Optionally restores the most recent `.hopet.bak`
- Keeps `~/.hopet/bin/hopet-emit` for easy reinstallation; the full uninstall option deletes the entire `~/.hopet/bin/`

### 5.3 Upgrades

- On app upgrade, if the `hopet-emit` version is older than the bundled version, the binary is replaced automatically (settings.json is not changed)

### 5.4 Troubleshooting (Sample HookDoctor Output)

```
✓ ~/.claude/settings.json exists and is valid
✓ Found 7 Hopet-injected hook entries
✗ ~/.hopet/run/hopetd.sock does not exist
  → Make sure Hopet.app is running
✓ ~/.hopet/bin/hopet-emit is executable (mode 0755, 1.4 MB)
```

---

## 6. Preferences Reference

The actual on-disk schema lives in `Sources/Hopet/Core/HopetConfig.swift`, consistent with [preferences.md §4.3](./preferences.md). `~/.hopet/config.json` currently holds only these keys:

| Key | Type | Default | Description |
| --- | --- | --- | --- |
| `version` | Int | 1 | Schema version; an unknown version falls back entirely to defaults with a warning |
| `appearance` | Enum | `system` | `light` / `dark` / `system`; switching takes effect immediately (`NSApp.appearance`) |
| `activeThemeId` | String | `hopi.default` | Current theme id; if at launch it points to a nonexistent theme (after the user deletes its directory), falls back to `hopi.default` and writes it back |
| `listeners.claudeCode` | Bool | `true` | Claude Code listener soft mute; when off, EventRouter silently drops events and SceneRouter clears bubbles with no pending item; hook files are untouched |
| `listeners.codex` | Bool | `true` | Codex CLI listener soft mute; same meaning as above |

The following UI visibility preferences are deliberately kept in `UserDefaults` and not in `~/.hopet/config.json`:

| Key | Type | Default | Description |
| --- | --- | --- | --- |
| `pet.visible` | Bool | `true` | Single source of truth for the Overview / menu bar toggle; `SceneRouter` shows/hides the pet window in real time |
| `notch.enabled` | Bool | `true` | Single source of truth for Overview / Behavior Notch; `SceneRouter` shows/hides the notch bar in real time |
| `notch.fallbackBarEnabled` | Bool | `false` | Toggle for the fallback top bar on displays without a physical notch; can only appear when `notch.enabled = true`; `SceneRouter` recomputes immediately on change |

Other keys listed in earlier docs, such as `general.launchAtLogin` / `pet.maxConcurrent` / `bubble.preferredTerminal` / `notifications.*` / `advanced.logLevel`: BehaviorTab / NotificationsTab are currently only UI placeholder skeletons, **not all wired to runtime behavior, and not written to config.json**. These will be added to the HopetConfig schema when they actually land in v0.2.

---

## 7. Keyboard Shortcuts

> v0.1 does not implement shortcut recording or global shortcut registration — the table below is planned. The current fallback entry point is the menu bar icon (left-click opens the menu: Show Pet / Open Preferences / Quit).

| Shortcut | Action | Scope | v0.1 status |
| --- | --- | --- | --- |
| `⌘⇧H` | Show/hide pet | Global | ⛔ |
| `⌘,` | Open Preferences panel | When app is active | ⛔ |
| `⌘W` | Close current window | When app is active | ⛔ |
| `Esc` | Collapse bubble / cancel drag | Bubble active | ⛔ |
| `↩` | Submit Permission decision / AskUserQuestion answer | Corresponding card active | ⛔ (reachable via buttons) |

### 7.1 Recording and Conflict Handling

- **Recording UI**: the Behavior tab provides a shortcut recorder (based on the `KeyboardShortcuts` library or a custom implementation); users can customize two global shortcuts
- **Reserved shortcuts blocked**: recording system-reserved keys (`⌘Q` / `⌘Tab` / `⌘Space`, etc.) is not allowed, with real-time "Already used by the system" feedback while recording
- **Registration failure handling**: when a call to `RegisterEventHotKey` fails (usually because another app has claimed it):
  1. The menu bar icon shows a small warning badge
  2. In the Behavior tab, that shortcut's row is highlighted yellow + hint text "Already used by another app; consider changing it"
  3. Two buttons are offered: "Record Again" and "Disable This Shortcut"
  4. Registration is not retried (to avoid loops) until the user acts manually
- **Conflict observability**: the output of the "Diagnostics" button at the bottom of Preferences includes the current registration status of both global shortcuts
- **Disabling**: each global shortcut can be disabled independently; after disabling, the menu bar entry point and the in-app "Open Preferences" button remain reachable

### 7.2 Ultimate Fallback

Regardless of global shortcut status, the menu bar icon is always a 100% reachable entry point: left-click opens the menu ("Quick Ask…" / "Show Pet" / "Preferences…" / "Quit").

---

## 8. Permissions and First-Run Onboarding

> v0.1 does not implement the Onboarding wizard; the following is planned for v0.2. Currently the first launch goes straight to the main interface, and users must open the Hooks tab in the Preferences panel themselves to complete installation.

### 8.1 Onboarding Pages (planned for v0.2)

The flow is a 5-step wizard:

1. **Welcome** — a short animation demoing one complete state flow
2. **Choose default AI tools** — Claude Code / Codex (multiple selection allowed)
3. **Install Hooks** — one-click install, with manual instructions on failure
4. **Grant permissions** (requested as needed): Notifications (recommended)
5. **Done** — shows the first pet and triggers one `completed` animation as a welcome

### 8.2 Fallback When Permissions Are Missing

- Permission / AskUserQuestion answering does not depend on any macOS permission (the hook channel is protocol-level)
- Notification Center banners are not actually registered in v0.1 (NotificationsTab only has placeholder toggles)
- The small red dot on the menu bar when any key permission is missing is planned for v0.2

---

## 9. Errors and Fallback Handling

### 9.1 Runtime Errors

| Error scenario | Behavior |
| --- | --- |
| Socket creation fails (address in use) | Automatically unlinks the stale socket and retries 3 times; if it still fails, red dot on the menu bar + log |
| Hook event JSON parsing fails | Logs a warning, discards that event, other events unaffected |
| Theme loading fails | Falls back to the built-in `hopi.default`; shows an alert to the user |
| Frame image missing | That state's animation falls back to the static first frame |
| Display configuration changes (external monitor plugged/unplugged) | Recomputes the notch rect and pet position after a 0.5s debounce |
| Dark/light mode switch | Notch bar and panel follow automatically; pet themes may declare their own `variantDark` |
| System power-saving mode | Animations drop to 30fps; notch bar motion is reduced |
| Accessibility permission revoked | Falls back and notifies the next time mode A is used |
| All permissions forgotten by the system after an app upgrade | An inherent limitation of unsigned distribution (TCC binds by signature); when the first launch detects all permissions are lost, a one-time re-onboarding page is shown with one-click links to the corresponding System Settings |

### 9.2 User-Visible Errors

- The bottom of the Behavior tab in the Preferences panel has a "Diagnostics" button that runs HookDoctor, a socket self-check, a permission self-check, and theme validation in one click; results can be copied to the clipboard for filing issues
- `~/.hopet/logs/hopet.log` always keeps the last 3 days of logs; the log directory can be opened from Advanced

### 9.3 Crash Recovery

- On restart after a crash: sessions from the last 10 minutes are restored from `state/sessions.json`, shown as grayed-out `idle`; they automatically "wake up" when subsequent events arrive
- Anything older than 10 minutes is considered stale and not restored

---

## 10. Future Release Roadmap

The full scope of v0.2 / v0.3 is maintained in [architecture.md §13](./architecture.md#13-milestone-roadmap) and is not repeated here. Key expectations from the user's perspective:

- **v0.2**: in-place input for externally launched sessions (Accessibility path); first batch of third-party theme imports; fine-grained Codex states; auto-update and sound feedback
- **v0.3**: theme author toolchain and docs; customizable "state → animation" mapping; multiple displays; iCloud preference sync

### Long-Term Vision (v1.0+)

- Theme store (requires a backend)
- Cross-machine "pet avatar" follow-along (QR code pairing)
- Integration with IDE extensions (Cursor / VS Code) to show AI sidebar state
- Community collaboration: interactions between multiple pets (e.g., one hands its task to another when it finishes)

---

## Related Documents

- For technical implementation details, see [architecture.md](./architecture.md)
- Protocol/schema/script samples are in the appendices of architecture.md, chapters 8 and 9
