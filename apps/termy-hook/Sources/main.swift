// termy-hook — tiny CLI invoked by Claude Code via ~/.claude/settings.json
// hooks (or by Codex CLI via ~/.codex/config.toml hooks). Reads the hook
// event name from argv and the agent's JSON payload from stdin, slims the
// payload, and writes ONE JSON line to the termy daemon's Unix-domain
// socket at /tmp/termy-$UID.sock. Always exits 0 — must never hang or fail
// the calling agent.
//
// Usage forms:
//   termy-hook SessionStart                        # Claude Code (default)
//   termy-hook --agent codex PermissionRequest     # Codex CLI
//   termy-hook --agent claude SessionEnd           # explicit, equivalent to default
//   termy-hook --agent opencode AgentStatus        # opencode TUI plugin
//
// The `--agent` flag stamps the wire-level `agent` field so the daemon can
// dispatch on AgentKind. Defaulting to "claude-code" preserves existing
// CC installs without churn.

import Foundation
#if canImport(Darwin)
import Darwin
#endif

// MARK: - Config

/// 100ms write budget is fine for a compiled Swift binary (~5ms cold start).
/// Budget covers: connect + send + close.
let writeDeadline: TimeInterval = 0.1

// MARK: - Helpers

func socketPath() -> String {
    "/tmp/termy-\(getuid()).sock"
}

func slim(_ raw: [String: Any]) -> [String: Any] {
    HookCLI.slimMeta(raw)
}

/// Best-effort breadcrumb when send() can't deliver. Writes one line to
/// /tmp/termy-hook-debug.log, rate-limited by the OS's append semantics
/// (we don't ferry around state). Always silent on success.
///
/// Why this exists: send() used to fail invisibly (exit 0 either way),
/// so a stalled HookDaemon presented as "the dashboard mysteriously stops
/// updating" with no breadcrumb on either side of the socket. One log
/// line per failure is enough to diagnose ECONNREFUSED next time without
/// reaching for lsof.
func logSendFailure(_ reason: String, errno errnoValue: Int32 = 0) {
    let ts = ISO8601DateFormatter().string(from: Date())
    let pid = getpid()
    let suffix = errnoValue != 0 ? " errno=\(errnoValue)" : ""
    let line = "[\(ts)] termy-hook[\(pid)]: \(reason)\(suffix)\n"
    guard let data = line.data(using: .utf8) else { return }
    let fd = open("/tmp/termy-hook-debug.log", O_WRONLY | O_APPEND | O_CREAT, 0o600)
    guard fd >= 0 else { return }
    defer { close(fd) }
    _ = data.withUnsafeBytes { write(fd, $0.baseAddress, data.count) }
}

/// Connect + write + close, all under the deadline. Failures are logged
/// to /tmp/termy-hook-debug.log but never raised — the hook always exits 0.
func send(_ line: Data, to path: String) {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else {
        logSendFailure("socket() failed", errno: errno)
        return
    }
    defer { close(fd) }

    // Non-blocking so we can enforce a write deadline via select().
    let flags = fcntl(fd, F_GETFL, 0)
    _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = path.utf8CString
    guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
        logSendFailure("socket path too long: \(path)")
        return
    }
    withUnsafeMutablePointer(to: &addr.sun_path) { dest in
        dest.withMemoryRebound(to: CChar.self, capacity: bytes.count) { dst in
            _ = bytes.withUnsafeBufferPointer { src in
                memcpy(dst, src.baseAddress!, src.count)
            }
        }
    }
    let len = socklen_t(MemoryLayout<sockaddr_un>.size)

    // connect() may return EINPROGRESS on a non-blocking socket; wait on it
    // with select() bounded by our deadline.
    let connectResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { s in
            connect(fd, s, len)
        }
    }
    if connectResult != 0 && errno != EINPROGRESS {
        // ECONNREFUSED on a bound socket means the daemon's accept loop
        // has stopped servicing connections. ENOENT means the daemon
        // isn't running. Either way, leave a trail.
        logSendFailure("connect(\(path)) failed", errno: errno)
        return
    }
    if connectResult != 0 {
        var writeSet = fd_set()
        fdSetZero(&writeSet)
        fdSet(fd, &writeSet)
        var tv = timeval(
            tv_sec: Int(writeDeadline),
            tv_usec: Int32((writeDeadline - floor(writeDeadline)) * 1_000_000)
        )
        if select(fd + 1, nil, &writeSet, nil, &tv) <= 0 {
            logSendFailure("connect select timeout/err")
            return
        }
        var soErr: Int32 = 0
        var errLen = socklen_t(MemoryLayout<Int32>.size)
        _ = getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &errLen)
        if soErr != 0 {
            logSendFailure("connect SO_ERROR", errno: soErr)
            return
        }
    }

    // Write. Loop until all bytes sent or deadline hit.
    let start = Date()
    var remaining = line
    while !remaining.isEmpty {
        if Date().timeIntervalSince(start) > writeDeadline { return }
        let n = remaining.withUnsafeBytes { buf -> Int in
            guard let ptr = buf.baseAddress else { return -1 }
            return write(fd, ptr, remaining.count)
        }
        if n > 0 {
            remaining = remaining.subdata(in: n..<remaining.count)
        } else if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
            // Kernel buffer full; wait briefly.
            var ws = fd_set()
            fdSetZero(&ws)
            fdSet(fd, &ws)
            var tv = timeval(tv_sec: 0, tv_usec: 10_000)
            if select(fd + 1, nil, &ws, nil, &tv) <= 0 { return }
        } else {
            return
        }
    }
}

