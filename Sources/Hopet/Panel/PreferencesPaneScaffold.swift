import SwiftUI

/// Shared shell for every Preferences tab: 14pt monospaced bold title + 12pt padding + automatic scrolling.
/// Centralizes font metrics, spacing and pixel background so each tab doesn't improvise its own.
/// See preferences.md §11.5.
struct PreferencesPaneScaffold<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String
    let content: () -> Content

    init(_ title: String, @ViewBuilder _ content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(title.uppercased())
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .foregroundStyle(PixelPalette.ink(colorScheme))
                    .padding(.horizontal, 4)
                content()
            }
            .padding(.horizontal, 12)
            .padding(.top, 2)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
