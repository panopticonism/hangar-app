import Foundation

/// How Hangar knows what each Claude is doing: Claude Code runs `Hangar hook <state>` as things happen.
/// The hooks are given to the Claudes Hangar starts, so your own Claude settings stay as they are.
public enum Hook {
    static let events = ["UserPromptSubmit": "working", "PreToolUse": "working", "PostToolUse": "working",
                         "Notification": "needs-input", "Stop": "done", "SessionStart": "idle", "SessionEnd": "ended"]

    /// For `claude --settings`.
    static func settings(program: String) -> String? {
        let hooks = events.mapValues { state in
            [["hooks": [["type": "command", "command": "\(Launch.quote(program)) hook \(state) >/dev/null 2>&1 || true", "timeout": 5, "async": true] as [String: Any]]]]
        }
        return (try? JSONSerialization.data(withJSONObject: ["hooks": hooks], options: .withoutEscapingSlashes)).map { String(decoding: $0, as: UTF8.self) }
    }

    struct Input: Decodable { var session_id: String?, notification_type: String?, message: String? }

    /// Saves what a Claude is doing, from the hook's input.
    public static func record(_ state: String, thread: String, input: Data, paths: Paths) {
        guard events.values.contains(state) else { return }
        let i = try? JSONDecoder().decode(Input.self, from: input)
        // Sent after a minute without an answer, or after signing in: not a question
        if state == "needs-input", ["idle_prompt", "auth_success"].contains(i?.notification_type)
            || i?.notification_type == nil && i?.message?.localizedCaseInsensitiveContains("waiting for your input") == true { return }
        let file = paths.status.appending(path: thread.replacingOccurrences(of: "/", with: "_") + ".json")
        let known = (try? JSONDecoder().decode(StatusRecord.self, from: Data(contentsOf: file)))?.session ?? ""
        let session = i?.session_id ?? ""
        // After /clear or a resume, the old session's end can come after the new one's start
        if state == "ended", !session.isEmpty, !known.isEmpty, session != known { return }
        let value: [String: Any] = ["thread": thread, "state": state, "session": session.isEmpty ? known : session, "at": Int(Date().timeIntervalSince1970)]
        try? FileManager.default.createDirectory(at: paths.status, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: value).write(to: file, options: .atomic)
    }
}
