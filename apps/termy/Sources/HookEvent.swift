// HookEvent.swift
//
// Wire format for messages traveling over /tmp/termy-$UID.sock.
// Producer side is the `termy-hook` CLI; consumer is HookDaemon.
//
// Schema is *slimmed* vs. what Claude Code actually passes to hooks — raw CC
// payloads include large fields (e.g. SessionStart carries a full plugin
// prompt blob, 150KB+). The helper binary drops noise before writing, so the
// daemon only parses a small, stable subset.

import Foundation

/// Canonical CC hook event names, plus `PtyExit` emitted synthetically by
/// PtyController when the child process exits (no real hook fires for hard
/// crashes — this is the only reliable ERRORED signal).
enum HookEventKind: String, Codable {
    case sessionStart         = "SessionStart"
    case sessionEnd           = "SessionEnd"
    case userPromptSubmit     = "UserPromptSubmit"
    case preToolUse           = "PreToolUse"
    case postToolUse          = "PostToolUse"
    case postToolUseFailure   = "PostToolUseFailure"
    case stop                 = "Stop"
    case stopFailure          = "StopFailure"
    case subagentStop         = "SubagentStop"
    case notification         = "Notification"
    case permissionRequest    = "PermissionRequest" // Codex-only WAIT trigger
    case preInvocation        = "PreInvocation"     // Antigravity model invocation start
    case postInvocation       = "PostInvocation"    // Antigravity tool batch end
    case agentStatus          = "AgentStatus" // opencode TUI plugin: derived pane status in meta.reason
    case ptyExit              = "PtyExit" // synthetic from PtyController on pty EOF
}

/// One event as it appears on the socket, line-delimited JSON.
struct HookEvent: Codable {
    let event: HookEventKind
    var paneId: String?          // initially $TERMY_PANE_ID
    var projectId: String?       // initially $TERMY_PROJECT_ID
    let ts: Double               // unix seconds (sub-second resolution on synthetic events)
    /// Wire label for the source. "claude-code" / "codex" / "antigravity" for
    /// hook-originated events, "termy" for synthetic ones (PtyExit, fg-process
    /// synthesis). Use `agentKind` for typed dispatch — `nil` means "synthetic,
    /// inherit the pane's existing kind".
    let agent: String
    let meta: Meta
    var codexParentHasTTY: Bool?  // absent on older hooks

    /// Typed view of `agent`. nil for synthetic events; the daemon should
    /// keep the pane's prior `agentKind` in that case.
    var agentKind: AgentKind? { AgentKind.from(rawAgent: agent) }

    enum CodingKeys: String, CodingKey {
        case event
        case paneId = "pane_id"
        case projectId = "project_id"
        case ts
        case agent
        case meta
        case codexParentHasTTY = "codex_parent_has_tty"
    }

    /// Event-specific payload (kept small by `termy-hook`).
    struct Meta: Codable {
        var sessionId: String?
        var cwd: String?
        var transcriptPath: String?          // Antigravity transcript_path
        var source: String?                  // SessionStart: "startup" | "resume" | "compact"
        var reason: String?                  // SessionEnd: "clear" | "exit" | ...; Notification: "permission" | "idle" | "mcp_elicit"; AgentStatus: "idle" | "running" | "permission" | "question" | "succeeded" | "failed"; Antigravity Stop: "CASCADE_DONE" | "TERMINAL_STEP_TYPE" | "ERROR" | ...
        /// Claude Code's Notification payload carries `notification_type`
        /// (permission_prompt, idle_prompt, ...) and no `reason`.
        var notificationType: String?        // Notification
        var prompt: String?                  // UserPromptSubmit, truncated
        var lastAssistantMessage: String?    // Stop, truncated
        /// CC actually sends this as a numeric string ("0"/"1") despite the
        /// field name, so we accept it as String? and let the daemon ignore
        /// the exact value. Typing it as Bool? crashed every Stop decode.
        var stopHookActive: String?          // Stop
        var toolName: String?                // Pre/PostToolUse
        var toolUseId: String?               // Pre/PostToolUse
        var toolInput: String?               // Pre/PostToolUse, truncated
        var error: String?                   // Antigravity PostToolUse error
        var exitCode: Int32?                 // PtyExit

        /// Normalized Notification reason: an explicit `reason` (legacy
        /// payloads) wins, else `notification_type` mapped onto the
        /// "permission" | "idle" | "mcp_elicit" vocabulary the state machine
        /// and Notifier use. Unknown types pass through as the raw string.
        var notificationReason: String? {
            if let reason { return reason }
            guard let type = notificationType else { return nil }
            switch type {
            case "permission_prompt": return "permission"
            case "idle_prompt": return "idle"
            case "elicitation_dialog", "elicitation_url_dialog": return "mcp_elicit"
            default: return type
            }
        }

        enum CodingKeys: String, CodingKey {
            case sessionId = "session_id"
            case cwd
            case transcriptPath = "transcript_path"
            case source
            case reason
            case notificationType = "notification_type"
            case prompt
            case lastAssistantMessage = "last_assistant_message"
            case stopHookActive = "stop_hook_active"
            case toolName = "tool_name"
            case toolUseId = "tool_use_id"
            case toolInput = "tool_input"
            case error
            case exitCode = "exit_code"
        }
    }
}
