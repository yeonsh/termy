# Changelog

All notable changes to termy. Each section heading's version must match the
`CFBundleShortVersionString` at release time — `scripts/render-release-notes.py`
extracts the matching section into the Sparkle appcast `<description>`.

## Unreleased

## 0.3.17 — 2026-12-15

- Fixed Codex notifications that showed another project's name and opened
  the wrong pane when several sessions shared a background server. If
  multiple panes share a folder and termy can't identify the session, it
  skips the alert. To keep those sessions separate, start each with
  `codex --no-daemon`.

## 0.3.16 — 2026-12-12

- Fixed dark blocks in the spaces between words and columns in Codex
  tables. They appeared when Codex overwrote only half of a two-column
  character, such as a Korean syllable. This fix applies to both local
  and herdr-core panes.

## 0.3.15 — 2026-12-12

- To reduce dark blocks in the spaces between words and columns in Codex
  tables, termy now repaints the affected rows once after a burst of
  multi-line output.

## 0.3.14 — 2026-12-11

- Cmd+click now opens `.txt` files in a preview window, the way it already
  did for Markdown, PDF, and image paths. The text is shown exactly as
  written in a monospaced font, with long lines wrapped to the window, and
  the preview updates live when the file changes. Dropping a `.txt` file on
  a Markdown preview window opens it too.

## 0.3.13 — 2026-12-04

- Switching projects in the title bar no longer leaves Claude Code showing
  only its status line. While termy rearranged stacked panes, a pane could
  briefly shrink to a single row, and that size reached the program running
  in it; Claude Code redrew for the one-row screen and stayed that way. Each
  pane now gets only its final size once the switch settles.

## 0.3.12 — 2026-11-22

- With ten or more projects in the title bar, you can now jump to project 10
  and beyond from the keyboard: keep ⌘ down and type both digits (⌘1, then 0
  for project 10). ⌘1 still jumps to project 1 right away, and with nine or
  fewer projects ⌘1 followed by ⌘0 still means project 1, then all panes.
  Before, ⌘1 fired as soon as it was pressed, so project 10 and up had no
  shortcut even though their chips showed a "10" badge.

## 0.3.11 — 2026-11-21

- Cmd+click now opens the second file in a line like
  `docs/notes/1.1.2+22.md를 1.1.2+23.md로 바꾸고`. The terminal treated
  everything up to the second name as one long link, so clicking the second
  file tried to open the first one instead, and only beeped when that file
  was gone. The second name now opens its own file, looked up next to the
  first path first.

## 0.3.10 — 2026-11-17

- Boxes and tables drawn with text inside code blocks now line up in the
  markdown preview when they contain Korean, Chinese or Japanese. Those
  characters used to take about one and a half columns instead of two, so
  every line with them came out shorter and the borders no longer met.

## 0.3.9 — 2026-11-14

- termy no longer opens tabs you never opened when it starts. If one of your
  herdr-core machines also runs termy, that machine's own panes used to show
  up in your window as unknown remote tabs every time you launched termy.
  They are now left alone, and any such tabs already saved in your session
  are dropped on the next launch without touching the shells behind them.

## 0.3.8 — 2026-11-14

- termy no longer pins a CPU core at 100% while an agent is thinking or
  waiting. The blinking dot on THINK and WAIT chips made the whole dashboard
  re-measure itself on every screen refresh. The dot now blinks on its own
  without touching the layout, so a WAIT chip nobody has looked at yet no
  longer keeps termy busy while every agent is idle.
- Less CPU while an agent is printing. Claude Code repaints its screen many
  times a second, and each repaint used to redraw every row of the pane. Now
  only the rows that changed are redrawn.

## 0.3.7 — 2026-11-14

