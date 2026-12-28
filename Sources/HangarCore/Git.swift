import Foundation

public enum Git {
    /// The ticket a branch belongs to: bug/abc-123-foo → ABC-123, chore/1597-foo → 1597, else the
    /// branch without its prefix.
    public static func ticket(of branch: String) -> String {
        if let m = branch.firstMatch(of: #/(?:^|[\/_-])([A-Za-z]+-[0-9]+)(?:-|$)/#) { return m.1.uppercased() }
        let rest = branch.firstIndex(of: "/").map { String(branch[branch.index(after: $0)...]) } ?? branch
        if let m = rest.firstMatch(of: #/^([0-9]+)(?:-|$)/#) { return String(m.1) }
        return rest
    }

    /// The project itself if it's a repo, and the repos one or two levels down.
    public static func repos(in root: String) -> [Repo] {
        let fm = FileManager.default
        let skip: Set = ["node_modules", "worktrees", "dist", "build", "vendor"]
        func isDir(_ p: String) -> Bool { var d: ObjCBool = false; return fm.fileExists(atPath: p, isDirectory: &d) && d.boolValue }
        // A worktree has a .git file, not a folder, so it isn't taken for a repo
        func isRepo(_ p: String) -> Bool { isDir(p + "/.git") }
        func below(_ p: String) -> [String] {
            ((try? fm.contentsOfDirectory(atPath: p)) ?? []).filter { !$0.hasPrefix(".") && !skip.contains($0) }
                .map { p + "/" + $0 }.filter(isDir)
        }
        var dirs = isRepo(root) ? [root] : []
        for a in below(root) { dirs += isRepo(a) ? [a] : below(a).filter(isRepo) }
        return dirs.map { Repo(name: ($0 as NSString).lastPathComponent, dir: $0) }.sorted { $0.name < $1.name }
    }

    static func plainFolders(in root: String) -> [Repo] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).filter { !$0.hasPrefix(".") }
            .map { Repo(name: $0, dir: root + "/" + $0, hasGit: false) }
            .filter { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: $0.dir, isDirectory: &d) && d.boolValue && !FileManager.default.fileExists(atPath: $0.dir + "/.git") }
    }

    /// The branches of worktrees made since then, read from git's own files.
    static func newWorktrees(in root: String, since: Date) -> [String] {
        let fm = FileManager.default
        return repos(in: root).flatMap { repo -> [String] in
            let dir = repo.dir + "/.git/worktrees"
            return ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).compactMap { name in
                guard let made = (try? fm.attributesOfItem(atPath: "\(dir)/\(name)"))?[.creationDate] as? Date, made >= since,
                      let head = try? String(contentsOfFile: "\(dir)/\(name)/HEAD", encoding: .utf8), head.hasPrefix("ref: refs/heads/") else { return nil }
                return head.dropFirst(16).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    static func worktrees(root: String) -> [Worktree] {
        repos(in: root).flatMap { repo -> [Worktree] in
            // Git keeps a folder per extra worktree here: without any, there's nothing to ask it
            let registered = (try? FileManager.default.contentsOfDirectory(atPath: repo.dir + "/.git/worktrees")) ?? []
            guard !registered.isEmpty, let out = Shell.git(repo.dir, "worktree", "list", "--porcelain") else { return [] }
            return parse(out).dropFirst().filter { FileManager.default.fileExists(atPath: $0.dir) }
                .compactMap { e in e.branch.map { Worktree(repo: repo.name, repoDir: repo.dir, dir: e.dir, branch: $0, root: root) } }
        }
    }

    /// The remote that is the link's repo, if any.
    static func remote(of dir: String, for link: PullRequestLink) -> String? {
        let want = "\(link.owner)/\(link.repo)".lowercased()
        for line in (Shell.git(dir, "remote", "-v") ?? "").split(separator: "\n") {
            let parts = line.split(whereSeparator: \.isWhitespace)
            if parts.count > 1, let m = parts[1].lowercased().firstMatch(of: #/[:/]([^/:]+/[^/]+?)(?:\.git)?/?$/#), m.1 == want { return String(parts[0]) }
        }
        return nil
    }

    static func parse(_ porcelain: String) -> [(dir: String, branch: String?)] {
        var out: [(dir: String, branch: String?)] = []
        for line in porcelain.split(separator: "\n") {
            if line.hasPrefix("worktree ") { out.append((String(line.dropFirst(9)), nil)) }
            else if line.hasPrefix("branch refs/heads/"), !out.isEmpty { out[out.count - 1].branch = String(line.dropFirst(18)) }
        }
        return out
    }
}
