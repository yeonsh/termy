// ForegroundProcessWatcher.swift
//
// Per-pane poller that watches which binary owns the foreground process
// group of each pane's PTY, and synthesizes SessionStart / SessionEnd
// events when known agent CLIs (`claude`, `codex`, `agy`, `opencode`, `pi`) enter
// or leave that foreground PG.
//
// Why we need this:
//   - Codex CLI has no native `SessionEnd` hook event. When the user types
//     `/exit` and lands back at a bare shell prompt, no hook fires — the
//     pane's chip would freeze on its last state (THINK/WAIT/IDLE).
//   - It also covers the bookend transitions for any agent that ships
//     without hooks at all (Aider, Gemini CLI, future `claude` versions).
//
// Approach (kernel signal, not screen scraping):
//   - `tcgetpgrp(masterFd)` returns the foreground process group of the
//     PTY. The pgrp ID equals the PID of the pgrp leader, so we can
//     `proc_name(pid)` to discover the binary.
//   - When the leader's name flips between a known agent and the shell
//     (or any other non-agent binary), we synthesize the right hook event.
//
// Limitations (acceptable for v1):
//   - Polling cadence is 1 Hz; if a user runs `claude` for <1s it may go
//     unobserved. State machine + real hooks correct the steady state.
//   - Pipelines (`claude | tee`) put `tee` in the foreground; we won't
//     see claude. If users hit this we add path-based detection later.

import Foundation
#if canImport(Darwin)
import Darwin
#endif

