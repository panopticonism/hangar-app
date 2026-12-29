import Foundation

/// One branch of a chat or ticket, as listed: under its repo, below the one its pull request builds on.
public struct Line: Sendable, Equatable, Identifiable {
    public var repo: String
    public var repoDir: String
    public var branch: String
    /// Nil for a branch that's only there as part of a stack.
    public var worktree: Worktree?
    public var pullRequest: PullRequest?
    /// How many of the listed ones it builds on.
    public var depth: Int
    public var id: String { "\(repoDir)|\(branch)" }

    /// `pullRequests` by worktree, and in `stacked` the others in each one's stack.
    public static func all(_ worktrees: [Worktree], pullRequests: [String: PullRequest], stacked: [String: [PullRequest]]) -> [Line] {
        var repos: [String] = []
        for w in worktrees where !repos.contains(w.repoDir) { repos.append(w.repoDir) }
        return repos.flatMap { repo -> [Line] in
            let own = worktrees.filter { $0.repoDir == repo }
            var lines = own.map { Line(repo: $0.repo, repoDir: repo, branch: $0.branch, worktree: $0, pullRequest: pullRequests[$0.dir], depth: 0) }
            for p in own.flatMap({ stacked[$0.dir] ?? [] }) where !lines.contains(where: { $0.branch == p.branch }) {
                lines.append(Line(repo: own[0].repo, repoDir: repo, branch: p.branch, worktree: nil, pullRequest: p, depth: 0))
            }
            var out: [Line] = []
            func add(_ l: Line, _ depth: Int) {
                guard !out.contains(where: { $0.branch == l.branch }) else { return }
                var l = l
                l.depth = depth
                out.append(l)
                for next in lines.filter({ $0.pullRequest?.base == l.branch }).sorted(by: { $0.pullRequest!.number < $1.pullRequest!.number }) { add(next, depth + 1) }
            }
            for l in lines where !lines.contains(where: { $0.branch == l.pullRequest?.base }) { add(l, 0) }
            // Left over only if they build on each other in a circle
            for l in lines { add(l, 0) }
            return out
        }
    }
}

extension PullRequest {
    /// The open pull requests `p` builds on and the ones that build on it, up to branches in `known`, which are looked up themselves.
    /// Nil if GitHub couldn't be asked.
    public static func stack(of p: PullRequest, dir: String, known: Set<String>) -> [PullRequest]? {
        guard p.isOpen, !p.branch.isEmpty else { return [] }
        let main = Shell.git(dir, "rev-parse", "--abbrev-ref", "origin/HEAD").map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).dropFirst("origin/".count)) }
        let trunks = Set(["main", "master", "develop"] + [main].compactMap { $0 })
        // Everything goes into those, which isn't a stack
        guard !trunks.contains(p.branch) else { return [] }
        var seen = known.union(trunks).union([p.branch]), out: [PullRequest] = []
        var base = p.base
        while out.count < 10, !base.isEmpty, seen.insert(base).inserted {
            switch look(url: base, dir: dir) {
            case .found(let q) where q.isOpen && q.branch == base: out.append(q); base = q.base
            case .failed: return nil
            default: base = ""
            }
        }
        var next = [p.branch]
        while out.count < 20, let b = next.popLast() {
            guard let above = list(base: b, dir: dir) else { return nil }
            for q in above where seen.insert(q.branch).inserted { out.append(q); next.append(q.branch) }
        }
        return out
    }
}