- Cmd+click an issue, pull request or merge request number such as `#1300`,
  `fl#45`, `bdrive-core #26` or `!189` to open its page in the browser. termy
  works out the project from the terminal text: a project name written next
  to the number (`bdrive-core #26~#28` covers all three), or the same number
  mentioned earlier in the pane's scrollback with a project name or an issue
  URL. On github.com `#N` opens the issue or pull request; on other hosts
  (treated as GitLab) `#N` opens the issue and `!N` the merge request.
- When the project can't be told from the text, a small menu opens at the
  click point with a search field, listing the pane's repo first, then
  projects named nearby and recently opened ones. Projects come from the
  folders you have opened with ⌘K, their submodules, and repos next to them.
  ⌥⌘-click always shows the menu so you can pick again.
- Short names you pick a project for, like `fl` in `fl#45`, are remembered.
  Settings… (⌘,) has a new **Issue Links** section to remove them.

## 0.3.6 — 2026-11-13

- Drag a pane by its header to move it. While you drag, a shadow box shows
  where the pane will land and how big it will be: drop on a pane's edge to
  split just that pane, between two panes to slot it in between, on the
  window's edge to span that whole side, or on a pane's middle to swap the
  two. Esc cancels. Dragging works inside one project's view, not in the
  multi-project ALL grid or while a pane is maximized.
- ⌘D now splits only the focused pane to the right and ⇧⌘D splits it
  downward (menu: **Split Right** / **Split Down**). ⌘T still places a new
  pane automatically.
- Sizes you set by dragging a divider now stay put through filter switches,
  restarts, and ⌘K reopen, instead of snapping back to equal sizes. A divider
  stops before a pane gets narrower than 120pt or shorter than 80pt.
- A pane that `cd`s into another project and comes back returns to its old
  spot and size, as long as that project's layout wasn't changed meanwhile.
- A WAIT left by a finished turn now clears only after you have looked at
  that pane: it stays on the chips, the dock badge and ⌘G until you view it,
  then settles to IDLE 30 seconds later.
- In Claude Code, Codex and Antigravity panes, stopping a turn with Esc or
  Ctrl-C now closes it quietly to IDLE instead of leaving a stale THINK or a
  false WAIT alert.

## 0.3.5 — 2026-11-10

- ⌘Q now asks before it quits, since programs running in panes are stopped
  and not restored. Settings… (⌘,) has a new **Quitting** section with
  "Ask before quitting" (on by default) for turning the prompt off.

## 0.3.4 — 2026-11-10

- Settings… (⌘,) can now mute termy's alert sound. The dock badge, dock
  bounce, and notification banner still land; only the chime and the
  banner's sound are silenced.

## 0.3.3 — 2026-11-09

- Panes running **pi** (`@earendil-works/pi-coding-agent` 1.5.0+) now get the
  same live state as the other agents: the status chip, the bouncing THINK
  bar, and macOS notifications follow the state pi reports about itself over
  OSC 7501. There is nothing to install — pi reports to the terminal, and
  termy answers that query. termy now recognizes the `pi` process (including
  the `node` + `pi` argv shape it launches as) as an agent, so the foreground
  watcher also closes the pane when pi exits.
- Esc in a pi pane cancels quietly to IDLE, the same as Claude Code; a turn
  that finishes on its own goes to WAIT and chimes.
- pi conversations are not reopened after an update relaunch yet.

## 0.3.2 — 2026-11-07

- Cmd+click an image path in a pane (png, jpg, gif, webp, heic, avif,
  tiff, bmp, svg) to open it in a termy preview window, just like
  Markdown and PDF files. Large images shrink to fit the window, small
  ones show at actual size; pinch to zoom, double-click to switch
  between fit and actual size. Animated GIFs play, and a checkerboard
  behind transparent images keeps them visible in dark mode.
- When an agent rewrites the image, the preview swaps in the new version
  only once the file is complete; while it is still being written, the
  previous version stays on screen. File ▸ Show in Finder (⌥⌘R) and the
  right-click menu reveal the file.
- `file://` links to images, image links inside a Markdown preview, and
  images dropped onto a Markdown preview open in a termy image preview
  too, instead of Preview.app.

