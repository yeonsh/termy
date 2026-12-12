// TermyTerminalView.swift
//
// Subclass of SwiftTerm's `LocalProcessTerminalView` that owns CMD+click URL
// activation directly. SwiftTerm's built-in handler underlines a hovered URL
// correctly (.hoverWithModifier), but its `mouseUp → linkForClick →
// requestOpenLink` path wasn't firing in practice here. Rather than fight
// SwiftTerm's internal state machine, we install a process-local NSEvent
// monitor and resolve the URL ourselves via the public
// `Terminal.link(at:mode:)` API, then hand it to NSWorkspace. The event is
// consumed only when we actually open a URL; otherwise it propagates
// normally so selection, mouse-reporting, etc. keep working.
//
// Cmd+click on a markdown, text, PDF or image file path (`docs/spec.md`, `./x.pdf:12`, …) opens
// it in a preview window instead: `linkClickAction` resolves the path
// against the pane's cwd candidates and the Pane opens the preview.

import AppKit
import Carbon.HIToolbox
import CoreText
import SwiftTerm

/// What a Cmd+click on a terminal link does.
enum LinkClickAction: Equatable {
    case preview(URL)
    case beep
    case openURL(URL)
    case ignore
}

final class TermyTerminalView: LocalProcessTerminalView {
    /// SwiftTerm's `TerminalOptions.default.scrollback` is 500 lines, which
    /// truncates a single `codex` reasoning dump. Bumped to match iTerm2 /
    /// Alacritty's default; applied per-instance via `changeScrollback`
    /// because `LocalProcessTerminalView` doesn't expose an options-injection
    /// initializer.
    private static let scrollbackLines = 10_000

    /// Set by Pane after construction — used to attribute PTY-byte pings
    /// to the right snapshot inside HookDaemon. nil before assignment.
    var paneId: String?

    // `nonisolated(unsafe)` so `deinit` (nonisolated) can read it. The monitor
    // is only written once during init on the main thread; removeMonitor is
    // safe to call from any thread.
    nonisolated(unsafe) private var linkClickMonitor: Any?

    // Counter, not bool, so nested freezes balance correctly if Workspace ever
    // grows another batched relayout site.
    private var sizePropagationFreezeDepth = 0
    private var pendingSizeWhileFrozen: NSSize?

    /// Suppress `setFrameSize` propagation (which SwiftTerm couples to
    /// `processSizeChange` → `terminal.resize` → TIOCSWINSZ) for the duration
    /// of a Workspace relayout transaction. Without this, the intermediate
    /// narrow frames AppKit produces while NSSplitView reparents arranged
    /// subviews would each fire SIGWINCH at the child PTY, and TUI clients
    /// like Claude Code redraw their splash at the smallest size they see.
    /// Pair every call with `thawSizePropagation()`.
    func freezeSizePropagation() {
        sizePropagationFreezeDepth += 1
    }

    func thawSizePropagation() {
        guard sizePropagationFreezeDepth > 0 else { return }
        sizePropagationFreezeDepth -= 1
        guard sizePropagationFreezeDepth == 0 else { return }
        if let pending = pendingSizeWhileFrozen {
            pendingSizeWhileFrozen = nil
            applyFrameSize(pending)
        } else {
            reportGridIfChanged()
        }
    }

    /// hc pane 전용. nil이 아니면 사용자 입력(키, 붙여넣기, 마우스, `send(txt:)`)이
    /// local process 대신 여기로 간다. local pane은 nil이라 동작이 그대로다.
    var remoteInput: ((ArraySlice<UInt8>) -> Void)?

    /// hc pane 전용. freeze 중이 아닐 때 터미널 cols/rows가 바뀌면(thaw로 미뤄진
    /// 크기가 적용될 때 포함) 불린다. HcPaneBackend가 RESIZE frame을 보내는 데 쓴다.
    var onGridSizeChanged: ((_ cols: Int, _ rows: Int) -> Void)?

    override func send(source: TerminalView, data: ArraySlice<UInt8>) {
        if let id = paneId, InterruptKey.isStandaloneInterrupt(data) {
            Task { await HookDaemon.shared.recordInterruptKey(paneId: id) }
        }
        if let remoteInput {
            remoteInput(data)
        } else {
            super.send(source: source, data: data)
        }
    }

    /// hc가 보낸 출력. `dataReceived`와 같은 부수 효과를 낸다.
    func receiveRemote(_ bytes: ArraySlice<UInt8>) {
        feed(byteArray: bytes)
        if let on = inBandResizeScanner.scan(bytes) {
            inBandResizeReports = on
            if on { sendInBandResizeReport() }   // 켜자마자 지금 크기를 한 번 알린다(Ghostty와 같다)
        }
        afterOutput()
    }

    /// local pane 전용. 프로그램의 OSC 7501 질의에 herdr-core처럼 답하고, 보고를 `onStatus`로 넘긴다(nil = 보고 끝).
    /// hc pane에서는 부르지 않는다: core가 이미 답하므로 termy까지 답하면 두 번째 답이 프로그램 입력으로 들어간다.
    /// `accepts`는 지금 PTY foreground가 agent인지다. 아니면(ssh, hc attach 등) 질의에 답하지 않고 보고도 버린다.
    /// 끝(nil) 보고는 항상 넘겨도 해롭지 않다.
    func enableProgramStatusReports(accepts: @escaping () -> Bool, onStatus: @escaping (HcStatus?) -> Void) {
        terminal.registerOscHandler(code: ProgramStatusOSC.code) { [weak self] payload in
            switch ProgramStatusOSC.parse(payload) {
            case .probe:
                if accepts() { self?.terminal.sendResponse(text: ProgramStatusOSC.probeReply) }
            case .status(let status):
                if status == nil || accepts() { onStatus(status) }
            case .ignored:
                break
            }
        }
    }

    /// hc pane에서 프로그램이 mode 2048을 켰는지. 켜져 있으면 grid가 바뀔 때마다 크기 알림을 입력으로 보낸다.
    /// 왜 termy가 보내야 하는지는 `InBandResizeModeScanner` 참고.
    private var inBandResizeScanner = InBandResizeModeScanner()
    private var inBandResizeReports = false

    private func sendInBandResizeReport() {
        guard let remoteInput else { return }
        remoteInput(ArraySlice(InBandResizeModeScanner.report(
            cols: terminal.cols, rows: terminal.rows,
            widthPixels: Int(frame.width), heightPixels: Int(frame.height)
        )))
    }

