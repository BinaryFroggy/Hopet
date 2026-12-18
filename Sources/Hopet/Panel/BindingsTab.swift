import SwiftUI

/// Theme selection: a single global theme. All AI tools share the same pet and the same animations.
/// Dropdown for the global theme; the Picker popup keeps the system look (see the non-pixelated widget list in preferences.md §11.2.3).
/// See preferences.md §11.6.
struct BindingsTab: View {
    @ObservedObject var themes: ThemeStore

    var body: some View {
        PreferencesPaneScaffold("Bindings") {
            PixelCard("GLOBAL THEME", titleTint: PixelPalette.sky) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Hopet now has a single global pet; all AI tools share this theme.")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $themes.activeThemeId) {
                        ForEach(themes.themes, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .font(.system(size: 12, design: .monospaced))
                }
            }
        }
    }
}
