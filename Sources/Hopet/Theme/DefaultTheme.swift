import Foundation

/// Built-in Hopi theme. Each of the 8 PetStates has its own pixel-art baby seal frame animation;
/// the glyph remains as a text fallback when rendering fails.
public enum DefaultTheme {
    public static let hopi = ThemePackage(
        id: "hopi.default",
        name: "Hopi",
        version: "0.1.0",
        author: "Hopet Team",
        description: "Default theme: pixel-art seal animations for every PetState.",
        glyphs: [
            .idle:             "🦭 zZz",
            .responding:       "🦭 ⌨️",
            .thinking:         "🦭 💭",
            .toolUse:          "🦭 🛠",
            .permissionPrompt: "🦭 ⚠️",
            .askUser:          "🦭 ❓",
            .completed:        "🦭 ✓",
            .errorInterrupted: "🦭 ⚡️"
        ],
        animations: hopiAnimations()
    )

    private static func hopiAnimations() -> [PetState: FrameAnimation] {
        // Directory names match PetState.rawValue exactly (the same kebab-case slugs as the animation
        // keys in a user theme's manifest.json); the dictionary only maps PetState -> directory.
        // seal-responding frames are already scaled by 0.82 and centered at the sprite stage (see
        // the --scale usage in scripts/build-pet-animation.py); the render layer does no second scaling.
        let suffix: [PetState: String] = [
            .idle:             "seal-idle",
            .thinking:         "seal-thinking",
            .responding:       "seal-responding",
            .toolUse:          "seal-tool-use",
            .permissionPrompt: "seal-permission-prompt",
            .askUser:          "seal-ask-user",
            .completed:        "seal-completed",
            .errorInterrupted: "seal-error-interrupted"
        ]
        return suffix.mapValues {
            FrameAnimation.bundlePNG(
                directory: "Resources/Themes/Hopi/\($0)",
                framesPerSecond: 8
            )
        }
    }
}