actor ForegroundProcessWatcher {
    static let shared = ForegroundProcessWatcher()

    /// 1-second tick is responsive enough for chip-state UX and cheap
    /// even with 32 panes (a `tcgetpgrp` + `proc_name` pair is two
    /// syscalls; 64 syscalls/sec is rounding error).
    private static let tickInterval: TimeInterval = 1.0

    private weak var daemon: HookDaemon?
    private var entries: [String: Entry] = [:]
    private var tickTask: Task<Void, Never>?

    private struct Entry {
        /// Where the foreground comes from. A local pane's PTY is polled with
        /// syscalls; an hc pane has no PTY in termy, so herdr-core's
        /// `foreground` events push the latest classification instead and
        /// each tick reads that value as "detected".
        enum Source {
            case pty(masterFd: Int32, shellPid: pid_t)
            case pushed(AgentKind?, localCwd: String?)
        }

        var source: Source
        let projectId: String?
        /// Last classification we observed — `nil` means "shell or other
        /// non-agent process is in the foreground". Transitions in or out
        /// of `nil` drive synthetic events.
        var lastDetected: AgentKind?
    }

    init() {}

    // MARK: - Lifecycle

    func start(daemon: HookDaemon) {
        self.daemon = daemon
        guard tickTask == nil else { return }
        tickTask = Task.detached(priority: .background) { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.tickInterval * 1_000_000_000))
                await self?.tick()
            }
        }
    }

    func stop() {
        tickTask?.cancel()
        tickTask = nil
    }

    // MARK: - Pane registration

    func register(paneId: String, masterFd: Int32, shellPid: pid_t, projectId: String?) {
        entries[paneId] = Entry(
            source: .pty(masterFd: masterFd, shellPid: shellPid),
            projectId: projectId,
            lastDetected: nil
        )
    }

    /// hc pane: no PTY to poll. `updatePushed` supplies what each tick sees.
    func registerPushed(paneId: String, projectId: String?) {
        entries[paneId] = Entry(source: .pushed(nil, localCwd: nil), projectId: projectId, lastDetected: nil)
    }

    /// Latest agent classification from an hc `foreground` event. The next
    /// tick turns a change into the same synthetic events and Codex
    /// reconcile a local pane gets. Ignored for unknown or local panes.
    func updatePushed(paneId: String, agent: AgentKind?, localCwd: String?) {
        guard var entry = entries[paneId], case .pushed = entry.source else { return }
        entry.source = .pushed(agent, localCwd: localCwd)
        entries[paneId] = entry
    }

    func unregister(paneId: String) {
        entries.removeValue(forKey: paneId)
    }

    /// The shared Codex server inherits one shell's environment for every
    /// client. Only a local foreground Codex can own a hook on our socket.
    func codexWorkingDirectories() -> [String: String] {
        entries.compactMapValues { entry in
            switch entry.source {
            case .pushed(let agent, let cwd):
                return agent == .codex ? cwd : nil
            case .pty(let fd, let shell):
                guard let pid = Self.foregroundProcessGroupLeader(masterFd: fd, shellPid: shell),
                      Self.agentKind(pid: pid) == .codex else { return nil }
                return Self.processCwd(pid: pid)
            }
        }
    }

    // MARK: - Polling

    private func tick() async {
        for (paneId, entry) in entries {
            let detected = detectedAgent(entry.source)
            guard detected != entry.lastDetected else { continue }
            let edges = ForegroundEdges.transition(from: entry.lastDetected, to: detected)

            // Edge: we left the previous agent (or first transition).
            if edges.end {
                await daemon?.postSyntheticSessionEnd(
                    paneId: paneId,
                    projectId: entry.projectId
                )
            }
            // Edge: we entered a new agent.
            if let next = edges.start {
                await daemon?.postSyntheticSessionStart(
                    paneId: paneId,
                    projectId: entry.projectId,
                    agent: next
                )
            }

            // Re-read after the awaits: a pushed value that arrived meanwhile
            // must survive, and an entry unregistered meanwhile stays gone.
            if var current = entries[paneId] {
                current.lastDetected = detected
                entries[paneId] = current
            }
        }

        for (paneId, entry) in entries where entry.lastDetected == .codex {
            await daemon?.reconcileCodexForeground(paneId: paneId)
        }
    }

    private func detectedAgent(_ source: Entry.Source) -> AgentKind? {
        switch source {
        case .pty(let masterFd, let shellPid):
            return currentForegroundAgent(masterFd: masterFd, shellPid: shellPid)
        case .pushed(let agent, _):
            return agent
        }
    }

    /// Read the foreground PG of `masterFd`, look up the PG leader, and
    /// classify it. Returns `nil` for the shell prompt, for unknown binaries
    /// (vim, less, etc.), and on syscall failure.
    private func currentForegroundAgent(masterFd: Int32, shellPid: pid_t) -> AgentKind? {
        guard let pid = Self.foregroundProcessGroupLeader(masterFd: masterFd, shellPid: shellPid)
        else { return nil }
        return Self.agentKind(pid: pid)
    }

    private static func agentKind(pid: pid_t) -> AgentKind? {
        guard let name = processName(pid: pid) else { return nil }
        return classifyAgent(processName: name, arguments: processArguments(pid: pid) ?? [])
    }

    /// PID of the PTY's foreground process-group leader, or nil when the
    /// shell itself owns the foreground (or on syscall failure). The pgrp ID
    /// equals the leader's PID. Static so `Pane` can call it synchronously
    /// on the main actor for the update-relaunch capture.
    static func foregroundProcessGroupLeader(masterFd: Int32, shellPid: pid_t) -> pid_t? {
        let fgPgrp = tcgetpgrp(masterFd)
        guard fgPgrp > 0 else { return nil }
        // If the foreground PG is the shell's own PG, no agent is running.
        // (Shell-builtins still run in the shell's PG, hence comparing PG
        // and not "exact PID == shell".)
        let shellPgrp = getpgid(shellPid)
        if shellPgrp > 0 && shellPgrp == fgPgrp { return nil }
        return fgPgrp
    }

    // MARK: - Pure helpers (testable)

    /// Classify a foreground process using both its executable name and argv.
    ///
    /// Homebrew / npm installs often launch Codex through a Node shebang, so
    /// Darwin reports the foreground PG leader as `node` instead of `codex`.
    /// The hook stream corrects state once the user submits a prompt, but the
    /// dashboard should show the pane as soon as Codex is launched. For known
    /// JS runtimes, inspect argv for a real Codex/Claude CLI entrypoint.
    ///
    /// Native Claude Code installs as a symlink to a version-named file
    /// (`~/.local/bin/claude -> .../versions/2.1.296`). `proc_name` then reports
    /// the file's basename ("2.1.296") while argv[0] keeps the name the user
    /// typed ("claude"), so other processes fall back to argv[0] only.
    static func classifyAgent(processName: String, arguments: [String]) -> AgentKind? {
        if let direct = classifyAgent(by: processName) {
            return direct
        }
        if isJavaScriptRuntime(processName) {
            return agentEntrypoint(in: arguments)?.kind
        }
        // argv[0] only: scanning other arguments would make
        // `less /tmp/claude-notes.md` look like claude.
        guard let argv0 = arguments.first else { return nil }
        return classifyAgent(by: (argv0 as NSString).lastPathComponent)
    }

    /// Map a process basename / executable name to a known agent.
    /// Lowercase comparison so `Codex`, `codex-cli`, `agy`, etc. all match.
    static func classifyAgent(by name: String) -> AgentKind? {
        let normalized = name.lowercased()
        // Check codex first because some users alias `claude → codex` for
        // experimentation; we trust the actual binary name, not the alias.
        if normalized == "codex" || normalized.hasPrefix("codex-") {
            return .codex
        }
        if normalized == "agy"
            || normalized.hasPrefix("agy-")
            || normalized == "antigravity-cli"
            || normalized.hasPrefix("antigravity-cli-") {
            return .antigravity
        }
        if normalized == "opencode" || normalized.hasPrefix("opencode-") {
            return .opencode
        }
        if normalized == "pi" { return .pi }
        if normalized == "claude" || normalized.hasPrefix("claude-") {
            return .claude
        }
        return nil
    }

    private static func isJavaScriptRuntime(_ name: String) -> Bool {
        let normalized = name.lowercased()
        return normalized == "node"
            || normalized == "nodejs"
            || normalized == "bun"
            || normalized == "deno"
    }

    /// Find the argument that names the agent CLI — `argv[0]` for a native
    /// binary, the script path after `node` / `bun` / `deno` for JS
    /// launchers. Shared with `AgentResumeFlags`, which keeps only the
    /// arguments after the entrypoint.
    static func agentEntrypoint(in arguments: [String]) -> (index: Int, kind: AgentKind)? {
        for (index, argument) in arguments.enumerated() {
            let normalized = argument.lowercased()
            let basename = (normalized as NSString).lastPathComponent
            if basename == "codex"
                || basename.hasPrefix("codex-")
                || normalized.contains("@openai/codex") {
                return (index, .codex)
            }
            if basename == "agy"
                || basename.hasPrefix("agy-")
                || basename == "antigravity-cli"
                || basename.hasPrefix("antigravity-cli-") {
                return (index, .antigravity)
            }
            if basename == "opencode" || basename.hasPrefix("opencode-") {
                return (index, .opencode)
            }
            // `pi`는 짧은 이름이라 argv[0]에서만 받는다. 그 밖의 위치는 npm 패키지 경로일 때만 인정한다.
            if (basename == "pi" && index == 0)
                || normalized.contains("@earendil-works/pi-coding-agent") {
                return (index, .pi)
            }
            if basename == "claude"
                || basename.hasPrefix("claude-")
                || normalized.contains("@anthropic-ai/claude-code") {
                return (index, .claude)
            }
        }
        return nil
    }

    /// libproc's `proc_name` returns the basename (not full path) of the
    /// executable for a PID, truncated to ~16 chars. Returns nil if the
    /// PID has gone away or the syscall fails.
    static func processName(pid: pid_t) -> String? {
        #if canImport(Darwin)
        var buf = [CChar](repeating: 0, count: 256)
        let n = buf.withUnsafeMutableBufferPointer { ptr in
            proc_name(pid, ptr.baseAddress, UInt32(ptr.count))
        }
        guard n > 0 else { return nil }
        return String(cString: buf)
        #else
        return nil
        #endif
    }

    /// Read argv for a process using macOS's KERN_PROCARGS2 sysctl. Returns
    /// nil if the process has exited, access is denied, or the buffer format
    /// is not the expected argc + exec-path + argv layout.
    static func processArguments(pid: pid_t) -> [String]? {
        #if canImport(Darwin)
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0,
              size > MemoryLayout<Int32>.size
        else { return nil }

        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, u_int(mib.count), &buffer, &size, nil, 0) == 0,
              size > MemoryLayout<Int32>.size
        else { return nil }

        let argc = buffer.withUnsafeBytes { raw -> Int32 in
            raw.load(as: Int32.self)
        }
        guard argc > 0 else { return [] }

        var offset = MemoryLayout<Int32>.size
        // Skip exec path.
        while offset < size, buffer[offset] != 0 {
            offset += 1
        }
        // Skip separator NULs before argv[0].
        while offset < size, buffer[offset] == 0 {
            offset += 1
        }

        var arguments: [String] = []
        arguments.reserveCapacity(Int(argc))
        for _ in 0..<argc {
            guard offset < size else { break }
            let start = offset
            while offset < size, buffer[offset] != 0 {
                offset += 1
            }
            if offset > start,
               let arg = String(bytes: buffer[start..<offset], encoding: .utf8) {
                arguments.append(arg)
            }
            while offset < size, buffer[offset] == 0 {
                offset += 1
            }
        }
        return arguments
        #else
        return nil
        #endif
    }

    /// The process's current working directory via
    /// `proc_pidinfo(PROC_PIDVNODEPATHINFO)`. Returns nil if the process is
    /// gone or the call fails. Used instead of the pane's OSC 7 cwd, which
    /// only updates when the user's shell config emits it.
    static func processCwd(pid: pid_t) -> String? {
        #if canImport(Darwin)
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else {
            return nil
        }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { raw in
            String(cString: raw.baseAddress!.assumingMemoryBound(to: CChar.self))
        }
        return path.isEmpty ? nil : path
        #else
        return nil
        #endif
    }
}

/// Synthetic session edges for one change in a pane's detected foreground
/// agent: leaving an agent ends its session, entering one starts a session.
/// A switch from one agent straight to another does both.
enum ForegroundEdges {
    static func transition(from prior: AgentKind?, to detected: AgentKind?) -> (end: Bool, start: AgentKind?) {
        guard prior != detected else { return (false, nil) }
        return (prior != nil, detected)
    }
}
