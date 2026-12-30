import Foundation

/// A ticket started before anyone knew which repos it needs, and the branches a chat's or ticket's Claude
/// has made worktrees on: those belong to it whatever they're called.
struct Work: Codable {
    var thread: String
    var root: String
    /// Whether it's listed without any worktrees.
    var started = false
    /// The branch it was started with, for Claude to use as it is.
    var branch: String?
    /// What was typed to start it.
    var about: String?
    var branches: [String] = []
    var at: Double = Date().timeIntervalSince1970.rounded(.down)

    static func file(_ thread: String, _ paths: Paths) -> URL { paths.work.appending(path: thread.replacingOccurrences(of: "/", with: "_") + ".json") }
    static func read(_ thread: String, _ paths: Paths) -> Work? { try? JSONDecoder().decode(Work.self, from: Data(contentsOf: file(thread, paths))) }
    func save(_ paths: Paths) throws {
        try FileManager.default.createDirectory(at: paths.work, withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: Self.file(thread, paths), options: .atomic)
    }

    /// Files the worktrees a Claude's command just made under it. `since` is when the command started.
    static func claim(for thread: String, command: String, output: String, since: Date, paths: Paths) {
        guard !thread.hasPrefix("review:"), let root = ThreadStore(paths: paths).start else { return }
        // Its other commands may have reported since, so one that plainly makes a worktree gets longer
        let plain = makesWorktrees(command)
        let from = plain ? min(since, Date().addingTimeInterval(-900)) : since
        let text = command + "\n" + output
        for branch in Set(Git.newWorktrees(in: root, since: from)) where mentions(text, branch) {
            guard canTake(branch, for: thread, paths: paths) else { continue }
            var w = read(thread, paths) ?? Work(thread: thread, root: root)
            if !w.branches.contains(branch) { w.branches.append(branch); try? w.save(paths) }
        }
    }

    static func makesWorktrees(_ command: String) -> Bool { command.contains(#/worktree\s+add|gtr\s+new/#) }

    private static func canTake(_ branch: String, for thread: String, paths: Paths) -> Bool {
        let others = jsonRecords(Work.self, in: paths.work).filter { $0.thread != thread }
        if others.contains(where: { $0.branches.contains(branch) }) { return false }
        // A chat doesn't take over a ticket that's being worked on
        let ticket = Git.ticket(of: branch)
        return !(thread.hasPrefix("chat:") && (others.contains { $0.thread == ticket }
            || FileManager.default.fileExists(atPath: paths.status.appending(path: ticket.replacingOccurrences(of: "/", with: "_") + ".json").path)))
    }

    /// The new worktrees of commands that are still running, by branch.
    static func beingMade(in root: String, paths: Paths) -> [String: String] {
        var out: [String: String] = [:]
        // One whose end was never reported stops counting
        for m in jsonRecords(Making.self, in: paths.making) where !m.thread.hasPrefix("review:") && Date().timeIntervalSince1970 - m.at < 900 {
            for branch in Git.newWorktrees(in: root, since: m.since) where mentions(m.command, branch) && canTake(branch, for: m.thread, paths: paths) { out[branch] = m.thread }
        }
        return out
    }

    /// Whether it's there as a word of its own, not as part of a longer name.
    static func mentions(_ text: String, _ branch: String) -> Bool {
        func part(_ c: Character) -> Bool { c.isLetter || c.isNumber || "-_./".contains(c) }
        var from = text.startIndex
        while let r = text.range(of: branch, range: from..<text.endIndex) {
            let before = r.lowerBound == text.startIndex ? nil : text[text.index(before: r.lowerBound)]
            let after = r.upperBound == text.endIndex ? nil : text[r.upperBound]
            if !(before.map(part) ?? false), !(after.map(part) ?? false) { return true }
            from = text.index(after: r.lowerBound)
        }
        return false
    }
}

/// A command that makes worktrees, from its start to its end.
struct Making: Codable {
    var thread: String
    var command: String
    var at: Double
    /// The hook can run a moment after the command starts.
    var since: Date { Date(timeIntervalSince1970: at - 2) }

    private static func file(_ use: String, _ paths: Paths) -> URL { paths.making.appending(path: use.filter { $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) } + ".json") }

    static func begin(_ command: String, use: String, thread: String, paths: Paths) {
        guard Work.makesWorktrees(command) else { return }
        try? FileManager.default.createDirectory(at: paths.making, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? JSONEncoder().encode(Making(thread: thread, command: command, at: Date().timeIntervalSince1970)).write(to: file(use, paths), options: .atomic)
    }

    static func end(use: String, paths: Paths) { try? FileManager.default.removeItem(at: file(use, paths)) }

    /// Once its Claude has stopped, nothing more will be heard of these: you can cancel a command halfway.
    static func endAll(of thread: String, paths: Paths) {
        for f in (try? FileManager.default.contentsOfDirectory(at: paths.making, includingPropertiesForKeys: nil)) ?? [] {
            guard let m = try? JSONDecoder().decode(Making.self, from: Data(contentsOf: f)), m.thread == thread else { continue }
            Work.claim(for: thread, command: m.command, output: "", since: m.since, paths: paths)
            try? FileManager.default.removeItem(at: f)
        }
    }
}
