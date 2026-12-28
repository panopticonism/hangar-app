import Foundation

public enum AgentState: String, Sendable { case needsInput = "needs-input", working, idle, stopped }

public struct Repo: Sendable, Equatable {
    public var name: String
    public var dir: String
    /// False for a project folder without git.
    public var hasGit = true
}

public struct Worktree: Sendable, Equatable {
    public var repo: String
    public var repoDir: String
    public var dir: String
    public var branch: String
    public var root: String
}

/// A chat or a ticket: something with a Claude of its own.
public struct Thread: Identifiable, Sendable, Equatable {
    public enum Kind: Sendable { case chat, ticket }
    /// The name its Claude and hooks go by: "chat:<id>", or the ticket's own.
    public var id: String
    public var kind: Kind
    public var title: String
    /// Where its Claude runs.
    public var folder: String
    public var root: String
    public var worktrees: [Worktree]
    /// The branch a ticket was started with, before it has worktrees.
    public var plannedBranch: String?
    /// The conversation to resume.
    public var session: String?
    public var state: AgentState
    /// The running Claude, when there is one, in this app or another.
    public var pid: pid_t?
    public var at: Date
    /// The repo or project folder its Claude has mostly worked in lately, for one without worktrees.
    public var checkout: Repo?
    /// The last pull request its Claude opened or worked on.
    public var prURL: String?
    /// Your own note on it, like "Waiting on someone". It keeps it at the bottom of the list.
    public var label: String?

    public var detail: String {
        let repos = Set(worktrees.map(\.repo)).sorted()
        return repos.isEmpty ? checkout?.name ?? (folder as NSString).lastPathComponent : repos.joined(separator: ", ")
    }
    /// The folders its changes are in.
    public var places: [Repo] {
        worktrees.isEmpty ? checkout.map { $0.hasGit ? [$0] : [] } ?? [] : worktrees.map { Repo(name: $0.repo, dir: $0.dir) }
    }
}

struct ChatRecord: Codable {
    var id: String
    var title: String?
    var root: String?
    var cwd: String?
    var session: String?
    var at: Double?
}
struct AgentRecord: Decodable { var ticket: String; var state: String; var session: String?; var at: Double? }
struct DraftRecord: Decodable { var ticket: String; var root: String?; var branch: String?; var branches: [String]?; var at: Double? }
struct ReviewRecord: Decodable { var id: String; var root: String?; var dir: String? }
struct EpicRecord: Decodable { var id: String; var root: String?; var tickets: [String]? }
/// What the VS Code extension says about its window.
public struct EditorStatus: Decodable, Sendable {
    public var scheme: String?
    public var `extension`: String?
    public var app: String?
    public var workspace: String?
    public var at: Double?
}

/// Reads chats and tickets from the extension's files, git and the running Claudes. Only adds new
/// chats; it never changes or removes what the extension wrote.
public final class ThreadStore: @unchecked Sendable {
    public let paths: Paths
    private let lock = NSLock()
    private var kept: [String] = []
    /// Projects seen before, so deleting a project's last chat doesn't lose the project.
    public var remembered: [String] {
        get { lock.withLock { kept } }
        set { lock.withLock { kept = newValue } }
    }
    private var read: [String: (size: UInt64, facts: Facts)] = [:]

    public init(paths: Paths = Paths()) { self.paths = paths }

    public func editorStatus() -> EditorStatus? {
        try? JSONDecoder().decode(EditorStatus.self, from: Data(contentsOf: paths.status))
    }

    /// Project folders: the extension window's, and every one a chat, ticket, review or epic is listed under.
    public func roots() -> [String] { roots(remembered) }
    public func roots(remembering dirs: [String]) -> [String] { roots(dirs) }
    private func roots(_ remembered: [String]) -> [String] {
        var found: [String] = []
        // <root>/.hangar/<name>.code-workspace
        if let w = editorStatus()?.workspace {
            let dir = URL(filePath: w).deletingLastPathComponent()
            if dir.lastPathComponent == ".hangar" { found.append(dir.deletingLastPathComponent().path) }
        }
        found += jsonRecords(ChatRecord.self, in: paths.chats).sorted { ($0.at ?? 0) > ($1.at ?? 0) }.compactMap(\.root)
        found += jsonRecords(DraftRecord.self, in: paths.drafts).compactMap(\.root)
        found += jsonRecords(ReviewRecord.self, in: paths.reviews).compactMap(\.root)
        found += jsonRecords(EpicRecord.self, in: paths.epics).compactMap(\.root)
        found += remembered
        var seen = Set<String>()
        return found.filter { FileManager.default.fileExists(atPath: $0) && seen.insert($0).inserted }
    }

