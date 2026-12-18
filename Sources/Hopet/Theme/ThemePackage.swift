import Foundation
import SwiftUI

/// v0.1 simplified theme package: glyph placeholders by default; states that are ready can attach frame animations.
/// `isUserProvided` distinguishes built-in themes from ~/.hopet/themes ones; the latter can be deleted in ThemesTab.
public struct ThemePackage: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let version: String
    public let author: String?
    public let description: String?
    public let glyphs: [PetState: String]
    public let animations: [PetState: FrameAnimation]
    public let accentOverrides: [PetState: ColorToken]
    public let isUserProvided: Bool
    public let sourceDirectory: URL?

    public init(
        id: String,
        name: String,
        version: String,
        author: String?,
        description: String?,
        glyphs: [PetState: String],
        animations: [PetState: FrameAnimation] = [:],
        accentOverrides: [PetState: ColorToken] = [:],
        isUserProvided: Bool = false,
        sourceDirectory: URL? = nil
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.author = author
        self.description = description
        self.glyphs = glyphs
        self.animations = animations
        self.accentOverrides = accentOverrides
        self.isUserProvided = isUserProvided
        self.sourceDirectory = sourceDirectory
    }

    public func glyph(for state: PetState) -> String {
        glyphs[state] ?? state.badgeText
    }

    public func animation(for state: PetState) -> FrameAnimation? {
        animations[state]
    }
}

/// Frame animation source: built-in themes use a PNG frame directory in the resource bundle, user themes use a single GIF file.
/// See preferences.md §4.1.
public enum FrameAnimation: Hashable, Sendable {
    case bundlePNG(directory: String, framesPerSecond: Double)
    case gifFile(url: URL)
    case codexPetSpriteSheet(
        url: URL,
        row: CodexPetAnimation,
        layout: CodexPetSpriteLayout,
        framesPerSecond: Double
    )
}

/// Abstract RGB token so the theme layer doesn't depend on SwiftUI.Color directly.
public struct ColorToken: Hashable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public init(_ r: Double, _ g: Double, _ b: Double) {
        red = r; green = g; blue = b
    }
    public var color: Color { Color(red: red, green: green, blue: blue) }
}
