import SwiftUI

/// Behavior preferences: notch bar visibility. Both toggles write UserDefaults keys that SceneRouter observes.
/// See preferences.md §11.6.
struct BehaviorTab: View {
    @AppStorage("notch.enabled")            private var notchEnabled: Bool = true
    @AppStorage("notch.fallbackBarEnabled") private var notchFallback: Bool = false

    var body: some View {
        PreferencesPaneScaffold("Behavior") {
            PixelCard("NOTCH", titleTint: PixelPalette.candyPink) {
                VStack(alignment: .leading, spacing: 10) {
                    PixelToggleRow(label: "Show notch bar", isOn: $notchEnabled)
                    PixelToggleRow(label: "Show top bar on non-notch displays", isOn: $notchFallback)
                }
            }
        }
    }
}