## 0.3.1 — 2026-11-07

- Pressing Esc to cancel a Claude Code turn now stops the pane's THINK
  bar right away. Panes that run directly in termy (not in herdr-core)
  kept the bar bouncing until the next prompt, because Claude sends no
  hook when you cancel. termy now answers Claude's status query the way
  herdr-core does and follows the status Claude reports.
- Cancelling with Esc is quiet: the pane goes straight to IDLE instead of
  WAIT, with no chime or dock bounce. herdr-core panes used to chime on
  Esc. A turn that finishes on its own still chimes.
- An update relaunch is no longer held back by a Claude turn you
  cancelled with Esc.
- nvim in a herdr-core pane no longer garbles long lines after you
  reattach (toggling NERDTree, opening a tab).

## 0.3.0 — 2026-11-02

- Panes can now run in herdr-core, so the agents in them outlive termy.
  Turn on Settings… (⌘,) → "Run local panes in herdr-core". New panes
  then run inside herdr-core: quitting termy or an update relaunch leaves
  Claude Code and other agents running, and termy puts each pane back on
  the same terminal, with the same screen and process, when it starts
  again. Panes saved before you turned it on reopen in herdr-core too.
  It is off by default, and termy offers to install herdr-core if it is
  missing. Panes in herdr-core show a small herdr mark at the right end
  of their header.
- Remote projects: ⌘K → "New Remote Project…" opens a folder on another
  machine you have added to herdr-core (`hc machine add`). Its panes are
  titled `<folder>@<machine>`, new panes and splits open on the same
  machine, and Claude Code's THINK and WAIT states and notifications show
  up in mission control like local ones.
- Clicking termy to come back from another app no longer jumps to a
  different project. The click also reached panes hidden behind the
  current project and switched to theirs. The same stray click could undo
  ⌘↵ maximize or open a link from a hidden pane on ⌘-click.

## 0.2.22 — 2026-11-01

- Claude Code's status line no longer comes back cut to a few letters
  per row (`[Op...`, `ter...`) after you look at another project. Going
  from ALL to a single project squeezed the hidden panes down to a sliver,
  and an agent that redrew its status line in the meantime drew it for
  that width. Hidden panes now keep the size they had on screen.

## 0.2.21 — 2026-10-31

- You can now remove a project from the ⌘K list. Each row has a trash
  button at its right end, and ⌘⌫ removes the selected row while the
  search field is empty. This is for projects whose folder you renamed or
  deleted, which used to stay in the list for good. Only termy's saved
  pane layout is forgotten; the folder itself is never touched. Projects
  with open panes have no trash button, since termy saves them again
  right away.

## 0.2.20 — 2026-10-31

- Circled numbers like ①②③ are big enough to read again. 0.2.19 shrank
  them into their one column, which left the number inside too small to
  make out. They now reach into part of an empty column next to them, and
  just into the side margin of a neighboring character, so after a space
  (`줄 ②가`) they are drawn close to full size. They still don't cover
  the character next to them.

## 0.2.19 — 2026-10-29

- Circled numbers like ①②③ no longer cover the character after them.
  They take one column, but D2Coding draws them two columns wide (and
  Menlo borrows a two-column ② from another font), so in Claude Code
  output such as `②를` the right half of ② hid the next character. They
  are now drawn slightly smaller so they fit their own column.

## 0.2.18 — 2026-10-21

- Cmd+click now opens Markdown and PDF paths whose file name contains
  parentheses, like `…/Strategy (revised) 2026-10-20.pdf`. Before, the
  click did nothing. The link underline still stops at the "(", but
  clicking the underlined part opens the whole file.

## 0.2.17 — 2026-10-20

- Cmd+click a PDF path in a pane to open it in a termy preview window,
  just like Markdown files. When an agent regenerates the PDF, the preview
  updates and stays on the page and zoom you were reading; while the file
  is still being written, the previous version stays on screen. `file://`
  links to PDFs, and PDF links or drops inside a Markdown preview, open in
  a termy PDF preview too.

