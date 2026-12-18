import XCTest
@testable import Hopet

/// Runs `HookInstaller` against a temporary settings file so no test touches `~/.claude/settings.json`.
final class HookInstallerTests: XCTestCase {
    private let emitPath = "/tmp/.hopet/bin/hopet-emit"
    private var dir: URL!
    private var settings: URL!
    private var installer: HookInstaller!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hopet-installer-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        settings = dir.appendingPathComponent(".claude/settings.json")
        installer = HookInstaller(settingsURL: settings, emitPath: emitPath)
    }

    override func tearDownWithError() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                              ofItemAtPath: settings.deletingLastPathComponent().path)
        try FileManager.default.removeItem(at: dir)
    }

    func testFreshInstallCreatesSettingsWithHopetHooks() throws {
        try installer.install(.claudeCode)

        XCTAssertTrue(installer.isInstalled(.claudeCode))
        let stop = try hookCommands(in: readSettings(), key: "Stop")
        XCTAssertEqual(stop, ["\(emitPath) --tool claude-code --event stop"])
    }

    func testInstallKeepsUserHooksAndOtherSettings() throws {
        try writeSettings("""
        {"model": "opus", "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say done"}]}]}}
        """)

        try installer.install(.claudeCode)

        let json = try readSettings()
        XCTAssertEqual(json["model"] as? String, "opus")
        XCTAssertEqual(try hookCommands(in: json, key: "Stop"),
                       ["say done", "\(emitPath) --tool claude-code --event stop"])
    }

    func testReinstallDoesNotDuplicateHopetHooks() throws {
        try installer.install(.claudeCode)
        let first = try Data(contentsOf: settings)

        try installer.install(.claudeCode)

        XCTAssertEqual(try Data(contentsOf: settings), first)
    }

    func testInstallRefusesInvalidJSONAndLeavesFileUntouched() throws {
        let original = "{\"hooks\": {\"Stop\": [ // half-edited\n"
        try writeSettings(original)

        XCTAssertThrowsError(try installer.install(.claudeCode)) { error in
            XCTAssertTrue(error.localizedDescription.contains(settings.path))
        }

        XCTAssertEqual(try Data(contentsOf: settings), Data(original.utf8))
        XCTAssertNotNil(installer.lastInstallFailure)
    }

    func testInstallAbortsWhenBackupFails() throws {
        let original = "{\"model\": \"opus\"}"
        try writeSettings(original)
        try FileManager.default.setAttributes([.posixPermissions: 0o555],
                                              ofItemAtPath: settings.deletingLastPathComponent().path)

        XCTAssertThrowsError(try installer.install(.claudeCode)) { error in
            guard case HookInstallError.backupFailed = error else {
                return XCTFail("expected backupFailed, got \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: settings), Data(original.utf8))
    }

    func testUninstallRemovesOnlyHopetHooks() throws {
        try writeSettings("""
        {"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say done"}]}]}}
        """)
        try installer.install(.claudeCode)

        try installer.uninstall(.claudeCode)

        XCTAssertFalse(installer.isInstalled(.claudeCode))
        let json = try readSettings()
        XCTAssertEqual(try hookCommands(in: json, key: "Stop"), ["say done"])
        XCTAssertEqual((json["hooks"] as? [String: Any])?.keys.sorted(), ["Stop"])
    }

    func testUninstallRefusesInvalidJSONAndLeavesFileUntouched() throws {
        let original = "not json"
        try writeSettings(original)

        XCTAssertThrowsError(try installer.uninstall(.claudeCode))
        XCTAssertEqual(try Data(contentsOf: settings), Data(original.utf8))
    }

    func testDoctorReportsRefusalReason() throws {
        try writeSettings("not json")
        XCTAssertThrowsError(try installer.install(.claudeCode))

        let report = HookDoctor.run(installer: installer)

        XCTAssertTrue(report.contains("✗ \(settings.path) could not be read as a JSON object"), report)
        XCTAssertTrue(report.contains("Last install refused:"), report)
    }

    func testDoctorReportsValidSettings() throws {
        try installer.install(.claudeCode)

        let report = HookDoctor.run(installer: installer)

        XCTAssertTrue(report.contains("✓ \(settings.path) exists and is valid"), report)
        XCTAssertFalse(report.contains("Last install refused:"), report)
    }

    // MARK: - Helpers

    private func writeSettings(_ text: String) throws {
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(text.utf8).write(to: settings)
    }

    private func readSettings() throws -> [String: Any] {
        let data = try Data(contentsOf: settings)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func hookCommands(in json: [String: Any], key: String) throws -> [String] {
        let hooks = try XCTUnwrap(json["hooks"] as? [String: Any])
        let entries = try XCTUnwrap(hooks[key] as? [[String: Any]])
        return entries.flatMap { entry in
            (entry["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String }
        }
    }
}