    public func threads(running: [String: pid_t]) -> [Thread] {
        lock.lock(); defer { lock.unlock() }
        let agents = Dictionary(jsonRecords(AgentRecord.self, in: paths.agents).map { ($0.ticket, $0) }, uniquingKeysWith: { a, _ in a })
        let roots = roots(kept)

        func state(_ name: String) -> AgentState {
            // The hooks can miss an ending (a closed window), so only a running Claude counts
            guard running[name] != nil else { return .stopped }
            return AgentState(rawValue: agents[name]?.state ?? "") ?? .idle
        }
        func session(_ name: String, own: String?, folder: String) -> String? {
            [agents[name]?.session, own].compactMap { $0 }.filter { !$0.isEmpty }
                .first { FileManager.default.fileExists(atPath: paths.transcript(session: $0, folder: folder).path) }
        }

        let repos = roots.flatMap { Git.repos(in: $0) + Git.plainFolders(in: $0) }
        func facts(_ session: String?, _ folder: String) -> Facts {
            session.map { self.facts(of: paths.transcript(session: $0, folder: folder), repos: repos) } ?? Facts()
        }

        var out: [Thread] = []
        for c in jsonRecords(ChatRecord.self, in: paths.chats) {
            guard let folder = c.cwd ?? c.root ?? roots.first else { continue }
            let name = "chat:\(c.id)"
            let s = session(name, own: c.session, folder: folder)
            let f = facts(s, folder)
            let title = f.title ?? c.title ?? "New chat"
            out.append(Thread(id: name, kind: .chat, title: title, folder: folder, root: c.root ?? folder, worktrees: [],
                              plannedBranch: nil, session: s, state: state(name), pid: running[name],
                              at: Date(timeIntervalSince1970: max(agents[name]?.at ?? 0, c.at ?? 0)), checkout: f.checkout, prURL: f.prURL))
        }

        func real(_ p: String) -> String { URL(filePath: p).resolvingSymlinksInPath().path }
        let drafts = jsonRecords(DraftRecord.self, in: paths.drafts)
        let reviewDirs = Set(jsonRecords(ReviewRecord.self, in: paths.reviews).compactMap(\.dir).map(real))
        let epics = jsonRecords(EpicRecord.self, in: paths.epics)
        // An epic's tickets share its Claude, and epics aren't in this app yet
        let inEpics = Set(epics.flatMap { [$0.id] + ($0.tickets ?? []) })
        var byTicket: [String: [Worktree]] = [:]
        for w in roots.flatMap({ Git.worktrees(root: $0) }) where !reviewDirs.contains(real(w.dir)) {
            let owner = drafts.first { ([$0.branch].compactMap { $0 } + ($0.branches ?? [])).contains(w.branch) }?.ticket
                ?? Git.ticket(of: w.branch)
            if byTicket[owner]?.contains(where: { $0.dir == w.dir }) != true { byTicket[owner, default: []].append(w) }
        }
        for d in drafts where byTicket[d.ticket] == nil { byTicket[d.ticket] = [] }
        for i in out.indices { out[i].worktrees = byTicket[out[i].id] ?? [] }
        for (name, wts) in byTicket where !name.contains(":") && !inEpics.contains(name) {
            let draft = drafts.first { $0.ticket == name }
            guard let root = roots.first(where: { r in wts.contains { $0.root == r } }) ?? draft?.root ?? roots.first else { continue }
            let s = session(name, own: nil, folder: root)
            out.append(Thread(id: name, kind: .ticket, title: name, folder: root, root: root,
                              worktrees: wts.sorted { $0.repo < $1.repo }, plannedBranch: draft?.branch,
                              session: s, state: state(name), pid: running[name],
                              at: Date(timeIntervalSince1970: max(agents[name]?.at ?? 0, draft?.at ?? 0)), prURL: facts(s, root).prURL))
        }
        let labels = labels()
        for i in out.indices { out[i].label = labels[out[i].id] }
        return out
    }

