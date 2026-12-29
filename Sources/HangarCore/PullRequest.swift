import Foundation

public struct Issue: Sendable, Equatable, Identifiable {
    public var label: String
    public var url: URL
    public var id: URL { url }
}

public struct PullRequest: Sendable, Equatable, Identifiable {
    public enum State: Sendable { case open, draft, merged, closed }
    public enum Checks: Sendable { case none, pending, pass, fail }
    public var id: URL { url }
    public var number: Int
    public var title: String
    public var url: URL
    public var state: State
    public var checks: Checks
    public var review: String
    public var branch: String
    public var base: String
    /// The commit GitHub has.
    public var head: String
    /// GitHub issues it closes, and the Linear ticket it links to.
    public var issues: [Issue]
    public var isOpen: Bool { state == .open || state == .draft }

    public enum Lookup: Sendable { case found(PullRequest), none, failed }
    private static let fields = "number,state,title,url,isDraft,reviewDecision,statusCheckRollup,headRefName,baseRefName,headRefOid,closingIssuesReferences,body,comments"

    /// By its link or branch, or the one for the branch checked out in `dir`.
    public static func look(url: String? = nil, dir: String? = nil) -> Lookup {
        guard let r = Shell.run("gh", ["pr", "view", "--json", fields] + (url.map { ["--", $0] } ?? []), in: dir) else { return .none }
        if r.status == 0 { return parse(Data(r.out.utf8)).map(Lookup.found) ?? .failed }
        return r.err.contains(#/(?i)no (open )?pull requests? found|no git remotes found|remotes .*known GitHub host/#) ? .none : .failed
    }

    /// The open ones into a branch.
    static func list(base: String, dir: String) -> [PullRequest]? {
        guard let r = Shell.run("gh", ["pr", "list", "--base", base, "--state", "open", "--limit", "10", "--json", fields], in: dir), r.status == 0,
              let all = try? JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [[String: Any]] else { return nil }
        return all.compactMap(parse)
    }

    static func parse(_ data: Data) -> PullRequest? { (try? JSONSerialization.jsonObject(with: data) as? [String: Any]).flatMap(parse) }

    private static func parse(_ j: [String: Any]) -> PullRequest? {
        guard let number = j["number"] as? Int,
              let url = (j["url"] as? String).flatMap(web) else { return nil }
        let state: State = switch j["state"] as? String {
        case "MERGED": .merged
        case "CLOSED": .closed
        default: j["isDraft"] as? Bool == true ? .draft : .open
        }
        var issues = (j["closingIssuesReferences"] as? [[String: Any]] ?? []).compactMap { i -> Issue? in
            guard let n = i["number"] as? Int, let u = (i["url"] as? String).flatMap(web) else { return nil }
            return Issue(label: "#\(n)", url: u)
        }
        let texts = [j["body"] as? String ?? ""] + (j["comments"] as? [[String: Any]] ?? []).compactMap { $0["body"] as? String }
        if let i = texts.lazy.compactMap(linearIssue).first { issues.append(i) }
        return PullRequest(number: number, title: j["title"] as? String ?? "", url: url, state: state,
                           checks: checks(j["statusCheckRollup"] as? [[String: Any]] ?? []), review: j["reviewDecision"] as? String ?? "",
                           branch: j["headRefName"] as? String ?? "", base: j["baseRefName"] as? String ?? "", head: j["headRefOid"] as? String ?? "", issues: issues)
    }

    private static func web(_ s: String) -> URL? { URL(string: s).flatMap { $0.scheme == "https" ? $0 : nil } }

    static func linearIssue(in text: String) -> Issue? {
        guard let m = text.firstMatch(of: #/https://linear\.app/([A-Za-z0-9-]+)/issue/([A-Za-z][A-Za-z0-9]*-[0-9]+)/#) else { return nil }
        return URL(string: String(m.0)).map { Issue(label: m.2.uppercased(), url: $0) }
    }

    /// Only a check's latest run counts, and an approval someone has yet to give isn't running CI.
    static func checks(_ rollup: [[String: Any]]) -> Checks {
        func s(_ c: [String: Any], _ k: String) -> String { c[k] as? String ?? "" }
        func name(_ c: [String: Any]) -> String { s(c, "name").isEmpty ? s(c, "context") : s(c, "name") }
        func outcome(_ c: [String: Any]) -> String { (s(c, "conclusion").isEmpty ? s(c, "state") : s(c, "conclusion")).uppercased() }
        func pending(_ c: [String: Any]) -> Bool {
            (!s(c, "status").isEmpty && s(c, "status") != "COMPLETED") || ["", "PENDING", "EXPECTED", "IN_PROGRESS", "QUEUED"].contains(outcome(c))
        }
        guard !rollup.isEmpty else { return .none }
        var latest: [String: [String: Any]] = [:]
        // One that's queued has no start yet, so it's the newest
        for c in rollup.sorted(by: { (s($0, "startedAt").isEmpty ? "~" : s($0, "startedAt")) < (s($1, "startedAt").isEmpty ? "~" : s($1, "startedAt")) }) {
            latest["\(s(c, "workflowName"))/\(name(c))"] = c
        }
        let failed: Set = ["FAILURE", "ERROR", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE"]
        if latest.values.contains(where: { failed.contains(outcome($0)) }) { return .fail }
        let holds = latest.values.filter { pending($0) && name($0).contains(#/(?i)approv|hold/#) }.map(name)
        let running = latest.values.contains { c in pending(c) && !holds.contains { $0 == name(c) || $0.contains(name(c) + "/") } }
        return running ? .pending : .pass
    }

    /// The issue a ticket is named after: ABC-123 on Linear, 1597 on GitHub.
    public static func issue(ticket: String, repoDir: String?, linearWorkspace: String?) -> Issue? {
        if ticket.wholeMatch(of: #/[A-Z][A-Z0-9]*-[0-9]+/#) != nil {
            let place = linearWorkspace.map { "\($0)/" } ?? ""
            return URL(string: "https://linear.app/\(place)issue/\(ticket)").map { Issue(label: ticket, url: $0) }
        }
        if ticket.wholeMatch(of: #/[0-9]+/#) != nil, let repoDir, let origin = Shell.git(repoDir, "remote", "get-url", "origin"),
           let m = origin.firstMatch(of: #/github\.com[:/]([\w.-]+/[\w.-]+?)(?:\.git)?\s*$/#) {
            return URL(string: "https://github.com/\(m.1)/issues/\(ticket)").map { Issue(label: "#\(ticket)", url: $0) }
        }
        return nil
    }
}
