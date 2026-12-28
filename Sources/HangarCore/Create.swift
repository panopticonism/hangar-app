import Foundation

public struct Problem: Error, Sendable {
    public var text: String
    public init(text: String) { self.text = text }
}

/// A ticket as typed: "ABC-123 fix login", a branch, or a link to an issue in Linear or GitHub.
public struct TicketName: Sendable, Equatable {
    public var name: String
    public var branch: String
    /// Only the ID, so a ticket that's already there keeps its own branch.
    public var isBare: Bool
    /// Typed as a branch, to be used as it is.
    public var isBranch: Bool
    /// An ID or a link, rather than any words.
    public var isExact: Bool

    public init?(_ typed: String) {
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        var exact = true, whole = false
        if let m = t.wholeMatch(of: #/https://linear\.app/[^/\s]+/issue/([A-Za-z]+-[0-9]+)(?:/([^/?#\s]*))?\S*/#) {
            branch = Self.slug("\(m.1) \(m.2 ?? "")")
        } else if let m = t.wholeMatch(of: #/https://[^/\s]+/[^/\s]+/[^/\s]+/issues/([0-9]+)(?:[/?#]\S*)?/#) {
            branch = String(m.1)
        } else {
            guard !t.contains("://") else { return nil }
            exact = t.firstMatch(of: #/^[A-Za-z]+-[0-9]+(?:\s|$)/#) != nil
            // With a slash it's a branch, kept as it is
            whole = t.contains("/") && !t.contains(where: \.isWhitespace)
            branch = whole ? t : Self.slug(t)
        }
        guard !branch.isEmpty, Self.isValid(branch) else { return nil }
        isExact = exact
        isBranch = whole
        name = Git.ticket(of: branch)
        isBare = branch.caseInsensitiveCompare(name) == .orderedSame
    }

    /// What a branch says besides its ticket: feat/abc-1-fix-login → "Fix login".
    static func words(in branch: String, ticket: String) -> String? {
        var s = String(branch.split(separator: "/").last ?? "")
        guard s.caseInsensitiveCompare(ticket) != .orderedSame else { return nil }
        if let r = s.range(of: ticket, options: .caseInsensitive) { s.removeSubrange(s.startIndex..<r.upperBound) }
        return sentence(s.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " "))
    }

    /// The same of what was typed to start it.
    static func words(typed: String, ticket: String) -> String? {
        guard !typed.contains("://"), typed.contains(where: \.isWhitespace) else { return TicketName(typed).flatMap { words(in: $0.branch, ticket: ticket) } }
        guard let r = typed.range(of: ticket, options: [.caseInsensitive, .anchored]) else { return nil }
        return sentence(String(typed[r.upperBound...]))
    }

    private static func sentence(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: CharacterSet(charactersIn: " :-–\n\t"))
        return t.isEmpty ? nil : t.prefix(1).uppercased() + t.dropFirst()
    }

    private static func isValid(_ b: String) -> Bool {
        // What git allows, and nothing it would read as an option
        b.wholeMatch(of: #/[\p{L}\p{N}_][^\s~^:?*\[\\\p{Cc}]*/#) != nil && !b.contains("..") && !b.contains("@{") && !b.contains("//")
            && !b.contains("/.") && !b.hasSuffix("/") && !b.hasSuffix(".") && !b.split(separator: "/").contains { $0.hasSuffix(".lock") }
    }

    /// Lowercase words with dashes, at most 60 characters.
    static func slug(_ s: String, limit: Int = 60) -> String {
        let plain = s.lowercased().replacingOccurrences(of: "æ", with: "ae").replacingOccurrences(of: "ø", with: "o").replacingOccurrences(of: "å", with: "aa")
            .folding(options: .diacriticInsensitive, locale: nil)
        var out = ""
        for w in plain.split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) }) {
            if out.isEmpty { out = String(w.prefix(limit)) } else if out.count + 1 + w.count <= limit { out += "-\(w)" } else { break }
        }
        return out
    }
}

public enum Create {
    /// A worktree on `branch` in each repo, or in none if one fails.
    public static func ticket(branch: String, in repos: [Repo]) -> Problem? {
        var made: [(repo: Repo, target: String, newBranch: Bool)] = []
        for r in repos {
            let target = "\(r.dir).worktrees/\(branch.replacingOccurrences(of: "/", with: "-"))"
            _ = Shell.run("git", ["-C", r.dir, "fetch", "-q", "origin"], timeout: 30)
            func has(_ ref: String) -> Bool { Shell.git(r.dir, "show-ref", "--verify", "--quiet", ref) != nil }
            let local = has("refs/heads/\(branch)")
            let args: [String]
            if local { args = [target, branch] }
            else if has("refs/remotes/origin/\(branch)") { args = ["--track", "-b", branch, target, "origin/\(branch)"] }
            else {
                let main = Shell.git(r.dir, "symbolic-ref", "--short", "refs/remotes/origin/HEAD")?.trimmingCharacters(in: .newlines)
                let base = main ?? ["origin/main", "origin/master"].first { has("refs/remotes/\($0)") } ?? "HEAD"
                // Its upstream is set on the first push, not to the branch it started from
                args = ["--no-track", "-b", branch, target, base]
            }
            let done = Shell.run("git", ["-C", r.dir, "worktree", "add"] + args)
            guard done?.status == 0 else {
                for m in made { undo(m.repo.dir, m.target, branch: m.newBranch ? branch : nil) }
                return Problem(text: "\(r.name): \(why(done))")
            }
            made.append((r, target, !local))
        }
        return nil
    }

