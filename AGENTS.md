# Hopet · Agent Collaboration Guidelines

This file is the single authoritative guideline for AI coding agents (Claude Code, etc.) working in the Hopet repository. `CLAUDE.md` references this file via `@AGENTS.md`; rule changes are made only in this file.

## 0. Project

A macOS desktop AI pet that maps the session lifecycle of Claude Code onto desktop states. Swift 5.10 / macOS 14+ / SwiftPM. Two executable targets: `Hopet` (the app) and `hopet-emit` (the hook delivery CLI).

## 1. Documentation

- The source of truth for architecture, the state machine, priorities and the hook protocol is `DevDocs/`. Comments reference it at section level, e.g. `See architecture.md §7.1`.
- Comments explain intent and constraints; they do not restate the code.
- The README describes only implemented capabilities. Unimplemented items must be clearly marked.
- The repository language is English: code comments, documentation, UI strings, CLI help and commit messages are all written in English.

## 2. Swift Code Style

### 2.1 Module Organization

Sources live in `Sources/Hopet/`, organized into directories by responsibility:


| Directory  | Responsibility                                                                      |
| ---------- | ----------------------------------------------------------------------------------- |
| `App/`     | NSApplication entry point, AppDelegate, menu bar, SceneRouter                       |
| `Core/`    | State machine, aggregator, session registry, logging, paths, timers (pure logic, unit-testable) |
| `Models/`  | Value types, enums, Codable data structures                                         |
| `IPC/`     | Unix Domain Socket, length-prefixed frames, synchronous hook channel                |
| `HookKit/` | Merge-install and uninstall of Claude hook settings                                 |
| `Pet/`     | Desktop pet NSPanel, bubble layout and rendering, permission / AskUser interaction  |
| `Notch/`   | Collapsed / expanded notch bar and fallback top bar                                 |
| `Panel/`   | Preferences panel tab skeleton                                                      |
| `Theme/`   | Theme packages, color tokens                                                        |


New files belong in the most fitting existing directory; do not introduce new layers. `Sources/hopet-emit/` is an independent CLI target and must not depend back on main app symbols.

### 2.2 Naming and Visibility

- Public types and APIs explicitly declare `public`; module-internal code defaults to `internal` and omits the keyword.
- Prefer a caseless `enum` as the namespace for collections of utilities and algorithms, see `HopetLog`, `SessionStateMachine`, `HopetPaths`. Do not use empty `struct`s or global functions.
- Annotate UI-facing aggregators and controllers with `@MainActor`, see `PetAggregator`.
- Cross-module event streams use Combine `PassthroughSubject` / `CurrentValueSubject`. `ObservableObject` stores consumed by SwiftUI expose state through `@Published`, see `SessionRegistry`.

### 2.3 Implementation Trade-offs

- Do not implement features that cannot be completed; prefer removing them.
- Do not introduce abstractions for hypothetical future needs. Three similar code blocks are better than a premature protocol.
- Error handling happens only at system boundaries (user input, socket decoding, external settings files). Inside a module, trust the caller and do not write defensive `guard`s.
- In the app target, all logging goes through `HopetLog`: `HopetLog.trace(_:_:)` for terminal event-stream tracing, `.info / .warn / .error` for structured logging, and no `print`. `hopet-emit` writes its hook reply to stdout.

### 2.4 IPC and Hook Protocol

- Cross-process messages always use length-prefixed JSON frames, with encoding and decoding centralized in `IPC/`. Business code must not assemble bytes itself.
- A new hook field requires updating the hook table in `DevDocs/hooks-and-priority.md` §1 and the `allowedKeys` allow-list in `hopet-emit`. Code and docs go in the same PR.
- Synchronous replies for Permission Allow/Deny and AskUserQuestion are a protocol-level commitment. Changes to these two paths must preserve compatibility across terminal hosts.

## 3. Testing and Building

