import XCTest
@testable import termy

final class CodexHookRoutingTests: XCTestCase {
    private let cwd = "/projects/example-timer"

    private func hook(_ kind: HookEventKind = .stop, pane: String? = "old", session: String = "timer-session",
                      agent: String = "codex", hasTTY: Bool? = false) throws -> Data {
        try JSONEncoder().encode(HookEvent(event: kind, paneId: pane, projectId: "example-notes", ts: 1,
                                           agent: agent, meta: .init(sessionId: session, cwd: cwd),
                                           codexParentHasTTY: hasTTY))
    }

    private func watcher() async -> ForegroundProcessWatcher {
        let watcher = ForegroundProcessWatcher()
        await watcher.registerPushed(paneId: "timer", projectId: "example-timer")
        await watcher.updatePushed(paneId: "timer", agent: .codex, localCwd: cwd)
        return watcher
    }

    func test_sharedServerRoutesPromptAndStopToLiveCodexPane() async throws {
        let daemon = HookDaemon.testInstance()
        let watcher = await watcher()
        await watcher.registerPushed(paneId: "old", projectId: "example-notes")
        await watcher.updatePushed(paneId: "old", agent: .codex, localCwd: "/docs/example-notes")
        await watcher.registerPushed(paneId: "sibling", projectId: "example-timer")
        await watcher.updatePushed(paneId: "sibling", agent: .opencode, localCwd: cwd)
        await daemon.postSyntheticSessionStart(paneId: "timer", projectId: "before-cd", agent: .codex)
        await daemon.decodeAndIngest(try hook(.userPromptSubmit), watcher: watcher)
        let thinking = await daemon.snapshot(paneId: "timer")
        XCTAssertEqual(thinking?.state, .thinking)
        await daemon.decodeAndIngest(try hook(), watcher: watcher)
        let waiting = await daemon.snapshot(paneId: "timer")
        XCTAssertEqual(waiting?.paneId, "timer")
        XCTAssertEqual(waiting?.projectId, "example-timer")
        XCTAssertEqual(waiting?.lastSessionId, "timer-session")
        XCTAssertEqual(waiting?.waitSource, .turnEnd)
        let old = await daemon.snapshot(paneId: "old")
        XCTAssertNil(old)
    }

    func test_sameDirectoryUsesBoundSessionAndDoesNotGuessForUnknownSession() async throws {
        let daemon = HookDaemon.testInstance()
        let watcher = await watcher()
        await daemon.decodeAndIngest(try hook(.userPromptSubmit), watcher: watcher)
        await watcher.registerPushed(paneId: "other", projectId: "example-timer")
        await watcher.updatePushed(paneId: "other", agent: .codex, localCwd: cwd)
        await daemon.decodeAndIngest(try hook(pane: "other"), watcher: watcher)
        await daemon.decodeAndIngest(try hook(session: "unknown"), watcher: watcher)
        await daemon.decodeAndIngest(try hook(pane: "other", session: "unbound"), watcher: watcher)
        let timer = await daemon.snapshot(paneId: "timer")
        XCTAssertEqual(timer?.waitSource, .turnEnd)
        XCTAssertEqual(timer?.lastSessionId, "timer-session")
        let other = await daemon.snapshot(paneId: "other")
        let stale = await daemon.snapshot(paneId: "old")
        XCTAssertNil(other)
        XCTAssertNil(stale)
    }

    func test_unregisteredRemoteAndOutsideHooksCannotCreatePhantomPanes() async throws {
        let daemon = HookDaemon.testInstance()
        let watcher = await watcher()
        await daemon.decodeAndIngest(try hook(pane: nil), watcher: watcher)
        await watcher.unregister(paneId: "timer")
        await watcher.registerPushed(paneId: "remote", projectId: "timer@remote")
        await watcher.updatePushed(paneId: "remote", agent: .codex, localCwd: nil)
        await daemon.decodeAndIngest(try hook(), watcher: watcher)
        for id in ["timer", "old", "remote"] {
            let snapshot = await daemon.snapshot(paneId: id)
            XCTAssertNil(snapshot)
        }
    }

    func test_stopCannotStealPaneFromAnotherSession() async throws {
        let daemon = HookDaemon.testInstance()
        let watcher = await watcher()
        await daemon.decodeAndIngest(try hook(.userPromptSubmit), watcher: watcher)
        await daemon.decodeAndIngest(try hook(session: "late"), watcher: watcher)
        let timer = await daemon.snapshot(paneId: "timer")
        XCTAssertEqual(timer?.lastSessionId, "timer-session")
        XCTAssertEqual(timer?.state, .thinking)
    }

    func test_terminalAttachedCodexKeepsDirectPaneForDifferentWorkingDirectory() async throws {
        let daemon = HookDaemon.testInstance()
        await daemon.decodeAndIngest(try hook(pane: "direct", hasTTY: true), watcher: await watcher())
        let direct = await daemon.snapshot(paneId: "direct")
        let timer = await daemon.snapshot(paneId: "timer")
        XCTAssertEqual(direct?.waitSource, .turnEnd)
        XCTAssertEqual(direct?.projectId, "example-timer")
        XCTAssertNil(timer)
    }

    func test_olderHookIgnoresStaleBindingInDifferentDirectory() async throws {
        let daemon = HookDaemon.testInstance()
        let watcher = await watcher()
        await watcher.registerPushed(paneId: "old", projectId: "example-notes")
        await watcher.updatePushed(paneId: "old", agent: .codex, localCwd: "/docs/example-notes")
        await daemon.injectSnapshot {
            var old = PaneSnapshot.empty(paneId: "old", projectId: "example-notes", agentKind: .codex)
            old.lastSessionId = "timer-session"
            return old
        }
        await daemon.decodeAndIngest(try hook(hasTTY: nil), watcher: watcher)
        let timer = await daemon.snapshot(paneId: "timer")
        XCTAssertEqual(timer?.waitSource, .turnEnd)
        let old = await daemon.snapshot(paneId: "old")
        XCTAssertEqual(old?.state, .initializing)
    }

    func test_nonCodexHooksKeepOriginalPane() async throws {
        let daemon = HookDaemon.testInstance()
        await daemon.decodeAndIngest(try hook(agent: "claude-code"), watcher: await watcher())
        let original = await daemon.snapshot(paneId: "old")
        XCTAssertEqual(original?.agentKind, .claude)
        XCTAssertEqual(original?.projectId, "example-notes")
    }
}