    // thaw 경로는 super.setFrameSize를 직접 부르므로(self.setFrameSize 재진입 없음)
    // 크기 변경은 두 경로가 공유하는 이 함수를 거친다.
    private func applyFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        reportGridIfChanged()
    }

    override func setFrameSize(_ newSize: NSSize) {
        if sizePropagationFreezeDepth > 0 {
            // Capture the latest desired size; apply it (and let SwiftTerm push
            // it to the PTY) once the transaction thaws. Skipping super here
            // also skips processSizeChange — that's the whole point.
            pendingSizeWhileFrozen = newSize
            // The frame itself still follows, through NSView's own
            // implementation so SwiftTerm's grid stays put. AppKit skips
            // `setFrame:` when the layout engine's rect equals the current
            // frame; with the frame held at its pre-freeze size, a pane
            // squeezed and restored within one layout pass (129×54 → 129×1 →
            // 129×54) never got the restoring call, the thaw applied the
            // squeezed size, and the next pass restored it — a SIGWINCH pair
            // that left Claude Code showing only its status line.
            Self.nsViewSetFrameSize(self, #selector(NSView.setFrameSize(_:)), newSize)
            return
        }
        applyFrameSize(newSize)
    }

    /// `-[NSView setFrameSize:]` itself, bypassing SwiftTerm's override (which
    /// resizes the grid and, for a local pane, the PTY).
    private static let nsViewSetFrameSize: @convention(c) (NSView, Selector, NSSize) -> Void = {
        let imp = class_getMethodImplementation(NSView.self, #selector(NSView.setFrameSize(_:)))
        return unsafeBitCast(imp, to: (@convention(c) (NSView, Selector, NSSize) -> Void).self)
    }()

    private var lastReportedGrid: (cols: Int, rows: Int)?

    /// grid 변경을 `onGridSizeChanged`로 알리는 단일 통로. frame 변경뿐 아니라
    /// 글꼴/줄 간격 변경도 grid를 바꾸는데, process가 없는 hc pane에서는 SwiftTerm이
    /// 그 변화를 알리지 않으므로 여기서 직접 비교한다. freeze 중에는 보류하고 thaw에서 알린다.
    func reportGridIfChanged() {
        guard sizePropagationFreezeDepth == 0 else { return }
        let now = (cols: terminal.cols, rows: terminal.rows)
        if let last = lastReportedGrid, last == now { return }
        lastReportedGrid = now
        onGridSizeChanged?(now.cols, now.rows)
        if inBandResizeReports { sendInBandResizeReport() }
    }

    /// 글꼴 변경 후 grid 변화까지 알린다. Pane의 `terminal.font =` 대신 쓴다.
    func setTerminalFont(_ font: NSFont) {
        self.font = font
        reportGridIfChanged()
    }

    override var lineSpacing: CGFloat {
        didSet { reportGridIfChanged() }
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        terminal.changeScrollback(Self.scrollbackLines)
        lastReportedGrid = (terminal.cols, terminal.rows)
        installLinkClickMonitor()
        installSelectionClearMonitor()
        installControlKeyRetargetMonitor()
        installShiftReturnMonitor()
        installOptionArrowMonitor()
        installScrollWheelMonitor()
        registerForDraggedTypes([.fileURL])
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        terminal.changeScrollback(Self.scrollbackLines)
        installLinkClickMonitor()
        installSelectionClearMonitor()
        installControlKeyRetargetMonitor()
        installShiftReturnMonitor()
        installOptionArrowMonitor()
        installScrollWheelMonitor()
        registerForDraggedTypes([.fileURL])
    }

    deinit {
        if let linkClickMonitor {
            NSEvent.removeMonitor(linkClickMonitor)
        }
        if let selectionClearMonitor {
            NSEvent.removeMonitor(selectionClearMonitor)
        }
        if let selectionReportingRestoreMonitor {
            NSEvent.removeMonitor(selectionReportingRestoreMonitor)
        }
        if let controlKeyRetargetMonitor {
            NSEvent.removeMonitor(controlKeyRetargetMonitor)
        }
        if let shiftReturnMonitor {
            NSEvent.removeMonitor(shiftReturnMonitor)
        }
        if let optionArrowMonitor {
            NSEvent.removeMonitor(optionArrowMonitor)
        }
        if let scrollWheelMonitor {
            NSEvent.removeMonitor(scrollWheelMonitor)
        }
    }

    // Under a TUI that captures the mouse (Claude Code fullscreen, tmux,
    // vim, …) SwiftTerm forwards clicks to the child, which selects text
    // itself. Only that selection survives scrolling: the child scrolls by
    // redrawing the screen, and SwiftTerm drops its own cell-based selection
    // on the next write while reporting is on (`feedPrepare`). termy used to
    // turn reporting off for every click so drags always selected natively;
    // under Claude Code fullscreen that selection vanished on the first
    // wheel tick. Shift+drag still selects natively (SwiftTerm 1.20 bypasses
    // reporting for Shift, 551bfcc).
    //
    // Cmd+click is the one press termy keeps from the child: it opens links
    // (`installLinkClickMonitor`), and the link monitor swallows the mouseUp,
    // which would leave the child holding a press with no release. For those
    // we flip `allowMouseReporting` off and restore it on the matching
    // mouseUp. This was built as a monitor because SwiftTerm f37922e kept
    // `selection` internal and `mouseDown` non-`open`; 1.20 opens both
    // (b4b78a3, 86456ca), so an override is now possible.
    nonisolated(unsafe) private var selectionClearMonitor: Any?
    nonisolated(unsafe) private var selectionReportingRestoreMonitor: Any?
    nonisolated(unsafe) private var reportingWasOverriddenForClick: Bool = false

    /// Fired on every left-mouse-down inside this view's bounds (any click
    /// count). Pane wires this to its own `onPaneClicked` callback so
    /// Workspace can focus the clicked pane — replacing the old
    /// `NSClickGestureRecognizer` that was eating the event before SwiftTerm
    /// could run its multi-click selection code.
    var onClickInBounds: (() -> Void)?

    /// Directories a relative markdown, PDF or image path is resolved against, most
    /// likely first. Set by Pane; without it only absolute and `~/` paths
    /// resolve.
    var previewBaseDirectories: (() -> [String])?

    /// Opens a resolved markdown, PDF or image file in a preview window. Set by Pane.
    var onOpenPreviewFile: ((URL) -> Void)?

    /// A Cmd+click on an issue reference (`#1300`, `fl#45`) that isn't part
    /// of a link. Set by Pane, which decides the project and opens it.
    var onIssueRefClick: ((IssueRefClick) -> Void)?

    /// Pane writes the focus-state caret color here instead of mutating
    /// `caretColor` directly. We mirror it onto `caretColor` except while
    /// an IME composition is in flight, where the cursor block would
    /// otherwise show through behind SwiftTerm's marked-text NSTextField
    /// overlay as a faint gray box (the overlay's background is clear; the
    /// caret behind it isn't). During composition we force `caretColor` to
    /// `.clear`; when composition ends we restore the pinned value.
    ///
    /// Stored separately from `caretColor` so we know what to restore — the
    /// terminal still needs `caretView.frame.origin` to position the
    /// overlay, so we can't simply hide the caret view (which is internal
    /// to SwiftTerm anyway).
    var pinnedCaretColor: NSColor? {
        didSet {
            applyEffectiveCaretColor()
        }
    }

    private var imeCompositionActive = false {
        didSet {
            if imeCompositionActive != oldValue {
                applyEffectiveCaretColor()
            }
        }
    }

    private func applyEffectiveCaretColor() {
        if imeCompositionActive {
            caretColor = .clear
        } else if let pinned = pinnedCaretColor {
            caretColor = pinned
        }
    }

    private func installSelectionClearMonitor() {
        selectionClearMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self else { return event }
            guard event.window === self.window else { return event }
            guard !event.modifierFlags.contains(.shift) else { return event }
            // A pane hidden by a project filter or maximize is parked under
            // a hidden view at its last on-screen frame, so the bounds check
            // alone also matches clicks on the pane now shown there.
            guard !self.isHiddenOrHasHiddenAncestor else { return event }
            let local = self.convert(event.locationInWindow, from: nil)
            guard self.bounds.contains(local) else { return event }
            self.handleClickInBounds(event)
            return event
        }

        selectionReportingRestoreMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            guard let self else { return event }
            self.endClickReportingOverride()
            return event
        }
    }

    /// Ends the Cmd+click mouse-reporting override started in
    /// `handleClickInBounds`.
    private func endClickReportingOverride() {
        guard reportingWasOverriddenForClick else { return }
        reportingWasOverriddenForClick = false
        allowMouseReporting = true
    }

    /// An unshifted left-mouse-down inside the view, before SwiftTerm's own
    /// `mouseDown` sees it.
    func handleClickInBounds(_ event: NSEvent) {
        onClickInBounds?()
        if event.modifierFlags.contains(.command), allowMouseReporting {
            allowMouseReporting = false
            reportingWasOverriddenForClick = true
        }
        // A Shift+drag selection under a mouse-capturing child is otherwise
        // un-clearable: the click goes to the child, so SwiftTerm's own
        // click-to-dismiss never runs.
        if event.clickCount == 1, selectionActive {
            selectNone()
        }
    }

    private func installLinkClickMonitor() {
        // Runs in-process before the event reaches any view. We only consume
        // the event (return nil) when the click was over this terminal AND
        // landed on a URL — otherwise the event keeps flowing so selection
        // and mouse reporting are unaffected.
        linkClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            guard let self else { return event }
            return self.handleLinkClickMouseUp(event)
        }
    }

    /// The link monitor's body: nil when a Cmd+click mouseUp over this
    /// view opened a link, the event itself otherwise.
    func handleLinkClickMouseUp(_ event: NSEvent) -> NSEvent? {
        guard event.modifierFlags.contains(.command) else { return event }
        guard event.window === window else { return event }
        // Parked hidden panes sit under the shown one; see the mouse-down monitor.
        guard !isHiddenOrHasHiddenAncestor else { return event }
        let local = convert(event.locationInWindow, from: nil)
        guard bounds.contains(local) else { return event }
        // ⌥⌘+click on an issue reference always asks which project.
        let forceMenu = event.modifierFlags.contains(.option)
        if openLinkUnderMouse(windowLocation: event.locationInWindow, forceMenu: forceMenu) {
            // Monitors that run after this one never see a nil-returned
            // event, the restore monitor included; end the override here.
            endClickReportingOverride()
            return nil
        }
        return event
    }

    private func openLinkUnderMouse(windowLocation: NSPoint, forceMenu: Bool) -> Bool {
        guard let pos = cellPosition(at: windowLocation) else { return false }
        let action = linkClickAction(
            atScreen: pos,
            baseDirectories: previewBaseDirectories?() ?? [],
            homeDirectory: NSHomeDirectory(),
            isRegularFile: PreviewLinkResolver.fileExistsAsRegularFile,
            listDirectory: { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }
        )
        switch action {
        case .preview(let url)?:
            onOpenPreviewFile?(url)
            return true
        case .beep?:
            // Consumed so SwiftTerm's own mouseUp doesn't act on it too.
            NSSound.beep()
            return true
        case .openURL(let url)?:
            NSWorkspace.shared.open(url)
            return true
        case .ignore?, nil:
            // Not a link: maybe an issue reference.
            guard let onIssueRefClick,
                  let click = issueRefClick(
                    atScreen: pos,
                    forceMenu: forceMenu,
                    // A view outside a window (tests) has no screen to convert to.
                    anchorScreenPoint: window?.convertPoint(toScreen: windowLocation) ?? windowLocation
                  )
            else { return false }
            onIssueRefClick(click)
            return true
        }
    }

    /// What a Cmd+click on screen cell `pos` does; nil when there's no link
    /// there. A click on a word SwiftTerm glued onto a path goes to that
    /// word, and a link that names no file may be a path SwiftTerm cut short
    /// at a "(" — the screen text after it gets a second look.
    func linkClickAction(
        atScreen pos: Position,
        baseDirectories: [String],
        homeDirectory: String,
        isRegularFile: (String) -> Bool,
        listDirectory: (String) -> [String]
    ) -> LinkClickAction? {
        guard let raw = terminal.link(at: .screen(pos), mode: .explicitAndImplicit) else {
            return nil
        }
        let onScreen = linkOnScreen(raw, at: pos)
        if let onScreen,
           let glued = PreviewLinkResolver.resolveGluedWord(
            linkText: onScreen.text,
            clickOffset: onScreen.clickOffset,
            followingText: onScreen.following,
            baseDirectories: baseDirectories,
            homeDirectory: homeDirectory,
            isRegularFile: isRegularFile
           ) {
            switch glued {
            case .file(let url): return .preview(url)
            case .missing: return .beep
            case .notPreviewable: return .ignore
            }
        }
        let action = Self.linkClickAction(
            for: raw,
            baseDirectories: baseDirectories,
            homeDirectory: homeDirectory,
            isRegularFile: isRegularFile
        )
        switch action {
        case .preview, .openURL:
            return action
        case .beep, .ignore:
            guard let onScreen,
                  let url = PreviewLinkResolver.resolveCutOff(
                    linkText: raw,
                    followingText: onScreen.following,
                    baseDirectories: baseDirectories,
                    homeDirectory: homeDirectory,
                    listDirectory: listDirectory,
                    isRegularFile: isRegularFile
                  )
            else { return action }
            return .preview(url)
        }
    }

    /// Where `linkText`, the link SwiftTerm found at `pos`, sits in the rows
    /// a wrap joined to that row (soft-wrapped rows as they are, and after a
    /// line break a row continuing one that reaches the right edge — Ink's
    /// hard wrap): the link as the screen shows it, the click's Character
    /// offset into that, and the screen text after it. nil when the link
    /// text isn't there around the click.
    private func linkOnScreen(
        _ linkText: String,
        at pos: Position
    ) -> (text: String, clickOffset: Int, following: String)? {
        let (text, clickOffset, _) = joinedScreenRows(at: pos)

        let chars = Substring(text)
        guard let first = linkText.first(where: { !$0.isWhitespace }) else { return nil }
        var start = chars.startIndex
        var offset = 0
        while start < chars.endIndex {
            if chars[start] == first,
               let end = PreviewLinkResolver.endOfMatchIgnoringWhitespace(linkText, in: chars[start...]),
               offset <= clickOffset,
               clickOffset < offset + chars.distance(from: start, to: end) {
                return (String(chars[start..<end]), clickOffset - offset, String(chars[end...]))
            }
            start = chars.index(after: start)
            offset += 1
        }
        return nil
    }

    /// The text around screen cell `pos` for issue-reference lookup: the
    /// rows a wrap joined to the clicked row, and every buffer row above
    /// them (scrollback included) for clues.
    func issueRefScreenContext(atScreen pos: Position) -> IssueRefScreenContext? {
        guard terminal.getLine(row: pos.row) != nil else { return nil }
        let (text, clickOffset, firstRow) = joinedScreenRows(at: pos)
        return IssueRefScreenContext(text: text, clickOffset: clickOffset, linesAbove: bufferRows(above: firstRow))
    }

    /// The issue reference a Cmd+click on screen cell `pos` names, with
    /// its screen context; nil when there is none. The scrollback is read
    /// only once a reference is found.
    func issueRefClick(atScreen pos: Position, forceMenu: Bool, anchorScreenPoint: NSPoint) -> IssueRefClick? {
        // Blank cells past the row's end would map past its "\n" into the
        // row a wrap joins below.
        guard let line = terminal.getLine(row: pos.row), pos.col < line.getTrimmedLength() else { return nil }
        let (text, clickOffset, firstRow) = joinedScreenRows(at: pos)
        guard let hit = IssueRefParser.hit(in: text, atOffset: clickOffset) else { return nil }
        let screen = IssueRefScreenContext(text: text, clickOffset: clickOffset, linesAbove: bufferRows(above: firstRow))
        return IssueRefClick(hit: hit, screen: screen, forceMenu: forceMenu, anchorScreenPoint: anchorScreenPoint)
    }

    /// Every buffer row (scrollback included) above screen row
    /// `screenRow`, oldest first.
    private func bufferRows(above screenRow: Int) -> [String] {
        let rows = String(decoding: terminal.getBufferAsData(), as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: false)
        let count = min(rows.count, max(0, terminal.getTopVisibleRow() + screenRow))
        return rows.prefix(count).map { $0.replacingOccurrences(of: "\u{0}", with: "") }
    }

    /// Whether screen row `upper + 1` continues row `upper`: soft-wrapped,
    /// or after a line break a row continuing one that reaches the right
    /// edge (Ink's hard wrap).
    private func continues(below upper: Int) -> Bool {
        guard let upperLine = terminal.getLine(row: upper),
              let lowerLine = terminal.getLine(row: upper + 1)
        else { return false }
        if lowerLine.isWrapped { return true }
        let cols = terminal.cols
        return lowerLine.getTrimmedLength() > 0
            && upperLine.getTrimmedLength() >= cols - max(2, cols / 5)
    }

    /// The screen rows joined to row `pos.row` (up to four either way) as
    /// one text: soft-wrapped rows as they are, other continuations after
    /// a "\n". `clickOffset` is the Character offset of `pos` in it;
    /// `firstRow` is the screen row the text starts on.
    private func joinedScreenRows(at pos: Position) -> (text: String, clickOffset: Int, firstRow: Int) {
        let reach = 4
        var firstRow = pos.row
        while firstRow > max(0, pos.row - reach), continues(below: firstRow - 1) { firstRow -= 1 }
        var lastRow = pos.row
        while lastRow < pos.row + reach, continues(below: lastRow) { lastRow += 1 }

        var text = ""
        var clickOffset = 0
        for row in firstRow...lastRow {
            guard let line = terminal.getLine(row: row) else { break }
            if row > firstRow && !line.isWrapped { text += "\n" }
            if row == pos.row {
                // The right half of a wide glyph belongs to the glyph.
                var col = min(pos.col, line.count)
                if col > 0, col < line.count, line[col - 1].width == 2 { col -= 1 }
                clickOffset = text.count
                    + line.translateToString(endCol: col, skipNullCellsFollowingWide: true).count
            }
            text += line.translateToString(trimRight: true, skipNullCellsFollowingWide: true)
                .replacingOccurrences(of: "\u{0}", with: " ")
        }
        return (text, clickOffset, firstRow)
    }

    /// Markdown and PDF files first (`file://` ones included, so they preview
    /// instead of launching the default app), then schemed URLs; any
    /// other path stays a no-op.
    nonisolated static func linkClickAction(
        for linkText: String,
        baseDirectories: [String],
        homeDirectory: String,
        isRegularFile: (String) -> Bool
    ) -> LinkClickAction {
        let trimmed = linkText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .ignore }
        switch PreviewLinkResolver.resolve(
            linkText: trimmed,
            baseDirectories: baseDirectories,
            homeDirectory: homeDirectory,
            isRegularFile: isRegularFile
        ) {
        case .file(let url):
            return .preview(url)
        case .missing:
            return .beep
        case .notPreviewable:
            return openableURL(from: trimmed).map(LinkClickAction.openURL) ?? .ignore
        }
    }

    /// A click the monitor above lets through reaches SwiftTerm's own
    /// `mouseUp`, which opens the link under it. Since SwiftTerm 1.20
    /// (1483b09) that default opener also opens any existing file path —
    /// launching it outright if it's an app or script. Hold SwiftTerm's path
    /// to the same scheme allowlist so a path-shaped click stays a no-op;
    /// markdown, PDF and image paths never get here because the monitor consumes them.
    override func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = Self.openableURL(from: trimmed) else { return }
        NSWorkspace.shared.open(url)
    }

    /// SwiftTerm's `.implicit` link detection happily matches rooted/relative
    /// paths (`./src/main.swift`, `/usr/local/bin`, `~/Documents/foo`) in
    /// addition to schemed URLs. `URL(string:)` parses those as scheme-less
    /// relative URLs; passing one to `NSWorkspace.shared.open` surfaces the
    /// LaunchServices "해당 프로그램을 실행할 수 없습니다" alert because the
    /// system can't route a path with no scheme. The same alert fires from
    /// any incidental CMD+leftMouseUp over path-shaped text — including the
    /// stray trackpad tap that can land while CMD is held for ⌘+TAB while a
    /// path is selected. Restrict the opener to URLs whose scheme NSWorkspace
    /// can actually route, so a path match silently no-ops instead of
    /// bubbling up as a system error dialog.
    nonisolated static func openableURL(from text: String) -> URL? {
        // Mirrors SwiftTerm's `ghosttyImplicitLinkRegex` URL-scheme branch
        // (Terminal.swift:6194) so anything its detector would flag as a
        // schemed URL stays openable here.
        let allowedSchemes: Set<String> = [
            "http", "https", "mailto", "file", "ftp", "ssh",
            "tel", "magnet", "ipfs", "ipns", "gemini", "gopher",
            "news", "git"
        ]
        let candidate = URL(string: text)
            ?? text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
                .flatMap { URL(string: $0) }
        guard let url = candidate, let scheme = url.scheme?.lowercased() else {
            return nil
        }
        return allowedSchemes.contains(scheme) ? url : nil
    }

    /// Mirrors SwiftTerm's internal `calculateMouseHit` — cell width from the
    /// "W" glyph advance, height from ascent + descent + leading.
    private func cellPosition(at windowLocation: NSPoint) -> Position? {
        let point = convert(windowLocation, from: nil)
        let f = self.font
        let ascent = CTFontGetAscent(f)
        let descent = CTFontGetDescent(f)
        let leading = CTFontGetLeading(f)
        let cellHeight = ceil(ascent + descent + leading)
        let glyph = f.glyph(withName: "W")
        let cellWidth = f.advancement(forGlyph: glyph).width
        guard cellWidth > 0, cellHeight > 0 else { return nil }
        let col = Int(point.x / cellWidth)
        // NSView y-up; terminal rows top-down.
        let row = Int((frame.height - point.y) / cellHeight)
        let clampedCol = max(0, min(col, terminal.cols - 1))
        let clampedRow = max(0, min(row, max(0, terminal.rows - 1)))
        return Position(col: clampedCol, row: clampedRow)
    }

    // SwiftTerm's `scrollWheel` is `public` but not `open` — same constraint
    // as `mouseDown` and `keyDown` — so the line-accurate replacement (see
    // TerminalScrollWheel.swift for why it exists) runs from a local monitor
    // that consumes every wheel event AppKit would have delivered here.
    nonisolated(unsafe) private var scrollWheelMonitor: Any?
    private var scrollGestureLatch = ScrollGestureLatch()
    private var scrollLineAccumulator = ScrollWheelLineAccumulator()

    private func installScrollWheelMonitor() {
        scrollWheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            guard event.window === self.window else { return event }
            let claimed = self.scrollGestureLatch.claims(
                phase: event.phase,
                momentumPhase: event.momentumPhase,
                isOverView: { self.isScrollTarget(windowLocation: event.locationInWindow) }
            )
            guard claimed else { return event }
            self.handleScrollWheel(event)
            return nil
        }
    }

    /// Every pane's monitor sees every wheel event, so the cheap bounds check
    /// runs first. The hit-test then leaves events to a view layered above
    /// the terminal, as AppKit's own routing would.
    private func isScrollTarget(windowLocation: NSPoint) -> Bool {
        guard bounds.contains(convert(windowLocation, from: nil)) else { return false }
        guard let hit = window?.contentView?.hitTest(windowLocation) else { return false }
        return hit.isDescendant(of: self)
    }

    /// Same three routes as SwiftTerm's `scrollWheel`, but the row count
    /// follows the finger's travel instead of the number of events.
    func handleScrollWheel(_ event: NSEvent) {
        if event.phase.contains(.began) {
            scrollLineAccumulator.reset()
        }
        let route = TerminalScrollRoute.route(
            mouseReporting: allowMouseReporting && terminal.mouseMode != .off,
            alternateBuffer: terminal.isCurrentBufferAlternate
        )
        // rows × SwiftTerm's internal cell height, line spacing included.
        let cellHeight = getOptimalFrameSize().height / CGFloat(max(terminal.rows, 1))
        let lines = scrollLineAccumulator.lines(
            delta: event.scrollingDeltaY,
            isPrecise: event.hasPreciseScrollingDeltas,
            cellHeight: cellHeight,
            route: route,
            sensitivity: TerminalScrollSensitivity.current()
        )
        guard lines != 0 else { return }
        let up = lines > 0
        let rows = abs(lines)

        switch route {
        case .scrollback:
            if up {
                scrollUp(lines: rows)
            } else {
                scrollDown(lines: rows)
            }
        case .cursorKeys:
            let sequence: [UInt8]
            if terminal.applicationCursor {
                sequence = up ? EscapeSequences.moveUpApp : EscapeSequences.moveDownApp
            } else {
                sequence = up ? EscapeSequences.moveUpNormal : EscapeSequences.moveDownNormal
            }
            for _ in 0..<rows {
                send(sequence)
            }
        case .mouseReport:
            guard let cell = cellPosition(at: event.locationInWindow) else { return }
            let point = convert(event.locationInWindow, from: nil)
            let pixelX = Int(min(max(point.x, 0), bounds.width))
            let pixelY = Int(bounds.height - min(max(point.y, 0), bounds.height))
            let flags = event.modifierFlags
            let buttonFlags = terminal.encodeButton(
                button: up ? 4 : 5,
                release: false,
                shift: flags.contains(.shift),
                meta: flags.contains(.option),
                control: flags.contains(.control)
            )
            for _ in 0..<rows {
                terminal.sendEvent(buttonFlags: buttonFlags, x: cell.col, y: cell.row, pixelX: pixelX, pixelY: pixelY)
            }
        }
    }

    /// When a non-ASCII input source is active (Hangul 2-beolsik remaps 'c' →
    /// 'ㅊ', 'a' → 'ㅁ', ...; Kana, Pinyin, Cyrillic behave the same way),
    /// `event.charactersIgnoringModifiers` hands SwiftTerm the non-ASCII
    /// scalar. Its non-kitty Ctrl branch feeds that through
    /// `applyControlToEventCharacters`, which only switches on
    /// `[UInt8](ch.utf8).count == 1` and returns `[]` for multi-byte input —
    /// so Ctrl+C, Ctrl+D, Ctrl+Z etc. silently disappear while Korean input is
    /// on. The kitty Ctrl branch has the same bug via
    /// `kittyTextEvent(from:)`, which uses the jamo as the CSI-u key code.
    ///
    /// Fix: install a local keyDown monitor that — when Control is held with
    /// a non-ASCII `charactersIgnoringModifiers` — translates the physical
    /// `keyCode` through the current ASCII-capable keyboard layout and
    /// returns a synthetic NSEvent carrying the ASCII character. SwiftTerm's
    /// `keyDown` then sees `'c'` instead of `'ㅊ'` and its existing Ctrl path
    /// (kitty + non-kitty) runs unchanged. Subclassing `keyDown` isn't
    /// available because SwiftTerm marks it `public` but not `open` (still
    /// true in 1.20).
    nonisolated(unsafe) private var controlKeyRetargetMonitor: Any?

    private func installControlKeyRetargetMonitor() {
        controlKeyRetargetMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            guard event.window === self.window else { return event }
            guard self.window?.firstResponder === self else { return event }
            guard event.modifierFlags.contains(.control) else { return event }
            guard Self.needsASCIIRetargeting(charactersIgnoringModifiers: event.charactersIgnoringModifiers) else {
                return event
            }
            guard let ascii = Self.asciiCharacter(for: event) else { return event }
            guard let synthetic = NSEvent.keyEvent(
                    with: .keyDown,
                    location: event.locationInWindow,
                    modifierFlags: event.modifierFlags,
                    timestamp: event.timestamp,
                    windowNumber: event.windowNumber,
                    context: nil,
                    characters: ascii,
                    charactersIgnoringModifiers: ascii,
                    isARepeat: event.isARepeat,
                    keyCode: event.keyCode) else {
                return event
            }
            // Interrupt semantics: any in-flight IME composition dies with the
            // control byte. Without this, an orphaned marked-text overlay
            // lingers after the child process has already received Ctrl+C.
            if self.hasMarkedText() {
                self.unmarkText()
            }
            return synthetic
        }
    }

    nonisolated static func needsASCIIRetargeting(charactersIgnoringModifiers: String?) -> Bool {
        guard let characters = charactersIgnoringModifiers,
              let first = characters.unicodeScalars.first else {
            // No characters reported — e.g. dead-key / composing state. Let the
            // retargeting path try; if UCKeyTranslate can't resolve the key we
            // fall through to super.keyDown anyway.
            return true
        }
        // Already ASCII → SwiftTerm's existing Ctrl path handles it correctly.
        return !first.isASCII
    }

    /// Translate the event's physical `keyCode` to its US-layout (or whichever
    /// ASCII-capable layout the user has installed) character. Returns nil if
    /// the key doesn't resolve to a single ASCII scalar — higher layers should
    /// fall back to `super.keyDown` in that case.
    nonisolated static func asciiCharacter(for event: NSEvent) -> String? {
        guard let sourceRef = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let dataPtr = TISGetInputSourceProperty(sourceRef, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let layoutData = Unmanaged<CFData>.fromOpaque(dataPtr).takeUnretainedValue() as Data
        // UCKeyTranslate wants modifier bits in the classic (EventRecord.modifiers >> 8)
        // format. Forward only shift — controlKey here would yield a 0x00–0x1F
        // control byte, defeating the "give me the printable ASCII" translation.
        var modifierState: UInt32 = 0
        if event.modifierFlags.contains(.shift) {
            modifierState |= UInt32(shiftKey >> 8)
        }
        return layoutData.withUnsafeBytes { raw -> String? in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else {
                return nil
            }
            var deadKeyState: UInt32 = 0
            var chars = [UniChar](repeating: 0, count: 4)
            var actualLength = 0
            let status = UCKeyTranslate(
                layout,
                event.keyCode,
                UInt16(kUCKeyActionDown),
                modifierState,
                UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysMask),
                &deadKeyState,
                chars.count,
                &actualLength,
                &chars)
            guard status == noErr, actualLength == 1 else { return nil }
            let result = String(utf16CodeUnits: chars, count: actualLength)
            guard let scalar = result.unicodeScalars.first, scalar.isASCII else {
                return nil
            }
            return result
        }
    }

    /// Without the kitty keyboard protocol's `disambiguate` flag,
    /// SwiftTerm's encoder emits plain `\r` for both Enter and Shift+Enter
    /// (`KittyKeyboardEncoder.legacySpecialKeySequence`; only Shift+Tab gets
    /// special-cased there). Codex CLI pushes the kitty flags on startup, so
    /// it correctly receives `CSI 13;2u` for Shift+Enter; Claude Code CLI
    /// (Ink/Node) does NOT push kitty flags and instead relies on the host
    /// terminal having a user-level keymap that turns Shift+Enter into a
    /// distinguishable byte sequence — what `claude /terminal-setup` sets up
    /// in iTerm2 / Terminal.app. Termy has no such keymap, so Shift+Enter
    /// inside Claude Code lands as plain Enter and submits the prompt.
    ///
    /// Fix: when kitty `disambiguate` is off, intercept Shift+Return at the
    /// monitor level (SwiftTerm's `keyDown` is `public` but not `open` — same
    /// constraint as the Ctrl monitor) and send `ESC + CR`, the
    /// same bytes macOS emits for Option+Enter and that Claude Code already
    /// documents as its multiline shortcut. In zsh/bash readline, Meta+CR
    /// runs `accept-line` identically to plain CR, so this doesn't regress
    /// shell submission. Gating on "no disambiguate flag" leaves Codex's
    /// `CSI 13;2u` path untouched.
    nonisolated(unsafe) private var shiftReturnMonitor: Any?

    private func installShiftReturnMonitor() {
        shiftReturnMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            guard event.window === self.window else { return event }
            guard self.window?.firstResponder === self else { return event }
            // Let IME finish composing — Shift+Enter on most macOS IMEs
            // commits the syllable and shouldn't be eaten before the commit.
            guard !self.hasMarkedText() else { return event }
            guard Self.isShiftReturn(event) else { return event }
            // SwiftTerm's encoder already emits CSI 13;2u when disambiguate
            // is on (Codex's flag set), so don't double-handle.
            guard !self.terminal.keyboardEnhancementFlags.contains(.disambiguate) else {
                return event
            }
            self.send(txt: "\u{1B}\r")
            return nil
        }
    }

    nonisolated static func isShiftReturn(_ event: NSEvent) -> Bool {
        let isReturnKey = Int(event.keyCode) == kVK_Return
            || Int(event.keyCode) == kVK_ANSI_KeypadEnter
        guard isReturnKey else { return false }
        let mods = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        return mods == .shift
    }

    /// SwiftTerm 1.20 (ae914b7) encodes arrow keys the xterm way when no
    /// kitty flag is set, so Option+Left/Right now send `CSI 1;3D` /
    /// `CSI 1;3C`. zsh and bash readline bind neither by default, so word
    /// motion at the shell prompt stopped working. SwiftTerm f37922e sent
    /// `ESC b` / `ESC f`, which both bind to backward-word / forward-word;
    /// restore that for bare Option+Left/Right only. Kitty apps keep
    /// SwiftTerm's encoding.
    nonisolated(unsafe) private var optionArrowMonitor: Any?

    private func installOptionArrowMonitor() {
        optionArrowMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            guard event.window === self.window else { return event }
            guard self.window?.firstResponder === self else { return event }
            // Let the IME commit an in-flight syllable first.
            guard !self.hasMarkedText() else { return event }
            guard self.optionAsMetaKey else { return event }
            guard self.terminal.keyboardEnhancementFlags.isEmpty else { return event }
            guard let motion = Self.optionArrowWordMotion(event) else { return event }
            self.send(txt: motion)
            return nil
        }
    }

    nonisolated static func optionArrowWordMotion(_ event: NSEvent) -> String? {
        let mods = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        guard mods == .option else { return nil }
        switch Int(event.keyCode) {
        case kVK_LeftArrow: return "\u{1B}b"
        case kVK_RightArrow: return "\u{1B}f"
        default: return nil
        }
    }

    /// When any kitty keyboard flag is active, SwiftTerm's `insertText` path
    /// routes committed text through its kitty encoder, which derives the
    /// outgoing key from the current physical keyDown. For IME commits
    /// (Hangul, Kana, ...) or dead-key composition, the physical key doesn't
    /// describe the inserted scalar. Worse: with `REPORT_ALTERNATE_KEYS` and
    /// a non-nil `baseLayoutKey` (always the case on non-US layouts like
    /// Korean 2-set, where keyCode 15 maps to 'r' but produces 'ㄱ'), the
    /// encoder strips the associated text and emits only the CSI-u key code,
    /// so Codex sees the raw jamo of the triggering key instead of the
    /// composed syllable.
    ///
    /// Fix: when a kitty mode is active and the commit is non-empty, non-
    /// control, non-ASCII text, bypass SwiftTerm's encoder and deliver the
    /// UTF-8 bytes directly. Pure-ASCII commits are left alone — SwiftTerm's
    /// encoder already emits them correctly in every observed kitty flag
    /// configuration. Gating on "any kitty flag" (not just
    /// `REPORT_ALL_KEYS_AS_ESCAPE_CODES`) is load-bearing: crossterm clients
    /// like Codex push only disambiguate + event-types + alternates and
    /// still hit the text-stripping path.
    override func insertText(_ string: Any, replacementRange: NSRange) {
        if let text = Self.plainText(from: string),
           Self.shouldBypassKittyEncoder(text: text, kittyFlags: terminal.keyboardEnhancementFlags) {
            send(txt: text)
            // Mirror the cleanup that super.insertText would have done: drop the
            // marked-text overlay and clear SwiftTerm's `kittyIsComposing` flag.
            // Without this, the next kitty-encoded key (e.g. Ctrl+A right after
            // the Korean + space that lands here) sees `composing: true` and is
            // silently dropped by KittyKeyboardEncoder.
            super.unmarkText()
            imeCompositionActive = false
            return
        }
        super.insertText(string, replacementRange: replacementRange)
        imeCompositionActive = hasMarkedText()
    }

    /// SwiftTerm's `setMarkedText` unconditionally sets its private
    /// `kittyIsComposing` to `true`, even when the incoming string is empty —
    /// which is the exact call Korean IME makes right after committing a
    /// syllable on space. That strands `kittyIsComposing` at `true` with no
    /// marked text in flight, and the next kitty-encoded key gets dropped.
    /// Route empty-string updates through `unmarkText` instead, which clears
    /// both the storage and the composing flag.
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if let text = Self.plainText(from: string), text.isEmpty {
            super.unmarkText()
            imeCompositionActive = false
            return
        }
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        maskMarkedTextOverlay()
        imeCompositionActive = hasMarkedText()
    }

    /// SwiftTerm 1.20's marked-text overlay spans the whole row and fills
    /// each line fragment with the terminal background. On the caret's row
    /// that fragment runs from the caret to the right edge, so composing in
    /// the middle of a line (cursor moved back into a Claude Code prompt)
    /// blanks out everything right of the caret until the syllable commits.
    ///
    /// Mask a single-line overlay down to the cells the composed text covers.
    /// Whole cells, because SwiftTerm centers a wide glyph in its slot while
    /// the overlay draws the composed one left-aligned and narrower; stopping
    /// at the composed glyph leaves the right edge of the syllable underneath
    /// showing. The overlay keeps SwiftTerm's geometry: narrowing its text
    /// container makes TextKit push the line below the caret's exclusion
    /// path, and resizing the view on every update drew the composing
    /// syllable over the previous character live. A wrapped composition
    /// already fills the rest of its first row and is left unmasked.
    private func maskMarkedTextOverlay() {
        guard let overlay = subviews.lazy.compactMap({ $0 as? NSTextView }).first,
              let layoutManager = overlay.layoutManager,
              let container = overlay.textContainer else { return }
        overlay.wantsLayer = true
        guard let layer = overlay.layer else { return }
        var lineCount = 0
        var text = NSRect.zero
        layoutManager.enumerateLineFragments(forGlyphRange: layoutManager.glyphRange(for: container)) { _, usedRect, _, _, _ in
            lineCount += 1
            text = usedRect
        }
        var visibleWidth = overlay.bounds.width
        if lineCount == 1, let cell = cellSizeInPixels(source: terminal), cell.width > 0 {
            let cellWidth = CGFloat(cell.width) / (window?.backingScaleFactor ?? 1)
            // The composed text starts at the caret, except that SwiftTerm
            // clamps a column-0 caret to the overlay's inset.
            let caretX = text.minX > 0 ? overlay.frame.minX + text.minX : 0
            let cells = ceil((overlay.frame.minX + text.maxX - caretX) / cellWidth - 0.01)
            visibleWidth = caretX + cells * cellWidth - overlay.frame.minX
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if visibleWidth < overlay.bounds.width {
            let mask = layer.mask ?? CALayer()
            mask.backgroundColor = NSColor.black.cgColor
            // Taller than the overlay, which AppKit may round up to whole
            // points between updates.
            let height = overlay.bounds.height
            mask.frame = CGRect(x: 0, y: -height, width: visibleWidth, height: 3 * height)
            layer.mask = mask
        } else {
            layer.mask = nil
        }
        CATransaction.commit()
    }

    override func unmarkText() {
        super.unmarkText()
        imeCompositionActive = false
    }

    /// SwiftTerm anchors the IME preview overlay to `caretView.frame.origin`
    /// at the instant `setMarkedText` runs. For TUIs that redraw their input
    /// line asynchronously (Claude, Codex, tmux, …) the caret hasn't advanced
    /// past the just-committed syllable yet, so the next syllable's overlay
    /// lands on top of the previous one — visually erasing it until the next
    /// keystroke. Re-anchor the overlay after each PTY echo.
    ///
    /// `caretView.frame` is updated by `updateDisplay`, which SwiftTerm
    /// throttles to 60 fps via `DispatchQueue.main.asyncAfter(16.67 ms)`, so a
    /// plain `async` would run *before* the caret repositions — we have to
    /// wait past that tick. Coalesce repeated receives onto a single deferred
    /// reposition.
    nonisolated(unsafe) private var markedTextRepositionWork: DispatchWorkItem?

    // Live verification (required per memory `feedback_termy_live_verify.md`):
    //   1. Build & launch termy with `xcodebuild -scheme termy -destination
    //      'platform=macOS' run`.
    //   2. Open a pane, run `codex` with a reasoning-heavy prompt
    //      ("think carefully and explain X in 5 paragraphs").
    //   3. Verify dashboard chip stays on THINK during the long reasoning
    //      period — should NOT flicker to WAIT (silent POSSIBLY_WAITING).
    //   4. Trigger an actual permission prompt (e.g. `codex` asks to run
    //      Bash); verify chip flips to WAIT with sound.
    //   5. After ~20s of model hang (kill -STOP `pidof codex`), confirm
    //      promotion to WAIT(.promotedFromPossible) with sound.

    /// Called after every chunk of PTY output has been rendered. `Pane`
    /// uses it to time a restored pane's agent-resume command.
    var onOutput: (@MainActor () -> Void)?

    /// PTY produced bytes — forward to SwiftTerm's renderer (via super) and
    /// publish a liveness ping to HookDaemon. The ping reverts a Codex pane
    /// out of POSSIBLY_WAITING because reasoning-summary text prints to the
    /// PTY even between hook events. Also re-anchors an in-flight IME overlay
    /// to the current caret position after each PTY echo.
    override func dataReceived(slice: ArraySlice<UInt8>) {
        super.dataReceived(slice: slice)
        afterOutput()
    }

    // Codex can leave solid cells in the gaps of a table until a selection
    // repaints it. Repaint the affected band once after a burst of multi-row
    // updates. Single-row cursor/spinner updates must not postpone that paint.
    private(set) var pendingRepaint: NSRect = .null
    private var repaintWork: DispatchWorkItem?

    private func scheduleTableRepaint() {
        if let range = terminal.getUpdateRange(), range.startY < range.endY {
            let height = getOptimalFrameSize().height / CGFloat(max(terminal.rows, 1))
            let band = NSRect(x: 0, y: bounds.maxY - CGFloat(range.endY + 1) * height,
                              width: bounds.width, height: CGFloat(range.endY - range.startY + 1) * height)
            pendingRepaint = pendingRepaint.union(band.intersection(bounds))
            repaintWork?.cancel()
            repaintWork = nil
        }
        guard !pendingRepaint.isEmpty, repaintWork == nil, !terminal.synchronizedOutputActive else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.repaintWork = nil
            guard !self.terminal.synchronizedOutputActive else { return }
            self.setNeedsDisplay(self.pendingRepaint)
            self.pendingRepaint = .null
        }
        repaintWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.120, execute: work)
    }

    private func afterOutput() {
        scheduleTableRepaint()
        onOutput?()

        // Liveness ping: revert POSSIBLY_WAITING → THINKING while PTY is
        // producing output (reasoning text keeps flowing even between hooks).
        if let id = paneId {
            Task { await HookDaemon.shared.recordPtyActivity(paneId: id) }
        }

        // IME overlay re-anchor: after a PTY echo SwiftTerm repositions the
        // caret, so we must re-deliver the marked text to sync the overlay.
        guard hasMarkedText() else { return }
        markedTextRepositionWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.repositionMarkedTextOverlay()
        }
        markedTextRepositionWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.030, execute: work)
    }

    private func repositionMarkedTextOverlay() {
        guard hasMarkedText() else { return }
        let range = markedRange()
        guard let text = attributedSubstring(forProposedRange: range, actualRange: nil) else { return }
        // Re-delivering the same marked text to super triggers SwiftTerm's
        // private `updateMarkedTextOverlay`, which re-reads `caretView.frame`
        // and repositions the NSTextField overlay to the now-current caret.
        super.setMarkedText(text, selectedRange: range, replacementRange: NSRange(location: NSNotFound, length: 0))
        maskMarkedTextOverlay()
    }

    nonisolated static func shouldBypassKittyEncoder(text: String, kittyFlags: KittyKeyboardFlags) -> Bool {
        guard !kittyFlags.isEmpty, !text.isEmpty else { return false }
        guard text.unicodeScalars.allSatisfy({ !isControlScalar($0) }) else { return false }
        return text.unicodeScalars.contains { !$0.isASCII }
    }

    nonisolated private static func plainText(from value: Any) -> String? {
        switch value {
        case let attributed as NSAttributedString:
            return attributed.string
        case let text as String:
            return text
        case let text as NSString:
            return text as String
        default:
            return nil
        }
    }

    nonisolated private static func isControlScalar(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x00...0x1F, 0x7F...0x9F:
            return true
        default:
            return false
        }
    }

    // MARK: - Drag and Drop
    //
    // Accept file drops onto the terminal and inject the dropped paths as
    // typed text — same UX iTerm2 / Terminal.app provide. Neither termy nor
    // SwiftTerm registers for any dragged types out of the box, so without
    // this the view silently rejects drags (no copy cursor, no drop). Paths
    // are backslash-escaped so unquoted shell context (zsh prompt) parses
    // them as a single argument; TUI clients (Claude, Codex) just see the
    // escaped text inserted into their input field, which is the same thing
    // those clients already document handling for drag-from-Finder.

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        return Self.canAcceptFileDrop(from: sender.draggingPasteboard) ? .copy : []
    }

    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        return Self.canAcceptFileDrop(from: sender.draggingPasteboard) ? .copy : []
    }

    public override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        return Self.canAcceptFileDrop(from: sender.draggingPasteboard)
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = pb.readObjects(forClasses: [NSURL.self], options: options) as? [URL],
              !urls.isEmpty else {
            return false
        }
        let escaped = urls.map { Self.shellEscape($0.path) }.joined(separator: " ")
        send(txt: escaped)
        return true
    }

    nonisolated private static func canAcceptFileDrop(from pasteboard: NSPasteboard) -> Bool {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return pasteboard.canReadObject(forClasses: [NSURL.self], options: options)
    }

    /// Backslash-escape characters that the shell would otherwise treat
    /// specially in unquoted context. Matches the set iTerm2/Terminal.app use
    /// for drag-and-drop, which keeps the inserted text legible (no wrapping
    /// quotes) while staying safe under zsh/bash word splitting.
    nonisolated static func shellEscape(_ path: String) -> String {
        var result = ""
        result.reserveCapacity(path.count)
        for ch in path {
            switch ch {
            case " ", "\t", "\n", "\\", "'", "\"", "$", "`", "&", "|", ";",
                 "(", ")", "<", ">", "*", "?", "[", "]", "{", "}", "~", "!", "#":
                result.append("\\")
                result.append(ch)
            default:
                result.append(ch)
            }
        }
        return result
    }
}
