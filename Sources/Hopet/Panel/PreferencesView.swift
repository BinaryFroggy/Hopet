import SwiftUI

/// Root view of the Preferences window. A custom PixelTabBar + content area, all drawn on a `PixelGridBackground`,
/// matching the desktop pet bubbles and notch bar. `PreferencesWindowController` makes the titlebar transparent
/// so the pixel background spans top to bottom (the traffic-light buttons keep their system look on top of it).
/// See preferences.md §11.5.
public struct PreferencesView: View {
    @ObservedObject var registry: SessionRegistry
    @ObservedObject var themes: ThemeStore
    @ObservedObject var configStore: ConfigStore
    @State private var activeTab: PreferencesTab = .overview
    let hookInstaller: HookInstaller
    let petWindowController: PetWindowController

    public init(
        registry: SessionRegistry,
        themes: ThemeStore,
        hookInstaller: HookInstaller,
        configStore: ConfigStore,
        petWindowController: PetWindowController
    ) {
        self.registry = registry
        self.themes = themes
        self.configStore = configStore
        self.hookInstaller = hookInstaller
        self.petWindowController = petWindowController
    }

    public var body: some View {
        ZStack {
            PixelGridBackground()
            VStack(spacing: 10) {
                // Top padding so the system traffic-light buttons float over the pixel background.
                Color.clear.frame(height: 24)
                PixelTabBar(selection: $activeTab)
                    .padding(.horizontal, 12)
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.bottom, 12)
        }
        .frame(minWidth: 760, minHeight: 520)
    }

    @ViewBuilder
    private var content: some View {
        switch activeTab {
        case .overview:
            OverviewTab(registry: registry, controller: petWindowController)
        case .themes:
            ThemesTab(themes: themes)
        case .appearance:
            AppearanceTab(configStore: configStore)
        case .bindings:
            BindingsTab(themes: themes)
        case .hooks:
            HooksTab(installer: hookInstaller, configStore: configStore)
        case .behavior:
            BehaviorTab()
        case .notifications:
            NotificationsTab()
        case .about:
            AboutTab()
        }
    }
}

/// Tab identifier. Order matches the `PixelTabBar` rendering order. See preferences.md §2.
enum PreferencesTab: String, CaseIterable, Hashable {
    case overview, themes, appearance, bindings, hooks, behavior, notifications, about

    var label: String {
        switch self {
        case .overview:      return "Overview"
        case .themes:        return "Themes"
        case .appearance:    return "Appearance"
        case .bindings:      return "Bindings"
        case .hooks:         return "Hooks"
        case .behavior:      return "Behavior"
        case .notifications: return "Notifs"
        case .about:         return "About"
        }
    }
}

/// Custom pixel segmented tab bar: replaces the system TabView segments, matching the bubble buttons.
/// Each tab is a `PixelButtonStyle(compact: true)`; the selected one switches to prominent + candyPink.
/// See preferences.md §11.2.2.
struct PixelTabBar: View {
    @Binding var selection: PreferencesTab

    var body: some View {
        HStack(spacing: 4) {
            ForEach(PreferencesTab.allCases, id: \.self) { tab in
                let active = selection == tab
                Button(tab.label) {
                    selection = tab
                }
                .buttonStyle(PixelButtonStyle(
                    tint: active ? PixelPalette.candyPink : PixelPalette.sky,
                    prominent: active,
                    compact: true
                ))
            }
        }
        .padding(6)
        .pixelChrome(
            cornerRadius: 6,
            accent: PixelPalette.lemon,
            strokeWidth: 1.5,
            strokeColor: PixelPalette.chromeBlue
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