    static func undo(_ repo: String, _ target: String, branch: String?) {
        _ = Shell.git(repo, "worktree", "remove", "--force", target)
        if let branch { _ = Shell.git(repo, "branch", "-D", "--", branch) }
    }

    static func why(_ r: Shell.Result?) -> String {
        guard let r else { return "the tool it needs isn't installed." }
        return r.err.split(separator: "\n").last.map { $0.replacingOccurrences(of: "fatal: ", with: "") } ?? "it failed (\(r.status))."
    }
}

/// A link to a pull request, or to one of its tabs.
public struct PullRequestLink: Sendable, Equatable {
    public var owner: String, repo: String, number: Int, url: String
    public var label: String { "\(owner)/\(repo)#\(number)" }
    /// The name of its review.
    public var id: String { "review:\(label.lowercased())" }

    public init?(_ typed: String) {
        guard let m = typed.trimmingCharacters(in: .whitespacesAndNewlines)
            .wholeMatch(of: #/(https://[\w.-]+/([\w.-]+)/([\w.-]+)/pull/([0-9]+))(?:[/?#]\S*)?/#), let n = Int(m.4) else { return nil }
        (owner, repo, number, url) = (String(m.2), String(m.3), n, String(m.1))
    }
}

/// Someone's pull request, checked out in a worktree of its own for a Claude to review.
public struct Review: Codable, Sendable, Equatable {
    public var id: String
    public var root: String
    public var repo: String
    public var repoDir: String
    public var remote: String
    public var number: Int
    public var title: String
    public var url: String
    public var base: String
    public var author: String
    public var branch: String
    public var dir: String
    /// The commit that was checked out.
    public var head: String
    public var at: Double

    static func file(_ id: String, _ paths: Paths) -> URL { paths.reviews.appending(path: id.replacingOccurrences(of: "/", with: "_") + ".json") }

    /// Checks it out next to its repo, on a branch of its own.
    public static func start(_ link: PullRequestLink, root: String, paths: Paths) -> Result<Review, Problem> {
        func failed(_ s: String) -> Result<Review, Problem> { .failure(Problem(text: s)) }
        var found: (repo: Repo, remote: String)?
        for r in Git.repos(in: root) where found == nil {
            if let remote = Git.remote(of: r.dir, for: link) { found = (r, remote) }
        }
        guard let (repo, remote) = found else {
            return failed("No repo in \((root as NSString).lastPathComponent) is \(link.owner)/\(link.repo). Clone it there first.")
        }
        struct Info: Decodable { struct Author: Decodable { var login: String? }; var title: String, url: String, baseRefName: String, author: Author? }
        let view = Shell.run("gh", ["pr", "view", link.url, "--json", "title,url,baseRefName,author"], in: repo.dir, timeout: 30)
        guard view?.status == 0, let info = view.flatMap({ try? JSONDecoder().decode(Info.self, from: $0.data) }) else {
            return failed("Couldn't find \(link.label): \(view == nil ? "gh isn't installed." : Create.why(view))")
        }
        // A branch that's already there is never taken over
        let slug = TicketName.slug(info.title, limit: 50)
        let named = "review/\(slug.isEmpty ? "pr-\(link.number)" : slug)"
        guard let branch = [named, "\(named)-\(link.number)"].first(where: { Shell.git(repo.dir, "show-ref", "--verify", "--quiet", "refs/heads/\($0)") == nil }) else {
            return failed("\(repo.name) already has the branch \(named). Delete it first.")
        }
        let target = "\(repo.dir).worktrees/review-pr-\(link.number)"
        // What it's compared with
        _ = Shell.run("git", ["-C", repo.dir, "fetch", "-q", remote, info.baseRefName], timeout: 60)
        let add = Shell.run("git", ["-C", repo.dir, "worktree", "add", "--detach", target])
        guard add?.status == 0 else { return failed("\(repo.name): \(Create.why(add))") }
        // GitHub keeps this for every pull request, from forks and after its branch is deleted too
        let ref = "refs/pull/\(link.number)/head"
        var checkout = Shell.run("git", ["-C", target, "fetch", "-q", remote, ref], timeout: 300)
        if checkout?.status == 0 { checkout = Shell.run("git", ["-C", target, "switch", "-q", "--no-track", "-c", branch, "FETCH_HEAD"]) }
        // So that git pull brings it up to date
        _ = Shell.git(target, "config", "branch.\(branch).remote", remote)
        _ = Shell.git(target, "config", "branch.\(branch).merge", ref)
        guard checkout?.status == 0, let head = Shell.git(target, "rev-parse", "HEAD")?.trimmingCharacters(in: .newlines) else {
            Create.undo(repo.dir, target, branch: branch)
            return failed("Couldn't check out \(link.label): \(Create.why(checkout))")
        }
        let r = Review(id: link.id, root: root, repo: repo.name, repoDir: repo.dir, remote: remote, number: link.number, title: info.title, url: info.url,
                       base: info.baseRefName, author: info.author?.login ?? "", branch: branch, dir: target, head: head,
                       at: Date().timeIntervalSince1970.rounded(.down))
        do {
            try FileManager.default.createDirectory(at: paths.reviews, withIntermediateDirectories: true)
            try JSONEncoder().encode(r).write(to: file(r.id, paths), options: .atomic)
        } catch {
            Create.undo(repo.dir, target, branch: branch)
            return failed("Couldn't save the review: \(error.localizedDescription)")
        }
        return .success(r)
    }
}
