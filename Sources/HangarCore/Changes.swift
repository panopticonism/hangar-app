import Foundation

public enum Changes {
    /// How many files have uncommitted changes, or nil if git can't say.
    public static func count(in dir: String) -> Int? {
        Shell.git(dir, "status", "--porcelain").map { $0.split(separator: "\n").count }
    }

    /// A folder name of its own for each repo folder.
    public static func name(for dir: String) -> String { String(dir.map { $0.isLetter || $0.isNumber ? $0 : "-" }) }

    /// Where the branch left its base.
    private static func start(of dir: String, base: String?) -> String {
        for ref in [base.map { "origin/\($0)" }, "origin/HEAD", "origin/main", "origin/master", "main", "master"].compactMap({ $0 }) {
            if let b = Shell.git(dir, "merge-base", ref, "HEAD") { return b.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        return "HEAD"
    }

    public struct Pair: Sendable, Equatable {
        /// The file as it was, a copy; and as it is, the file itself. An empty one stands in for a new or deleted one.
        public var before: String, after: String
    }

    /// The same changes as `patch`, as files to compare side by side. The copies go in `folder`, replacing
    /// what was there. Nil if there are more than `limit`, or a file can't be read.
    public static func pairs(of dir: String, base: String?, into folder: URL, limit: Int) -> [Pair]? {
        let from = start(of: dir, base: base)
        guard let top = Shell.git(dir, "rev-parse", "--show-toplevel")?.trimmingCharacters(in: .newlines),
              let changed = Shell.git(top, "diff", "--name-status", "-z", "--no-renames", from),
              let new = Shell.git(top, "ls-files", "-z", "--others", "--exclude-standard") else { return nil }
        let parts = changed.split(separator: "\0").map(String.init)
        var files = stride(from: 0, to: parts.count - 1, by: 2).map { (kind: parts[$0], path: parts[$0 + 1]) }
        files += new.split(separator: "\0").map { (kind: "A", path: String($0)) }
        guard files.count <= limit else { return nil }
        let fm = FileManager.default
        try? fm.removeItem(at: folder)
        func write(_ data: Data, _ side: String, _ path: String) -> String? {
            let f = folder.appending(path: side).appending(path: path)
            do {
                try fm.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try data.write(to: f)
                try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: f.path)
            } catch { return nil }
            return f.path
        }
        var out: [Pair] = []
        for f in files {
            var old = Data()
            if f.kind != "A" {
                guard let r = Shell.run("git", ["-C", top, "show", "\(from):\(f.path)"]), r.status == 0 else { return nil }
                old = r.data
            }
            guard let before = write(old, "before", f.path),
                  let after = f.kind == "D" ? write(Data(), "deleted", f.path) : top + "/" + f.path else { return nil }
            out.append(Pair(before: before, after: after))
        }
        return out
    }

    /// Everything not on the base branch yet, committed or not, new files included. Empty if there's nothing.
    public static func patch(of dir: String, base: String?) -> String {
        let from = start(of: dir, base: base)
        var out = Shell.git(dir, "diff", "--no-color", "--no-ext-diff", "--no-textconv", from) ?? ""
        let new = Shell.run("git", ["-C", dir, "ls-files", "-z", "--others", "--exclude-standard", "--full-name", ":/"])?.out.split(separator: "\0") ?? []
        guard let top = Shell.git(dir, "rev-parse", "--show-toplevel")?.trimmingCharacters(in: .newlines) else { return out }
        for f in new.prefix(200) {
            // It says 1 when files differ, which these always do
            out += Shell.run("git", ["-C", top, "diff", "--no-color", "--no-ext-diff", "--no-textconv", "--no-index", "--", "/dev/null", String(f)])?.out ?? ""
        }
        return out
    }
}

/// What deleting a chat or ticket does, worked out before asking.
public struct Removal: Sendable, Equatable {
    public var thread: Thread
    /// Why it can't be deleted.
    public var blocked: String?
    /// What a review's worktree has that goes with it, often left by its Claude running the tests.
    public var losing: [String] = []

    public static func plan(_ t: Thread, heads: [String: String]) -> Removal {
        if let r = t.review { return Removal(thread: t, losing: losing(r, t, prHead: heads[r.dir])) }
        guard t.kind == .ticket else { return Removal(thread: t) }
        for w in t.worktrees {
            if let why = unsaved(w, prHead: heads[w.dir]) { return Removal(thread: t, blocked: why) }
        }
        return Removal(thread: t)
    }

