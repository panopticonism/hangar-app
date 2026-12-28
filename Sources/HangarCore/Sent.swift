import Foundation

/// Something you selected or copied in another app, on its way to a Claude.
public struct Sent: Sendable, Equatable {
    public enum What: Sendable, Equatable { case text(String), files([String]) }
    public var what: What
    /// The app it's from, when that's known.
    public var app: String?
    /// When it was copied, when that's known.
    public var copied: Date?

    public init?(text: String, app: String? = nil) {
        // Control characters would be keys in a terminal
        let clean = String(String.UnicodeScalarView(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").unicodeScalars
            .filter { $0 == "\n" || $0 == "\t" || !($0.value < 0x20 || (0x7f...0x9f).contains($0.value)) }))
            .trimmingCharacters(in: .newlines)
        guard clean.contains(where: { !$0.isWhitespace }) else { return nil }
        self.init(what: .text(clean), app: app)
    }

    public init?(files: [String], app: String? = nil) {
        let good = files.filter { !$0.unicodeScalars.contains { $0.value < 0x20 || (0x7f...0x9f).contains($0.value) } }
        guard !good.isEmpty else { return nil }
        self.init(what: .files(good), app: app)
    }

    private init(what: What, app: String?) { self.what = what; self.app = app }

    /// A link Hangar knows what to do with by itself: a pull request or an issue.
    public var link: String? {
        guard case .text(let s) = what else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.hasPrefix("https://") && (PullRequestLink(t) != nil || TicketName(t) != nil) ? t : nil
    }

    public var isPicture: Bool {
        guard case .files(let f) = what, f.count == 1 else { return false }
        return ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff"].contains((f[0] as NSString).pathExtension.lowercased())
    }

    /// Its first line, or the files' names.
    public var title: String {
        switch what {
        case .text(let s): String((s.split(separator: "\n").first { $0.contains { !$0.isWhitespace } } ?? "").trimmingCharacters(in: .whitespaces).prefix(300))
        case .files(let f): f.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
        }
    }

    /// "12 lines from Slack"
    public var summary: String {
        let much = switch what {
        case .text(let s): { let n = s.split(separator: "\n", omittingEmptySubsequences: false).count; return n == 1 ? "Text" : "\(n) lines" }()
        case .files(let f): f.count > 1 ? "\(f.count) files" : isPicture ? "Picture" : "File"
        }
        return app.map { "\(much) from \($0)" } ?? much
    }

    /// "copied 12 min ago", for one that may not be what you meant.
    public func age(now: Date = Date()) -> String? {
        guard let copied else { return nil }
        let m = Int(now.timeIntervalSince(copied)) / 60
        return m < 1 ? nil : m < 60 ? "copied \(m) min ago" : "copied \(m / 60) h ago"
    }

    /// As a message, after what you say about it.
    public func message(with words: String = "") -> String {
        let from = app.map { " in \($0)" } ?? ""
        let body = switch what {
        case .text(let s): "I selected this\(from):\n\n<selected-text>\n\(s.replacingOccurrences(of: "</selected-text", with: "<\\/selected-text", options: .caseInsensitive))\n</selected-text>"
        case .files(let f): "I selected \(f.count == 1 ? "this file" : "these files")\(from):\n\n" + f.joined(separator: "\n")
        }
        let w = words.trimmingCharacters(in: .whitespacesAndNewlines)
        return w.isEmpty ? body : "\(w)\n\n\(body)"
    }

    /// What to paste into a Claude's prompt, one at a time. It turns a picture's path into the picture.
    public var pastes: [String] {
        switch what {
        case .text: [message() + "\n\n"]
        case .files(let f): f.map { $0.replacing(#/[^A-Za-z0-9_\/.,:@%+=\-\u{80}-\u{10FFFF}]/#) { "\\\($0.output)" } + " " }
        }
    }

    // MARK: Files of its own

    /// Text too long for a message goes in a file.
    public func fitted(_ paths: Paths) -> Sent {
        guard case .text(let s) = what, s.utf8.count > 60_000, let file = try? Self.save(Data(s.utf8), as: "txt", paths) else { return self }
        var out = Sent(what: .files([file]), app: app)
        out.copied = copied
        return out
    }

    public static func save(_ data: Data, as type: String, _ paths: Paths) throws -> String {
        try FileManager.default.createDirectory(at: paths.sent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = paths.sent.appending(path: "\(type == "png" ? "picture" : "text")-\(UUID().uuidString.prefix(8).lowercased()).\(type)")
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return file.path
    }

    /// Deletes the ones from more than a month ago.
    public static func tidy(_ paths: Paths, now: Date = Date()) {
        for f in (try? FileManager.default.contentsOfDirectory(at: paths.sent, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            if let at = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, now.timeIntervalSince(at) > 30 * 86400 {
                try? FileManager.default.removeItem(at: f)
            }
        }
    }
}