- Build: `swift build`. Run the app: `swift run Hopet`. Run the CLI: `swift run hopet-emit --help`.
- `swift build` must pass before committing; CI runs `swift build` and `swift test`. Pure-logic changes under `Core/` should add unit tests in `test/`; the state machine, aggregator and frame decoding are high-priority test targets.
- Do not introduce external dependencies. `dependencies: []` in `Package.swift` is an intentional constraint. A new dependency must be justified in the PR description and approved by a human.

## 4. Commit Conventions

This repository follows [Conventional Commits 1.0](https://www.conventionalcommits.org/). The subject is written in English, in the imperative mood, starting with a lowercase letter and without a trailing period.

### 4.1 Format

```
<type>(<scope>): <subject>

<body>

<footer>
```

- The subject line (including `type(scope):`) must not exceed 72 characters.
- `(scope)` is optional; a `!` marks a breaking change, e.g. `feat(ipc)!: ...`.
- Leave a blank line between the subject line and the body; hard-wrap the body at 72 columns.
- One intent per commit. Mixed changes must be split.

### 4.2 type


| type       | Purpose                                         |
| ---------- | ----------------------------------------------- |
| `feat`     | New feature or capability                       |
| `fix`      | Bug fix                                         |
| `refactor` | Internal restructuring without external behavior change |
| `perf`     | Performance improvement                         |
| `docs`     | Documentation changes (README / DevDocs / comments) |
| `test`     | Only adding or fixing tests                     |
| `build`    | Build system, `Package.swift`, artifact paths   |
| `ci`       | CI configuration                                |
| `chore`    | Miscellaneous cleanup and configuration with no source impact |
| `revert`   | Revert a commit; the body names the reverted commit hash |


Do not invent types not listed in the table. Removing a feature uses `refactor` or a breaking `feat` with `!`, explained in the body.

### 4.3 scope

The scope aligns with a source directory or responsibility and is all lowercase. Allowed values:

`app` · `core` · `models` · `ipc` · `hookkit` · `pet` · `notch` · `panel` · `theme` · `emit` · `docs` · `build` · `test`

Changes spanning multiple scopes leave the scope empty; `(*)` or `(all)` must not be used.

### 4.4 subject

- Imperative mood: `add` / `fix` / `remove` / `rename`; do not use past or progressive tense.
- Lowercase first letter, no trailing period.
- Describe what changed; do not restate the diff and do not include PR numbers (PR numbers go in the footer).
- Exceeding 72 characters indicates an unfocused subject; split the commit first.

### 4.5 body

- Explain the motivation and trade-offs of the change, not implementation details.
- When `DevDocs/` decisions are involved, cite the section, e.g. `See DevDocs/architecture.md §7.1`.
- Commits that remove a capability must explain why in the body.

### 4.6 footer

- Breaking change: `BREAKING CHANGE: <description>`, together with `!` in the subject line.
- Linked issues: `Closes #123` or `Refs #45`.
- Revert: `Reverts: <commit-sha>`.
- Do not append AI attributions such as `Co-Authored-By: Claude ...` or `Generated with ...`.

### 4.7 Examples

Recommended:

```
feat(pet): highlight the bubble of the session driving the pet

With several sessions open, users could not tell which one the pet's
state came from. The leader bubble now gets a bold stroke in the
current pet state color.

See DevDocs/features.md §3.5.3.
```

```
fix(ipc): drop frames whose declared length exceeds the 1 MiB cap

A malformed length prefix could otherwise allocate unbounded memory
before the JSON decoder rejected the payload.

Closes #42
```

```
refactor(core)!: rename SessionStateMachine.transition to nextState

BREAKING CHANGE: callers using `transition(from:event:)` must migrate
to `nextState(from:event:)`. The new name reflects the pure-function
semantics described in DevDocs/architecture.md §7.1.
```

Not accepted:

```
update bubble                      # does not describe the change
Fixed a bug.                       # uppercase, period, past tense, no information
feat: Blase ein bisschen repariert # non-English subject
chore: misc fixes + refactor pet   # multiple intents mixed
WIP                                # WIP commits are not accepted
```

### 4.8 Prohibited

- Do not `git commit --amend` commits that have already been pushed.
- Do not skip hooks with `--no-verify`; if pre-commit fails, fix the root cause first.
- Do not commit `.build/`, `~/.hopet/` artifacts, or absolute local machine paths.
- Do not run `git push` / `git config` / `git reset --hard` automatically; these require explicit human confirmation.
- Do not add AI attributions or tool trailers to commit messages.


## 5. AI Agent Collaboration Rules

- Read the relevant `DevDocs/` sections before changing code. The semantics of the state machine, aggregator and hook protocol live in the docs; changing them by intuition may break cross-session invariants.
- Do not create new `*.md` files unless a human explicitly asks for it; new content is merged into existing `DevDocs/` documents. The exception is `DevDocs/GLOSSARY.md` and `DevDocs/adr/`, created lazily per `DevDocs/agents/domain.md`.
- UI changes must be verified locally: start the process with `swift run Hopet` and trigger the corresponding hook path; confirm the behavior before marking the work complete. A passing `swift build` does not count as verification.
- High-risk operations require explicit human confirmation: deleting files, renaming directories, changing the `Package.swift` topology, changing hook protocol fields.

### 5.1 PetState Animation Assets

Slicing sprite sheets and generating GIF previews **must** go through `scripts/build-pet-animation.py`; do not reinvent the wheel with ad-hoc inline Python / shell scripts. The script handles: a fixed 7×N grid, 320×240 cell slicing, automatic clearing of old frames, transparent-background GIFs (magenta sentinel + shared palette), and an alignment validation report.

To add / replace the animation assets of a `PetState`:

1. Place the source image at `DevDocs/assets/seal-<state>-spritesheet.png`. Requirements:
   - Transparent-background PNG; white backgrounds are forbidden (the script handles the GIF 1-bit alpha fallback)
   - A regular, evenly spaced grid of 7 columns × N rows (N ∈ {3, 4}), each frame exactly 320 × 240
   - Full image 2240 × 720 (21 frames) or 2240 × 960 (28 frames)
   - The seal body shares a common baseline across all frames, with horizontal center cx deviation ≤ 8 pixels (the script validates and warns)
2. Run `scripts/build-pet-animation.py <state>` (use a kebab-case slug, e.g. `ask-user`, `tool-use`, `permission-prompt`)
3. Map the `PetState` to its directory in the `suffix` dictionary of `hopiAnimations()` in `Sources/Hopet/Theme/DefaultTheme.swift`:
   ```swift
   .askUser: "seal-ask-user",
   ```
4. Once `swift build` passes, verify locally per item 3 of §5 that the animation plays in the corresponding state.

If the source image is irregular (dimensions not evenly divisible, white background, row drift), do not add fallback logic to the script to patch a single image; go back to the design tool, clean it up, and feed it in again. The script is the agreed entry point, not an image repair tool.

Source images with a `-vN` suffix (`-v2`, `-v3`, ...) are drafts. The script does not read them by default and agents should not pick them on their own; only when a human explicitly names a version, pass it as the second argument for a one-off run: `scripts/build-pet-animation.py <state> DevDocs/assets/seal-<state>-spritesheet-v3.png`.

Some sprites fill the entire frame (typically `seal-responding`, where the seal plus laptop nearly touch the edges), so they look larger than other states when rendered with SwiftUI `scaledToFit`. In that case, use `--scale` to shrink the content proportionally to match the other states visually, keeping the 320×240 frame unchanged with transparent padding: `scripts/build-pet-animation.py responding --scale 0.82`. Scaling is done at the asset layer; the rendering layer does not need to scale again.

## 6. Relationship to `CLAUDE.md`

`CLAUDE.md` references this file via `@AGENTS.md`. Rule changes are made only in this file; nothing may be appended to `CLAUDE.md`.

## Agent skills

### Issue tracker

Issues live in GitHub Issues on `acc-aqt/Hopet`, managed via the `gh` CLI. See `DevDocs/agents/issue-tracker.md`.

### Triage labels

Default five-role vocabulary: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`. See `DevDocs/agents/triage-labels.md`.

### Domain docs

Single-context, rooted in `DevDocs/`. See `DevDocs/agents/domain.md`.
