# Hopet · Management Panel (Preferences v0.2) Design

> This file is the source of truth for the "management panel" subsystem. Code and this document are changed in the same PR; comments reference it with section-level paths, e.g. `See preferences.md §5.3`.
>
> Relationship to `architecture.md` / `features.md`: this document does not restate the global state machine or hook protocol. It only describes the structure, data model and runtime behavior of the preferences panel (the Preferences window) reached from the menu bar.

---

## §1 Goals and Non-Goals

### §1.1 Goals

Extend the existing Preferences window with three capabilities, reachable directly from the menu bar "Open Preferences…" entry:

1. **Pet management**: choose which pet theme is active; support uploading custom themes (one GIF per PetState + a theme name), parsing the GIFs at runtime as the animation for each state.
2. **Appearance**: Light / Dark / System.
3. **Listener settings**: check which AI terminals to listen to (Claude Code / Codex …); Claude Code is checked by default.

These settings are persisted to `~/.hopet/config.json` and restored on launch.

### §1.2 Non-Goals (not in v0.2)

- `.hopettheme` zip container distribution + zip slip extraction safety checks (reserved for v0.3). For now a zip is only used as a "one-off import container" (see §5.3.A), not as a distribution format.
- Theme marketplace / remote sync.
- Customizing `accentOverrides` and `glyphs` in custom themes.
- Editing custom theme author metadata, version numbers, signatures.

> The earlier §1.2 entry "Codex listener install reports unimplemented" no longer applies: Codex CLI 0.129+ exposes a public hook system, `HookInstaller.install(.codex)` now really writes 6 hooks to `~/.codex/hooks.json`, and the listener toggle soft-mutes it the same way as Claude (see §6 / §11.6).

---

## §2 Entry Point and Window

- Menu bar entry: keep the existing "Open Preferences…" menu item in `MenuBarItem.swift`; **no new menu items**.
- Window: reuse the `PreferencesWindowController` singleton (NSWindow + SwiftUI HostingController). Window configuration:
  - `styleMask` includes `.fullSizeContentView`, `titlebarAppearsTransparent = true`, `titleVisibility = .hidden`.
  - Lets the pixel background extend from top to bottom; the red/yellow/green buttons float over the pixel background and keep the system look (§11.2.3).
- The top tab bar is rendered by the custom-drawn `PixelTabBar` (§11.2.2) and **no longer uses SwiftUI `TabView`**, so the system segmented control does not steal focus and break the overall pixel feel.
- Tab order: insert a new **Appearance** tab between **Themes** and **Bindings**. The order of the other 6 tabs is unchanged.

Final tab order:

```
Overview · Themes · Appearance · Bindings · Hooks · Behavior · Notifs · About
```

> The `Notifs` label is a compact display of `Notifications`, so that 8 tabs fit in a row at the 760pt minimum width without crowding.

Listener settings stay in the **Hooks** tab rather than getting a new tab, to avoid splitting them from the existing HookDoctor / install flow.

---

## §3 Tab Mapping

| User need | Location | Change overview |
|---|---|---|
| Pet management | Enhance `ThemesTab` | Add "Import Theme…" button, custom theme list items, Delete button; render the theme preview first frame with `FrameAnimationView` (replacing the 🦭 placeholder); wrap per the §11 pixel style spec |
| Appearance | New `AppearanceTab` | Single picker (Light / Dark / System), applied live; rendered per the §11 pixel style spec |
| Listener settings | Rework `HooksTab` | Collapse the Install/Uninstall button pair into a toggle list; Claude Code on by default; Codex shown, but if the underlying install fails it is non-fatal and the UI reverts to unchecked with a hint; rendered per the §11 pixel style spec |

Overview keeps the pet status summary and session list, and provides quick Display toggles; Behavior keeps the more complete runtime preference groups. Bindings benefits naturally from `themes.themes` gaining user theme entries and needs no change.

> **Overall style constraint**: the visual spec for all tab content is in §11, sharing the same language as the pet bubble and notch bar (pixel pitch=2, stepped corners, hard black stroke, block shadow, top highlight, light/dark adaptive).

---

## §4 Data Model

### §4.1 Change `FrameAnimation` to an enum (breaking, App-internal only)

Current shape:

```swift
public struct FrameAnimation: Hashable, Sendable {
    public let resourceDirectory: String
    public let framesPerSecond: Double
}
```

Changed to:

```swift
public enum FrameAnimation: Hashable, Sendable {
    /// Built-in theme: PNG frame sequence directory inside the Bundle. Reuses the existing build-pet-animation.py output.
    case bundlePNG(directory: String, framesPerSecond: Double)

    /// User theme: ~/.hopet/themes/<id>/<state>.gif
    case gifFile(url: URL)
}
```

Breaking impact:

- `DefaultTheme.hopiAnimations()` now constructs `.bundlePNG(directory:framesPerSecond:)`, behaviorally equivalent.
- All `FrameAnimation(resourceDirectory:framesPerSecond:)` call sites (grep the whole repo during implementation) change to `.bundlePNG(...)`.
- Code reading `framesPerSecond` (inside `FrameAnimationView`) changes to a switch over the enum.

No third case is exposed. `accentOverrides` / `glyphs` are unrelated to the enum and unaffected.

### §4.2 `ThemePackage` extension

```swift
public struct ThemePackage {
    // …existing fields unchanged…
    public let isUserProvided: Bool      // default false; true for user themes, which can be deleted in ThemesTab
    public let sourceDirectory: URL?     // absolute path of the user theme directory; nil means built-in
}
```

