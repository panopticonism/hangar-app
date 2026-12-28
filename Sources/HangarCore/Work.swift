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
        let plain = command.contains(#/worktree\s+add|gtr\s+new/#)
        let from = plain ? min(since, Date().addingTimeInterval(-900)) : since
        let text = command + "\n" + output
        for branch in Set(Git.newWorktrees(in: root, since: from)) where mentions(text, branch) {
            let others = jsonRecords(Work.self, in: paths.work).filter { $0.thread != thread }
            if others.contains(where: { $0.branches.contains(branch) }) { continue }
            // A chat doesn't take over a ticket that's being worked on
            let ticket = Git.ticket(of: branch)
            if thread.hasPrefix("chat:"), others.contains(where: { $0.thread == ticket })
                || FileManager.default.fileExists(atPath: paths.status.appending(path: ticket.replacingOccurrences(of: "/", with: "_") + ".json").path) { continue }
            var w = read(thread, paths) ?? Work(thread: thread, root: root)
            if !w.branches.contains(branch) { w.branches.append(branch); try? w.save(paths) }
        }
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
