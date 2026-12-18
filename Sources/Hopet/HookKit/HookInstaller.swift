import Foundation

/// Why Hopet refused to touch the Claude settings file. The file is never rewritten in these cases.
public enum HookInstallError: LocalizedError {
    case unreadableSettings(path: String, reason: String)
    case backupFailed(path: String, reason: String)

    public var errorDescription: String? {
        switch self {
        case let .unreadableSettings(path, reason):
            return "\(path) could not be read as a JSON object, so Hopet left it unchanged. "
                + "Fix the file and relaunch Hopet. (\(reason))"
        case let .backupFailed(path, reason):
            return "Could not back up \(path), so Hopet left it unchanged. (\(reason))"
        }
    }
}

/// Merges Hopet's hook registrations into the user's `~/.claude/settings.json`.
public final class HookInstaller {
    private let claudeSettings: URL
    private let emitPath: String

    /// Reason the most recent install was refused; `nil` after a successful install. Shown in the Hooks tab and Doctor.
    public private(set) var lastInstallFailure: String?

    public init(
        settingsURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/settings.json"),
        emitPath: String = HopetPaths.emitBinary.path
    ) {
        self.claudeSettings = settingsURL
        self.emitPath = emitPath
    }

    // MARK: - Public

    public func isInstalled(_ tool: AITool) -> Bool {
        switch tool {
        case .claudeCode:
            guard let json = try? readClaudeSettings() else { return false }
            guard let hooks = json["hooks"] as? [String: Any] else { return false }
            return containsHopetMarker(in: hooks)
        case .custom:
            return false
        }
    }

    @discardableResult
    public func install(_ tool: AITool) throws -> URL {
        do {
            let url: URL
            switch tool {
            case .claudeCode: url = try installClaude()
            case .custom:     throw NSError(domain: "Hopet.Hook", code: 2,
                                            userInfo: [NSLocalizedDescriptionKey: "custom tool not supported in v0.1"])
            }
            lastInstallFailure = nil
            return url
        } catch {
            lastInstallFailure = error.localizedDescription
            throw error
        }
    }

    /// Throws `HookInstallError.unreadableSettings` when the settings file exists but cannot be parsed.
    public func validateSettings() throws {
        _ = try readClaudeSettings()
    }

    public var settingsPath: String { claudeSettings.path }

    @discardableResult
    public func uninstall(_ tool: AITool) throws -> URL {
        switch tool {
        case .claudeCode: return try uninstallClaude()
        case .custom:     throw NSError(domain: "Hopet.Hook", code: 2,
                                        userInfo: [NSLocalizedDescriptionKey: "custom tool not supported in v0.1"])
        }
    }

    // MARK: - Claude

    private func installClaude() throws -> URL {
        try FileManager.default.createDirectory(at: claudeSettings.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        var json = try readClaudeSettings()
        try backup(claudeSettings)

        var hooks = (json["hooks"] as? [String: Any]) ?? [:]
        let hopetEntries = HookScriptTemplates.claudeHooks(emitPath: emitPath)

        for (key, hopetItems) in hopetEntries {
            var existing = (hooks[key] as? [Any]) ?? []
            // Remove entries Hopet previously wrote under the same key to avoid duplicate appends.
            existing = existing.filter { !isHopetEntry($0) }
            existing.append(contentsOf: hopetItems)
            hooks[key] = existing
        }
        json["hooks"] = hooks

        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: claudeSettings, options: .atomic)
        return claudeSettings
    }

    private func uninstallClaude() throws -> URL {
        var json = try readClaudeSettings()
        guard var hooks = json["hooks"] as? [String: Any] else {
            return claudeSettings
        }
        try backup(claudeSettings)
        for (key, value) in hooks {
            guard let arr = value as? [Any] else { continue }
            let filtered = arr.filter { !isHopetEntry($0) }
            if filtered.isEmpty {
                hooks.removeValue(forKey: key)
            } else {
                hooks[key] = filtered
            }
        }
        if hooks.isEmpty {
            json.removeValue(forKey: "hooks")
        } else {
            json["hooks"] = hooks
        }
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: claudeSettings, options: .atomic)
        return claudeSettings
    }

    /// A missing or empty file reads as `{}`; anything else that is not a JSON object is refused.
    private func readClaudeSettings() throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: claudeSettings.path) else { return [:] }
        let parsed: Any
        do {
            let data = try Data(contentsOf: claudeSettings)
            if data.isEmpty { return [:] }
            parsed = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw HookInstallError.unreadableSettings(path: claudeSettings.path, reason: error.localizedDescription)
        }
        guard let json = parsed as? [String: Any] else {
            throw HookInstallError.unreadableSettings(path: claudeSettings.path,
                                                      reason: "top level is not a JSON object")
        }
        return json
    }

    private func containsHopetMarker(in hooks: [String: Any]) -> Bool {
        for (_, value) in hooks {
            guard let arr = value as? [Any] else { continue }
            if arr.contains(where: isHopetEntry) { return true }
        }
        return false
    }

    private func isHopetEntry(_ any: Any) -> Bool {
        guard let dict = any as? [String: Any],
              let inner = dict["hooks"] as? [Any] else { return false }
        return inner.contains { item in
            guard let one = item as? [String: Any],
                  let cmd = one["command"] as? String else { return false }
            return cmd.contains(HookScriptTemplates.hopetMarker)
        }
    }

    // MARK: - Common

    public func ensureEmitBinary() throws {
        try HopetPaths.ensureDirectories()
        let dst = HopetPaths.emitBinary
        let fm = FileManager.default

        var candidates: [URL] = []

        // 1. swift run: same directory as the Hopet executable (most reliable source).
        if let exe = Bundle.main.executableURL {
            candidates.append(exe.deletingLastPathComponent().appendingPathComponent("hopet-emit"))
        }
        // 2. Standard .app bundle.
        candidates.append(Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("hopet-emit"))
        candidates.append(Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/hopet-emit"))
        // 3. SPM default output under the current working directory (fallback for running directly in dev).
        let cwd = fm.currentDirectoryPath
        for arch in ["arm64-apple-macosx", "x86_64-apple-macosx"] {
            for cfg in ["debug", "release"] {
                candidates.append(URL(fileURLWithPath: "\(cwd)/.build/\(arch)/\(cfg)/hopet-emit"))
            }
        }

        guard let src = candidates.first(where: { fm.fileExists(atPath: $0.path) }) else {
            let listing = candidates.map { "  - \($0.path)" }.joined(separator: "\n")
            HopetLog.warn("hopet-emit binary not found.\n\(listing)")
            HopetLog.trace("hopet-emit not found. Looked in:\n\(listing)")
            return
        }

        try? fm.removeItem(at: dst)
        try fm.copyItem(at: src, to: dst)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dst.path)
        HopetLog.info("hopet-emit installed: \(src.path) → \(dst.path)")
        HopetLog.trace("hopet-emit installed at \(dst.path)")
    }

    private static let backupFormatter = ISO8601DateFormatter()

    /// Copies an existing settings file aside before it is rewritten. A missing file has nothing to back up.
    private func backup(_ url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let stamp = Self.backupFormatter.string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        let base = url.deletingPathExtension().path + ".hopet.\(stamp)"
        var dst = base + ".bak"
        var suffix = 1
        while FileManager.default.fileExists(atPath: dst) {
            dst = base + "-\(suffix).bak"
            suffix += 1
        }
        do {
            try FileManager.default.copyItem(atPath: url.path, toPath: dst)
        } catch {
            throw HookInstallError.backupFailed(path: url.path, reason: error.localizedDescription)
        }
    }
}
