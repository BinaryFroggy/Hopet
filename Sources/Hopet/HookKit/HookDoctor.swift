import Foundation

public enum HookDoctor {
    public static func run(installer: HookInstaller) -> String {
        var lines: [String] = []
        lines.append("=== Hopet Doctor ===")

        // Paths
        lines.append("home dir: \(HopetPaths.home.path)")
        for url in [HopetPaths.bin, HopetPaths.run, HopetPaths.themes, HopetPaths.logs] {
            let exists = FileManager.default.fileExists(atPath: url.path)
            lines.append("\(exists ? "✓" : "✗") \(url.path)")
        }

        // Socket
        let sockExists = FileManager.default.fileExists(atPath: HopetPaths.socket.path)
        lines.append("\(sockExists ? "✓" : "✗") socket: \(HopetPaths.socket.path)")

        // Emit binary
        let emitExists = FileManager.default.fileExists(atPath: HopetPaths.emitBinary.path)
        lines.append("\(emitExists ? "✓" : "✗") hopet-emit: \(HopetPaths.emitBinary.path)")

        // Claude settings
        let settingsPath = installer.settingsPath
        if !FileManager.default.fileExists(atPath: settingsPath) {
            lines.append("· \(settingsPath) does not exist yet; installing hooks creates it")
        } else {
            do {
                try installer.validateSettings()
                lines.append("✓ \(settingsPath) exists and is valid")
            } catch {
                lines.append("✗ \(error.localizedDescription)")
            }
        }

        // Tools
        lines.append("Claude hooks installed: \(installer.isInstalled(.claudeCode) ? "yes" : "no")")
        if let failure = installer.lastInstallFailure {
            lines.append("Last install refused: \(failure)")
        }

        return lines.joined(separator: "\n")
    }
}
