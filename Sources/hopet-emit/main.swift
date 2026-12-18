import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// MARK: - Output

func eprint(_ msg: String) {
    FileHandle.standardError.write(Data((msg + "\n").utf8))
}

// MARK: - Args

struct Args {
    var tool: String?
    var event: String?
    var requires: [(path: String, value: String)] = []
    var excludes: [(path: String, value: String)] = []
    var sessionIdOverride: String?
    var help: Bool = false
}

func parseArgs(_ argv: [String]) -> Args {
    var args = Args()
    var i = 1
    while i < argv.count {
        let a = argv[i]
        switch a {
        case "--tool":
            i += 1
            if i < argv.count { args.tool = argv[i] }
        case "--event":
            i += 1
            if i < argv.count { args.event = argv[i] }
        case "--require":
            i += 1
            if i < argv.count, let pair = parsePair(argv[i]) { args.requires.append(pair) }
        case "--exclude":
            i += 1
            if i < argv.count, let pair = parsePair(argv[i]) { args.excludes.append(pair) }
        case "--session-id":
            i += 1
            if i < argv.count { args.sessionIdOverride = argv[i] }
        case "-h", "--help":
            args.help = true
        default:
            break
        }
        i += 1
    }
    return args
}

func parsePair(_ s: String) -> (String, String)? {
    guard let eq = s.firstIndex(of: "=") else { return nil }
    let k = String(s[s.startIndex..<eq])
    let v = String(s[s.index(after: eq)...])
    return (k, v)
}

let args = parseArgs(CommandLine.arguments)

if args.help {
    let text = """
    Usage: hopet-emit --tool <claude-code|codex|custom> --event <kind>
                       [--require <field>=<value>] [--exclude <field>=<value>]
                       [--session-id <id>]
                       < hook_payload.json

    Reads a hook payload from stdin and dispatches a normalized StateEvent
    to ~/.hopet/run/hopetd.sock as a length-prefixed JSON frame.

    On any failure (socket missing, write error, invalid input, filter mismatch),
    exits 0 silently to avoid blocking the parent AI hook.
    """
    print(text)
    exit(0)
}

guard let toolRaw = args.tool, let eventRaw = args.event else {
    eprint("hopet-emit: missing --tool or --event"); exit(0)
}

// MARK: - Read stdin (hook payload)

// Must use readDataToEndOfFile to block until cc closes stdin - availableData is non-blocking
// and returns empty Data if cc's fork+pipe hasn't finished writing the payload, so session_id downstream falls back to
// `anon-XXXX` with an empty payload. Hopet's EventRouter drops the `anon-` prefix as a subagent,
// so the paired PostToolUse never reaches cancelPending, the permission bubble gets stuck and the pet state doesn't change.
let stdin = FileHandle.standardInput
let stdinData = stdin.readDataToEndOfFile()
var hookJson: [String: Any]
if stdinData.isEmpty {
    hookJson = [:]
} else if let obj = try? JSONSerialization.jsonObject(with: stdinData) as? [String: Any] {
    hookJson = obj
} else {
    hookJson = [:]
}

// MARK: - Codex rollout filename parsing
//
// Codex persists sessions to `~/.codex/sessions/.../rollout-<iso>-<uuid>.jsonl`, and the hook payload's
// `transcript_path` is that path. The session_id field is often empty, but the UUID in the filename is stable and unique.
// Extract the UUID as a fallback sessionId so EventRouter doesn't drop anon-XXXX as a subagent.
private let codexRolloutUuidRegex: NSRegularExpression = {
    let pattern = "rollout-.+-([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\\.jsonl$"
    return try! NSRegularExpression(pattern: pattern)
}()

func extractCodexSessionUuid(fromTranscriptPath path: String) -> String? {
    let fileName = (path as NSString).lastPathComponent
    let range = NSRange(fileName.startIndex..., in: fileName)
    guard let match = codexRolloutUuidRegex.firstMatch(in: fileName, range: range),
          match.numberOfRanges >= 2,
          let r = Range(match.range(at: 1), in: fileName)
    else { return nil }
    return String(fileName[r])
}