## 0.2.16 — 2026-10-19

- OpenCode now works with termy alongside Claude Code, Codex and
  Antigravity CLI. Panes running `opencode` show their live state (IDLE,
  THINK, WAIT, ERR) in the dashboard and on the pane header, and play
  notifications when OpenCode asks for permission, asks a question, or
  finishes a turn.
- Install the termy plugin for OpenCode from termy ▸ OpenCode Plugin….
  It adds one file, `~/.config/opencode/plugins/termy/tui.js`. OpenCode
  sessions that are already open pick it up right away.

## 0.2.15 — 2026-10-16

- Antigravity CLI (`agy`) now works with termy alongside Claude Code and
  Codex. Panes running `agy` show their live state (IDLE, THINK, WAIT,
  ERR) in the dashboard and on the pane header, play notifications when
  `agy` asks a question or finishes a turn, and reopen the same
  conversation (`agy --conversation`) after a termy update.
- If `agy` is installed, termy offers to set up its hooks on launch, or
  you can install and remove them anytime from termy ▸ Antigravity
  Hooks…. Your other entries in `~/.gemini/config/hooks.json` stay
  untouched.

## 0.2.14 — 2026-10-15

- Each pane now shows on its own when its agent is working.
  While an agent is thinking, a bar in the project's color slides back and
  forth along the bottom edge of that pane's header, the strip that shows
  the folder name and git branch. The bar goes away as soon as the agent
  stops to wait for you or finishes. With Reduce Motion turned on in
  System Settings, the bar stays still instead of sliding.

## 0.2.13 — 2026-10-13

- Open the folder of the Markdown file you're previewing: File ▸ Show in
  Finder (⌥⌘R), or right-click the preview and choose Show in Finder.
  Finder opens with the file selected. If the file has been deleted
  since, the folder it was in opens instead.

## 0.2.12 — 2026-10-12

- Typing Korean in the middle of a line no longer hides the rest of the
  line. When you moved the cursor back into a Claude Code prompt or a
  shell command and started a Hangul syllable, everything to the right of
  the cursor disappeared until the syllable was finished. Now only the
  cell under the syllable you're composing is covered.

## 0.2.11 — 2026-10-12

- Cmd+click a Markdown file path in a pane — a spec or plan Claude Code
  just wrote, for example — to open it rendered in its own window. Tables,
  task lists and code blocks look the way they do on GitHub, and the
  preview follows termy's light or dark appearance. When an agent edits
  the file, the preview updates in place and keeps your scroll position.
  Clicking a path to a file that doesn't exist beeps. ⌘W closes the
  preview without touching your panes.
- Drop a Markdown file onto a preview window to open it in a preview of
  its own.

## 0.2.10 — 2026-10-10

- Updating termy no longer ends your Claude Code and Codex sessions. When
  you choose Install and Relaunch while an agent is in the middle of a turn,
  termy asks whether to wait and restarts once every agent has finished.
  After the restart, each pane that was running an agent reopens the same
  conversation with `claude --resume` or `codex resume`, keeping flags such
  as `--model` and `--dangerously-skip-permissions`. The version doing the
  restart must have this feature, so it takes effect from the update after
  this one.
- If a turn you stopped with Esc keeps an update waiting, choose termy ▸
  Restart Now to Install Update. termy also asks again every 10 minutes
  while it waits.
- termy now notices when Claude Code is waiting for your approval or for
  input to an MCP tool. The pane's chip turns to WAIT and termy plays its
  alert sound. Once you answer, the chip goes back to working. Before, only
  Codex prompts did this.
- termy now recognizes Claude Code installed with the native installer
  (`~/.local/bin/claude`), so the dashboard sees it as soon as it starts.
- Panes no longer inherit Claude Code or Codex session variables when termy
  itself was started from inside an agent session, for example by a script
  an agent ran. Claude Code started in such a pane now saves its
  conversation as usual, so it can be resumed.

