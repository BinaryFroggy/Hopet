import AppKit
import Combine

/// Coordinates all in-app subsystems: socket server, timers, pet window, notch bar, panel.
@MainActor
public final class SceneRouter {
    public let registry: SessionRegistry
    public let themes: ThemeStore
    public let inputCoordinator: InputCoordinator
    public let hookInstaller: HookInstaller
    public let configStore: ConfigStore

    private let aggregator: PetAggregator
    private let thinkingTimer: ThinkingTimer
    private let decayTimer: CompletedDecayTimer
    private let permissionPrompter: PermissionPrompter
    private let codexVscodeWatcher: CodexVscodeSessionWatcher
    private var router: EventRouter
    private var server: SocketServer?
    private var configCancellables: Set<AnyCancellable> = []

    public let petWindowController: PetWindowController
    public let notchController: NotchWindowController
    public let preferencesController: PreferencesWindowController

    public init() {
        let registry = SessionRegistry()
        let configStore = ConfigStore()
        let themes = ThemeStore(configStore: configStore)
        let prompter = PermissionPrompter(registry: registry)
        let coordinator = InputCoordinator(registry: registry, permissionPrompter: prompter)
        let installer = HookInstaller()
        self.registry = registry
        self.configStore = configStore
        self.themes = themes
        self.inputCoordinator = coordinator
        self.hookInstaller = installer

        self.aggregator = PetAggregator(registry: registry)
        self.thinkingTimer = ThinkingTimer(registry: registry)
        self.decayTimer = CompletedDecayTimer(registry: registry)
        self.permissionPrompter = prompter
        let eventRouter = EventRouter(
            registry: registry,
            permissionPrompter: prompter,
            isToolListening: { [weak configStore] tool in
                configStore?.current.listeners[tool] ?? true
            }
        )
        self.router = eventRouter
        self.codexVscodeWatcher = CodexVscodeSessionWatcher(router: eventRouter)

        self.petWindowController = PetWindowController(
            registry: registry,
            themes: themes,
            inputCoordinator: coordinator
        )
        self.notchController = NotchWindowController(
            registry: registry,
            inputCoordinator: coordinator,
            onUserRequestedClose: {
                // User clicked the close button at the top right of the Dynamic Island: write the persisted setting so the BehaviorTab
                // switch and the next launch both reflect OFF. The NotificationCenter sink below
                // receives didChangeNotification and calls hide() to actually close the window.
                UserDefaults.standard.set(false, forKey: "notch.enabled")
            }
        )
        self.preferencesController = PreferencesWindowController(
            registry: registry,
            themes: themes,
            hookInstaller: installer,
            configStore: configStore,
            petWindowController: petWindowController
        )
    }

    public func boot() {
        do {
            try HopetPaths.ensureDirectories()
            try? hookInstaller.ensureEmitBinary()

            // First install: write the default config to establish a baseline (see preferences.md §6.1).
            if !FileManager.default.fileExists(atPath: HopetPaths.configFile.path) {
                configStore.current.save()
            }

            applyAppearance(configStore.current.appearance)
            ensureHooksInstalled()
            themes.reload()

            configStore.$current
                .map(\.appearance)
                .removeDuplicates()
                .sink { [weak self] in self?.applyAppearance($0) }
                .store(in: &configCancellables)

            // @Published emits during willSet - configStore.current seen by the sink is still the old value,
            // so we must use the new listeners from the closure parameter, or sweep would still see on after toggling off.
            configStore.$current
                .map(\.listeners)
                .removeDuplicates()
                .sink { [weak self] listeners in self?.enforceListenerMute(listeners: listeners) }
                .store(in: &configCancellables)

            // Sweep again when pending clears / state changes, so sessions held during toggle-off are removed
            // the moment they are released. .added never triggers a mute and .removed would recurse forever - skip both.
            registry.mutations
                .compactMap { mut -> Void? in
                    switch mut {
                    case .fieldsUpdated, .stateChanged: return ()
                    case .added, .removed: return nil
                    }
                }
                .sink { [weak self] _ in
                    guard let self else { return }
                    let listeners = self.configStore.current.listeners
                    // With both listeners on, nobody is muted; skip scanning activeSessions.
                    guard !listeners.claudeCode || !listeners.codex else { return }
                    self.enforceListenerMute(listeners: listeners)
                }
                .store(in: &configCancellables)

            let router = self.router
            let server = SocketServer { data, channel in
                Task { @MainActor in router.handleRaw(data, channel: channel) }
            }
            try server.start()
            self.server = server

            thinkingTimer.start()
            decayTimer.start()
            codexVscodeWatcher.start()
            wirePetVisibility()
            wireNotchVisibility()
            HopetLog.info("Hopet booted.")
            HopetLog.trace("booted ok.")
        } catch {
            HopetLog.error("boot failed: \(error)")
            HopetLog.trace("boot failed: \(error)")
        }
    }

