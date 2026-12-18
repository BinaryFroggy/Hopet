import SwiftUI

/// Color and geometry tokens for the pixel-art look. All panel controls and bubbles share the same values,
/// keeping everything from pet bubbles to Preferences cards pixel-identical. See preferences.md §11.3.
enum PixelPalette {
    /// Pixel pitch: stepped corners / shadow offsets are quantized to this.
    static let pixel: CGFloat = 2

    /// Stroke color: hard black (shared by light / dark, independent of theme).
    static let stroke = Color.black.opacity(0.85)

    /// Block shadow color.
    static let shadow = Color.black.opacity(0.22)

    /// Primary pixel colors matching the reference art: blue stroke + pink / yellow / cyan / green accents.
    static let chromeBlue = Color(red: 0.04, green: 0.42, blue: 0.86)
    static let candyPink = Color(red: 0.98, green: 0.50, blue: 0.78)
    static let lemon = Color(red: 0.99, green: 0.93, blue: 0.38)
    static let mint = Color(red: 0.66, green: 0.92, blue: 0.48)
    static let sky = Color(red: 0.56, green: 0.92, blue: 0.98)
    static let cream = Color(red: 1.00, green: 1.00, blue: 0.94)

    /// Card background: cool near-white in light, deep cool tone in dark.
    static func base(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.13, green: 0.13, blue: 0.16)
            : Color(red: 0.97, green: 0.97, blue: 0.99)
    }

    /// Panel background: light uses the reference art's pale blue grid; dark keeps a cool dark base with more readable blue.
    static func panelBase(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.08, green: 0.10, blue: 0.14)
            : Color(red: 0.84, green: 0.96, blue: 1.00)
    }

    static func panelLowerBand(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? candyPink.opacity(0.16) : candyPink.opacity(0.26)
    }

    static func gridLine(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.58)
    }

    static func ink(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.92) : chromeBlue
    }

    static func mutedInk(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.58) : Color.black.opacity(0.52)
    }

    /// Text color for secondary buttons: dark gray in light mode (avoids chromeBlue text making "everything brand-colored"),
    /// dark mode keeps ink's white text for readability. See preferences.md §11.4.
    static func buttonInk(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.92) : Color.black.opacity(0.78)
    }

    /// Tint ratio of the theme accent over the base color. Higher saturation in dark.
    static func accentTint(_ scheme: ColorScheme) -> Double {
        scheme == .dark ? 0.40 : 0.10
    }

    /// Opacity of the top highlight band. Dimmed in dark to avoid overexposure.
    static func topHighlight(_ scheme: ColorScheme) -> Double {
        scheme == .dark ? 0.18 : 0.45
    }
}

/// Pale blue / pink pixel grid background for Preferences. Draws only straight lines and rectangular bands, avoiding a modern gradient look.
/// See preferences.md §11.3.
struct PixelGridBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Canvas { context, size in
            context.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .color(PixelPalette.panelBase(colorScheme))
            )

            let lowerBand = CGRect(
                x: 0,
                y: size.height * 0.68,
                width: size.width,
                height: size.height * 0.32
            )
            context.fill(Path(lowerBand), with: .color(PixelPalette.panelLowerBand(colorScheme)))

            let cell: CGFloat = 24
            var grid = Path()
            var x: CGFloat = 0
            while x <= size.width {
                grid.move(to: CGPoint(x: x.rounded(.down) + 0.5, y: 0))
                grid.addLine(to: CGPoint(x: x.rounded(.down) + 0.5, y: size.height))
                x += cell
            }
            var y: CGFloat = 0
            while y <= size.height {
                grid.move(to: CGPoint(x: 0, y: y.rounded(.down) + 0.5))
                grid.addLine(to: CGPoint(x: size.width, y: y.rounded(.down) + 0.5))
                y += cell
            }
            context.stroke(grid, with: .color(PixelPalette.gridLine(colorScheme)), lineWidth: 1)
        }
        .ignoresSafeArea()
    }
}