## 0.2.9 — 2026-10-10

- Text you select in Claude Code's fullscreen mode now stays selected while
  you scroll. termy used to take over every click to make its own selection,
  and that selection disappeared as soon as Claude Code redrew the screen to
  scroll. Clicks and drags now go to apps that use the mouse, like Claude
  Code fullscreen, tmux, and vim, the same as in Ghostty and iTerm2. Claude
  Code copies your selection to the clipboard when you release the mouse.
  Hold Shift while dragging to use termy's own selection instead.
  Cmd+click still opens links.

## 0.2.8 — 2026-10-07

- termy now runs on SwiftTerm 1.20, a newer version of the terminal engine
  with many upstream rendering and input fixes.
- Selected text stays readable. It is drawn in the terminal's text color on
  the selection highlight in both dark and light mode, so colored output
  inside a selection shows in that one color while selected.
- Scrolling back through a pane's history no longer snaps to the bottom each
  time new output arrives. The pane follows new output again once you scroll
  back down.

## 0.2.7 — 2026-10-07

- Trackpad scrolling now follows your fingers instead of racing ahead of
  them. Every scroll event used to move at least one full row, and a
  trackpad sends dozens of tiny events per second, so a gentle swipe flew
  through the scrollback and a quick flick jumped a whole screen at a time.
  Scrolling now moves by the distance you swipe, at the same speed as
  Ghostty: momentum eases out smoothly, a mouse wheel moves three rows per
  notch, and Claude Code, `less`, and other full-screen apps scroll at the
  same rate. A flick keeps scrolling the pane it started in even if the
  pointer drifts onto a neighboring pane. To adjust the speed, run
  `defaults write app.termy.macos termy.scrollSensitivity -float 0.8`
  (lower is slower; it takes effect immediately).

## 0.2.6 — 2026-10-04

- The ALL view now gives every pane the same share of the window instead of
  giving every project the same share. Panes used to be grouped into one
  equal-sized cell per project, so a project with a single pane took as much
  room as one with six. Panes now sit in one even grid — 5 panes as 3 + 2,
  7 as 3 + 2 + 2 — with each project's panes kept next to each other in chip
  order, and ⌘[ / ⌘] walk them left to right, top to bottom. Single-project
  views keep the column layout you built with ⌘D / ⌘⇧D.

## 0.2.5 — 2026-09-28

- ⌘[ / ⌘] now move focus through panes in on-screen order — left column to
  right, top to bottom within each column — instead of the order the panes
  were created. Inserting a column next to a middle one with ⌘D, or adding a
  pane to an earlier column with ⌘⇧D, used to send focus jumping around the
  grid. In the ALL view with several projects, focus walks the project
  clusters in chip order and applies the same rule inside each cluster.

## 0.2.4 — 2026-09-05

- Codex hooks: termy now repairs the deprecated `[features].codex_hooks`
  setting at launch, not only when hooks are (re)installed. Upgrading from
  0.2.2 left the old key in place because the hook path already matched, so
  Codex kept warning on every start; `omx setup` also writes the old key
  back. The Codex Hooks… menu reports the repair when run by hand.
- Running the unit tests no longer rewrites `~/.claude` and `~/.codex`. The
  test host used to run termy's real launch sequence, which re-pointed both
  hook configurations at the DerivedData build on every test run.

## 0.2.3 — 2026-09-05

- Codex hook setup now enables `[features].hooks` instead of the deprecated
  `[features].codex_hooks` setting. Installing or reinstalling termy's Codex
  hooks removes the deprecated alias while preserving other feature settings
  and user hooks. Existing installations can migrate by uninstalling and
  reinstalling hooks from termy → Codex Hooks….

## 0.2.2 — 2026-09-02

