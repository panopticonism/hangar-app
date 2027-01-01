import Foundation

/// How Hangar knows what each Claude is doing: Claude Code runs `Hangar hook <state>` as things happen.
/// The hooks are given to the Claudes Hangar starts, so your own Claude settings stay as they are.
public enum Hook {
    static let events = ["UserPromptSubmit": "working", "PreToolUse": "working", "PostToolUse": "working", "PostToolUseFailure": "working",
                         "Notification": "needs-input", "Stop": "done", "SessionStart": "idle", "SessionEnd": "ended"]

    /// For `claude --settings`. `reads` is a folder it can read from without asking.
    static func settings(program: String, reads: String? = nil, pinsPrompt: Bool = false) -> String? {
        let hooks = events.mapValues { state in
            [["hooks": [["type": "command", "command": "\(Launch.quote(program)) hook \(state) >/dev/null 2>&1 || true", "timeout": 5, "async": true] as [String: Any]]]]
        }
        var all: [String: Any] = ["hooks": hooks]
        // Claude speeds up quick scrolling, on top of the Mac doing so
        if pinsPrompt { all["wheelScrollAccelerationEnabled"] = false }
        if let reads { all["permissions"] = ["allow": ["Read(/\(reads)/**)"]] }
        return (try? JSONSerialization.data(withJSONObject: all, options: .withoutEscapingSlashes)).map { String(decoding: $0, as: UTF8.self) }
    }

    struct Input: Decodable { var session_id: String?, hook_event_name: String?, tool_name: String?, notification_type: String?, message: String? }

    /// The notifications that wait for you; the others only tell you something.
    static let waits: Set<String?> = ["permission_prompt", "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input", "quota_auto_resume_stale"]

    /// A shell command, and what it printed or why it failed.
    private static func command(_ input: Data) -> (command: String, output: String, use: String)? {
        guard let j = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
              let command = (j["tool_input"] as? [String: Any])?["command"] as? String else { return nil }
        let r = j["tool_response"] ?? j["error"]
        let parts = (r as? [String: Any]).map { [$0["stdout"], $0["stderr"]].compactMap { $0 as? String } } ?? [r as? String].compactMap { $0 }
        return (command, parts.joined(separator: "\n"), j["tool_use_id"] as? String ?? "")
    }

    /// Saves what a Claude is doing, from the hook's input.
    public static func record(_ state: String, thread: String, input: Data, paths: Paths) {
        guard events.values.contains(state) else { return }
        let i = try? JSONDecoder().decode(Input.self, from: input)
        if state == "needs-input", i?.notification_type != nil && !waits.contains(i?.notification_type)
            || i?.notification_type == nil && i?.message?.localizedCaseInsensitiveContains("waiting for your input") == true { return }
        let file = paths.status.appending(path: thread.replacingOccurrences(of: "/", with: "_") + ".json")
        let last = try? JSONDecoder().decode(StatusRecord.self, from: Data(contentsOf: file))
        // Deleted while its Claude was still stopping
        if i?.hook_event_name == "SessionEnd", last == nil { return }
        let known = last?.session ?? ""
        switch i?.hook_event_name {
        case "PreToolUse": if let c = command(input) { Making.begin(c.command, use: c.use, thread: thread, paths: paths) }
        case "PostToolUse", "PostToolUseFailure":
            guard let c = command(input) else { break }
            Work.claim(for: thread, command: c.command, output: c.output, since: Date(timeIntervalSince1970: (last?.at ?? Date().timeIntervalSince1970) - 1), paths: paths)
            Making.end(use: c.use, paths: paths)
        case "UserPromptSubmit", "Stop", "SessionEnd": Making.endAll(of: thread, paths: paths)
        default: break
        }
        let session = i?.session_id ?? ""
        // After /clear or a resume, the old session's end can come after the new one's start
        if state == "ended", !session.isEmpty, !known.isEmpty, session != known { return }
        let now = Date().timeIntervalSince1970.rounded(.down)
        let going = ["working", "needs-input"].contains(last?.state) && i?.hook_event_name != "UserPromptSubmit"
        var r = StatusRecord(thread: thread, state: state, session: session.isEmpty ? known : session, at: now)
        r.active = ["idle", "ended"].contains(state) ? last.map { $0.active ?? $0.at ?? 0 } ?? 0 : now
        r.turn = going ? last?.turn ?? now : now
        r.since = state == "working" ? r.turn : now
        r.tool = i?.hook_event_name == "PreToolUse" ? i?.tool_name : nil
        if state == "needs-input" {
            // A question and an approval send the same notification
            r.tool = last?.tool
            r.asks = ![nil, "permission_prompt"].contains(i?.notification_type) || r.tool == "AskUserQuestion"
            if last?.state == state { r.since = last?.since ?? now }
        }
        try? FileManager.default.createDirectory(at: paths.status, withIntermediateDirectories: true)
        try? JSONEncoder().encode(r).write(to: file, options: .atomic)
    }
}