/// 8-bit pixel shell: stepped pixel corners + body fill + top highlight + block shadow. All geometry aligns to the `pixelSize` grid,
/// giving visible 2pt stepped grain at the corners, matching the retro UI edges of the reference art and the baby seal sprite.
/// Stroke width / color are adjustable independently: the leader session prefers a slightly thicker black stroke (emphasis), other bubbles keep the base width.
///
/// Colors follow the system colorScheme:
/// - light: cool near-white base + 10% accent tint + white top highlight, paired with the system .primary black text.
/// - dark: deep cool base + 40% accent tint ("more saturated at night"), dimmed top highlight, paired with .primary white text
///   while keeping 4:1+ contrast (including the brightest askUser yellow).
///
/// See preferences.md §11.2.1.
struct PixelChrome: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let cornerRadius: CGFloat
    let accent: Color
    let strokeWidth: CGFloat
    let strokeColor: Color

    func body(content: Content) -> some View {
        let pixel = PixelPalette.pixel
        let strokeInset = strokeWidth
        let baseFill = PixelPalette.base(colorScheme)
        let accentTint = PixelPalette.accentTint(colorScheme)
        let topHighlight = PixelPalette.topHighlight(colorScheme)

        return content
            .padding(strokeInset + 1)  // Keep content off the inner light edge
            .background(
                GeometryReader { _ in
                    let cr = self.cornerRadius
                    let outer = PixelRoundedRectangle(cornerRadius: cr, pixelSize: pixel)
                    let inner = PixelRoundedRectangle(
                        cornerRadius: max(pixel, cr - strokeInset),
                        pixelSize: pixel
                    )
                    ZStack {
                        // 1. Block pixel shadow: hard offset, no blur, stepped pixel edges too.
                        outer
                            .fill(PixelPalette.shadow)
                            .offset(x: 0, y: pixel * 2)
                        // 2. Stroke base (the outer shape is filled with the stroke color; once the inner layer is filled, only a strokeInset-wide stroke remains).
                        outer.fill(strokeColor)
                        // 3. Inner layer: base body + accent tint (higher ratio at night) + top highlight band. padding(strokeInset) insets it.
                        ZStack {
                            inner.fill(baseFill)
                            inner.fill(accent.opacity(accentTint))
                            // 4px pixel highlight band at the top, emphasizing "light from above".
                            inner
                                .fill(Color.white.opacity(topHighlight))
                                .mask(
                                    VStack(spacing: 0) {
                                        Rectangle().frame(height: pixel * 2)
                                        Spacer(minLength: 0)
                                    }
                                )
                        }
                        .padding(strokeInset)
                    }
                }
            )
    }
}

/// Pixelated rounded rectangle: splits the 4 corners into a staircase of `pixelSize` squares, giving the grain of 8-bit UI edges.
/// For each corner, squares are filled based on a circle test against the corner center; the middle is two spanning rectangles so no angle leaks.
///
/// See preferences.md §11.2.1.
struct PixelRoundedRectangle: Shape {
    let cornerRadius: CGFloat
    let pixelSize: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let r = max(0, min(cornerRadius, min(rect.width, rect.height) / 2))
        // Central spanning bars: a vertical column + a horizontal bar; their union = the rectangle minus the 4 square corner holes.
        if rect.width > 2 * r {
            path.addRect(CGRect(x: rect.minX + r, y: rect.minY,
                                width: rect.width - 2 * r, height: rect.height))
        }
        if rect.height > 2 * r {
            path.addRect(CGRect(x: rect.minX, y: rect.minY + r,
                                width: rect.width, height: rect.height - 2 * r))
        }

        // 4 corners: sample the grid and fill squares whose distance to the corner anchor is < r.
        let cells = max(1, Int(round(r / pixelSize)))
        guard cells > 0 else { return path }
        let cell = r / CGFloat(cells)
        let r2 = CGFloat(cells * cells)
        for cy in 0..<cells {
            for cx in 0..<cells {
                let dx = CGFloat(cells) - CGFloat(cx) - 0.5
                let dy = CGFloat(cells) - CGFloat(cy) - 0.5
                guard dx * dx + dy * dy <= r2 else { continue }
                let ox = CGFloat(cx) * cell
                let oy = CGFloat(cy) * cell
                // top-left
                path.addRect(CGRect(x: rect.minX + ox, y: rect.minY + oy,
                                    width: cell, height: cell))
                // top-right
                path.addRect(CGRect(x: rect.maxX - ox - cell, y: rect.minY + oy,
                                    width: cell, height: cell))
                // bottom-left
                path.addRect(CGRect(x: rect.minX + ox, y: rect.maxY - oy - cell,
                                    width: cell, height: cell))
                // bottom-right
                path.addRect(CGRect(x: rect.maxX - ox - cell, y: rect.maxY - oy - cell,
                                    width: cell, height: cell))
            }
        }
        return path
    }
}