`DefaultTheme.hopi` explicitly passes `isUserProvided: false, sourceDirectory: nil`.

### §4.3 `HopetConfig` (new Codable)

Persisted to `HopetPaths.configFile` = `~/.hopet/config.json`.

```jsonc
{
  "version": 1,
  "appearance": "system",          // "light" | "dark" | "system"
  "activeThemeId": "hopi.default",
  "listeners": {
    "claudeCode": true,
    "codex": true
  }
}
```

Field constraints:

- `version`: currently fixed at `1`, used for migration as the schema evolves. An unknown version falls back to defaults with `HopetLog.warn`.
- `appearance`: only the three enum strings are accepted; unknown values fall back to `"system"`.
- `activeThemeId`: if at launch it points to a nonexistent theme (after the user deleted the directory), fall back to `"hopi.default"`.
- `listeners.claudeCode` defaults to `true`; written as `true` when the config is first created, matching §1.1 "Claude Code checked by default".
- `listeners.codex` defaults to `true` (Codex hooks have landed and are enabled the same as Claude). `AITool.custom` is on by default, is not stored in HopetConfig and has no toggle in the Hooks tab, so future extension tools do not silently drop events.

Add `Sources/Hopet/Core/HopetConfig.swift`: a pure Codable value type + static `load()` / `save()`, falling back on errors rather than throwing.

---

## §5 Custom Theme File Protocol

### §5.1 Directory structure

```
~/.hopet/themes/
  <user-theme-id>/
    manifest.json
    idle.gif
    thinking.gif
    responding.gif
    tool-use.gif
    permission-prompt.gif
    ask-user.gif
    completed.gif
    error-interrupted.gif
```

File names strictly match `PetState.rawValue` (see `Sources/Hopet/Models/PetState.swift`), 8 GIF files in total. **Any one missing = invalid theme** (validated in §5.3).

### §5.2 manifest.json

```jsonc
{
  "schemaVersion": 1,
  "id": "user.<slug>.<uuid8>",
  "name": "<user input>",
  "createdAt": "2026-05-09T12:34:56Z"
}
```

Field descriptions:

- `schemaVersion`: currently fixed at `1`; future field extensions migrate by version number.
- `id`: generated by the App, format `user.<slug>.<uuid8>`.
  - `slug`: the user-entered name normalized (lowercase, ASCII, spaces to hyphens, non-alphanumerics stripped); an empty slug becomes `theme`.
  - `uuid8`: first 8 characters of a UUID; prevents name collisions.
  - Does not overlap the built-in `hopi.default` namespace (the `user.` prefix is strictly reserved).
- `name`: display name entered by the user in the import sheet, max 32 characters (UTF-8 truncation).
- `createdAt`: ISO8601 string, used only as display metadata, not for sorting logic.

Launch-time scan: `ThemeStore.reload()` iterates `~/.hopet/themes/*/manifest.json`; directories that fail to decode are skipped with `HopetLog.warn` and do not block loading other themes.

### §5.3 Import flow (UI behavior)

There are two entry paths, both leading to the same sheet:

#### §5.3.A Manual 8-slot fill

1. The user clicks "Import Theme…" in ThemesTab.
2. A SwiftUI sheet appears, containing:
   - A theme name text field (required, non-empty after trimming).
   - 8 GIF drag / choose slots (`PixelDropSlot`), ordered by `PetState.allCases`: idle → thinking → responding → toolUse → permissionPrompt → askUser → completed → errorInterrupted. Each slot shows the state's English name + a state-color dot.
   - Each slot supports: dropping a GIF file onto it; clicking to open an NSOpenPanel (only `.gif` UTI allowed); once chosen, it shows the file name + a first-frame thumbnail.
3. The "Import" button is enabled when: theme name non-empty ∧ all 8 slots filled. If any slot is empty the button is disabled and red text at the bottom of the sheet lists the missing state names.

#### §5.3.B Folder / `.zip` auto-scan

`Sources/Hopet/Theme/UserThemeImporter.swift` provides `DirectoryScan(suggestedName, gifs, missing, issues, tmpDirToCleanUp?)`:

- After clicking "Import Theme…" in ThemesTab, the user can **drop in a whole** folder or `.zip` file
- A `.zip` is extracted with `/usr/bin/ditto -x -k` into a temporary `_staging/<uuid>/` directory; the caller cleans it up after the scan
- Names are matched against `PetState.rawValue` after "ignoring case and ignoring `-` / `_` / spaces", so `idle.gif` / `IDLE.gif` / `Idle.GIF` / `tool-use.gif` / `tool_use.gif` / `Tool Use.gif` are all recognized
- When a state has multiple candidates, the first in alphabetical order is taken and the rest are recorded in `issues`
- Unrecognized / non-`.gif` files are also recorded in `issues` and shown as a collapsible list at the bottom of the sheet
- Fills both the sheet's theme name (`suggestedName`, derived from the normalized source folder name) and the 8 slots

Whether filled manually or by auto-scan, both end up on the same persistence path:

#### §5.3.C Persistence

1. Generate `id = user.<slug>.<uuid8>`, create `~/.hopet/themes/<id>/`
2. Validate each of the 8 source files in turn:
   - UTI must be `public.gif` (prevents bypass by renaming the extension)
   - `CGImageSourceCreateWithURL` must succeed with frame count ≥ 1