- Drag the titlebar project chips to reorder them. Project order used to be derived from the sequence the first pane of each project opened in, with no way to change it. A user-set order now layers on top of that: chips you've moved come first, projects you haven't touched follow in the derived order, and a project drops out on its own when its last pane closes. Opening a new project appends it instead of reshuffling what's already there. The same order drives the chip strip, the ⌘1–9 numbering, and the project clusters in the ALL view, so they never disagree. A drag under 4pt still reads as a plain filter switch, the strip auto-scrolls when the pointer reaches a viewport edge, and the ALL chip stays pinned first. The order survives a restart alongside the rest of the window record; session files written by older builds decode without one and fall back to the derived order.
- App icon returns to the dark tile. 0.2.1 moved the mark onto a light/paper background; the near-black gradient with the mint-green glyph is back, byte-for-byte the artwork that shipped before 0.2.1.

## 0.2.1 — 2026-08-22

- New app icon. The mark moves from a near-black tile to a light one — white/off-white gradient, deep-green glyph, and the three brand pills (teal, amber, pink) re-mixed at full opacity so they stay saturated against paper instead of washing out. The dark tile disappeared into the Dock on dark wallpapers and read as a featureless square at 16pt; the light version keeps its silhouette at every size.

## 0.2.0 — 2026-05-18

- Multi-window support. ⌘N opens an independent new window — its own pane grid, project filter, and split behaviour — cascaded off the front window so it doesn't land exactly on top. ⌘T now adds a pane to the current window (⌘N did this previously; the ⌘/ shortcut overlay and the dashboard's empty-state hint legend reflect the new mapping). The use case is spreading agent work across multiple monitors.
- The mission-control dashboard aggregates every window. Each window's bottom bar shows the pane chips for all open windows, not just its own. Clicking a chip — or tapping a WAITING notification banner — brings the owning window forward and focuses the right pane, wherever it lives.
- Full session restore. Quit with several windows open at different sizes and positions, relaunch, and they all come back: window frames, pane layouts, and project filters. A frame that would land off-screen (a monitor was unplugged) is clamped back onto a visible display. The session file is schema-versioned and written atomically, with the same quarantine-on-corruption handling as the per-project workspace store.

## 0.1.8 — 2026-05-04

- Pane caret unifies to a single mono color (white in dark mode, black in light mode) instead of taking the per-project accent. Multi-pane windows feel calmer and the caret stays legible regardless of the focus-border color.
- Refreshed per-project accent palette to a jewel-tone set with broader hue spread. The prior pastel/Tailwind-300 family read as washed out once the alpha-blended header tint and pill fills muted them further; consecutive panes now contrast strongly. Dark `headerTintAlpha` drops 0.65 → 0.5 so the more saturated colors don't crush the pane behind them.
- Mission-control dashboard skips re-renders when only timestamps changed. Hook events that just stamped `updatedAt` / `lastPtyActivityAt` were forcing a full SwiftUI re-measure of the chip strip on every PTY chunk, pegging the main thread on 9-pane windows; the dashboard diff now ignores fields the chips don't render. Mission-control bar height changes are also de-bounced against equal values to break a measurement-probe feedback loop.
- CMD+click on a path no longer pops a "해당 프로그램을 실행할 수 없습니다" alert. SwiftTerm's link detector matches paths like `./src/main.swift`, but `NSWorkspace.shared.open` on a scheme-less URL fails loudly — common reproducer was an incidental trackpad tap landing while CMD was held for ⌘+TAB. The opener now no-ops on path matches and only routes URLs whose scheme NSWorkspace can actually handle.
- Closing the last pane no longer stalls visibly. The shutdown autosave that ran inside `applicationWillTerminate` blocked the main thread for up to 2s; the flush now starts the moment the workspace empties, so by the time the app terminates the disk write is in flight (often complete) and the WillTerminate budget shrinks to 0.5s.

## 0.1.7 — 2026-04-28

