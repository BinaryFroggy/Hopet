import Foundation

/// Single authority for all paths under `~/.hopet/`.
public enum HopetPaths {
    public static var home: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".hopet", isDirectory: true)
    }

    public static var bin:    URL { home.appendingPathComponent("bin",    isDirectory: true) }
    public static var run:    URL { home.appendingPathComponent("run",    isDirectory: true) }
    public static var themes: URL { home.appendingPathComponent("themes", isDirectory: true) }
    public static var logs:   URL { home.appendingPathComponent("logs",   isDirectory: true) }

    public static var socket:     URL { run.appendingPathComponent("hopetd.sock") }
    public static var configFile: URL { home.appendingPathComponent("config.json") }

    public static var emitBinary: URL { bin.appendingPathComponent("hopet-emit") }

    /// Resource root of the SwiftPM `Hopet_Hopet.bundle`, which sits beside the binary
    /// (`swift run`) or in the .app's Resources (build-release.sh). Resolving through `Bundle` handles
    /// both the flat and the `Contents/Resources` bundle layouts that different toolchains produce.
    public static var resourceBundleRoot: URL? {
        Bundle.main.resourceURL
            .flatMap { Bundle(url: $0.appendingPathComponent("Hopet_Hopet.bundle", isDirectory: true)) }?
            .resourceURL
    }

    /// Ensures all directories exist at launch (idempotent).
    public static func ensureDirectories() throws {
        let fm = FileManager.default
        for dir in [home, bin, run, themes, logs] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}