3. Any validation failure → delete the partial directory, show the error in red, keep the sheet contents for correction
4. All pass → copy the 8 GIFs into the directory, renamed to `<rawValue>.gif`
5. Write `manifest.json`
6. Close the sheet, trigger `ThemeStore.reload()`, the new theme appears in the list
7. **Not set as active automatically**; the user clicks "Apply" in the list manually

#### §5.3.D Errors / edge cases

- User cancels the sheet: no files are created; if from zip extraction, the caller cleans up `tmpDirToCleanUp`
- Multiple imports with the same name (same slug): `uuid8` keeps ids from colliding, nothing is blocked; the ThemesTab list will show two themes with the same name. The doc records this as a known edge case; v0.2 does not deduplicate
- File write failure (disk full / permissions): roll back copied files and delete the directory, keep the sheet

### §5.4 Deleting a custom theme

- ThemesTab list items show a "Delete" button for themes with `isUserProvided == true`.
- Clicking it shows an NSAlert confirmation ("Remove theme '<name>'? GIF files will be deleted.").
- After confirmation:
  - If the theme is the current active one: first switch `activeThemeId` back to `"hopi.default"` and persist the config, then delete the directory.
  - Otherwise delete the directory directly.
- The built-in `hopi.default` does not show a Delete button.

---

## §6 Runtime

### §6.1 Launch order

`SceneRouter.boot()` inserts new steps into the existing `applicationDidFinishLaunching` flow (new steps in bold):

1. `HopetPaths.ensureDirectories()` (existing; ensures `~/.hopet/themes/` exists).
2. **`HopetConfig.load()`**: read `config.json`; if the file doesn't exist, use defaults and immediately `save()` to disk, establishing the first-install baseline.
3. **`applyAppearance(config.appearance)`**: on SceneRouter's `@MainActor`, call `NSApp.appearance = NSAppearance(named: ...)`:
   - `light` → `.aqua`
   - `dark`  → `.darkAqua`
   - `system` → `nil` (clear the override, follow the system)
4. `ThemeStore` initialization: holds a `ConfigStore` reference at construction; calls `reload()`:
   - Uses `[DefaultTheme.hopi]` as the base.
   - Scans `~/.hopet/themes/*/manifest.json` and builds user `ThemePackage`s (with 8 `.gifFile(url:)` each).
   - `activeThemeId = config.activeThemeId`; if the id is not in `themes`, fall back to `"hopi.default"` and write back to the config.
5. **Call `HookInstaller.install/uninstall` according to `config.listeners`**: only change things when the current install state differs from the config, to avoid rewriting `~/.claude/settings.json` on every launch. A failure on the Codex path only does `HopetLog.warn` and does not affect launch.
6. Afterwards: SocketServer / pet window startup etc. stay as they are.

### §6.2 ConfigStore (@MainActor ObservableObject)

Add `Sources/Hopet/Core/ConfigStore.swift`:

```swift
@MainActor
public final class ConfigStore: ObservableObject {
    @Published public private(set) var current: HopetConfig
    public init(initial: HopetConfig) { self.current = initial }

    public func update(_ mutate: (inout HopetConfig) -> Void) {
        var next = current
        mutate(&next)
        guard next != current else { return }
        current = next
        do { try next.save() } catch { HopetLog.warn(...) }
    }
}
```

Callers:

- `AppearanceTab` injects it via `@ObservedObject` and binds it to the picker.
- `HooksTab` writes `listeners`.
- `ThemeStore` reads and writes `activeThemeId`.

A failed save does not roll back the in-memory value: correct UI response takes priority, and the next successful save overwrites it. This matches the project's `Core/` principle of "error handling only at system boundaries" (see AGENTS.md §2.3).

### §6.3 GIF rendering

Add `Sources/Hopet/Pet/GIFAnimationView.swift`:

- Input is a `URL` (pointing to `~/.hopet/themes/<id>/<state>.gif`).
- Decode once at startup: read all frames with `CGImageSourceCreateWithURL(url, nil)`; for each frame read:
  - `CGImageSourceCreateImageAtIndex` → `NSImage`
  - `CGImageSourceCopyPropertiesAtIndex` → `kCGImagePropertyGIFDictionary` → `kCGImagePropertyGIFUnclampedDelayTime`, falling back to `kCGImagePropertyGIFDelayTime`, then to 0.1s.
- Cumulative frame timeline: `durations: [TimeInterval]`, `totalDuration = sum`; each tick binary-searches the current frame index using `(elapsed % totalDuration)`. This preserves the GIF's embedded variable frame delays (decision per user answer §0).
- Rendering: `TimelineView(.animation(minimumInterval: minDuration))` wrapping `Image(nsImage:)`, scaled with `.scaledToFit()`, visually consistent with `FrameAnimationView`.
- Caching: following the existing `FrameImageCache` pattern, add `GIFFrameCache` with key = `URL.path` + `mtime` (`.modificationDate` from `FileManager.default.attributesOfItem(...)`). After deleting/re-importing a theme the mtime changes and the cache invalidates automatically, no manual invalidate needed.

`Sources/Hopet/Pet/FrameAnimationView.swift` becomes a dispatcher:

```swift
struct FrameAnimationView: View {
    let animation: FrameAnimation
    var body: some View {
        switch animation {
        case .bundlePNG(let dir, let fps): BundleFrameRenderer(directory: dir, fps: fps)
        case .gifFile(let url):            GIFAnimationView(url: url)
        }
    }
}
```