// MARK: - Field path lookup (dotted path)

func value(at path: String, in dict: [String: Any]) -> Any? {
    let parts = path.split(separator: ".").map(String.init)
    var cursor: Any = dict
    for part in parts {
        guard let map = cursor as? [String: Any], let next = map[part] else { return nil }
        cursor = next
    }
    return cursor
}

func stringify(_ any: Any?) -> String? {
    guard let any else { return nil }
    if let s = any as? String { return s }
    if let n = any as? NSNumber { return n.stringValue }
    if let b = any as? Bool { return b ? "true" : "false" }
    return nil
}

// Strip first, then truncate to 256: selected code often exceeds 256 characters, and once the closing tag is cut off EventRouter's
// regex no longer matches, so the title becomes "<ide_selection>The user selected...". This is
// the same regex as `EventRouter.stripLeadingContextTags` - AGENTS.md §2.1 forbids hopet-emit
// from depending on main App symbols, so both copies must be changed together.
private let leadingContextTagRegex: NSRegularExpression = {
    let pattern = "\\A\\s*<([A-Za-z][A-Za-z0-9_-]*)(?:\\s[^>]*)?>[\\s\\S]*?</\\1>\\s*"
    return try! NSRegularExpression(pattern: pattern)
}()

func stripLeadingContextTags(_ raw: String) -> String {
    var s = raw
    while true {
        let range = NSRange(s.startIndex..., in: s)
        guard let match = leadingContextTagRegex.firstMatch(in: s, range: range),
              match.range.location == 0,
              let r = Range(match.range, in: s)
        else { break }
        s = String(s[r.upperBound...])
    }
    return s.trimmingCharacters(in: .whitespacesAndNewlines)
}

// --require / --exclude
for (k, v) in args.requires {
    guard stringify(value(at: k, in: hookJson)) == v else { exit(0) }
}
for (k, v) in args.excludes {
    if stringify(value(at: k, in: hookJson)) == v { exit(0) }
}

// MARK: - Codex recursion guard / session_id fallback
//
// Codex's Stop hook has the same self-recursion guard flag as Claude: when this hook was triggered with stop_hook_active=true,
// it must exit silently, otherwise it recurses infinitely.
//
// Codex also often sends an empty session_id; the real value has to be extracted from transcript_path, whose filename looks like
// `rollout-<isoDateUtc>-<uuid>.jsonl`. Once the uuid is found, write it back to hookJson.session_id
// so the generic sessionId resolution below naturally takes the highest-priority branch.
if toolRaw == "codex" {
    if let active = value(at: "stop_hook_active", in: hookJson) as? Bool, active {
        exit(0)
    }
    let existingSid = stringify(value(at: "session_id", in: hookJson)) ?? ""
    if existingSid.isEmpty,
       let tp = stringify(value(at: "transcript_path", in: hookJson)),
       let uuid = extractCodexSessionUuid(fromTranscriptPath: tp) {
        hookJson["session_id"] = "codex-\(uuid)"
    }
}

// MARK: - Build StateEvent payload (whitelist fields only)

let allowedKeys: [String] = [
    "tool_name",
    "tool_input",                   // For AskUserQuestion, keep the whole original tool_input; the bubble needs the questions list
    "tool_input.command",
    "tool_input.file_path",
    "tool_input.question",
    // The UserPromptSubmit hook's prompt: Hopet uses it to generate the session title.
    // Without it in the allowlist, the bubble always falls back to cwd as the title.
    "prompt",
    "notification_type",
    "message",
    "session_id",
    "cwd",
    // Subagent detection fields (child contexts spawned by the Task tool).
    // Field names differ across Claude Code versions; pass them all through and let Hopet do the detection.
    "parent_session_id",
    "agent_id",
    "agent_type",
    "subagent_id",
    "subagent_type",
    "transcript_path",
    "source"
]

