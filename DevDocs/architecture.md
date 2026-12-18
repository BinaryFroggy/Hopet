# Hopet Technical Architecture Design Document v0.1

> Version: 0.1 (initial)
> Last updated: 2026-04-24
> Status: Draft — v0.1 implementation begins after review

---

## 1. Overview

### 1.1 Project Positioning

**Hopet** is a native macOS desktop pet app designed for developers who work alongside AI command-line assistants (Claude Code, Codex CLI, etc.). It translates the lifecycle of an AI session — from idle, responding and tool calls to needing the user to confirm something or answer a question — into the movements and expressions of a living little pet on the desktop, so that a single glance tells the user "what is the AI doing right now, and does it need me?"

### 1.2 Core Capabilities

In the table below, v0.1 means "must ship in the MVP"; v0.2+ means designed, with interfaces reserved, but not shipped in this release.

| Capability | v0.1 | v0.2+ |
| --- | --- | --- |
| State-aware animation (idle / responding / thinking / tool-use / permission-prompt / ask-user / completed; the error-interrupted enum value is kept but its event source is disabled, see the note in §7.1) | ✅ Full Claude Code pipeline + most of Codex (except ask-user / error-interrupted) | — |
| Claude Code hooks integration | ✅ | ✅ |
| Codex CLI hooks integration | ✅ 6 hooks (SessionStart / UserPromptSubmit / Pre&PostToolUse / PermissionRequest / Stop), via `~/.codex/hooks.json` | ✅ |
| Dynamic Notch on notched displays + fallback top bar on models without a notch | ✅ | ✅ |
| Desktop pet (**one global pet**: aggregates all AI tools and all sessions) | ✅ | ✅ |
| Session bubbles (**vertical stack pinned above the pet's head + ScrollView**, each bubble = 1 active session) | ✅ Shows cwd / title / latest reply / state badge / state duration by default | ✅ |
| State aggregation (multiple sessions → single pet, aggregated by priority; see [hooks-and-priority.md §2](./hooks-and-priority.md#2-petstate-priority)) | ✅ | ✅ |
| Click the pet itself → "choose directory + input" dialog → open a new terminal and launch the CLI | ⛔ Explicitly not doing this (see §12.5) | Depends on user demand |
| Permission bubble Allow / Deny / Ask decisions | ✅ Synchronous reply over the hook socket, works across all hosts | ✅ |
| AskUserQuestion bubble with structured answers | ✅ Via the PermissionRequest hook + `updatedInput.answers` | ✅ |
| ExitPlanMode bubble plan-approval (plan markdown + keep-planning feedback) | ✅ | ✅ |
| Built-in default Hopi theme | ✅ 8 states × 21 or 28 frames | ✅ |
| User custom theme import (8 GIFs or a Codex pet sprite sheet + manifest, automatic scan of folder / `.zip`) | ✅ | ✅ |
| `.hopettheme` zip distribution + zip slip protection | ⛔ | ⛔ v0.3+ |
| Preferences panel (Overview / Themes / Appearance / Bindings / Hooks / Behavior / Notifs / About) | ✅ All 8 tabs implemented | ✅ |
| Hook install wizard + Doctor | ✅ | ✅ |
| Listener soft-mute toggle (leaves hook files untouched, drops events at runtime) | ✅ | ✅ |
| Notification Center banners | ⚠️ The tab only has a placeholder toggle; UserNotifications is not registered | ✅ |
| `hopet` CLI companion | — | ✅ |
| Sparkle auto-update | — | ✅ |

### 1.3 Non-goals (v0.1)

- No cloud sync, account system, or theme store.
- No Windows / Linux ports.
- No built-in voice, TTS, or LLM inference.
- Does not replace the AI tools' terminal UI; it is only an "expression layer".

### 1.4 Audience

- Developers and contributors of the Hopet project.
- Integrators who need to understand the hooks protocol to connect new AI tools.
- Designers who need to understand the theme specification to create custom themes.

---

## 2. Glossary

| Term | Meaning |
| --- | --- |
| **Hopet.app** | The user-facing main app, providing pet rendering, the management panel, and the notch bar UI. |
| **HopetCore** | The daemon subsystem built into the app's main process, responsible for IPC, the session state machine, and event dispatch. |
| **Session** | An active AI CLI session (one running instance of Claude Code / Codex), uniquely identified by `sessionId`. |
| **PetInstance** | The single global pet rendering instance. Its state is aggregated from all active sessions across all AI tools. |
| **SessionBubble** | A session bubble placed around the pet, bound 1:1 to a Session, carrying metadata such as cwd / title / state duration. |
| **ThemePackage** | A theme package, containing animation resources and manifest.json. |
| **Hook script** | A shell script the AI tool invokes at state transition points to push events to HopetCore. |
| **IPC Socket** | The Unix Domain Socket exposed by HopetCore, through which hooks deliver events. |
| **StateEvent** | A single state transition event in JSON format, containing sessionId, the new state, payload, etc. |
| **Notch Bar** | The notch bar UI: an information strip that docks to the notch area and expands. |

---

## 3. System Overview

### 3.1 Four-layer Architecture

```mermaid
flowchart TD
    subgraph L1["① Ingress layer"]
        CC["Claude Code hooks"]
        CX["Codex CLI hooks"]
        MCP["Future: custom MCP"]
    end
    subgraph L2["② Daemon layer HopetCore"]
        SS["SocketServer"] --> ER["EventRouter"]
        ER --> SR["SessionRegistry"]
        SR --> SM["StateMachine"]
        SM --> PS["PersistentStore"]
    end
    subgraph L3["③ Presentation layer"]
        NB["NotchBar"]
        PT["PetStage (SpriteKit)"]
        BI["BubbleInput"]
        PN["Panel"]
    end
    subgraph L4["④ Theme layer"]
        TL["ThemeLoader"] --> TC["ThemeCache"]
        TC --> SA["SpriteAtlas"]
        SA --> AC["AnimationCatalog"]
    end
    CC -->|JSON over Unix Socket| SS
    CX -->|JSON over Unix Socket| SS
    MCP -->|JSON over Unix Socket| SS
    SM -->|Combine Publishers| L3
    L3 --> L4
```

### 3.2 Data Flow (a typical event)

1. The user sends a message to Claude Code in the terminal.
2. Claude Code fires the `UserPromptSubmit` hook → invokes `~/.hopet/bin/hopet-emit --tool claude-code --event user_prompt` (see §8.4).
3. `hopet-emit` parses the stdin payload and writes a normalized JSON event to `$HOME/.hopet/run/hopetd.sock`.
4. **HopetCore.SocketServer** unpacks it → **EventRouter** locates the Session by `sessionId` → **StateMachine** moves the state to `responding`.
5. The state change is pushed to subscribers through a Combine `Publisher`.
6. **PetStage** switches to the responding animation; **NotchBar** updates its text to "Claude is thinking...".
7. When Claude finishes replying and fires the `Stop` hook, the same pipeline repeats and the state goes to `completed` → after 2 seconds it returns to `idle`.

### 3.3 Process Model

- **Single process**: Hopet.app is a macOS app bundle; all subsystems run in the same process.
- **No background launchd**: v0.1 does not register a LaunchAgent; the service stops when the user quits the app. Launching at system startup is done through the standard "Login Items".
- **Child processes**: none in v0.1; hopet-emit is an independent, short-lived process spawned by hooks and is not managed by Hopet.

---

## 4. Technology Choices

### 4.1 Languages and Frameworks

| Layer | Technology | Rationale |
| --- | --- | --- |
| App entry / preferences panel / pet bubbles | **SwiftUI** (macOS 14+) | Declarative, compositional UI; the pixel-art look is provided consistently by the custom-drawn components in `Theme/PixelChrome.swift` / `Theme/PixelControls.swift`. |
| Frame-by-frame pet rendering | **SwiftUI `Image` frame sequence + `TimelineView`** | The built-in Hopi theme is sliced into 7×N PNG frames by `scripts/build-pet-animation.py`; GIF user themes are decoded with `ImageIO`, preserving variable frame delays; Codex pets decode v1 1536×1872 or v2 1536×2288 PNG / WebP sprite sheets directly with `ImageIO`, cropping only the contiguous visible standard frames from left to right to avoid playing transparent trailing cells. **No dependency on SpriteKit / SKView** — frame sequences + pixel-art rendering make no use of its feature set, and it would add SKScene lifecycle and hit-test complexity with transparent NSPanel windows. |
| Notch bar / pet window | **AppKit** (`NSPanel`, `NSWindow`) + embedded SwiftUI | Needs `.nonactivatingPanel`, custom window levels, and cross-Space behavior, which SwiftUI scenes cannot provide. |
| IPC | **Network.framework** `NWListener` (Unix path) | Recommended by Apple, no third-party dependencies, built-in TLS (not needed here but available). |
| Concurrency | **Swift Concurrency** + **Combine** for state broadcasting | Core components such as `SessionRegistry` / `PetAggregator` are marked `@MainActor`; UI subscriptions use Combine `PassthroughSubject` / `@Published`. |
| Persistence | `JSONEncoder` + files | Only `~/.hopet/config.json` (preferences) and `~/.hopet/themes/<id>/manifest.json` (user theme metadata). Session state is not persisted (see §7.3). |
| Theme archives | System `/usr/bin/ditto` (Process) | Invoked when automatically scanning user theme `.zip` files, avoiding a third-party SPM dependency. On macOS, `ditto -x -k` has more reliable zip compatibility than `/usr/bin/unzip` and handles macOS app packaging conventions (including `__MACOSX` resource forks). |
| Command-line arguments (hopet-emit / future hopet CLI companion) | Hand-written flag parsing (`Sources/hopet-emit/main.swift`) | The binary should be as small as possible with zero dependencies (every hook firing does a fork-exec), so swift-argument-parser is unnecessary. |

### 4.2 Minimum System Requirements

- **macOS 14.0 Sonoma** or later.
  - SwiftUI `MenuBarExtra` is stable; `NSPanel` Stage Manager behavior is mature.
  - Starting with Sonoma, the Dynamic Notch related APIs (via `NSScreen.safeAreaInsets`) are stable and usable.
- **Apple Silicon first**, while remaining compatible with Intel (no Neural Engine dependency).

### 4.3 Build and Release

- **Xcode 15+**, SwiftPM manages third-party dependencies.
- **Code signing**: no Apple Developer ID is requested; CI artifacts are only ad-hoc signed (`codesign -s -`). As an open-source project, it does not go through notarization.
- **Distribution format**: `.dmg` published on GitHub Releases.
- **Gatekeeper restrictions**: un-notarized apps are blocked by Gatekeeper by default on macOS 14+. The README must clearly tell users the two ways to open the app:
  1. Run `xattr -dr com.apple.quarantine /Applications/Hopet.app` in the terminal
  2. Or try opening it first (after it is blocked), then go to "System Settings → Privacy & Security" and click "Open Anyway"
- **Homebrew distribution**: from v0.2+, possibly maintain our own tap (`brew install --cask <user>/hopet/hopet`) as circumstances allow. **No commitment to getting into the official Homebrew cask repository** — the official cask acceptance rules for unsigned apps keep changing, and acceptance depends on the signing/notarization status at that time.
- **Known limitation (documented in the README and 8.1 Onboarding)**: with unsigned builds, TCC (Transparency, Consent and Control, the macOS permission database) forgets authorizations after each upgrade, and users must re-enable Accessibility / Automation / Notifications.
- **Auto-update** (v0.2+): Sparkle 2 (note: the Sparkle update flow for unsigned apps requires additional EdDSA signing configuration instead of code signing).

### 4.4 Dependency List

`Package.swift` still has an empty `dependencies: []`. Both Hopet and hopet-emit depend only on system frameworks (AppKit / SwiftUI / Combine / Network / UserNotifications / ImageIO). Zip extraction uses a `/usr/bin/ditto` child process and theme previews use `ImageIO`; neither ZIPFoundation nor Sparkle is introduced — zero dependencies is a hard constraint for v0.1, and any new dependency must be justified in the PR description and approved by a human (see AGENTS.md §3).

---

## 5. Module Breakdown

Hopet is a single SPM target, with directories layered by responsibility (see AGENTS.md §2.1). Dependencies flow top-down, in one direction. The "actual directory" names below correspond to subdirectories under `Sources/Hopet/`.

```mermaid
flowchart LR
    App["App/"]
    Panel["Panel/"]
    Notch["Notch/"]
    Pet["Pet/"]
    Core["Core/"]
    IPC["IPC/"]
    Theme["Theme/"]
    Hook["HookKit/"]
    Models["Models/"]

    App --> Panel
    App --> Notch
    App --> Pet
    App --> Core
    App --> IPC
    Panel --> Core
    Panel --> Theme
    Notch --> Core
    Pet --> Core
    Pet --> Theme
    IPC --> Core
    Hook --> Core
    Core --> Models
    Theme --> Models
```

### 5.1 Core/ (daemon core, pure logic)

- `SessionRegistry` (@MainActor `ObservableObject`) — registry of all active Sessions + the single global `PetInstance`; broadcasts `added/removed/stateChanged/fieldsUpdated` through a `PassthroughSubject<Mutation, Never>`
- `SessionStateMachine` (caseless enum) — pure function `nextState(from:event:)`
- `PetAggregator` — subscribes to `SessionRegistry.mutations` and aggregates multiple sessions → a single pet by priority (algorithm in hooks-and-priority.md §3.2)
- `ThinkingTimer` — scans every 500 ms and upgrades `responding` sessions that have stayed ≥ 8 s to `thinking`
- `CompletedDecayTimer` — scans every second, switches `completed` back to `idle` after ≥ 2 s; removes a session in any state whose `lastActivityAt` is ≥ 10 min ago (a fallback for hosts such as the VS Code Claude extension that do not send `SessionEnd`)
- `HopetConfig` (`Codable`) + `ConfigStore` (@MainActor `ObservableObject`) — source of truth for user preferences + persistence (`~/.hopet/config.json`)
- `HopetPaths` (caseless enum) — centralized computation of `~/.hopet/{bin,run,themes,logs,config.json}`
- `HopetLog` (caseless enum) — structured logging + `trace(tag:_:)` event stream tracing

> Session state is not persisted (no `PersistentStore`). A restart loses all Sessions, which are cold-rebuilt from the next incoming event.

### 5.2 IPC/ (event ingress)

- `SocketServer` — Unix socket server built on `NWListener`
- `FrameCodec` — length-prefixed JSON frame encoding/decoding
- `EventRouter` (@MainActor) — routes `StateEvent`s to `SessionRegistry`; additionally:
  - Reroutes subagents with the same `transcript_path` → the main session
  - `pruneStaleSiblings`: automatically cleans up dead sessions with the same cwd / same terminal host whose `lastActivityAt` is > 90 s ago
  - `cancelPending` on terminal events such as `error` / `stop`

### 5.3 Pet/ (pet and bubble rendering)

- `PetWindowController` + nested `PetWindow: NSPanel` — the always-on-top, non-activating, cross-Space host window; visibility is bound by `SceneRouter` to `UserDefaults pet.visible`
- `PetStageView` (SwiftUI) — one pet + the column of session bubbles directly above its head (**vertical stack + ScrollView**, see §12.4)
- `PetBadgeView` — placeholder badge / animation container for the pet itself
- `SessionBubbleView` — a single session bubble: default card / Permission decision card / AskUserQuestion answer card / ExitPlanMode card / plain question card
- `FrameAnimationView` — dispatcher for the `FrameAnimation` enum: `.bundlePNG` goes to `BundleFrameRenderer` (PNG frame sequence inside the bundle + `TimelineView`), `.gifFile` goes to `GIFAnimationView`, `.codexPetSpriteSheet` goes to the PNG / WebP sprite sheet frame-cropping renderer
- `GIFAnimationView` — decodes user theme GIFs with `ImageIO`, preserves variable frame delays, cache key = `(URL.path, mtime)`
- `InputCoordinator` — serializes Allow / Deny / AskUserQuestion answers from bubbles into a `PermissionResponse` and writes it back to the pending socket
- `PermissionPrompter` — placeholder for the old fire-and-forget notification channel (since v0.1, all Permission/AskUser flows use synchronous replies; PermissionPrompter only covers a few remaining edge branches)

> There is no SpriteKit / SKView / SKTextureAtlas, and no separate `AnimationController` / `PetPositionManager` / `HitTestProxy` — SwiftUI + a transparent NSPanel handle all of this directly.

### 5.4 Notch/ (notch bar)

- `NotchDetector` — determines the hardware model via `NSScreen.auxiliaryTopLeftArea / safeAreaInsets`
- `NotchWindow: NSPanel` — a borderless window docked to the notch area; visibility is controlled by `UserDefaults notch.enabled`; on models without a notch with `UserDefaults notch.fallbackBarEnabled = true`, it falls back to a thin top bar (the same `NotchWindow`; there is no longer a separate `FallbackTopBarWindow` class)
- `NotchView` (SwiftUI) — three states: collapsed / expanded / fullBubble

### 5.5 Panel/ (preferences panel)

Actual tabs: `Overview · Themes · Appearance · Bindings · Hooks · Behavior · Notifs · About` (order per preferences.md §2).

- `PreferencesWindowController` — window + SwiftUI HostingController
- `PreferencesView` — root view, custom-drawn `PixelTabBar` + content area
- `PreferencesPaneScaffold` — common shell for each tab (title, padding, `PixelGridBackground` passthrough)
- `OverviewTab` / `ThemesTab` / `AppearanceTab` / `BindingsTab` / `HooksTab` / `BehaviorTab` / `NotificationsTab` / `AboutTab`

### 5.6 Theme/ (themes)

- `ThemePackage` (struct) — runtime theme object (see §6.6)
- `FrameAnimation` (enum) — `.bundlePNG(directory:framesPerSecond:)` / `.gifFile(url:)` / `.codexPetSpriteSheet(url:row:layout:framesPerSecond:)`
- `DefaultTheme` (caseless enum) — hard-coded construction of the built-in Hopi theme, with resources pointing to `Sources/Hopet/Resources/Themes/Hopi/seal-<state>/*.png`
- `ThemeStore` (@MainActor `ObservableObject`) — theme list + active theme id; scans `~/.hopet/themes/*/manifest.json` at startup
- `UserThemeImporter` (caseless enum) — validates 8 PetState GIFs or a Codex pet (`pet.json` + PNG / WebP sprite sheet), copies them to `~/.hopet/themes/<id>/`, writes the manifest; supports automatic scanning of folders / `.zip`
- `UserThemeStore` — cache of user theme metadata
- `PixelChrome` / `PixelControls` — pixel-art SwiftUI component library (`PixelChrome`, `PixelRoundedRectangle`, `PixelButtonStyle`, `PixelPalette`, `PixelToggle`, `PixelSegmentedControl`, `PixelTabBar`, `PixelGridBackground`, `PixelCard`, `PixelDropSlot`, `PixelScrollThumb`). Design guidelines in preferences.md §11

> There is no `ThemeValidator` / `SpriteAtlasBuilder` / `AnimationCatalog` / `ThemeCache` (LRU) — the built-in theme is hard-coded and the number of user themes is limited, so keeping them all resident in memory is fine.

### 5.7 HookKit/ (hook tooling)

- `HookScriptTemplates` (caseless enum) — hook dictionaries for Claude Code / Codex (generated in-process, no longer shipped as an embedded resource)
- `HookInstaller` — writes to / reverse-removes from `~/.claude/settings.json` and `~/.codex/hooks.json`; also cleans up the `[notify]` block v0.1 left in `~/.codex/config.toml`; uninstall logic lives inside `HookInstaller` (no separate `HookUninstaller` class)
- `HookDoctor` — diagnoses whether hooks are correctly installed and executable

### 5.8 Models/ (shared value types)

`AITool` / `PetState` / `Session` / `SessionBubble` / `PetInstance` / `StateEvent` / `EventKind` / `AnyCodable`. See §6.

### 5.9 App/ (entry point)

- `HopetApp` / `AppDelegate` — NSApplication lifecycle
- `MenuBarItem` — menu bar entry
- `SceneRouter` — coordinates the startup order of the windows (PetWindow / NotchWindow / Preferences) and the injection of `ConfigStore` / `ThemeStore`

---

## 6. Data Model

All core models are `Codable` Swift `struct`s that can be serialized directly to disk and over IPC.

### 6.1 AI Tool

```swift
enum AITool: String, Codable, CaseIterable {
    case claudeCode = "claude-code"
    case codex       = "codex"
    case custom      // reserved: user-defined integrations
}
```

### 6.2 Session

```swift
public struct Session: Codable, Identifiable, Hashable, Sendable {
    public let id: String                  // sessionId (provided by the hook, or derived by hopet-emit from transcript_path as a fallback)
    public let tool: AITool
    public var cwd: String                 // session working directory (absolute path)
    public var title: String?              // derived session title (first prompt truncated to 40 chars); falls back to cwdLastComponent when absent
    public var terminalApp: String?        // known terminal bundleId
    public var terminalTty: String?        // known tty, used by pruneStaleSiblings to identify the same host
    public var terminalSessionId: String?  // the terminal host's own session id (iTerm2, etc.)
    public let startedAt: Date
    public var currentState: PetState
    public var stateSince: Date            // time of the last state change
    public var lastActivityAt: Date        // time any event was last received; used for 10 min stale session cleanup
    public var lastPromptSnippet: String?  // summary of the latest user prompt (≤256 chars)
    public var lastAssistantMessage: String? // start of the reply extracted by the Stop hook (≤120 chars), cleared on the next UserPromptSubmit

    // Pending decision payloads for synchronous hooks — the three are mutually exclusive (pendingKind trims by priority):
    public var pendingQuestion: String?        // leftover from the old fire-and-forget AskUserQuestion path, display only
    public var pendingAskUser: PendingAskUser? // structured AskUserQuestion, includes requestId, answers can be written back synchronously
    public var pendingPermission: PendingPermission? // pending PermissionRequest decision, includes requestId

    public var cwdLastComponent: String { /* derived from cwd */ }
    public var pendingKind: SessionPendingKind? { /* permission > planApproval > askUser > legacyQuestion */ }
}
```

`PendingPermission` contains `requestId / toolName / command / filePath / plan`; when `toolName == "ExitPlanMode"` it carries the trimmed plan markdown and the bubble renders a plan-approval card (its expanded height differs from a normal allow/deny card by nearly 200 pt, which is why `SessionPendingKind` lists it as a separate case).

`PendingAskUser` contains `requestId / questions: [AskUserQuestionItem] / originalToolInputJSON: Data`; after the user answers, `answers = { question: answer }` is merged into `originalToolInputJSON` and written back synchronously as `updatedInput`, which Claude treats as the result of the AskUserQuestion tool.

The Codex VSCode / Cursor extensions do not trigger `~/.codex/hooks.json`; Hopet uses `CodexVscodeSessionWatcher` to read-only watch the local `~/.codex/sessions/**/rollout-*.jsonl` files, mapping `task_started / user_message / function_call / function_call_output / task_complete / turn_aborted` to the same set of `StateEvent`s and handing them to `EventRouter`. This path only drives state display: it does not generate `permission_ask` and provides no synchronous reply for permission approvals; the extension's own approval prompts are still handled by Codex VSCode / Cursor.

### 6.3 PetState

```swift
enum PetState: String, Codable {
    case idle
    case thinking
    case responding
    case toolUse          = "tool-use"
    case permissionPrompt = "permission-prompt"
    case askUser          = "ask-user"
    case completed
    case errorInterrupted = "error-interrupted"
}
```

### 6.4 StateEvent (IPC payload)

```swift
public struct StateEvent: Codable, Sendable {
    public let schema: Int                  // protocol version, currently 1
    public let sessionId: String
    public let tool: AITool
    public let event: EventKind
    public let timestamp: Date
    public let cwd: String?
    public let terminalApp: String?
    public let terminalTty: String?
    public let terminalSessionId: String?
    public let payload: [String: AnyCodable]?
    public let requestId: String?           // only needed by synchronous hooks (permission_ask / ask_user via PermissionRequest), used for writing the reply back
    public let isSubagent: Bool?            // set by hopet-emit when it detects markers such as parent_session_id / agent_id; EventRouter reroutes to the main session
}

public enum EventKind: String, Codable, Sendable {
    case sessionStart    = "session_start"
    case sessionEnd      = "session_end"        // SessionEnd hook, used to retire session bubbles
    case userPrompt      = "user_prompt"
    case preToolUse      = "pre_tool_use"
    case postToolUse     = "post_tool_use"
    case thinkingStart   = "thinking_start"     // injected by ThinkingTimer, not from a hook
    case permissionAsk   = "permission_ask"     // PermissionRequest hook (not AskUserQuestion)
    case askUser         = "ask_user"           // AskUserQuestion: PreToolUse path (fire-and-forget display) / PermissionRequest path (synchronous answers with requestId)
    case askUserResolved = "ask_user_resolved"  // PostToolUse + tool_name=AskUserQuestion
    case stop            = "stop"
    case error           = "error"              // PostToolUseFailure / StopFailure; EventRouter only calls cancelPending and does not change PetState
}
```

The reverse channel (Hopet → hopet-emit) has exactly one message, `PermissionResponse`:

```swift
public struct PermissionResponse: Codable, Sendable {
    public let schema: Int
    public let requestId: String
    public let decision: String            // "allow" | "deny" | "ask"
    public let reason: String?             // optional feedback text on deny (used by the plan-approval card)
    public let updatedInput: AnyCodable?   // filled in when writing AskUserQuestion answers back synchronously, carries { questions, answers }
}
```

### 6.5 PetInstance and SessionBubble

**Key change (since v0.x)**: the pet is **globally unique** — all active sessions of all AI tools share the same pet. The pet's state is aggregated from all sessions (highest priority wins, see §7.4). The `SessionBubble.tool` field is kept as source metadata but no longer determines which pet it belongs to.

```swift
struct PetInstance: Identifiable {
    let id: UUID                       // rendering instance id
    var themeId: String
    var screenPosition: CGPoint        // center coordinate of the pet itself
    var visible: Bool
    var aggregatedState: PetState      // highest-priority state among all active sessions (see §7.4)
    var drivenBySessionId: String?     // the session currently driving the animation (its bubble is highlighted)
}

public struct SessionBubble: Identifiable, Sendable {
    public let id: String                  // = sessionId
    public let tool: AITool                // source metadata (the view layer does not currently render a tool chip, but it can be used to distinguish tools in the future)
    public var displayTitle: String        // derived from Session.title or cwdLastComponent, truncated to 40 chars
    public var hasTitle: Bool              // false means displayTitle is a cwd fallback placeholder, so the view avoids rendering a duplicate "title row"
    public var displayCwd: String
    public var state: PetState
    public var lastAssistantMessage: String?    // second line of the default card
    public var pendingQuestion: String?
    public var pendingAskUser: PendingAskUser?
    public var pendingPermission: PendingPermission?
}
```

> The old fields `orbitAngle / orbitRing / displayElapsed / expanded` have been removed: since v0.x the bubble column is a **vertical stack + ScrollView** (see §12.4) and no longer orbits the pet; elapsed time is computed live by the view layer from `Session.stateSince` and rendered via `stateDurationPhrase`, so it is not part of the data model; the "expanded state" is implied by the presence of `pendingPermission / pendingAskUser / pendingQuestion`, so no separate expanded flag is needed.

**Bubble lifecycle**:
- **Creation**: any event with a new `sessionId` → `EventRouter` creates the Session, which in turn produces a SessionBubble
- **Update**: any `Session` field changes → `SessionRegistry.mutations` broadcasts → `PetStageView` re-renders the list
- **Retirement**: the `SessionEnd` hook, the user clicking ✕ in the bubble's top-right corner (`InputCoordinator.dismissSession`), `CompletedDecayTimer` detecting `lastActivityAt` ≥ 10 min ago, or `EventRouter.pruneStaleSiblings` detecting a new session under the same cwd / same terminal host while the old session's `lastActivityAt` is > 90 s ago

### 6.6 ThemePackage

The actual runtime model has been greatly simplified. The built-in Hopi theme is constructed in hard-coded form in `Sources/Hopet/Theme/DefaultTheme.swift` and **does not read a manifest**; user themes use `~/.hopet/themes/<id>/manifest.json` + 8 GIF files (see preferences.md §5).

```swift
public struct ThemePackage: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let version: String
    public let author: String?
    public let description: String?
    public let glyphs: [PetState: String]                  // placeholder text when the theme has no animation for a state (e.g. "💤 Idle")
    public let animations: [PetState: FrameAnimation]
    public let accentOverrides: [PetState: ColorToken]
    public let isUserProvided: Bool                        // when true, ThemesTab shows Delete
    public let sourceDirectory: URL?                       // absolute path of the user theme directory; nil for built-in
}

/// Source of a frame-by-frame animation.
public enum FrameAnimation: Hashable, Sendable {
    case bundlePNG(directory: String, framesPerSecond: Double) // built-in theme: PNG frame directory inside Bundle.module
    case gifFile(url: URL)                                     // user theme: a single GIF file
    case codexPetSpriteSheet(
        url: URL,
        row: CodexPetAnimation,
        layout: CodexPetSpriteLayout,
        framesPerSecond: Double
    )
}

public struct ColorToken: Hashable, Sendable { /* RGB */ }
```

**User GIF theme manifests have 4 fields by default** (preferences.md §5.2):

```json
{ "schemaVersion": 1, "id": "user.<slug>.<uuid8>", "name": "<user input>", "createdAt": "2026-05-09T12:34:56Z" }
```

The 8 GIF files of a GIF theme are named after `PetState.rawValue` (`idle.gif` / `tool-use.gif` / `permission-prompt.gif` …); if any is missing, the theme is invalid. Codex pet themes instead store a single `spritesheet.png` or `spritesheet.webp`, with the metadata from the source `pet.json` kept in optional fields of the Hopet manifest; both formats keep schemaVersion 1, and existing GIF themes are unaffected.

**Conventions**:
- The built-in Hopi theme has no manifest; resource paths are hard-coded to `Resources/Themes/Hopi/seal-<state>/*.png`
- If any user theme GIF is missing / its UTI is not `public.gif` / it has 0 frames → the import is rejected and the partial directory is rolled back
- There is no transition animation model (`TransitionStyle` has been removed): a very short linear animation in the SwiftUI rendering layer is enough
- There is no `loop` field: everything loops by default; non-looping semantics such as `completed` are handled by the view layer based on `PetState`

### 6.7 Theme Selection (single global theme)

Since v0.x the pet is globally unique, and so there is only one global theme value — `HopetConfig.activeThemeId`. The `ToolThemeBinding` struct is deprecated; if per-cwd / per-session theme switching is introduced in the future, it will be modeled separately and will not go back to "binding per AI tool".

---

## 7. Session State Machine

### 7.1 State Diagram

```mermaid
stateDiagram-v2
    [*] --> idle: session_start
    idle --> responding: user_prompt
    idle --> permissionPrompt: permission_ask
    idle --> askUser: ask_user
    idle --> toolUse: pre_tool_use
    responding --> thinking: thinking_start
    thinking --> responding: post_tool_use
    responding --> toolUse: pre_tool_use
    thinking --> toolUse: pre_tool_use
    toolUse --> responding: post_tool_use
    responding --> permissionPrompt: permission_ask
    thinking --> permissionPrompt: permission_ask
    toolUse --> permissionPrompt: permission_ask
    permissionPrompt --> responding: post_tool_use
    permissionPrompt --> completed: stop
    responding --> askUser: ask_user
    thinking --> askUser: ask_user
    toolUse --> askUser: ask_user
    askUser --> responding: ask_user_resolved
    askUser --> responding: user_prompt
    askUser --> completed: stop
    responding --> completed: stop
    thinking --> completed: stop
    toolUse --> completed: stop
    completed --> idle: 2s delay
```

> The `error` event is **not in the state diagram**: in real Claude usage `PostToolUseFailure` includes non-zero exits from commands such as `grep` / `head` / `ls` and fires far too often; when the state machine receives `error`, it only triggers `EventRouter.cancelPending` to clear pending permission / answer bubbles, and **the current `PetState` stays unchanged**. The `errorInterrupted` state value is still kept, to be re-enabled once a real "session-level error" event source exists.

### 7.2 Transition Table

| Current state | Event | Next state | Event source / notes |
| --- | --- | --- | --- |
| *(any)* | `session_start` | idle | Claude `SessionStart` hook; registers the Session and creates its bubble |
| *(any)* | `session_end` | *(removed)* | Claude `SessionEnd` hook; removes the Session from the Registry, retires the bubble, triggers pet aggregation recomputation |
| idle / errorInterrupted / askUser | `user_prompt` | responding | Claude `UserPromptSubmit` hook; records lastPromptSnippet |
| responding | `thinking_start` | thinking | **Determined actively by `ThinkingTimer`** (responding lasts ≥ 8s); no corresponding hook |
| idle / responding / thinking | `pre_tool_use` | toolUse | Claude `PreToolUse` hook, **with `tool_name != "AskUserQuestion"`** (AskUserQuestion uses the `ask_user` row below). `idle → toolUse` covers cold-start scenarios (subagent reroute / hosts missing SessionStart) |
| toolUse | `post_tool_use` | responding | Claude `PostToolUse` hook, **with `tool_name != "AskUserQuestion"`** |
| idle / responding / thinking / toolUse | `permission_ask` | permissionPrompt | Claude `PermissionRequest` hook (no more Notification fallback, see hooks-and-priority.md §1). `idle → permissionPrompt` is the fallback for the cold-start path where the first event of an unregistered session is a permission request |
| permissionPrompt | `post_tool_use` | responding | User clicks Allow → Claude continues the tool call → fires PostToolUse |
| permissionPrompt | `stop` | completed | Claude ends the turn after the user's decision is applied |
| idle / responding / thinking / toolUse | `ask_user` | askUser | Claude `PreToolUse` hook with `tool_name == "AskUserQuestion"` |
| askUser | `ask_user_resolved` | responding | Claude `PostToolUse` hook with `tool_name == "AskUserQuestion"` |
| askUser | `user_prompt` | responding | Fallback: the user actively sends a new prompt and PostToolUse was missed |
| askUser | `stop` | completed | Claude ends directly while in askUser (rare, but the fallback is kept) |
| responding / toolUse / thinking | `stop` | completed | Claude `Stop` hook |
| completed | *(2s timeout)* | idle | Handled by `CompletedDecayTimer` |
| *(any)* | `error` | *(no change, cancelPending only)* | See the note in §7.1 |

### 7.3 Timeouts and Degradation

| Rule | Description |
| --- | --- |
| **Automatic thinking upgrade** | `ThinkingTimer` scans every 500 ms and switches sessions that have stayed in `responding` for ≥ 8 s to `thinking`. The `thinking` state itself is not degraded further |
| **Completed naturally returns to idle** | `CompletedDecayTimer` scans every second and switches `completed` back to `idle` after ≥ 2 s |
| **Long-running toolUse** | `toolUse` **is never automatically degraded to idle** — it strictly waits for `post_tool_use` / `error` / `stop`, so long tasks such as `npm install` / `pytest` are not mistaken for idle halfway through |
| **Stale session cleanup (10 min)** | `CompletedDecayTimer` also checks `Session.lastActivityAt` and removes the session from the Registry if there has been no event for ≥ 10 min. A fallback for hosts such as the VS Code Claude extension that do not send the `SessionEnd` hook |
| **Same-host dead session cleanup (90 s)** | `EventRouter.pruneStaleSiblings`: whenever an event creates a new Session, scan other Sessions with the same cwd / same terminal host (matching tty / terminalApp / terminalSessionId) and directly remove those whose `lastActivityAt` is > 90 s ago. Handles "repeatedly launching `claude` in the same terminal tab" |
| **Recovery after app restart** | Not done. Session state is not persisted; restarting the app loses all Sessions, which are cold-rebuilt from the next event (the Registry has fallbacks on transitions such as `idle → permission_ask` / `idle → pre_tool_use`) |
| **Animation transitions** | Controlled by `withAnimation` in the SwiftUI view layer; the model layer does no deduplication |

> Hopet **does not assume** hook scripts send heartbeats. Core does not infer state from "no events for x seconds" (except the thinking upgrade, because that only happens within `responding`).

### 7.4 Subagent Rerouting

When a Claude Code subagent triggers a synchronous hook (permission_ask / ask_user), `hopet-emit` treats it as a subagent if any of `parent_session_id` / `agent_id` / `subagent_id` / `subagent_type` / `agent_type` is present in stdin, and sets `StateEvent.isSubagent = true`. When `EventRouter` receives a synchronous hook with the subagent flag:

1. Use `transcript_path` to find the first "main session id" seen on that transcript
2. Call `StateEvent.reroute(toSessionId:)` to rewrite the sessionId to the main session's id
3. Run it through the state machine again → the bubble attaches to the main session

The subagent itself does not create a Session or show a bubble — from the user's point of view, it is "the main session waiting for your answer". On state (non-synchronous) events, the `StateEvent.isSubagent` field is also used to drop the event outright, so the main bubble does not flicker with the subagent's toolUse.

### 7.4 Aggregated Pet State (multiple sessions → single pet)

The pet is globally unique; its `aggregatedState` equals the highest-priority state among all active sessions (across tools).

**Priority table, aggregation algorithm, tie-break rules, edge cases** — the single authoritative source is [hooks-and-priority.md §2 and §3](./hooks-and-priority.md#2-petstate-priority). This section only describes the Combine pipeline for triggering and broadcasting:

```
Session.currentState changes
    │
    ▼
SessionRegistry.didMutate(.session(id, newState))
    │
    ▼
PetAggregator.recompute()           ← runs synchronously
    │
    ▼
PetInstance.aggregatedState changes
    │
    ▼  Combine: petStatePublisher
    ▼
HopetPet.AnimationController        ← switches the pet animation
HopetNotch.NotchView                ← updates the notch bar text
HopetPet.SessionBubbleHost          ← updates the highlighted leader bubble
```

`PetAggregator` is implemented in HopetCore; subscribers use `.removeDuplicates()` to prevent redundant animation switches.

---

## 8. Appendix A: IPC Protocol

### 8.1 Transport

- **Type**: Unix Domain Socket (STREAM)
- **Path**: `$HOME/.hopet/run/hopetd.sock`
- **Permissions**: `0600`, readable/writable only by the current user
- **Availability**: created when Hopet.app launches and deleted on quit; if a leftover socket is found at launch, Hopet first tries to connect to it, and if the connection fails it unlinks and recreates it

### 8.2 Frame Format

Length-prefixed JSON, one direction: hook → HopetCore.

```
┌─────────── 4 bytes ───────────┬──────── N bytes ────────┐
│  payload length (UInt32 BE)    │   UTF-8 JSON payload    │
└───────────────────────────────┴────────────────────────┘
```

Hopet does not require an ack; hook scripts can simply fire and forget, and failures are silent and never block the AI's main flow.

### 8.3 StateEvent JSON Schema (v1)

```json
{
  "$schema": "http://json-schema.org/draft-07/schema#",
  "type": "object",
  "required": ["schema", "sessionId", "tool", "event", "timestamp"],
  "properties": {
    "schema":      { "const": 1 },
    "sessionId":   { "type": "string", "minLength": 1 },
    "tool":        { "enum": ["claude-code", "codex", "custom"] },
    "event":       {
      "enum": [
        "session_start", "session_end",
        "user_prompt",
        "pre_tool_use", "post_tool_use",
        "thinking_start", "permission_ask",
        "ask_user", "ask_user_resolved",
        "stop", "error"
      ]
    },
    "timestamp":   { "type": "string", "format": "date-time" },
    "cwd":         { "type": "string" },
    "terminalApp": { "type": "string" },
    "payload":     { "type": "object" }
  }
}
```

### 8.4 Claude Code Hook Script Examples

#### 8.4.1 `hopet-emit` Helper

To avoid quote/newline/backslash injection risks when building JSON through shell string concatenation, HopetHookKit copies a **statically linked Swift CLI tool**, `hopet-emit`, to `~/.hopet/bin/hopet-emit` when the app installs hooks. Its responsibilities are narrow:

1. Read the raw Claude/Codex hook JSON from stdin
2. Merge it with the command-line arguments into a valid `StateEvent` JSON (using `JSONEncoder`, never string concatenation)
3. Write it as a length-prefixed frame to `~/.hopet/run/hopetd.sock`
4. If the socket does not exist or the write fails, exit 0 silently; never block the AI's main flow

Invocation interface:

```text
hopet-emit --tool <claude-code|codex> --event <event-kind>
            [--require <field>=<value> ...]
            [--exclude <field>=<value> ...]
            < hook_payload.json
```

`--require` and `--exclude` are used to filter the stdin JSON conditionally inside the helper (field paths support dot-separated nesting, e.g. `tool_input.command`):

- **All** `--require` conditions must be satisfied for the event to be sent
- If **any** `--exclude` condition is satisfied, the event is **not** sent
- When conditions are not met, the helper exits 0 silently, **sends no event**, and never blocks the hook's main flow

Typical usage:

```text
# Only permission-type Notifications trigger permission_ask
hopet-emit --tool claude-code --event permission_ask \
           --require notification_type=permission_prompt

# AskUserQuestion is a regular tool, but must go to ask_user instead of pre_tool_use
hopet-emit --tool claude-code --event ask_user \
           --require tool_name=AskUserQuestion

# Regular tool calls: exclude AskUserQuestion to avoid double-sending with ask_user above
hopet-emit --tool claude-code --event pre_tool_use \
           --exclude tool_name=AskUserQuestion
```

The decision of "which hook subtype maps to which state" lives in settings.json and the helper flags, so the shell side has zero scripts and the rules can be revised at any time with app upgrades.

#### 8.4.2 `~/.claude/settings.json` Snippet (merged automatically by HopetHookKit)

```json
{
  "hooks": {
    "SessionStart": [
      { "hooks": [{ "type": "command", "command": "~/.hopet/bin/hopet-emit --tool claude-code --event session_start" }] }
    ],
    "SessionEnd": [
      { "hooks": [{ "type": "command", "command": "~/.hopet/bin/hopet-emit --tool claude-code --event session_end" }] }
    ],
    "UserPromptSubmit": [
      { "hooks": [{ "type": "command", "command": "~/.hopet/bin/hopet-emit --tool claude-code --event user_prompt" }] }
    ],
    "PreToolUse": [
      { "hooks": [{ "type": "command", "command": "~/.hopet/bin/hopet-emit --tool claude-code --event ask_user --require tool_name=AskUserQuestion" }] },
      { "hooks": [{ "type": "command", "command": "~/.hopet/bin/hopet-emit --tool claude-code --event pre_tool_use --exclude tool_name=AskUserQuestion" }] }
    ],
    "PostToolUse": [
      { "hooks": [{ "type": "command", "command": "~/.hopet/bin/hopet-emit --tool claude-code --event ask_user_resolved --require tool_name=AskUserQuestion" }] },
      { "hooks": [{ "type": "command", "command": "~/.hopet/bin/hopet-emit --tool claude-code --event post_tool_use --exclude tool_name=AskUserQuestion" }] }
    ],
    "PostToolUseFailure": [
      { "hooks": [{ "type": "command", "command": "~/.hopet/bin/hopet-emit --tool claude-code --event error" }] }
    ],
    "PermissionRequest": [
      { "hooks": [{ "type": "command", "command": "~/.hopet/bin/hopet-emit --tool claude-code --event permission_ask" }] }
    ],
    "Stop": [
      { "hooks": [{ "type": "command", "command": "~/.hopet/bin/hopet-emit --tool claude-code --event stop" }] }
    ],
    "StopFailure": [
      { "hooks": [{ "type": "command", "command": "~/.hopet/bin/hopet-emit --tool claude-code --event error" }] }
    ]
  }
}
```

**Two key routing design points**:

1. **AskUserQuestion routing**: `AskUserQuestion` is a built-in Claude Code tool; every call goes through the standard `PreToolUse` / `PostToolUse` hooks, and `tool_name == "AskUserQuestion"` in the payload is a very reliable discriminator. Hopet splits each of these two hooks into two registrations: `--require` captures AskUserQuestion and routes it separately to `ask_user` / `ask_user_resolved`, and `--exclude` removes AskUserQuestion from the regular `pre_tool_use` / `post_tool_use` to avoid double-sending.
   > **Synchronous answering** for AskUserQuestion (with `requestId`, replying with `updatedInput.answers`) actually goes through the **`PermissionRequest`** hook — the `AskUserQuestion` call itself passes through Claude's permission system internally, triggering that hook with `tool_name == "AskUserQuestion"`. The `ask_user` path on `PreToolUse` is only used to show the question text in the bubble as early as possible (fire-and-forget). Both paths coexist: `PreToolUse` first puts the UI into answering mode early, then `PermissionRequest` brings the real `requestId` and `originalToolInputJSON` and waits for the user's answer to be written back.
2. **PermissionRequest routing**: only `PermissionRequest` is registered. Earlier versions also registered `Notification + --require notification_type=permission_prompt` as a compatibility fallback, but in practice both hooks fired concurrently and double-sent the same permission event, so it was removed entirely (see hooks-and-priority.md §1, note 1).

#### 8.4.3 About `--require` and the `payload` Field

In the `StateEvent.payload` sent to the socket, `hopet-emit` **keeps only the following allowlisted fields** (from the Claude hook stdin); all other fields are dropped to reduce exposure of sensitive data:

- `tool_name`, `tool_input`, `tool_input.command` (truncated to 256 chars), `tool_input.file_path`, `tool_input.question`
- `notification_type`, `message` (truncated to 256 chars)
- `session_id`, `cwd`, `transcript_path`
- `parent_session_id`, `agent_id`, `subagent_id`, `subagent_type`, `agent_type` (subagent indicators)
- `assistant_message` (when the Stop hook fires, hopet-emit extracts the start of this turn's Claude reply from `transcript_path`, trimmed + truncated to 120 chars)

Authoritative source: `payloadKeyAllowlist` in `Sources/hopet-emit/main.swift`. This is consistent with the privacy boundary in §10.3.

### 8.5 Codex Hook Script Examples (official hooks integrated since v0.2)

Since Codex CLI 0.129.0-alpha, Codex exposes a fine-grained lifecycle hook system nearly identical to Claude's. To enable it: set `[features] codex_hooks = true` in `~/.codex/config.toml`; hook registrations are written to `~/.codex/hooks.json`, whose top-level structure has exactly the same shape as Claude's `settings.json.hooks` dictionary (`{ "hooks": { <EventName>: [{ "hooks": [{ "type": "command", "command": "...", "timeout": <s> }] }] } }`). Since v0.2, Hopet integrates with these hooks directly, replacing v0.1's `[notify]` completion notification.

#### 8.5.1 `~/.codex/hooks.json` Snippet (merged automatically by HopetHookKit)

```json
{
  "hooks": {
    "SessionStart": [
      { "hooks": [{ "type": "command", "command": "~/.hopet/bin/hopet-emit --tool codex --event session_start", "timeout": 30 }] }
    ],
    "UserPromptSubmit": [
      { "hooks": [{ "type": "command", "command": "~/.hopet/bin/hopet-emit --tool codex --event user_prompt", "timeout": 30 }] }
    ],
    "PreToolUse": [
      { "hooks": [{ "type": "command", "command": "~/.hopet/bin/hopet-emit --tool codex --event pre_tool_use", "timeout": 30 }] }
    ],
    "PostToolUse": [
      { "hooks": [{ "type": "command", "command": "~/.hopet/bin/hopet-emit --tool codex --event post_tool_use", "timeout": 30 }] }
    ],
    "PermissionRequest": [
      { "hooks": [{ "type": "command", "command": "~/.hopet/bin/hopet-emit --tool codex --event permission_ask", "timeout": 590 }] }
    ],
    "Stop": [
      { "hooks": [{ "type": "command", "command": "~/.hopet/bin/hopet-emit --tool codex --event stop", "timeout": 30 }] }
    ]
  }
}
```

The merge strategy is the same as for Claude: append Hopet's marker entries and keep entries already registered by other tools (clawd-on-desk, etc.); uninstalling removes only commands carrying the hopet marker. The `PermissionRequest` timeout is given a large enough value (≈10 minutes) to let the user take their time deciding.

#### 8.5.2 How `hopet-emit` Handles Codex Payload Differences

The detailed field difference table is in [hooks-and-priority.md §1.2](./hooks-and-priority.md#12-codex-cli-the-6-subscribed-hooks-v02). On the `--tool codex` path, `hopet-emit` does two additional things:

1. **Silent exit on `stop_hook_active=true`**: like Claude, Codex's Stop hook has a self-recursion guard flag; it must exit early to avoid infinite recursion
2. **`session_id` fallback**: Codex often sends an empty `session_id`, but `transcript_path` looks like `rollout-<isoDateUtc>-<uuid>.jsonl`, and the UUID in the filename is stable and unique. When the sid is empty, the uuid is extracted from transcript_path, formed into `codex-<uuid>`, and written back into the payload, so EventRouter's `anon-` prefix logic does not drop it as a subagent

#### 8.5.3 Codex Capability Boundaries

| State | Detectable? | Event source |
| --- | --- | --- |
| `idle` | ✅ | SessionStart |
| `responding` / `thinking` | ✅ | UserPromptSubmit + `ThinkingTimer` 8 s upgrade |
| `tool-use` | ✅ | PreToolUse / PostToolUse |
| `permission-prompt` | ✅ | PermissionRequest (synchronous reply) |
| `completed` | ✅ | Stop |
| `ask-user` | ❌ | Codex has no built-in AskUserQuestion tool |
| `error-interrupted` | ❌ | Codex does not split out error hooks (also disabled on Claude, see the note in §7.1) |

**Migration: the `~/.codex/config.toml [notify]` block written by older Hopet versions** is cleaned up automatically on install (identified by the `# >>> hopet-managed >>>` / `# <<< hopet-managed <<<` guard lines) to avoid double-sending stop events.

#### 8.5.4 Codex VSCode / Cursor Local Rollout Watching

Main sessions of the Codex VSCode / Cursor extensions do not trigger `~/.codex/hooks.json`. At launch, the Hopet app additionally uses `CodexVscodeSessionWatcher` to scan and incrementally read `~/.codex/sessions/**/rollout-*.jsonl`, ingesting only main sessions where `session_meta.originator == "codex_vscode"` or `source == "vscode"`, and `thread_source != "subagent"`.

The mapping is limited to non-blocking states: `task_started / user_message` → `user_prompt`, `function_call / custom_tool_call` → `pre_tool_use`, the last `function_call_output / custom_tool_call_output` → `post_tool_use`, `task_complete / turn_aborted` → `stop`. The initial scan reads only the metadata at the head of the file and the recent events at its tail, to avoid fully decoding large rollout files on the main thread.

Permission approval is not part of this path: `exec_command` in a rollout may carry `sandbox_permissions = "require_escalated"` and `justification`, but there is no synchronous decision channel. Hopet therefore does not show interactive approval bubbles for the Codex VSCode / Cursor extensions; Allow / Deny / Handoff are still handled by the extension's own UI.

---

## 9. Appendix B: Theme Package Specification

> For the actual implementation, see [preferences.md §5](./preferences.md). This section only describes the current form and future extension plans.

### 9.1 Current Form: User Custom Themes

User themes live in `~/.hopet/themes/<id>/`:

```
~/.hopet/themes/<id>/
├── manifest.json
├── idle.gif
├── thinking.gif
├── responding.gif
├── tool-use.gif
├── permission-prompt.gif
├── ask-user.gif
├── completed.gif
└── error-interrupted.gif
```

File names strictly match `PetState.rawValue`. **If any** of the 8 GIF files **is missing, the theme is invalid**.

```json
{
  "schemaVersion": 1,
  "id": "user.<slug>.<uuid8>",
  "name": "<user input>",
  "createdAt": "2026-05-09T12:34:56Z"
}
```

The `id` is generated by the app: the slug comes from the user-entered name after normalization (lowercase, ASCII, spaces converted to hyphens), uuid8 prevents name collisions, and the `user.` prefix isolates the namespace from the built-in `hopi.default`.

### 9.2 Import Flow

See [preferences.md §5.3](./preferences.md). The import entry point supports these paths:

1. **Fill 8 slots manually**: in the sheet, the user drags in / selects one GIF for each of the 8 PetStates
2. **Automatic scan of a GIF folder / .zip**: `UserThemeImporter.DirectoryScan` matches `PetState.rawValue` by file name (ignoring case and `-`/`_`/spaces), fills in the 8 slots automatically, and reports missing / duplicate / unrecognized files
3. **Codex pet folder / .zip**: detects `pet.json` and `spritesheet.png` / `spritesheet.webp`, validates the v1 8×9 or current v2 8×11 format (both with 192×208 cells) and contiguous visible frames, then copies the original sprite sheet directly; no intermediate GIF files are generated

Validation:
- The UTI must be `public.gif` (prevents bypassing by renaming a file to `.gif`)
- `CGImageSourceCreateWithURL` must succeed with a frame count ≥ 1
- Any validation failure → the partial directory is deleted and rolled back

The Codex pet state mapping is fixed in `CodexPetStateMapping`: `idle→idle`, `thinking→review`, `responding→running`, `tool-use→runRight`, `permission-prompt→waiting`, `ask-user→waving`, `completed→jumping`, `error-interrupted→failed`. `runLeft` only expresses the direction of movement on the desktop; Hopet does not derive direction from session state, so it is not mapped.

### 9.3 Built-in Hopi Theme

Nothing is written to disk and no manifest is read — `Sources/Hopet/Theme/DefaultTheme.swift` constructs the `ThemePackage` in hard-coded form, with each `PetState` pointing to the PNG frame sequence under `Resources/Themes/Hopi/seal-<state>/`. The frame sequences are sliced from `DevDocs/assets/seal-<state>-spritesheet.png` by `scripts/build-pet-animation.py` (see AGENTS.md §5.1).

### 9.4 Future Plans (v0.3+)

- `.hopettheme` zip distribution + safe extraction checks (zip slip protection: reject absolute paths / `..` / symlinks / total size cap / staging UUID directory / second realpath check)
- Chrome color scheme / glyphs overrides bundled within theme packages
- Signature verification for the theme store

None of these are in the current v0.1/v0.2 scope.

---

## 10. Security and Privacy

### 10.1 Sandbox

- v0.1 **does not enable the App Sandbox** (it needs to write `~/.claude/settings.json` and `~/.codex/config.toml` and create a socket), and is distributed un-notarized with an ad-hoc signature.
- v0.2 considers Sandbox + User-Selected File Access; hook installation would change to guiding the user to drag in the config files.

### 10.2 Network

- v0.1 is fully offline: it makes no outbound network requests.
- v0.2 optional: update checks (Sparkle), theme store (requires explicit user opt-in).

### 10.3 Data Boundaries

#### 10.3.1 Does it leave the machine?

| Data | Leaves the machine? |
| --- | --- |
| Session metadata (sessionId / cwd / timestamps) | No |
| User prompt content | No (only a 256-char summary of the latest prompt is kept for the bubble tooltip; can be disabled in preferences) |
| Theme resources | No (local only in v0.1) |
| Crash logs | No (not reported in v0.1; kept locally in `~/.hopet/logs/`) |

#### 10.3.2 Full payloads are never persisted

The raw JSON of hook input may contain sensitive data such as the **full prompt, tool_input, tool_response, file paths, transcript path**. Hopet must follow these hard rules:

| Data flow | Allowed to process in memory? | Allowed to write to logs/state? |
| --- | --- | --- |
| Full hook payload (stdin) | ✅ Temporarily | ❌ |
| `tool_input.command / file_path` truncated to 256 chars | ✅ | ⚠️ Only at debug log level, and only if the user explicitly enables it in Behavior |
| `tool_response` | ✅ Temporarily (only for notch bar text) | ❌ |
| `lastPromptSnippet` 256 chars | ✅ | ✅ Written to `state/sessions.json`; can be disabled in preferences |
| Full prompt | ✅ Temporarily (only for injecting into the session, v0.2) | ❌ |

**Default logs record only**: `event_kind`, the first 8 characters of `sessionId` as a short id, `tool`, `timestamp`, error type, error code. **Message bodies are not logged**.

Debug logs (`advanced.logLevel = debug`) may record a truncated subset of payload fields; the menu bar must show a red debug badge to warn the user that sensitive data is currently being recorded.

### 10.4 Permissions

- **Permission / AskUserQuestion answers**: go entirely through the synchronous hook socket reply channel and **require no macOS permissions** (no dependency on Accessibility / Automation).
- **Apple Events / Automation**: not needed in v0.1 (`open -a Terminal` is no longer invoked).
- **Notifications**: banner alerts require User Notifications authorization (falls back to NSLog when v0.x is not packaged as a .app).
- **Free typing in a bubble to send messages to a session: not done in v0.1** (see §12.5).

---

## 11. Storage Layout

```
~/.hopet/
├── config.json                 # HopetConfig: version / appearance / activeThemeId / listeners
├── themes/
│   └── <user-theme-id>/        # user-imported theme; built-in hopi.default is not written to disk, hard-coded at runtime
│       ├── manifest.json       # { schemaVersion, id, name, createdAt }
│       └── {idle,thinking,...}.gif  # one GIF for each of the 8 PetStates
├── bin/
│   └── hopet-emit              # Swift CLI helper; every hook sends events through it
├── run/
│   └── hopetd.sock             # IPC Unix socket (runtime)
└── logs/                       # rolling logs (persisted by HopetLog)
```

- The built-in Hopi theme is not written to disk — `DefaultTheme.swift` constructs the `ThemePackage` directly, with resources from `Resources/Themes/Hopi/` inside `Bundle.module`. `hopi.default` has no corresponding directory on the file system.
- There is no `bindings.json` — since v0.x the pet is globally unique, and the theme is a single global `HopetConfig.activeThemeId` value.
- There is no `state/sessions.json` — Session state is not persisted (see §7.3).
- `logs/` rotates daily by default; it can be disabled or cleared in preferences.

---

## 12. Extension Points

### 12.1 Integrating a New AI Tool

1. Add a case to the `AITool` enum (or use `.custom(identifier:)`)
2. Under `HopetHookKit`, implement a subtype of the `HookInstaller` protocol describing the config file path and fields
3. Register `hopet-emit --tool <new-tool> --event <kind>` in settings.json / config.toml; no shell script is needed (everything goes through the helper in §8.4.1)
4. Register the new tool in the HookInstallerView of `HopetPanel`

The whole process requires no changes to `HopetCore`, because Core only cares about the `StateEvent` protocol.

### 12.2 Replacing the Renderer

`HopetPet`'s `PetScene` and `AnimationController` are encapsulated behind the `PetRenderer` protocol:

```swift
protocol PetRenderer {
    func play(_ state: PetState, in theme: ThemePackage)
    var rendererView: NSView { get }
}
```

The SpriteKit implementation is `SpriteKitPetRenderer`; `Live2DPetRenderer` and `LottiePetRenderer` can be added later, and a theme manifest can declare a `renderer` field to select one dynamically.

### 12.3 Reserved for Cloud Sync

- `bindings.json` and theme packages are all self-contained files; in v0.3 they can simply be synced via iCloud Drive or a user-specified sync directory.
- Session state is not synced (it is runtime data).

### 12.4 Session Bubble Layout Algorithm

The pet is globally unique, and the bubble column is a **vertical stack pinned above the pet's head + ScrollView** — no longer orbiting (the orbit layout easily went out of bounds at screen edges, the leader arc's visual pointer could not be hit-tested, and placing 6+ bubbles around a single seal was visually crowded). Implemented in `Sources/Hopet/Pet/PetStageView.swift`.

**Layout parameters** (matching the code constants):

| Parameter | Default |
| --- | --- |
| Estimated default card height `defaultBubbleHeight` | 76 pt |
| Estimated Permission card height | 260 pt |
| Estimated plan-approval card height | 430 pt |
| Estimated AskUserQuestion card height | 390 pt |
| Old fire-and-forget question card | 120 pt |
| Simultaneously visible in the default scenario `maxVisibleBubbles` | 5 (scrolling starts from the 6th) |
| Bubble spacing `interBubbleSpacing` | 6 pt |
| Bubble-to-pet gap `bubbleToPetGap` | 6 pt |
| Pet window height | `PetWindow.stageSize.height` (constant in PetWindowController) |

**Arrangement rules**:

1. Sorted by `Session.startedAt` descending: the newest session is at the head of the list (top), the oldest at the end (directly above the pet's head)
2. Viewport height = `min(estimate, expandedBubbleAreaMaxHeight)`, where estimate is the sum of each bubble's estimated height by `pendingKind`
3. When the viewport is not full, all bubbles are bottom-aligned, directly above the pet's head
4. Once the viewport exceeds `defaultBubbleAreaMaxHeight` (about 5 default cards), the top overflows; the `PixelScrollThumb` on the right indicates this and the user scrolls up to see more
5. When a pending card (permission / plan-approval / askUser) appears, the viewport jumps straight to `expandedBubbleAreaMaxHeight` (the space available in the pet window), then settles once GeometryReader measures the real height on the next frame

**Leader highlight**: the bubble corresponding to `PetInstance.drivenBySessionId` has `isLeader = true` and is rendered by `SessionBubbleView` itself (thicker border + state color); other bubbles use a normal border.

**Default card**: title (or cwd placeholder) + `lastAssistantMessage` as the second line + state badge + `stateDurationPhrase` ("running 3s" / "5m ago"). The top-right corner always has a ✕ for manually clearing zombie bubbles — if a truly live session is closed by mistake, the next state event cold-rebuilds it.

**When a Permission is triggered**: the bubble adaptively renders as a decision card, showing the tool name + command/path preview + Allow / Deny / Ask (Ask means "hand off to the terminal", letting Claude use its own TUI prompt). The `ExitPlanMode` tool uses a separate plan-approval card that carries the trimmed plan markdown and a "custom feedback" input field (written back as the deny reason). Decisions are written back synchronously through the pending hook socket.

**When AskUserQuestion is triggered**: the bubble adaptively renders as an answer card, showing Claude's question + option buttons (from `tool_input.options`) + a custom text field; multiple questions are answered page by page, and with `multiSelect` a set of checked options is maintained and joined on submit. Submitting the last page replies once with `{ behavior: "allow", updatedInput: { questions, answers } }`, and Claude gets the result directly (no reliance on PTY injection or terminal automation; works across all hosts).

### 12.5 About "free-form message input in bubbles" — a feature not done in v0.1

Pet bubbles **do not provide** an entry point for "typing freely on an idle session and injecting it into Claude/Codex". The reason is that macOS has no clean, general-purpose path for reverse stdin injection:

| Candidate approach | Status |
| --- | --- |
| TIOCSTI ioctl | macOS 11+ restricts the controlling tty; third-party processes get `errno=EACCES` |
| AppleScript (iTerm2 `write text` / Apple Terminal `keystroke`) | Only works for iTerm / Apple Terminal; VS Code / Cursor / Ghostty / Warp etc. have no interface |
| CGEvent global keyboard simulation | Requires Accessibility permission + bringing the target window to the front; targeting is extremely fragile in multi-pane IDE setups, and stealing the user's keyboard focus is a terrible experience |
| Writing to the PTY slave file | Slave writes go in the output direction and do not reach stdin |
| Obtaining the PTY master fd of the claude child process spawned by an IDE extension | Held by the IDE extension process; not accessible to third-party processes |

**The only two paths that can close the loop from an engineering standpoint** both require changing how the CLI is launched or adding extra components, which is beyond v0.1's scope:

- **PTY wrapper (hopet-pty)**: the user runs `hopet-pty claude` instead of `claude`; Hopet holds the PTY master fd itself and can inject freely. Requires an alias in the shell rc. Claude child processes spawned by Cursor / VS Code extensions bypass the alias, so **this path does not work for the IDE built-in Claude extension scenario**.
- **Companion IDE extension**: write a Hopet extension that injects via `vscode.window.activeTerminal.sendText(...)`. Requires users to install an extra component, and requires investigating whether the target extension exposes a public "send message to the current conversation" command.

Both are left for evaluation in later versions. The v0.1 boundary is clear:

- ✅ Permission Allow / Deny / hand off to terminal — via the hook socket, across all hosts
- ✅ AskUserQuestion structured answers — via the hook socket + `updatedInput.answers`, across all hosts
- ❌ Typing freely in an existing session's bubble to inject a message (the feature discussed in this section)
- ❌ Clicking the pet itself → choose directory + enter the first command → launch a new terminal session (the same class of problem as "free input": Hopet cannot hold the new session's stdin and could at most copy the command to the clipboard for the user to paste; this "looks guided but is actually disconnected" experience has been removed from v0.1)

---

## 13. Milestone Roadmap

> Scope matches the capability table in §1.2; any scope change must update both places.

### v0.1 (MVP — completed)

**Must-have**:

- [x] Core: SocketServer + FrameCodec + EventRouter + SessionRegistry + SessionStateMachine + PetAggregator + ThinkingTimer + CompletedDecayTimer
- [x] `hopet-emit` Swift CLI helper: length-prefixed JSON frames, allowlist field filtering, Codex `stop_hook_active` / `session_id` fallback, Stop hook extracts `assistant_message` from the transcript
- [x] Claude Code hooks: SessionStart / SessionEnd / UserPromptSubmit / Pre&PostToolUse (including AskUserQuestion `--require` / `--exclude` routing) / PostToolUseFailure / PermissionRequest / Stop / StopFailure (authoritative list in [hooks-and-priority.md §1.1](./hooks-and-priority.md#11-subscribed-claude-code-hooks); Notification is no longer registered)
- [x] Codex CLI hooks: SessionStart / UserPromptSubmit / Pre&PostToolUse / PermissionRequest / Stop (written to `~/.codex/hooks.json`; install clears the legacy `[notify]` block from `~/.codex/config.toml`)
- [x] Codex VSCode / Cursor extension state watching: read-only `~/.codex/sessions/**/rollout-*.jsonl`, shows only the non-blocking lifecycle; extension permission approvals are not taken over
- [x] Built-in Hopi theme (8 state animations with 21 or 28 frames; sprite sheets sliced by `scripts/build-pet-animation.py`)
- [x] Single global PetInstance + SwiftUI frame animation + aggregated state switching
- [x] SessionBubble rendering: **vertical stack pinned above the pet's head + ScrollView**, cwd / title / state / stateDurationPhrase, leader highlight, automatic expansion for Permission / AskUser / ExitPlanMode
- [x] NotchWindow three states + fallback top bar on models without a notch (`notch.fallbackBarEnabled`)
- [x] **PermissionRequest bubble decisions**: Allow / Deny / Ask (synchronous reply over the hook socket)
- [x] **AskUserQuestion bubble answers**: option buttons + custom text + multiSelect set (hook reply carries `updatedInput.answers`)
- [x] **ExitPlanMode bubble plan-approval**: plan markdown display + Approve / keep planning (custom feedback as the deny reason)
- [x] Preferences panel with 8 tabs: Overview / Themes / Appearance / Bindings / Hooks / Behavior / Notifs / About
- [x] HopetConfig persistence (version / appearance / activeThemeId / listeners)
- [x] User theme import (manifest.json + 8 GIFs; supports automatic scanning of folders / `.zip`)
- [x] Pixel-art visual system (PixelChrome / PixelPalette / PixelTabBar / PixelToggle / PixelSegmentedControl / PixelDropSlot / PixelScrollThumb / PixelGridBackground)
- [x] One-click hook install / uninstall + HookDoctor
- [x] Listener soft-mute toggle (hook files untouched; events are silently dropped in EventRouter)

**Not yet delivered in v0.1 (does not block release, but recorded)**:

- ⛔ Onboarding wizard (planned in features.md §8.1, not implemented)
- ⛔ Notification Center banners (NotificationsTab currently only has a placeholder toggle; UserNotifications is not actually registered)
- ⛔ Shortcut recording / global shortcuts (features.md §7)
- ⛔ Session recovery on app restart (explicitly abandoned, see §7.3)

**Explicit out (architecturally ruled out)**:

- ⛔ **Typing freely in a bubble to inject messages into an existing session** (see §12.5; macOS has no clean, general-purpose injection path; would need a PTY wrapper or an IDE extension)
- ⛔ MCP `Elicitation` / `ElicitationResult` routing (to be evaluated in v0.2)
- ⛔ `.hopettheme` zip distribution (v0.3+)
- ⛔ Sparkle auto-update (v0.2+)
- ⛔ `hopet` CLI companion (v0.2+)
- ⛔ A working event source for the `error-interrupted` state (enum value kept; `PostToolUseFailure` is too routine, so the corresponding transition is disabled, see the note in §7.1)

### v0.2 (enhancements)

- [ ] Route MCP `Elicitation` / `ElicitationResult` to ask_user / ask_user_resolved
- [ ] Evaluate the two candidate paths for "injecting messages from bubbles into an existing session" (PTY wrapper / IDE extension) and ship one
- [ ] Actually wire up Notification Center banners (Permission / AskUser / Completed / Error categories)
- [ ] Onboarding wizard + permission guidance
- [ ] `hopet` CLI companion (doctor / theme / send)
- [ ] Sparkle 2 + EdDSA signing

### v0.3 (polish)

- [ ] `.hopettheme` zip distribution + safe extraction checks (see §9.4)
- [ ] Theme creation guide + sample project
- [ ] User-defined state → animation mapping (edited in preferences)
- [ ] Sound feedback (completion / permission request)
- [ ] iCloud Drive config sync (optional)
- [ ] Consider adopting the App Sandbox

---

## Related Documents

- This document focuses on "how it is built"; for the user-facing "what it does", see [features.md](./features.md).