    /// Label by chat or ticket.
    public func labels() -> [String: String] {
        (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: paths.labels))) ?? [:]
    }

    public func setLabel(_ label: String?, on id: String) throws {
        var all = labels()
        all[id] = label
        try FileManager.default.createDirectory(at: paths.labels.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(all).write(to: paths.labels, options: .atomic)
    }

    /// Adds a chat, in the extension's format so it shows up there too.
    public func newChat(root: String, title: String) throws -> Thread {
        let id = String(Int(Date().timeIntervalSince1970 * 1000), radix: 36)
        let at = Date().timeIntervalSince1970.rounded(.down)
        try FileManager.default.createDirectory(at: paths.chats, withIntermediateDirectories: true)
        try JSONEncoder().encode(ChatRecord(id: id, title: title, root: root, at: at))
            .write(to: paths.chats.appending(path: "\(id).json"), options: .atomic)
        return Thread(id: "chat:\(id)", kind: .chat, title: title, folder: root, root: root, worktrees: [],
                      plannedBranch: nil, session: nil, state: .stopped, pid: nil, at: Date(timeIntervalSince1970: at))
    }

    // MARK: Transcripts

    struct Facts { var title: String?; var prURL: String?; var checkout: Repo? }

    /// The latest title, pull request and repo in a transcript, read backwards: they run to hundreds of MB
    /// with the latest near the end. They only grow, so later reads look just at the new part.
    func facts(of file: URL, repos: [Repo]) -> Facts {
        guard let h = try? FileHandle(forReadingFrom: file) else { return Facts() }
        defer { try? h.close() }
        guard let size = try? h.seekToEnd() else { return Facts() }
        let known = read[file.path].flatMap { $0.size <= size ? $0 : nil }
        if let known, known.size == size { return known.facts }
        let chunk: UInt64 = 1 << 20, overlap: UInt64 = 4096, limit: UInt64 = 48 << 20
        let start = known.map { $0.size - min($0.size, overlap) } ?? (size > limit ? size - limit : 0)
        var new = Facts()
        var hi = size
        while hi > start, new.title == nil || new.prURL == nil || new.checkout == nil {
            let lo = max(start, hi > chunk ? hi - chunk : 0)
            try? h.seek(toOffset: lo)
            let data = (try? h.read(upToCount: Int(min(hi - lo + overlap, size - lo)))) ?? Data()
            if new.title == nil {
                new.title = [#""customTitle":"#, #""aiTitle":"#].compactMap { Self.last($0, in: data) { _ in true } }.max { $0.0 < $1.0 }?.1
            }
            if new.prURL == nil {
                new.prURL = Self.last(#""prUrl":"#, in: data) { $0.wholeMatch(of: #/https://[\w.-]+/[\w.-]+/[\w.-]+/pull/[0-9]+/#) != nil }?.1
            }
            if new.checkout == nil { new.checkout = Self.mostUsed(repos, in: data) }
            hi = lo
        }
        // A little new text says little about where it works, so that's judged on the last stretch as a whole
        if known != nil {
            let from = size > chunk ? size - chunk : 0
            try? h.seek(toOffset: from)
            new.checkout = Self.mostUsed(repos, in: (try? h.read(upToCount: Int(size - from))) ?? Data())
        }
        let facts = Facts(title: new.title ?? known?.facts.title, prURL: new.prURL ?? known?.facts.prURL, checkout: new.checkout ?? known?.facts.checkout)
        read[file.path] = (size, facts)
        return facts
    }

    /// The repo most of the messages were written in: a Claude also looks around in others.
    private static func mostUsed(_ repos: [Repo], in data: Data) -> Repo? {
        var uses: [String: Int] = [:]
        _ = last(#""cwd":"#, in: data) { uses[$0, default: 0] += 1; return false }
        var byRepo: [String: Int] = [:]
        for (cwd, n) in uses {
            if let r = repos.filter({ cwd == $0.dir || cwd.hasPrefix($0.dir + "/") }).max(by: { $0.dir.count < $1.dir.count }) { byRepo[r.dir, default: 0] += n }
        }
        guard let top = byRepo.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }) else { return nil }
        return repos.first { $0.dir == top.key }
    }

    /// The last string after `key` that `fits`, and where it is. Text quoted inside a message has its
    /// quotes escaped, so only the transcript's own fields match.
    private static func last(_ key: String, in data: Data, fits: (String) -> Bool) -> (Int, String)? {
        let k = Data(key.utf8)
        var end = data.endIndex
        while let r = data.range(of: k, options: .backwards, in: data.startIndex..<end) {
            end = r.lowerBound
            guard r.upperBound < data.endIndex, data[r.upperBound] == UInt8(ascii: "\"") else { continue }
            var i = r.upperBound + 1
            while i < data.endIndex, data[i] != UInt8(ascii: "\"") { i += data[i] == UInt8(ascii: "\\") ? 2 : 1 }
            guard i < data.endIndex, let s = try? JSONDecoder().decode(String.self, from: data[r.upperBound...i]), fits(s) else { continue }
            return (r.lowerBound, s)
        }
        return nil
    }
}