    private static func losing(_ r: Review, _ t: Thread, prHead: String?) -> [String] {
        guard !t.worktrees.isEmpty else { return [] }
        var out = (Shell.git(r.dir, "status", "--porcelain") ?? "").split(separator: "\n").map { String($0.dropFirst(3)) }
        let head = Shell.git(r.dir, "rev-parse", "HEAD")?.trimmingCharacters(in: .newlines) ?? ""
        if head != r.head, head != prHead, (Shell.git(r.dir, "branch", "-r", "--contains", head) ?? "").isEmpty { out.append("Commits that aren't in the pull request") }
        return out
    }

    /// Work in the worktree that exists nowhere else.
    static func unsaved(_ w: Worktree, prHead: String?) -> String? {
        guard let n = Changes.count(in: w.dir), let head = Shell.git(w.dir, "rev-parse", "HEAD")?.trimmingCharacters(in: .newlines) else {
            return "Git can't read the \(w.repo) worktree."
        }
        if n > 0 { return "\(w.repo) has \(n) uncommitted \(n == 1 ? "file" : "files") on \(w.branch)." }
        // A merged PR's remote branch is often gone, but GitHub keeps the PR's commits
        if head == prHead { return nil }
        let remote = Shell.git(w.dir, "branch", "-r", "--contains", head) ?? ""
        // Nothing of its own yet, or merged here
        let elsewhere = (Shell.git(w.dir, "branch", "--contains", head, "--format=%(refname:short)") ?? "").split(separator: "\n").contains { $0 != w.branch && !$0.hasPrefix("(") }
        return remote.isEmpty && !elsewhere ? "\(w.repo) has commits on \(w.branch) that aren't pushed." : nil
    }

    /// Its Claude has to have exited. Returns what went wrong, if anything.
    public func run(paths: Paths, heads: [String: String]) -> String? {
        if thread.kind == .ticket {
            for w in thread.worktrees {
                // Checked again: something may have changed while you were asked
                if let why = Self.unsaved(w, prHead: heads[w.dir]) { return why }
                guard let r = Shell.run("git", ["-C", w.repoDir, "worktree", "remove", w.dir]), r.status == 0 else {
                    return "Git couldn't remove \(w.dir)."
                }
                _ = Shell.git(w.repoDir, "branch", "-D", "--", w.branch)
            }
        }
        if let r = thread.review {
            guard Self.losing(r, thread, prHead: heads[r.dir]) == losing else { return "Something in its worktree just changed, so nothing was deleted. Try again." }
            if !thread.worktrees.isEmpty {
                let done = Shell.run("git", ["-C", r.repoDir, "worktree", "remove"] + (losing.isEmpty ? [] : ["--force"]) + [r.dir])
                guard done?.status == 0 else { return "Git couldn't remove \(r.dir): \(Create.why(done))" }
            } else { _ = Shell.git(r.repoDir, "worktree", "prune") }
            _ = Shell.git(r.repoDir, "branch", "-D", "--", r.branch)
        }
        let file = thread.id.replacingOccurrences(of: "/", with: "_") + ".json"
        var files = [paths.status.appending(path: file)]
        if thread.kind == .chat { files.append(paths.chats.appending(path: "\(thread.id.dropFirst("chat:".count)).json")) }
        if let r = thread.review { files.append(Review.file(r.id, paths)) }
        for f in files where FileManager.default.fileExists(atPath: f.path) {
            do { try FileManager.default.removeItem(at: f) } catch { return error.localizedDescription }
        }
        return nil
    }
}

/// Deleting everything that's done, except what has work that exists nowhere else.
public struct Cleanup: Sendable, Equatable {
    public struct Kept: Sendable, Equatable {
        public var title: String, why: String
        public init(title: String, why: String) { self.title = title; self.why = why }
    }
    public var removals: [Removal] = []
    public var kept: [Kept] = []

    public static func plan(_ threads: [Thread], heads: [String: String]) -> Cleanup {
        var out = Cleanup()
        for t in threads where Search.group(t) == .done {
            let r = Removal.plan(t, heads: heads)
            if let why = r.blocked { out.kept.append(Kept(title: t.title, why: why)) }
            else if !r.losing.isEmpty {
                out.kept.append(Kept(title: t.title, why: "Its worktree has \(r.losing.count == 1 ? r.losing[0] : "\(r.losing.count) changes")."))
            } else { out.removals.append(r) }
        }
        return out
    }
}