var safePayload: [String: Any] = [:]
for path in allowedKeys {
    if var v = value(at: path, in: hookJson) {
        // Strip leading context tag blocks from the prompt field first, then apply the generic truncation. If it's all tags, fall back to the original,
        // so there's at least something to see.
        if path == "prompt", let s = v as? String {
            let stripped = stripLeadingContextTags(s)
            v = stripped.isEmpty ? s : stripped
        }
        if let s = v as? String, s.count > 256 {
            v = String(s.prefix(256))
        }
        safePayload[path] = v
    }
}

// MARK: - Stop hook: extract last assistant message
//
// When the Stop hook fires, send the opening of Claude's reply for this turn to Hopet so the default bubble's second line can show it.
// Lookup order:
//   1. If the stdin JSON directly carries `assistant_message` (exposed by some Claude Code versions), use it.
//   2. Otherwise parse the JSONL at `transcript_path`, scanning backwards for the last `type:"assistant"`
//      or `message.role:"assistant"` line, and concatenate the text of all `content[].type=="text"` blocks.
// Then trim → collapse newlines → truncate to 120 characters → write to safePayload["assistant_message"];
// EventRouter reads this field in the .stop branch and stores it in Session.lastAssistantMessage.
//
// All parse failures are silent: this is a fire-and-forget hook; better to show one line less in the bubble than block Claude.

func collectAssistantText(fromMessage msg: Any) -> String? {
    // Claude transcript lines commonly have two shapes:
    //   { "type": "assistant", "message": { "content": [...] } }
    //   { "type": "assistant", "content": [...] }
    let content: Any?
    if let m = msg as? [String: Any], let c = m["content"] {
        content = c
    } else {
        content = msg
    }
    guard let arr = content as? [[String: Any]] else {
        if let s = content as? String { return s }
        return nil
    }
    var pieces: [String] = []
    for block in arr {
        guard (block["type"] as? String) == "text",
              let text = block["text"] as? String else { continue }
        pieces.append(text)
    }
    let joined = pieces.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    return joined.isEmpty ? nil : joined
}

/// Read at most this many bytes from the end of the transcript. A single-session Claude transcript with tool_use / tool_result
/// is commonly 1-10 MiB; re-reading the whole file on every fsevents write adds 100ms+ × N on long sessions. This turn's end_turn
/// assistant text + the preceding user prompt are almost always within the last 1 MiB, so the read range is capped at that.
private let transcriptTailBudget: Int = 1 * 1024 * 1024

func lastAssistantText(fromTranscriptAt path: String) -> String? {
    guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? handle.close() }

    let size: UInt64
    do { size = try handle.seekToEnd() } catch { return nil }
    let readLen = Int(min(UInt64(transcriptTailBudget), size))
    let startOffset = size - UInt64(readLen)
    do { try handle.seek(toOffset: startOffset) } catch { return nil }
    guard let data = try? handle.read(upToCount: readLen),
          let raw = String(data: data, encoding: .utf8) else { return nil }

    // When the start lands mid-line, everything before the first '\n' is an incomplete JSON fragment; discard it. Keep the first line when reading from offset 0.
    let text: Substring
    if startOffset > 0, let firstNewline = raw.firstIndex(of: "\n") {
        text = raw[raw.index(after: firstNewline)...]
    } else {
        text = Substring(raw)
    }

    // JSONL: scan from the end backwards. Only accept an end_turn assistant that comes "after the last user prompt",
    // otherwise we might pick up a leftover end_turn from the previous turn (common when hopet-emit starts before this turn's assistant is flushed to disk).
    //
    // Scan termination:
    //   - assistant with stop_reason="end_turn": return that line's text.
    //   - user prompt line (not tool_result): return nil so the caller polls until this turn's end_turn lands.
    //   - intermediate stop_reason="tool_use" / tool_result / attachment / system, etc.: skip.
    let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
    for line in lines.reversed() {
        guard let lineData = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any]
        else { continue }
        let topType = obj["type"] as? String
        let messageDict = obj["message"] as? [String: Any]
        let role = messageDict?["role"] as? String

        // user line: either a real user prompt or an injected tool_result. Skip tool_result;
        // a real user prompt means this turn's end_turn isn't flushed yet, so give up immediately to trigger a retry.
        if topType == "user" && role == "user" {
            let content = messageDict?["content"]
            if let arr = content as? [[String: Any]] {
                let allToolResult = !arr.isEmpty && arr.allSatisfy { ($0["type"] as? String) == "tool_result" }
                if allToolResult { continue }
            }
            return nil
        }

        guard topType == "assistant" || role == "assistant" else { continue }
        let messageBlock: Any = messageDict ?? obj
        // stop_reason is usually nested in message; a few transcripts put it at the top level. Check both.
        let stopReason = (messageDict?["stop_reason"] as? String)
            ?? (obj["stop_reason"] as? String)
        guard stopReason == "end_turn" else { continue }
        if let extracted = collectAssistantText(fromMessage: messageBlock) {
            return extracted
        }
    }
    return nil
}