- Drag-and-drop file paths into the terminal. Drop one or more files from Finder onto a pane and termy injects the absolute paths as typed text — backslash-escaped so unquoted shell context (zsh prompt) parses each as a single argument. TUI clients (Claude Code, Codex) receive the same text into their input fields, mirroring the drag-from-Finder UX iTerm2 / Terminal.app provide. Multiple files are space-separated.
- Shift+Enter now inserts a newline inside Claude Code (and other CLIs that don't push the kitty keyboard `disambiguate` flag). Termy intercepts Shift+Return when the kitty flag is off and sends `ESC + CR` — the same byte sequence as macOS Option+Enter, which Claude Code already documents as its multiline shortcut. Codex CLI's existing kitty path (`CSI 13;2u`) is unchanged.

## 0.1.6 — 2026-04-28

- Codex: replace 8s fake-WAIT heuristic with two-stage POSSIBLY_WAITING → WAITING(.promotedFromPossible). Reasoning-model silence (GPT-5/o-series) no longer triggers spurious WAIT chips or sounds; PTY byte arrival reverts the silent interim state. Total silence-to-sound is now ~20s.
- ⌘⌥G now jumps to the next dashboard chip — single-handed alternative to ⌘⌥], pairing with ⌘G (next WAITING) under different modifiers. Listed in the ⌘/ shortcuts overlay.

## 0.1.5 — 2026-04-26

- Codex CLI support: termy now reads Codex's hook events alongside Claude
  Code's, so panes running `codex` get the same live IDLE / THINK / WAIT
  chips and macOS notifications. `PermissionRequest` is the THINK→WAIT
  trigger (Codex's equivalent of CC's permission notification).
- Codex install path: <kbd>termy</kbd> menu → *Codex Hooks…* writes to
  `~/.codex/config.toml` with the same non-destructive merge contract as
  the Claude Code installer (marker-tagged blocks, backup before write,
  user blocks preserved).
- Foreground-process detection: 1 Hz watcher synthesizes
  `SessionStart` / `SessionEnd` when `claude` or `codex` enters or leaves
  the foreground PG of a pane's shell. Closes Codex's missing
  `SessionEnd` event and resets the chip when the user types `/exit`.
- Active pane now wears the project accent border; inactive panes dim,
  making focus state legible at a glance across a packed dashboard.
- Project filter respects the last active pane: changing the filter
  returns focus to the previously focused pane in that scope rather than
  the topmost.
- Dashboard chip's state pill no longer compresses its label when the
  chip is narrow.

## 0.1.4 — 2026-04-25

- App icon: drop the small blue pill that sat below the underscore in
  the `>_<` face. Eyebrows + face only — cleaner read at small sizes.

## 0.1.3 — 2026-04-25

- Dashboard chip redesign: per-pane state now reads as a right-side
  capsule with a blinking dot for THINK/WAIT, the chip body becomes a
  neutral surface that holds up in light and dark modes, and a left
  accent bar carries the project hue so chips for the same project
  group visually.
- Caret no longer bleeds through SwiftTerm's marked-text overlay as
  a faint gray box during Korean / CJK IME composition.
- Focused pane gets a blinking bar caret; previously the focus state
  was ambiguous when the pane held a TUI that hadn't issued DECSCUSR.
- Forcing a full SwiftTerm redraw after a pane is unparked fixes the
  blank-frame flicker that showed up on the first redraw.
- IDLE dashboard chip stays gray even when `needsAttention` is set
  (e.g. an `auth_success` notification), instead of flashing accent
  blue and reading like a blocking THINK/WAIT chip.

## 0.1.2 — 2026-04-25

- ALL view now packs projects into a balanced grid (e.g. 2×2 for four
  projects) instead of stacking them as thin vertical columns. Each
  project's internal row/column layout is preserved inside its grid cell.

## 0.1.1 — 2026-04-25

- Project filter chips now sit in the titlebar zone, reclaiming ~28pt of
  vertical space for the workspace. Empty regions of the bar still drag the
  window.

## 0.1.0 — 2026-04-22

Initial release.
