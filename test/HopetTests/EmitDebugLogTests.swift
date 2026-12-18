import XCTest

final class EmitDebugLogTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("hopet-emit-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: home)
    }

    func testWritesNothingUnderLogsByDefault() throws {
        try runEmit(environment: [:])
        XCTAssertFalse(FileManager.default.fileExists(atPath: logsDir.path))
    }

    func testOptInCreatesOwnerOnlyLog() throws {
        try runEmit(environment: ["HOPET_EMIT_DEBUG": "1"])
        let log = logsDir.appendingPathComponent("emit-debug.log")
        let attributes = try FileManager.default.attributesOfItem(atPath: log.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertGreaterThan((attributes[.size] as? NSNumber)?.intValue ?? 0, 0)
    }

    func testLeavesExistingLogUntouchedByDefault() throws {
        try writeLegacyLog()
        try runEmit(environment: [:])
        XCTAssertEqual(try Data(contentsOf: logFile), Data("old\n".utf8))
    }

    func testOptInTightensLegacyLogPermissions() throws {
        try writeLegacyLog()
        try runEmit(environment: ["HOPET_EMIT_DEBUG": "1"])
        let attributes = try FileManager.default.attributesOfItem(atPath: logFile.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    private var logFile: URL { logsDir.appendingPathComponent("emit-debug.log") }

    private func writeLegacyLog() throws {
        try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: logFile.path, contents: Data("old\n".utf8),
                                       attributes: [.posixPermissions: 0o644])
    }

    private var logsDir: URL { home.appendingPathComponent(".hopet/logs") }

    // The binary sits next to the test bundle in the SwiftPM build products directory.
    private func runEmit(environment: [String: String]) throws {
        let products = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        let process = Process()
        process.executableURL = products.appendingPathComponent("hopet-emit")
        process.arguments = ["--tool", "claude-code", "--event", "session_start"]
        process.environment = ["HOME": home.path].merging(environment) { _, new in new }
        let stdin = Pipe()
        process.standardInput = stdin
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        stdin.fileHandleForWriting.write(Data(#"{"session_id":"test-session","prompt":"secret"}"#.utf8))
        try stdin.fileHandleForWriting.close()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }
}