/// The Codex transcript format differs from Claude's (see comments in the parser below). Scans backwards
/// for the last assistant message with `phase == "final_answer"` and concatenates all
/// `output_text` blocks; hitting a user line (real user prompt) returns nil early so the caller retries.
func lastCodexAssistantText(fromTranscriptAt path: String) -> String? {
    guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? handle.close() }

    let size: UInt64
    do { size = try handle.seekToEnd() } catch { return nil }
    let readLen = Int(min(UInt64(transcriptTailBudget), size))
    let startOffset = size - UInt64(readLen)
    do { try handle.seek(toOffset: startOffset) } catch { return nil }
    guard let data = try? handle.read(upToCount: readLen),
          let raw = String(data: data, encoding: .utf8) else { return nil }

    let text: Substring
    if startOffset > 0, let firstNewline = raw.firstIndex(of: "\n") {
        text = raw[raw.index(after: firstNewline)...]
    } else {
        text = Substring(raw)
    }

    // Example Codex `rollout-*.jsonl` line shapes:
    //   { "timestamp": ..., "type": "response_item",
    //     "payload": { "type": "message", "role": "assistant",
    //                  "content": [{ "type": "output_text", "text": "..." }],
    //                  "phase": "final_answer" } }
    //   { "type": "event_msg", "payload": { "type": "task_started", ... } }
    //   { "type": "response_item",
    //     "payload": { "type": "message", "role": "user", "content": [...] } }
    //
    // Scan termination:
    //   - payload.role=="assistant" && payload.phase=="final_answer": return that line's text.
    //   - response_item with payload.role=="user": this turn's final_answer isn't flushed yet; return nil immediately so the caller retries.
    //   - event_msg / intermediate messages (including reasoning / tool_call): skip.
    let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
    for line in lines.reversed() {
        guard let lineData = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any]
        else { continue }
        guard (obj["type"] as? String) == "response_item",
              let payload = obj["payload"] as? [String: Any],
              (payload["type"] as? String) == "message"
        else { continue }
        let role = payload["role"] as? String
        if role == "user" {
            // Real user prompt line (Codex never uses tool_result in the user slot): this turn's final hasn't arrived.
            return nil
        }
        guard role == "assistant" else { continue }
        guard (payload["phase"] as? String) == "final_answer" else { continue }
        guard let content = payload["content"] as? [[String: Any]] else { continue }
        var pieces: [String] = []
        for block in content {
            guard (block["type"] as? String) == "output_text",
                  let t = block["text"] as? String else { continue }
            pieces.append(t)
        }
        let joined = pieces.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !joined.isEmpty { return joined }
    }
    return nil
}

