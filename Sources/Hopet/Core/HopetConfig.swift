import CoreGraphics
import Foundation

/// Source of truth for user preferences, persisted at `HopetPaths.configFile` (`~/.hopet/config.json`).
/// See preferences.md §4.3.
public struct HopetConfig: Codable, Equatable, Sendable {
    public var version: Int
    public var appearance: Appearance
    public var activeThemeId: String
    public var listeners: Listeners
    /// Bottom-left origin of the pet window where the user last dropped it, in global screen coordinates.
    /// nil until the first drag; optional so configs written before it existed still decode. See features.md §3.3.2.
    public var petPosition: CGPoint?

    public init(
        version: Int = 1,
        appearance: Appearance = .system,
        activeThemeId: String = "hopi.default",
        listeners: Listeners = .init(),
        petPosition: CGPoint? = nil
    ) {
        self.version = version
        self.appearance = appearance
        self.activeThemeId = activeThemeId
        self.listeners = listeners
        self.petPosition = petPosition
    }

    public static let `default` = HopetConfig()

    public enum Appearance: String, Codable, CaseIterable, Sendable {
        case light, dark, system
    }

    /// Listener soft switch (compromise mute). Toggling does not touch hook files - hooks are installed at launch;
    /// off only makes EventRouter silently drop events and SceneRouter clear bubbles with no pending decision.
    /// Bubbles with a pending decision stay until the user resolves them. Full uninstall goes through the Hooks tab (planned for v0.3).
    /// See preferences.md §11.6.
    public struct Listeners: Codable, Equatable, Sendable {
        public var claudeCode: Bool

        public init(claudeCode: Bool = true) {
            self.claudeCode = claudeCode
        }

        /// `.custom` defaults to enabled, matching the EventRouter fallback: tools unknown to v0.1
        /// are not soft-muted, so future tools don't silently drop events. The Hooks tab has no toggle for it.
        public subscript(tool: AITool) -> Bool {
            get {
                switch tool {
                case .claudeCode: return claudeCode
                case .custom:     return true
                }
            }
            set {
                switch tool {
                case .claudeCode: claudeCode = newValue
                case .custom:     break
                }
            }
        }
    }
}

extension HopetConfig {
    /// Reads `~/.hopet/config.json`. Falls back to defaults with a warning if the file is missing or invalid; never throws.
    /// On a schema upgrade, an unknown version falls back entirely to defaults (see preferences.md §4.3).
    public static func load() -> HopetConfig {
        let url = HopetPaths.configFile
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            return .default
        }
        do {
            let decoded = try JSONDecoder().decode(HopetConfig.self, from: data)
            guard decoded.version == 1 else {
                HopetLog.warn("HopetConfig: unknown version \(decoded.version), fallback to default.")
                return .default
            }
            return decoded
        } catch {
            HopetLog.warn("HopetConfig: decode failed, fallback to default: \(error)")
            return .default
        }
    }

    /// Writes synchronously. Failures only warn, never throw - the in-memory value takes precedence over disk availability.
    public func save() {
        let url = HopetPaths.configFile
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(self)
            try data.write(to: url, options: .atomic)
        } catch {
            HopetLog.warn("HopetConfig: save failed: \(error)")
        }
    }
}