`BundleFrameRenderer` is the existing `FrameAnimationView` implementation inlined as a private View. The outer API shape is unchanged, so no call sites (`PetStageView` etc.) need changes.

### §6.4 Live appearance switching

- The picker in `AppearanceTab` is bound to `config.appearance`.
- `ConfigStore.update { $0.appearance = .dark }` triggers `objectWillChange`.
- `SceneRouter` subscribes to `ConfigStore.$current.removeDuplicates(by: \.appearance)` and calls `applyAppearance(_:)` on each change.
- SwiftUI views redraw naturally via `@Environment(\.colorScheme)`; the NSPanel / notch bar / bubbles all follow.
- Timing: user actions take effect immediately, no restart needed. Persistence happens asynchronously (`ConfigStore.save` writes synchronously but a failure does not affect the UI).

---

## §7 Affected Code Points

The table below reflects the implementation status of this spec in code. `§5.3.B` folder / `.zip` auto-scan is an active enhancement in the working tree; the other phases A–D have all landed.

| File | Kind | Status |
|---|---|---|
| `Sources/Hopet/Core/HopetConfig.swift` | New | ✅ |
| `Sources/Hopet/Core/ConfigStore.swift` | New | ✅ |
| `Sources/Hopet/Theme/PixelChrome.swift` | New | ✅ Pixel base components promoted from SessionBubbleView |
| `Sources/Hopet/Theme/PixelControls.swift` | New | ✅ PixelTabBar / PixelToggle / PixelSegmentedControl / PixelDropSlot / PixelScrollThumb / PixelGridBackground / PixelCard / PixelToggleRow etc. |
| `Sources/Hopet/Pet/SessionBubbleView.swift` | Modified | ✅ Uses the promoted PixelChrome; permission / askUser / planApproval / legacyQuestion cards are implemented here |
| `Sources/Hopet/Theme/ThemePackage.swift` | Modified | ✅ `FrameAnimation` enum + `ThemePackage.isUserProvided` / `sourceDirectory` |
| `Sources/Hopet/Theme/DefaultTheme.swift` | Modified | ✅ |
| `Sources/Hopet/Theme/ThemeStore.swift` | Modified | ✅ |
| `Sources/Hopet/Theme/UserThemeImporter.swift` | New | ✅ 8-GIF validation / persistence / rollback; §5.3.B `DirectoryScan` (folder / zip auto-scan) is a working-tree enhancement |
| `Sources/Hopet/Theme/UserThemeStore.swift` | New | ✅ |
| `Sources/Hopet/Pet/FrameAnimationView.swift` | Modified | ✅ Dispatcher, containing private `BundleFrameRenderer` |
| `Sources/Hopet/Pet/GIFAnimationView.swift` | New | ✅ ImageIO + GIFFrameCache (mtime key) |
| `Sources/Hopet/Panel/PreferencesView.swift` | Modified | ✅ Custom-drawn `PixelTabBar` replaces SwiftUI `TabView` |
| `Sources/Hopet/Panel/PreferencesPaneScaffold.swift` | New | ✅ |
| `Sources/Hopet/Panel/ThemesTab.swift` | Modified | ✅ Import / Apply / Delete |
| `Sources/Hopet/Panel/AppearanceTab.swift` | New | ✅ |
| `Sources/Hopet/Panel/HooksTab.swift` | Modified | ✅ `PixelToggle` list + Doctor; Codex now really installs to `~/.codex/hooks.json` |
| `Sources/Hopet/Panel/BindingsTab.swift` | Modified | ✅ Global theme `Picker(.menu)` |
| `Sources/Hopet/Panel/OverviewTab.swift` | Modified | ✅ Pet status summary + quick Display toggles (`pet.visible` / `notch.enabled`) |
| `Sources/Hopet/Panel/BehaviorTab.swift` | New | ✅ Notch visibility wired to runtime; other Toggle / Segmented items are still planned |
| `Sources/Hopet/Panel/NotificationsTab.swift` | New | ✅ Skeleton (UserNotifications not registered) |
| `Sources/Hopet/Panel/AboutTab.swift` | New | ✅ |
| `Sources/Hopet/App/SceneRouter.swift` | Modified | ✅ boot wires in ConfigStore, subscribes to appearance changes |
| `Sources/Hopet/App/AppDelegate.swift` | Modified | ✅ |
| `test/HopetConfigTests.swift` | Planned | ⛔ Not implemented |
| `test/UserThemeImporterTests.swift` | Planned | ⛔ Not implemented |

---

## §8 Verification

Passing `swift build` is only the entry bar; UI changes must be verified locally in `swift run Hopet` per AGENTS.md §5. This section lists the acceptance script:

1. **First launch**:
   - Delete `~/.hopet/config.json` and launch the App; check that `~/.hopet/config.json` is automatically created with defaults (appearance=system, activeThemeId=hopi.default, listeners.claudeCode=true).
2. **Live appearance switching**:
   - Cycle the picker through "Light", "Dark", "System"; observe the NSPanel background, notch bar color and pet bubble (SessionBubbleView) all flip accordingly.
   - Restart and confirm the preference is restored.
3. **Default theme animation**:
   - Trigger a Claude Code session; observe the hopi theme's PNG frame animations playing in all 8 states. Expected to match v0.1 behavior exactly (regression baseline).
