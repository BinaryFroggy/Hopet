import Foundation
import os

public enum LogLevel: String { case debug, info, warn, error }

/// Minimal logging: osLog + optional write to ~/.hopet/logs/hopet.log.
public enum HopetLog {
    private static let logger = Logger(subsystem: "com.hopet.app", category: "core")
    public static var level: LogLevel = .info

    public static func debug(_ msg: @autoclosure () -> String) { emit(.debug, msg()) }
    public static func info(_ msg: @autoclosure () -> String)  { emit(.info,  msg()) }
    public static func warn(_ msg: @autoclosure () -> String)  { emit(.warn,  msg()) }
    public static func error(_ msg: @autoclosure () -> String) { emit(.error, msg()) }

    /// Always writes to stderr with a `[hopet][tag]` prefix. Used to trace the event stream in a `swift run` terminal.
    /// Bypasses level filtering and os.Logger (os.Logger is handled by debug/info/warn/error).
    public static func trace(_ tag: String, _ msg: String) {
        FileHandle.standardError.write(Data("[hopet][\(tag)] \(msg)\n".utf8))
    }

    /// Untagged variant of `trace`; writes `[hopet] msg`.
    public static func trace(_ msg: String) {
        FileHandle.standardError.write(Data("[hopet] \(msg)\n".utf8))
    }

    private static func emit(_ severity: LogLevel, _ message: String) {
        guard severityRank(severity) >= severityRank(level) else { return }
        switch severity {
        case .debug: logger.debug("\(message, privacy: .public)")
        case .info:  logger.info("\(message, privacy: .public)")
        case .warn:  logger.warning("\(message, privacy: .public)")
        case .error: logger.error("\(message, privacy: .public)")
        }
    }

    private static func severityRank(_ s: LogLevel) -> Int {
        switch s {
        case .debug: return 0
        case .info:  return 1
        case .warn:  return 2
        case .error: return 3
        }
    }
}
