import Combine
import Foundation

/// In-memory catalog of installed themes.
/// - Built-in: `DefaultTheme.hopi`.
/// - User themes: `~/.hopet/themes/<id>/manifest.json`, scanned and loaded by `reload()` (see preferences.md §5).
/// `activeThemeId` is kept in two-way sync with `ConfigStore.current.activeThemeId`.
@MainActor
public final class ThemeStore: ObservableObject {
    @Published public private(set) var themes: [ThemePackage] = [DefaultTheme.hopi]
    @Published public var activeThemeId: String {
        didSet { configStore.update { $0.activeThemeId = activeThemeId } }
    }

    private let configStore: ConfigStore
    private var cancellables: Set<AnyCancellable> = []

    public init(configStore: ConfigStore) {
        self.configStore = configStore
        self.activeThemeId = configStore.current.activeThemeId

        // Sync back to @Published when config changes externally (e.g. rolling back to default after a failed reload write).
        configStore.$current
            .map(\.activeThemeId)
            .removeDuplicates()
            .sink { [weak self] id in
                guard let self, self.activeThemeId != id else { return }
                self.activeThemeId = id
            }
            .store(in: &cancellables)
    }

    public func theme(_ id: String) -> ThemePackage {
        themes.first { $0.id == id } ?? DefaultTheme.hopi
    }

    public var activeTheme: ThemePackage { theme(activeThemeId) }

    /// Rescans `~/.hopet/themes/`: built-in themes + successfully parsed user themes.
    /// In this phase (A) only built-in themes are listed; user theme scanning lands in phase D (preferences.md §5.3).
    /// Also: if the current `activeThemeId` points to a theme that no longer exists, fall back to `hopi.default`.
    public func reload() {
        let userThemes = UserThemeStore.scan()
        themes = [DefaultTheme.hopi] + userThemes
        if !themes.contains(where: { $0.id == activeThemeId }) {
            activeThemeId = DefaultTheme.hopi.id
        }
    }
}