4. **Import a valid custom theme**:
   - Prepare 8 test GIFs (any resolution), click Import Theme… in ThemesTab, name it "test-cat", fill all slots; click Import; a new entry appears in the list; click Apply; trigger a session and verify the GIFs render in the corresponding PetState with frame timing matching the GIF's embedded delay.
5. **Reject uploads with missing frames**:
   - Fill only 7 slots, confirm the Import button is disabled and red text at the bottom of the sheet lists the missing state names.
   - Deliberately rename a `.png` to `.gif` and drop it in; confirm ImageIO validation fails, the whole import rolls back, and no directory is left behind.
6. **Delete the current active theme**:
   - Set "test-cat" as active; click Delete; confirm active switches back to hopi.default automatically, the directory is deleted, and the pet animation switches immediately.
7. **Listener toggle**:
   - Uncheck Claude Code → `HookDoctor` shows not installed, and the hopet section in `~/.claude/settings.json` is removed.
   - Re-check → reinstalled.
   - Checking Codex does not crash the UI (the underlying install reports unimplemented, the UI shows "Codex will be enabled in v0.3" and keeps the checked state written to config).
8. **Persistence**:
   - Fully modify all three settings → restart the App → all restored.
9. **Fallback tolerance**:
   - Manually write invalid JSON to `~/.hopet/config.json` → the App launches without crashing, falls back to defaults and warns.
   - Manually delete `~/.hopet/themes/<active-id>/` → launch the App, active falls back to `hopi.default`, and the config is written back automatically.
10. **Pixel style consistency** (§11 acceptance):
    - Compare screenshots of the pet bubble and each Preferences tab side by side: stepped corner granularity, stroke weight, top highlight band and block shadow offset look like the same source in both light and dark themes.
    - When switching between tabs, card margins, button specs and font metrics are consistent across tabs (`PixelButtonStyle` / `PixelChrome` defaults in effect).
    - After phase A' promotes `PixelChrome`, pet bubble screenshots are pixel-identical to before the promotion (no regression).

Unit test coverage (`swift test`):

- `HopetConfigTests`: encode/decode round-trip, unknown version, missing fields, invalid enum value fallback.
- `UserThemeImporterTests`: 8-slot completeness, UTI validation, slug normalization, directory rollback (using a tmp directory).

No unit tests for the following (high cost, low benefit):

- GIF frame decoding details: left to visual confirmation of `GIFAnimationView` in the local regression script.
- AppKit `NSApp.appearance` behavior: left to local verification.

---

## §9 Open Questions

Recorded for the implementation phase; they do not block v0.2:

- Do custom theme GIFs need resolution / file size / duration limits? v0.2 sets no limit; recorded as a watch item, and a threshold will be added if users uploading 4K long GIFs cause memory bloat.
- Should custom theme import expose `accentOverrides` / custom `glyphs`? v0.2 does not expose them, reusing the default palette and the PetState glyph fallback.
- Does BindingsTab need new interactions once user themes are added? BindingsTab already renders from `themes.themes` and benefits automatically; if users want per-theme × per-tool configuration, that is left for v0.3.
- Should `manifest.json` validate `schemaVersion`? v0.2 only accepts `1`; unknown versions are skipped with a warn.
- Does the theme list need sorting (built-in first, users by createdAt)? v0.2 default order: built-in → user themes in ascending `createdAt` order.

---

## §10 Relationship to Existing Documents

- `architecture.md`: this panel introduces no new state machine or IPC protocol, it only consumes `Theme/`, `HookKit/`, `Core/HopetPaths`. No changes to architecture needed.
- `features.md`: "appearance preference" and "custom themes" are local capabilities of the preferences panel and do not enter the user-scenario narrative; they are not repeated in features.
- `hooks-and-priority.md`: the listener toggle does not change hook field semantics and does not affect that document.

If the panel grows into an independent subsystem in the future (with its own menus / command palette etc.), consider splitting this file into `panel-architecture.md` + `panel-themes.md`.

---

## §11 Pixel Style Visual Consistency

> **Core principle**: the Preferences panel shares one 8-bit pixel visual language with the desktop pet bubble and notch bar. The "stepped corners the user sees on the session bubble" and the "stepped corners the user sees on Preferences cards" must be pixel-identical in origin. This is the key to pulling the "management panel" back into Hopet's own context (instead of looking like System Settings).

### §11.1 Design principles

1. **Pixel pitch = 2pt**: all stepped geometry (corners, shadow offsets, highlight band height) aligns to 2pt as the minimum unit. Pixel feel below 2pt gets swallowed by anti-aliasing on Retina.
2. **Hard black stroke**: all edges are stroked in solid black (light mode `Color.black.opacity(0.85)`, same value in dark mode), at least 1.5pt wide. **Never** use the system default semi-transparent gray stroke.
3. **Block shadow**: the drop shadow is a hard-offset, zero-blur solid rectangle (not `.shadow(radius:)`). Card shells and buttons use the same block bottom edge; a pressed button moves down 2pt as a whole.
4. **Top highlight band**: the topmost 4px of the inner layer is an opaque white band (light mode 0.45 / dark mode 0.18), reinforcing the retro UI illusion of "light from above".
5. **Light and dark sets**: light uses a near-white cool base (RGB 0.97/0.97/0.99) + 10% accent tint; dark uses a near-black cool base (RGB 0.13/0.13/0.16) + 40% accent tint. Light and dark each keep 4:1+ text contrast.
6. **Fonts**: primarily the system monospaced font (`.system(_, design: .monospaced)`), weight bold / semibold; titles and button text must be monospaced. Long explanatory text may use the default SF Pro. **No third-party bitmap fonts**: the `Package.swift` dependency allowlist stays empty (AGENTS.md §3).
7. **Anti-aliasing**: all decorative images (theme preview first frame, state-color dots etc.) render with interpolation disabled (`.interpolation(.none)`, `.antialiased(false)`) to keep hard pixel edges.
8. **Transitions**: interaction transitions use very short linear animations like `.linear(duration: 0.05)`, avoiding the "modern feel" of easing.