/// Waits until the transcript has this turn's end_turn / final_answer line, then extracts the assistant text.
///
/// There's a millisecond (even second) lag between the Stop hook firing and the file flush, and it drifts with disk IO,
/// CLI version and system load. Fixed-interval polling is unreliable, so we watch file writes with fsevents,
/// re-read on each event, and return as soon as this turn's final state is found.
///
/// Flow:
/// 1. Read once synchronously right away (the common path when the transcript is already flushed).
/// 2. If nothing is found, open an fd + DispatchSource watching write/extend/delete/rename.
/// 3. After resume, read once more asynchronously (catch-up: covers events missed between register and file write).
/// 4. Wait on a semaphore with a timeout fallback (default 5s) - on abnormal paths lastAssistantMessage is better left empty
///    than hanging the Stop hook.
///
/// The event handler and catch-up read run on the same serial queue, and the settled flag is only modified
/// on that queue, so no extra lock is needed. `parser` is one of the Claude / Codex specific synchronous parsers.
func waitForLastAssistantText(transcriptPath: String, timeout: TimeInterval, parser: @escaping (String) -> String?) -> String? {
    if let found = parser(transcriptPath) {
        return found
    }

    let fd = open(transcriptPath, O_EVTONLY)
    guard fd >= 0 else { return nil }

    let queue = DispatchQueue(label: "hopet-emit.transcript-watch")
    let source = DispatchSource.makeFileSystemObjectSource(
        fileDescriptor: fd,
        eventMask: [.write, .extend, .delete, .rename],
        queue: queue
    )
    let sem = DispatchSemaphore(value: 0)
    var result: String? = nil
    var settled = false

    let tryReadAndSignal: () -> Void = {
        if settled { return }
        if let found = parser(transcriptPath) {
            result = found
            settled = true
            sem.signal()
        }
    }

    source.setEventHandler(handler: tryReadAndSignal)
    source.setCancelHandler { close(fd) }
    source.resume()

    // catch-up: if the flush completed between register/resume and the file write, no more write
    // events will reach the handler, so we must read once more proactively. Same serial queue, so it doesn't race the event handler.
    queue.async(execute: tryReadAndSignal)

    _ = sem.wait(timeout: .now() + timeout)
    source.cancel()
    return result
}