/// 8-bit style button.
/// - prominent=true: solid fill (primary action).
/// - prominent=false: light fill + dark stroke (secondary action).
/// - compact=true: smaller font / padding / stroke, for dense horizontal rows like the tab bar.
/// Common traits: 4px corners, hard black stroke, block bottom edge, inner highlight; shifts down when pressed to simulate "pressing in".
///
/// See preferences.md §11.2.1.
struct PixelButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    let tint: Color
    let prominent: Bool
    let compact: Bool

    init(tint: Color, prominent: Bool, compact: Bool = false) {
        self.tint = tint
        self.prominent = prominent
        self.compact = compact
    }

    func makeBody(configuration: Configuration) -> some View {
        PixelButtonBody(
            configuration: configuration,
            tint: tint,
            prominent: prominent,
            compact: compact,
            colorScheme: colorScheme
        )
    }
}

/// The actual rendering of PixelButtonStyle. It is a separate View so that `@State flashPressed` can hold
/// a "keep the highlight briefly after press" state: some button actions (sheet / modal / state changes that rebuild the view immediately)
/// swallow `configuration.isPressed` instantly, and a single frame of `isPressed=true` isn't enough for SwiftUI to render the effect.
/// Here the flash turns on at the rising edge of onChange(isPressed) and off 120ms after the falling edge, so the user can see it.
private struct PixelButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let tint: Color
    let prominent: Bool
    let compact: Bool
    let colorScheme: ColorScheme

    @State private var flashPressed: Bool = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        let pressed = configuration.isPressed || flashPressed
        let fontSize: CGFloat = compact ? 11 : 12
        let padH: CGFloat = compact ? 10 : 14
        let padV: CGFloat = compact ? 5 : 7
        let stroke: CGFloat = compact ? 1.2 : 1.5

        return configuration.label
            .font(.system(size: fontSize, weight: .bold, design: .monospaced))
            .padding(.horizontal, padH)
            .padding(.vertical, padV)
            .foregroundStyle(prominent ? Color.white : PixelPalette.buttonInk(colorScheme))
            .background(
                ZStack {
                    if !pressed {
                        shape
                            .fill(PixelPalette.stroke)
                            .offset(x: 0, y: 3)
                    }
                    if prominent {
                        shape.fill(tint)
                        if pressed {
                            // Overlay a dark layer while pressed so the prominent button "sinks in" with clearer contrast.
                            shape.fill(Color.black.opacity(0.18))
                        }
                    } else {
                        shape.fill(PixelPalette.base(colorScheme))
                        let dyeOpacity: Double = pressed
                            ? (colorScheme == .dark ? 0.55 : 0.32)
                            : (colorScheme == .dark ? 0.30 : 0.10)
                        shape.fill(tint.opacity(dyeOpacity))
                    }
                    shape.stroke(PixelPalette.stroke, lineWidth: stroke)
                    shape
                        .inset(by: stroke)
                        .stroke(
                            Color.white.opacity(pressed ? 0.20 : (prominent ? 0.45 : 0.70)),
                            lineWidth: 1
                        )
                }
            )
            .scaleEffect(pressed ? 0.96 : 1.0, anchor: .center)
            .offset(x: 0, y: pressed ? 3 : 0)
            .animation(.spring(response: 0.22, dampingFraction: 0.62), value: pressed)
            .onChange(of: configuration.isPressed) { _, newValue in
                if newValue {
                    flashPressed = true
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        flashPressed = false
                    }
                }
            }
    }
}

extension View {
    /// Convenience: wrap any View in `PixelChrome`. See preferences.md §11.2.
    func pixelChrome(
        cornerRadius: CGFloat = 6,
        accent: Color = .clear,
        strokeWidth: CGFloat = 1.5,
        strokeColor: Color = PixelPalette.stroke
    ) -> some View {
        modifier(PixelChrome(
            cornerRadius: cornerRadius,
            accent: accent,
            strokeWidth: strokeWidth,
            strokeColor: strokeColor
        ))
    }
}