### §11.2 Visual asset inventory

#### §11.2.1 Existing components (promoted)

Currently defined as `private` inside `Sources/Hopet/Pet/SessionBubbleView.swift`; this change promotes them to `Sources/Hopet/Theme/PixelChrome.swift` with visibility changed to `internal`, i.e. usable by any view in the module:

| Component | Type | Location before promotion | Location after promotion |
|---|---|---|---|
| `PixelChrome` | `ViewModifier` | `SessionBubbleView.swift:609` | `Theme/PixelChrome.swift` |
| `PixelRoundedRectangle` | `Shape` | `SessionBubbleView.swift:667` | `Theme/PixelChrome.swift` |
| `PixelButtonStyle` | `ButtonStyle` | `SessionBubbleView.swift:718` | `Theme/PixelChrome.swift` |

Hard constraints for the promotion:

- **Pixel-level zero regression**: after `SessionBubbleView` switches to the promoted components, the pet bubble must look pixel-identical (screenshot diff passes). This is the acceptance bar for phase A'.
- **No change to the public API shape**: the `PixelChrome(cornerRadius:accent:strokeWidth:strokeColor:)` call shape stays the same; only the access level and file location change.
- **Keep existing comments**: the visual-language header comments of `PixelChrome` / `PixelRoundedRectangle` are moved whole, not rewritten.

#### §11.2.2 New components (panel-only)

| Component | Type | Purpose |
|---|---|---|
| `PixelGridBackground` | `View` | Preferences root background: light blue base, pink band at the bottom, 24pt white grid lines, close to the window paper background in the reference image. |
| `PixelCard` | `View` | Convenience shell around `PixelChrome`: card background + default padding (12pt), optionally with a lightweight section caption. All tab content is wrapped in it. |
| `PixelToggle` | `View` | Pixel square switch replacing SwiftUI `Toggle`. Two-state visuals: off = gray hollow square + black stroke; on = accent-tinted solid square + black stroke. Used by the `Hooks` / `Behavior` / `Notifs` tabs. |
| `PixelSegmentedControl<Value: Hashable>` | `View` | Pixel segmented control replacing SwiftUI `Picker(.segmented)`. Used by AppearanceTab and BehaviorTab (preferred terminal / log level). Each segment is a `PixelButtonStyle.secondary`; the selected segment switches to the `prominent` style. |
| `PixelTabBar` + `PixelTabButtonStyle` | `View` + `ButtonStyle` | Custom-drawn top tab bar replacing the system segmented control of SwiftUI `TabView`. All tabs in a row; the selected state switches to prominent. `PixelTabButtonStyle` is a compact variant of `PixelButtonStyle` (padding 10/5, 11pt font), so 8 tabs fit in a row at the 760pt minimum width without crowding. |
| `PixelDropSlot` | `View` | File drag / choose slot replacing the default dashed box. Empty slot = stepped dashed border + centered monospaced text; filled = first-frame thumbnail + file name + state-color dot. The import sheet (§5.3) uses 8 of them. |
| `PixelScrollThumb` | `View` | Pixel scroll bar thumb. Already implemented for the bubble list in the `feat(pet): scroll bubble list with pixel scroll thumb` commit; this change also promotes it to `Theme/PixelChrome.swift` for reuse in long Preferences lists (ThemesTab with many themes). |

> Naming convention: all components use the `Pixel` prefix; low-level shapes / palette go in `Sources/Hopet/Theme/PixelChrome.swift`, composite controls go in `Sources/Hopet/Theme/PixelControls.swift`.

#### §11.2.3 Components that are not pixelated

To avoid breaking system-level behavior such as keyboard / VoiceOver / double-click editing, the following components **keep the system look**:

- Window red/yellow/green buttons: keep the system look. Only the titlebar is made transparent (`titlebarAppearsTransparent = true`, `titleVisibility = .hidden`), letting the pixel background extend from top to bottom with the buttons floating over the pixel base.
- `NSAlert` confirmation (delete theme): keep the system dialog, not custom-drawn.
- File selection `NSOpenPanel`: system dialog.
- Context menus / right-click menus / `Picker(.menu)` dropdown popovers: popup content keeps the system look (`BindingsTab` uses `Picker(.menu)` to choose the global theme, with the trigger embedded in a `PixelCard`).

> **Historical decision revision**: an early version (§11.2.3 v0) also listed the native macOS `TabView` top segmented control as "not pixelated". After implementation, user feedback was that the system segments "broke the spell" on the pixel background, so `TabView` was replaced with the custom-drawn `PixelTabBar` (§11.2.2), keeping only truly "non-pixelatable" OS chrome such as the window red/yellow/green buttons.

This boundary is written into the §11.7 checklist to avoid confusion during implementation.

### §11.3 Color tokens

The promoted `Theme/PixelChrome.swift` exposes the following tokens (`internal` static), referenced uniformly by all panel controls:

```swift
enum PixelPalette {
    // Pixel primary colors matching the reference image: blue stroke + pink / yellow / cyan / green accents.
    static let chromeBlue = Color(red: 0.04, green: 0.42, blue: 0.86)
    static let candyPink = Color(red: 0.98, green: 0.50, blue: 0.78)
    static let lemon = Color(red: 0.99, green: 0.93, blue: 0.38)
    static let mint = Color(red: 0.66, green: 0.92, blue: 0.48)
    static let sky = Color(red: 0.56, green: 0.92, blue: 0.98)
    static let cream = Color(red: 1.00, green: 1.00, blue: 0.94)

    // Base color (baseFill)
    static func base(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.13, green: 0.13, blue: 0.16)
            : Color(red: 0.97, green: 0.97, blue: 0.99)
    }

    // Preferences panel light blue / pink pixel grid background
    static func panelBase(_ scheme: ColorScheme) -> Color { ... }
    static func panelLowerBand(_ scheme: ColorScheme) -> Color { ... }
    static func gridLine(_ scheme: ColorScheme) -> Color { ... }
    static func ink(_ scheme: ColorScheme) -> Color { ... }
    static func mutedInk(_ scheme: ColorScheme) -> Color { ... }

    // Accent tint ratio
    static func accentTint(_ scheme: ColorScheme) -> Double {
        scheme == .dark ? 0.40 : 0.10
    }

    // Top highlight band opacity
    static func topHighlight(_ scheme: ColorScheme) -> Double {
        scheme == .dark ? 0.18 : 0.45
    }

    // Stroke color (light / dark share the same hard black)
    static let stroke = Color.black.opacity(0.85)

    // Block shadow color
    static let shadow = Color.black.opacity(0.22)

    // Pixel pitch
    static let pixel: CGFloat = 2
}
```

`base` / `accentTint` / `topHighlight` / `stroke` / `shadow` are still taken from the current `PixelChrome` implementation, guaranteeing zero regression for the pet bubble after promotion. `chromeBlue` / `candyPink` / `lemon` / `mint` / `sky` / `cream` are exclusive to the Preferences panel, matching the reference image's retro pink-and-blue window language, and do not enter the IPC / theme package data model.

Implementation path for appearance switching (§6.4): `@Environment(\.colorScheme)` changes → `PixelPalette.base(scheme)` / `panelBase(scheme)` etc. return different values → all views using the components redraw automatically. No central broadcast needed.

### §11.4 Font and typography rules

| Use | Font | Notes |
|---|---|---|
| Title (H1 inside a tab, e.g. "Installed Themes") | `.system(size: 14, weight: .bold, design: .monospaced)` | Uses `PixelPalette.ink(scheme)`; white in dark mode |
| Card subtitle (theme name) | `.system(size: 13, weight: .semibold, design: .monospaced)` | Matches the bubble leader main title |
| Metadata (id / version / description) | `.system(size: 11, design: .monospaced)`, `foregroundStyle(.secondary)` | Same as current `ThemesTab.swift` |
| Long explanatory text (Hooks Doctor output / errors / hints) | `.system(size: 11, design: .monospaced)` | Monospaced display of paths / error stacks |
| Button text | Built into `PixelButtonStyle`: `.system(size: 12, weight: .bold, design: .monospaced)` | Non-prominent uses `PixelPalette.ink(scheme)`, white in dark mode; reuses the permission bubble button style |
| Picker / Toggle labels | `.system(size: 12, weight: .semibold, design: .monospaced)` | |

**Forbidden**:

- Do not use SwiftUI semantic fonts such as `.title` / `.headline` / `.body` (they jump to SF Pro).
- Do not use italic / decorative weights.
- Do not introduce third-party bitmap fonts (dependency allowlist constraint).

Line spacing: SwiftUI default + 1pt (`lineSpacing(1)`); paragraph spacing uses integer multiples of the 12pt pixel grid.

### §11.5 In-tab layout rules

Each tab's root `body` uses a shared shell, so no tab decides padding on a whim:

```swift
PreferencesPaneScaffold(title: "Installed Themes") {
    // tab content
}
```

Responsibilities of `PreferencesPaneScaffold` (new in `Sources/Hopet/Panel/PreferencesPaneScaffold.swift`):

- 14pt monospaced bold title at the top.
- 12pt padding around the content area, full width.
- Long content is automatically wrapped in `ScrollView` + `PixelScrollThumb`.
- The root window base is drawn by `PixelGridBackground` as a light blue / pink grid; the Scaffold itself stays transparent so the area outside the cards doesn't revert to a System Settings look.

Every card / list item inside a tab is wrapped in `PixelCard`. The `PixelCard` title is only a lightweight section caption (small color block + monospaced text); do not give child cards fake window title bars, close buttons or three control dots. The reference image is only borrowed for its pink-and-blue pixel texture, not to replicate window chrome. Preferences no longer renders a fixed "HOPET PREFS" header at the top; the only fixed first-level navigation inside the window is `PixelTabBar`. Bare `RoundedRectangle.fill(Color.gray.opacity(0.05))`, as in existing code, is forbidden.

### §11.6 Per-tab pixel mapping

Every tab starts with `PreferencesPaneScaffold("<Title>") { ... }`; the content area is always composed of several `PixelCard`s, buttons are always `PixelButtonStyle`, switches always `PixelToggle`, segmented controls always `PixelSegmentedControl`, and fonts always monospaced (per the §11.4 table).