if eventRaw == "stop" {
    var raw: String? = stringify(value(at: "assistant_message", in: hookJson))
    if (raw ?? "").isEmpty,
       let tp = stringify(value(at: "transcript_path", in: hookJson)),
       !tp.isEmpty {
        let parser: (String) -> String? = toolRaw == "codex"
            ? lastCodexAssistantText(fromTranscriptAt:)
            : lastAssistantText(fromTranscriptAt:)
        raw = waitForLastAssistantText(transcriptPath: tp, timeout: 5.0, parser: parser)
    }
    if var msg = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !msg.isEmpty {
        // Collapse multiple lines into a single space: the UI's second line shows only the opening, so newlines wasting display length isn't worth it.
        msg = msg.split(whereSeparator: { $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if msg.count > 120 {
            msg = String(msg.prefix(120))
        }
        safePayload["assistant_message"] = msg
    }
}

// session_id resolution order: override > stdin.session_id > random
let sessionId: String = args.sessionIdOverride
    ?? (stringify(value(at: "session_id", in: hookJson)))
    ?? "anon-\(UUID().uuidString.prefix(8))"

let cwd: String? = stringify(value(at: "cwd", in: hookJson))

// Terminal identity: lets Hopet later find which Terminal/iTerm tab this is.
// Taken from environment variables inherited by the hook process + looking up the tty along the ppid chain.
let env = ProcessInfo.processInfo.environment
let termProgram = env["TERM_PROGRAM"]
// Apple Terminal uses TERM_SESSION_ID, iTerm2 uses ITERM_SESSION_ID.
let termSessionEnvId = env["ITERM_SESSION_ID"] ?? env["TERM_SESSION_ID"]

// tty: try stderr/stdout/stdin first (stdin of a hook is usually a pipe, but stderr is likely attached to the Terminal pty).
// On failure, walk up the ppid chain with ps.
func ttyOfFd(_ fd: Int32) -> String? {
    guard isatty(fd) != 0 else { return nil }
    guard let cstr = ttyname(fd) else { return nil }
    return String(cString: cstr)
}
var psTrace: [String] = []
func ttyViaPsChain() -> String? {
    var pid = getppid()
    var hops = 0
    while pid > 1, hops < 12 {
        let task = Process()
        task.launchPath = "/bin/ps"
        task.arguments = ["-o", "tty=,ppid=,comm=", "-p", "\(pid)"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()
        do { try task.run() } catch {
            psTrace.append("hop\(hops) pid=\(pid) launch failed: \(error)")
            return nil
        }
        task.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
        psTrace.append("hop\(hops) pid=\(pid) raw=\"\(trimmed)\"")
        let parts = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard parts.count >= 2 else { return nil }
        let tty = parts[0]
        if tty != "??" && !tty.isEmpty {
            return tty.hasPrefix("/dev/") ? tty : "/dev/\(tty)"
        }
        guard let nextPid = pid_t(parts[1]) else { return nil }
        pid = nextPid
        hops += 1
    }
    return nil
}
let tty = ttyOfFd(STDERR_FILENO)
       ?? ttyOfFd(STDOUT_FILENO)
       ?? ttyOfFd(STDIN_FILENO)
       ?? ttyViaPsChain()

// permission_ask uses the bidirectional request-response path and needs a requestId.
let needsResponse = (eventRaw == "permission_ask")
let requestId: String? = needsResponse ? UUID().uuidString : nil

// Subagent detection: mark as subagent if any detection field has a value, so Hopet drops it.
// Note: main agents also have transcript_path, so it can't be the sole criterion.
let subagentSignals = ["parent_session_id", "agent_id", "subagent_id", "subagent_type", "agent_type"]
let isSubagent = subagentSignals.contains { key in
    if let v = stringify(value(at: key, in: hookJson)), !v.isEmpty { return true }
    return false
}

// Top-level envelope
var envelope: [String: Any] = [
    "schema": 1,
    "sessionId": sessionId,
    "tool": toolRaw,
    "event": eventRaw,
    "timestamp": ISO8601DateFormatter().string(from: Date())
]
if let cwd { envelope["cwd"] = cwd }
if let termProgram { envelope["terminalApp"] = termProgram }
if let tty { envelope["terminalTty"] = tty }
if let termSessionEnvId { envelope["terminalSessionId"] = termSessionEnvId }
if !safePayload.isEmpty { envelope["payload"] = safePayload }
if let requestId { envelope["requestId"] = requestId }
if isSubagent { envelope["isSubagent"] = true }

guard let envelopeData = try? JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys]) else {
    exit(0)
}

// Debug log: append each emitted envelope to ~/.hopet/logs/emit-debug.log, for troubleshooting where hook stderr isn't visible.
do {
    let home = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
    let logDir = home + "/.hopet/logs"
    try? FileManager.default.createDirectory(atPath: logDir, withIntermediateDirectories: true)
    let logPath = logDir + "/emit-debug.log"
    let stamp = ISO8601DateFormatter().string(from: Date())
    var line = "\(stamp)  ttyDetect: stderrIsTTY=\(isatty(STDERR_FILENO)) stdoutIsTTY=\(isatty(STDOUT_FILENO)) stdinIsTTY=\(isatty(STDIN_FILENO)) tty=\(tty ?? "nil") termProgram=\(termProgram ?? "nil") termSessionEnvId=\(termSessionEnvId ?? "nil")\n"
    let envKeys = ["TERM_PROGRAM", "TERM_SESSION_ID", "ITERM_SESSION_ID", "TERM", "TTY",
                   "WINDOWID", "ALACRITTY_LOG", "WEZTERM_PANE", "VSCODE_INJECTION",
                   "LC_TERMINAL", "LC_TERMINAL_VERSION",
                   "SHELL", "USER", "HOME", "PATH"]
    var envSnapshot: [String] = []
    for k in envKeys {
        if let v = env[k] { envSnapshot.append("\(k)=\(v)") }
    }
    line += "  env: \(envSnapshot.joined(separator: " | "))\n"
    line += "  psChain:\n"
    for entry in psTrace {
        line += "    \(entry)\n"
    }
    line += "  envelope: " + (String(data: envelopeData, encoding: .utf8) ?? "<bin>") + "\n"
    if let data = line.data(using: .utf8) {
        if let fh = FileHandle(forWritingAtPath: logPath) {
            try? fh.seekToEnd()
            fh.write(data)
            try? fh.close()
        } else {
            FileManager.default.createFile(atPath: logPath, contents: data)
        }
    }
}

// MARK: - Send via Unix Domain Socket

let socketPath: String = {
    let home = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
    return home + "/.hopet/run/hopetd.sock"
}()

let fd = socket(AF_UNIX, SOCK_STREAM, 0)
guard fd >= 0 else { exit(0) }
defer { close(fd) }

var addr = sockaddr_un()
addr.sun_family = sa_family_t(AF_UNIX)
let pathBytes = Array(socketPath.utf8)
guard pathBytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { exit(0) }
withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
    ptr.withMemoryRebound(to: CChar.self, capacity: pathBytes.count + 1) { cptr in
        for (idx, b) in pathBytes.enumerated() {
            cptr[idx] = CChar(bitPattern: b)
        }
        cptr[pathBytes.count] = 0
    }
}