    public func shutdown() {
        thinkingTimer.stop()
        decayTimer.stop()
        codexVscodeWatcher.stop()
        notchController.hide()
        server?.stop()
    }

    public func openPreferences() { preferencesController.show() }
    public func togglePet() {
        UserDefaults.standard.set(!petWindowController.isVisible, forKey: "pet.visible")
    }

    /// Maps the appearance preference to `NSApp.appearance`: light → .aqua / dark → .darkAqua / system → nil.
    /// See preferences.md §6.4.
    private func applyAppearance(_ appearance: HopetConfig.Appearance) {
        switch appearance {
        case .light:  NSApp.appearance = NSAppearance(named: .aqua)
        case .dark:   NSApp.appearance = NSAppearance(named: .darkAqua)
        case .system: NSApp.appearance = nil
        }
    }

    /// Ensures hooks for all recognized AI tools are installed at launch. Skips if already installed (avoids rewriting files and
    /// piling up backups on every launch). The listener toggle no longer affects this - it only mutes at the EventRouter entry.
    /// Actually uninstalling Hopet hooks goes through an explicit entry in the Hooks tab (planned for v0.3).
    private func ensureHooksInstalled() {
        for tool in AITool.recognized {
            installIfNeeded(tool)
        }
    }

    private func installIfNeeded(_ tool: AITool) {
        guard !hookInstaller.isInstalled(tool) else { return }
        do {
            try hookInstaller.install(tool)
            HopetLog.trace("\(tool.displayName) hooks installed at boot.")
        } catch {
            HopetLog.warn("\(tool.displayName) hook install failed: \(error)")
        }
    }

    /// Binds pet window visibility to UserDefaults `pet.visible`. The Overview switch and the menu bar
    /// "Toggle Pet Visibility" both write this key; the pet is shown by default and stays hidden on next launch once turned off.
    private func wirePetVisibility() {
        let initial = UserDefaults.standard.object(forKey: "pet.visible") as? Bool ?? true
        if initial { petWindowController.show() }

        NotificationCenter.default
            .publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.standard)
            .map { _ in UserDefaults.standard.object(forKey: "pet.visible") as? Bool ?? true }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] visible in
                visible ? self?.petWindowController.show() : self?.petWindowController.hide()
            }
            .store(in: &configCancellables)
    }

    /// Binds the Dynamic Island window visibility to UserDefaults `notch.enabled`. The switches on Overview / Behavior
    /// and the Dynamic Island close button all trigger show/hide by writing this same key - a single source of truth.
    /// `notch.fallbackBarEnabled` is observed too, so the fallback top-bar switch for notchless screens takes effect immediately.
    /// Read once at launch to decide initial visibility, then observe changes via didChangeNotification.
    private func wireNotchVisibility() {
        let initial = NotchVisibilityPreference.current()
        if initial.enabled { notchController.show() }

        NotificationCenter.default
            .publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.standard)
            .map { _ in NotchVisibilityPreference.current() }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] preference in
                guard let self else { return }
                if preference.enabled {
                    self.notchController.hide()
                    self.notchController.show()
                } else {
                    self.notchController.hide()
                }
            }
            .store(in: &configCancellables)
    }

    /// Compromise-mute sweep: scans the registry and removes sessions whose "tool listener is off and nothing is pending".
    /// Sessions with pending decisions stay; once the user resolves them, registry.mutations triggers this function again
    /// and clears them too. Idempotent. `listeners` must be passed by the caller - see the sink comment in boot().
    private func enforceListenerMute(listeners: HopetConfig.Listeners) {
        let victims = registry.activeSessions.filter { !listeners[$0.tool] && $0.pendingKind == nil }
        guard !victims.isEmpty else { return }
        for s in victims {
            HopetLog.trace("listener-mute",
                "remove sid=\(s.id.hopetShortId) tool=\(s.tool.rawValue) state=\(s.currentState.rawValue)")
            permissionPrompter.cancelPending(sessionId: s.id)
            registry.remove(s.id)
            router.purgeTranscriptMaps(for: s.id)
        }
    }
}

private struct NotchVisibilityPreference: Equatable {
    let enabled: Bool
    let fallbackBarEnabled: Bool

    static func current() -> NotchVisibilityPreference {
        NotchVisibilityPreference(
            enabled: UserDefaults.standard.object(forKey: "notch.enabled") as? Bool ?? true,
            fallbackBarEnabled: UserDefaults.standard.object(forKey: "notch.fallbackBarEnabled") as? Bool ?? false
        )
    }
}