// fd_set helpers — Swift lacks the C macros.
func fdSetZero(_ set: UnsafeMutablePointer<fd_set>) {
    memset(set, 0, MemoryLayout<fd_set>.size)
}
func fdSet(_ fd: Int32, _ set: UnsafeMutablePointer<fd_set>) {
    let intOffset = Int(fd / 32)
    let bitOffset = fd % 32
    let mask: Int32 = 1 << bitOffset
    withUnsafeMutableBytes(of: &set.pointee.fds_bits) { bytes in
        let words = bytes.bindMemory(to: Int32.self)
        words[intOffset] |= mask
    }
}

// MARK: - main

guard let parsed = HookCLI.parse(CommandLine.arguments) else {
    // No event name; bail silently (the calling agent shouldn't invoke us this way).
    exit(0)
}
let eventName = parsed.event

// Antigravity CLI requires hook commands to output a valid JSON object on stdout.
if parsed.agent == "antigravity", let emptyJSON = "{}\n".data(using: .utf8) {
    try? FileHandle.standardOutput.write(contentsOf: emptyJSON)
}

// Read stdin with a tight timeout so we never block CC.
let stdinData: Data = {
    let handle = FileHandle.standardInput
    // availableData returns immediately with whatever's buffered; if CC fed us
    // a payload it's already there by the time we run.
    return handle.availableData
}()

let parsedStdin: [String: Any] = {
    guard !stdinData.isEmpty else { return [:] }
    if let obj = try? JSONSerialization.jsonObject(with: stdinData, options: [.allowFragments]) as? [String: Any] {
        return obj
    }
    return [:]
}()

let env = ProcessInfo.processInfo.environment
let paneId = env["TERMY_PANE_ID"]
let projectId = env["TERMY_PROJECT_ID"]

let meta = slim(parsedStdin)

var payload: [String: Any] = [
    "event": eventName,
    "pane_id": paneId as Any? ?? NSNull(),
    "project_id": projectId as Any? ?? NSNull(),
    "ts": Date().timeIntervalSince1970,
    "agent": parsed.agent,
    "meta": meta
]

// The hook's own stdio is piped. A terminal-attached parent (e.g.
// codex --no-daemon) has a pane-scoped environment even when Codex
// runs with -C or resumes a conversation in a different directory.
if parsed.agent == "codex" {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    if proc_pidinfo(getppid(), PROC_PIDTBSDINFO, 0, &info, size) == size {
        payload["codex_parent_has_tty"] = info.pbi_flags & UInt32(PROC_FLAG_CONTROLT) != 0
    }
}

guard let line = try? JSONSerialization.data(withJSONObject: payload, options: [.withoutEscapingSlashes]) else {
    exit(0)
}
var withNewline = line
withNewline.append(0x0A)

send(withNewline, to: socketPath())
exit(0)