| Tab | Main components | Notes |
|---|---|---|
| OverviewTab | Top `PixelPetCard` (global pet: state glyph + active session count + Locate button) + `PixelDisplayCard` (`Show notch bar` / `Show pet`) + a session list wrapped in a `PixelCard` below | `Show notch bar` writes `UserDefaults notch.enabled`; `Show pet` writes `UserDefaults pet.visible`; each session list row: state-color dot + tool name + title + badgeLabel + elapsed time + `×` delete button (`PixelButtonStyle.gray`) |
| ThemesTab | `PixelButtonStyle.prominent` "Import Theme…" + `PixelCard` ×N (one per theme: 56×56 preview first frame + name + description + Apply / Delete buttons) | The theme preview first frame is rendered with `FrameAnimationView` overlaid with a `PixelChrome` border, anti-aliasing off; user themes show a `[user]` badge |
| AppearanceTab | `PixelCard` wrapping a three-way `PixelSegmentedControl` | Option text "Light / Dark / System"; a monospaced 11pt line below explains what is currently in effect |
| BindingsTab | A single `PixelCard`: global theme `Picker(.menu)` | The picker popover keeps the system look (§11.2.3); the pet is globally unique, with no per-tool binding |
| HooksTab | `PixelCard`s rendered by looping over `AITool.recognized` (one per tool: tool name + Listening on/off + `PixelToggle`, a soft-mute switch); a bottom `PixelCard` wraps the Doctor "Run" button + a monospaced ScrollView | Hooks are written to disk unconditionally at launch; when the toggle is off, EventRouter silently drops events, and SceneRouter immediately sweeps that tool's bubbles with no pending decision (sessions holding a permission/askUser are kept until the next decision is settled, then cleared) |
| BehaviorTab | 4 `PixelCard`s (General / Notch / Terminal / Diagnostics): the first two all `PixelToggle`, the last two `PixelSegmentedControl` | Notch section: `Show notch bar` is the master switch for the notch bar, `Show top bar on non-notch displays` only controls the fallback top bar on screens without a physical notch; `preferredTerminal` has 2 options, `logLevel` has 4 |
| NotificationsTab | 2 `PixelCard`s (Banners all `PixelToggle` / Sound placeholder note) | |
| AboutTab | Centered `PixelCard`: project title + version + one-line description + feedback Link | |
| Import sheet | Top `PixelCard` (theme name TextField) + a grid of 8 `PixelDropSlot`s (2 columns × 4 rows) + Cancel / Import buttons at the bottom | Missing-frame hint uses red (equivalent to `PetState.errorInterrupted.accentColor`) monospaced 11pt text |

### §11.7 Pixelation checklist (shared by implementation and review)

Before committing, tick off each modified / new view:

- [ ] Apart from `PixelButtonStyle` / `PixelTabButtonStyle`, which use `RoundedRectangle` to preserve the permission bubble button look, all other rounded rectangles use `PixelRoundedRectangle` or `PixelChrome`.
- [ ] All buttons use `.buttonStyle(PixelButtonStyle(...))`; **no** default / `.borderedProminent` / `.bordered`.
- [ ] All borders are hard black (`PixelPalette.stroke`); **no** strokes with `.opacity(< 0.85)`.
- [ ] All shadows are blocks (`offset` + `fill`); **no** `.shadow(radius:)`.
- [ ] All text uses monospaced (per the §11.4 table); **no** semantic fonts like `.headline` / `.title`.
- [ ] All images use `.interpolation(.none).antialiased(false)`.
- [ ] Both light and dark modes have been switched and verified locally (§8 step 2 + step 10).
- [ ] Non-pixelated components (§11.2.3) keep the system look and are not wrongly wrapped in `PixelChrome`.

**Review gate**: PRs that fail this checklist are not merged; visual differences are attributed via commit screenshot comparison.

### §11.8 Risks and rollback

- **Risk 1**: the pet bubble shows a pixel-level regression after promoting `PixelChrome`.
  - Mitigation: phase A' is committed separately in its own PR, with bubble screenshots before and after (idle / askUser / permissionPrompt states); merged only when the diff passes.
- **Risk 2**: custom components (such as `PixelToggle`) degrade in keyboard accessibility / VoiceOver behavior.
  - Mitigation: all custom-drawn switches explicitly set toggle accessibility traits / value and keep the button click area; do not just draw static graphics.
- **Risk 3**: insufficient text contrast in dark mode.
  - Mitigation: when accepting each new component, use macOS Accessibility → Color Filters → Increase Contrast / Invert and check visually that nothing is muddy.
- **Rollback**: §11 is the visual spec of the panel as an independent subsystem, with no coupling to data / the hook protocol. If the style needs to be reverted wholesale, only revert the `Theme/PixelChrome.swift` promotion + switch the panel tabs back to the original SwiftUI default controls. The Theme / Hook / Config data layers are unaffected.

---

## §12 Open Style Questions Unrelated to §11 (v0.3+)

- Should `TabView` be replaced with custom-drawn pixel segments? v0.2 does not replace it (§11.2.3); if the panel's tab count stabilizes below 6 in the future, full pixelation can be considered.
- Should "theme packages ship their own chrome colors", letting user themes override `PixelPalette` in addition to replacing the seal animations? A v0.3 topic, requiring a manifest schema upgrade.
- Should the status bar `🦭` emoji be replaced with a pixel icon? A v0.3 topic, depending on `NSImage` template color support for hard-edged pixel rendering.