let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
let connectResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
        connect(fd, sa, addrLen)
    }
}
guard connectResult == 0 else { exit(0) }

// Length-prefixed frame (UInt32 BE) + JSON
var lengthBE = UInt32(envelopeData.count).bigEndian
let header = Data(bytes: &lengthBE, count: MemoryLayout<UInt32>.size)
var frame = Data()
frame.append(header)
frame.append(envelopeData)

frame.withUnsafeBytes { raw in
    var sent = 0
    while sent < frame.count {
        let result = write(fd, raw.baseAddress!.advanced(by: sent), frame.count - sent)
        if result <= 0 { break }
        sent += result
    }
}

// Not permission_ask: fire-and-forget, exit immediately.
guard needsResponse else { exit(0) }

// permission_ask path: block waiting for Hopet's decision, no local timeout -
// the user may be away for a long time before clicking the bubble; a timeout would only add "fake-alive buttons".
// When the Hopet process exits the socket closes, the read below hits EOF / an error, and emitDecision(nil)
// falls back to outputting `{}` so Claude uses its own UI.

func recvAll(_ fd: Int32, count: Int) -> Data? {
    var buf = [UInt8](repeating: 0, count: count)
    var got = 0
    while got < count {
        let n = buf.withUnsafeMutableBufferPointer { ptr -> Int in
            read(fd, ptr.baseAddress!.advanced(by: got), count - got)
        }
        if n <= 0 { return nil }
        got += n
    }
    return Data(buf)
}

/// Writes the hookSpecificOutput JSON expected by Claude's PermissionRequest to stdout.
///
/// - Regular permission: decision = "allow" | "deny", optionally with a reason (only deny uses message).
/// - AskUserQuestion answer: decision = "allow" with updatedInput; hookSpecificOutput.decision
///   looks like `{ behavior: "allow", updatedInput: { ...original tool_input, answers: { question: answer } } }`.
/// - Other cases (ask / timeout / parse failure): output {} so Claude uses its default UI.
func emitDecision(_ decision: String?, reason: String? = nil, updatedInput: Any? = nil) -> Never {
    guard let decision, decision == "allow" || decision == "deny" else {
        FileHandle.standardOutput.write(Data("{}".utf8))
        exit(0)
    }
    var decisionDict: [String: Any] = ["behavior": decision]
    if let reason, decision == "deny" { decisionDict["message"] = reason }
    if let updatedInput, decision == "allow" { decisionDict["updatedInput"] = updatedInput }
    let hookSpecific: [String: Any] = [
        "hookEventName": "PermissionRequest",
        "decision": decisionDict
    ]
    let payload: [String: Any] = ["hookSpecificOutput": hookSpecific]
    if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) {
        FileHandle.standardOutput.write(data)
    }
    exit(0)
}

guard let lengthBuf = recvAll(fd, count: 4) else { emitDecision(nil) }
let respLen = lengthBuf.withUnsafeBytes { raw -> UInt32 in
    raw.load(as: UInt32.self).bigEndian
}
guard respLen > 0, respLen < 1_000_000 else { emitDecision(nil) }
guard let body = recvAll(fd, count: Int(respLen)),
      let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
      let decision = obj["decision"] as? String else {
    emitDecision(nil)
}
emitDecision(
    decision,
    reason: obj["reason"] as? String,
    updatedInput: obj["updatedInput"]
)
