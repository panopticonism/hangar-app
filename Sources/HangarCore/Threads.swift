import Foundation

public enum AgentState: String, Sendable { case needsInput = "needs-input", working, idle, stopped }

public struct Repo: Sendable, Equatable {
    public var name: String
    public var dir: String
    /// False for a project folder without git.
    public var hasGit = true

    public init(name: String, dir: String, hasGit: Bool = true) {
        self.name = name
        self.dir = dir
        self.hasGit = hasGit
    }
}

public struct Worktree: Sendable, Equatable {
    public var repo: String
    public var repoDir: String
    public var dir: String
    public var branch: String
    public var root: String
}

/// A chat, a ticket or a review: something with a Claude of its own.
public struct Thread: Identifiable, Sendable, Equatable {
    public enum Kind: Sendable { case chat, ticket, review }
    /// The name its Claude and hooks go by: "chat:<id>", "review:<owner>/<repo>#<number>", or the ticket's own.
    public var id: String
    public var kind: Kind
    public var title: String
    /// The title, but nil for a ticket that has only its ID.
    public var name: String?
    /// Where its Claude runs.
    public var folder: String
    public var root: String
    public var worktrees: [Worktree]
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
    public var review: Review?
    /// Its Claude has finished what you asked, and you haven't looked yet.
    public var ready = false
    /// It waits for an answer to a question, rather than for an approval.
    public var asks = false
    /// Since when it has been waiting, ready or working.
    public var since: Date?
    /// When you last sent it something.
    public var turn: Date?
    /// Its pull requests are all merged or closed.
    public var finished = false
    /// For a ticket without worktrees: the branch to use, and what was typed to start it.
    public var branch: String?
    public var about: String?

    /// Claude doesn't report your answer, only when what you approved has finished.
    public mutating func answered() {
        guard state == .needsInput else { return }
        state = .working
        asks = false
        since = turn ?? since
    }

    public var detail: String {
        let repos = Set(worktrees.map(\.repo)).sorted()
        return repos.isEmpty ? checkout?.name ?? (folder as NSString).lastPathComponent : repos.joined(separator: ", ")
    }
    /// The folders its changes are in.
    public var places: [Repo] {
        worktrees.isEmpty ? checkout.map { $0.hasGit ? [$0] : [] } ?? [] : worktrees.map { w in
            // With several in one repo, its name alone doesn't say which
            let branches = worktrees.filter { $0.repoDir == w.repoDir }.map(\.branch)
            guard branches.count > 1 else { return Repo(name: w.repo, dir: w.dir) }
            // Without what they all start with: "web payment" for feat/abc-1-payment
            let same = branches.dropFirst().reduce(branches[0]) { $0.commonPrefix(with: $1) }
            let own = w.branch.dropFirst(same.lastIndex { "-/_".contains($0) }.map { same.distance(from: same.startIndex, to: $0) + 1 } ?? 0)
            return Repo(name: "\(w.repo) \(own)", dir: w.dir)
        }
    }
}

struct ChatRecord: Codable {
    var id: String
    var title: String?
    var root: String?
    var session: String?
    var at: Double?
}
struct StatusRecord: Codable {
    var thread: String
    var state: String
    var session: String?
    var at: Double?
    /// When it last did something: starting and stopping it isn't that. Without one, `at`.
    var active: Double?
    /// When it got into this state; for "working", when you last sent it something.
    var since: Double?
    var turn: Double?
    /// The tool it's about to use.
    var tool: String?
    /// Whether it waits for an answer, rather than an approval.
    var asks: Bool?
}
struct Settings: Codable {
    var start: String?
    /// The MCP servers to search, by name, and how each does it.
    var sources: [String: Source.SearchTool]?
}

/// Reads chats and tickets from Hangar's files, git and the running Claudes.
public final class ThreadStore: @unchecked Sendable {
    public let paths: Paths
    private let lock = NSLock()
    private var read: [String: (size: UInt64, facts: Facts)] = [:]

    public init(paths: Paths = Paths()) { self.paths = paths }

    /// The folder new chats start in and tickets are looked for in. Nil until you've picked one, or when it's gone.
    public var start: String? {
        settings.start
            .flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
    }

    private var settings: Settings { (try? JSONDecoder().decode(Settings.self, from: Data(contentsOf: paths.settings))) ?? Settings() }

    private func change(_ edit: (inout Settings) -> Void) throws {
        var s = settings
        edit(&s)
        try FileManager.default.createDirectory(at: paths.data, withIntermediateDirectories: true)
        try JSONEncoder().encode(s).write(to: paths.settings, options: .atomic)
    }

    public func setStart(_ dir: String) throws { try change { $0.start = dir } }

    public var sources: [String: Source.SearchTool] { settings.sources ?? [:] }
    public func setSource(_ name: String, _ tool: Source.SearchTool?) throws { try change { $0.sources = ($0.sources ?? [:]).merging([name: tool].compactMapValues { $0 }) { $1 }.filter { tool != nil || $0.key != name } } }

    public func threads(running: [String: pid_t]) -> [Thread] {
        lock.lock(); defer { lock.unlock() }
        let status = Dictionary(jsonRecords(StatusRecord.self, in: paths.status).map { ($0.thread, $0) }, uniquingKeysWith: { a, _ in a })
        let start = start, chats = jsonRecords(ChatRecord.self, in: paths.chats)

        func state(_ name: String) -> AgentState {
            // The hooks can miss an ending (a closed window), so only a running Claude counts
            guard running[name] != nil else { return .stopped }
            // "done" is idle too: see ready
            return AgentState(rawValue: status[name]?.state ?? "") ?? .idle
        }
        func last(_ name: String) -> Double { status[name].flatMap { $0.active ?? $0.at } ?? 0 }
        func session(_ name: String, own: String?, folder: String) -> String? {
            [status[name]?.session, own].compactMap { $0 }.filter { !$0.isEmpty }
                .first { FileManager.default.fileExists(atPath: paths.transcript(session: $0, folder: folder).path) }
        }

        let repos = Set(chats.compactMap(\.root) + [start].compactMap { $0 }).flatMap { Git.repos(in: $0) + Git.plainFolders(in: $0) }
        func facts(_ session: String?, _ folder: String) -> Facts {
            session.map { self.facts(of: paths.transcript(session: $0, folder: folder), repos: repos) } ?? Facts()
        }

        let work = jsonRecords(Work.self, in: paths.work)
        let owner = Dictionary(work.flatMap { w in w.branches.map { ($0, w.thread) } }, uniquingKeysWith: { a, _ in a })
            .merging(start.map { Work.beingMade(in: $0, paths: paths) } ?? [:]) { a, _ in a }
        func real(_ dir: String) -> String { URL(filePath: dir).resolvingSymlinksInPath().path }
        let reviews = jsonRecords(Review.self, in: paths.reviews), reviewed = Set(reviews.map { real($0.dir) })
        let known = Set(chats.map { "chat:\($0.id)" })
        let made = Dictionary(grouping: start.map { Git.worktrees(root: $0) }?.filter { !reviewed.contains(real($0.dir)) } ?? []) { w in
            owner[w.branch].flatMap { !$0.hasPrefix("chat:") || known.contains($0) ? $0 : nil } ?? Git.ticket(of: w.branch)
        }.mapValues { $0.sorted { ($0.repo, $0.dir) < ($1.repo, $1.dir) } }

        var out: [Thread] = []
        for c in chats {
            guard let folder = c.root ?? start else { continue }
            let name = "chat:\(c.id)"
            let s = session(name, own: c.session, folder: folder)
            let f = facts(s, folder)
            let title = f.title ?? c.title ?? "New chat"
            out.append(Thread(id: name, kind: .chat, title: title, folder: folder, root: folder, worktrees: made[name] ?? [],
                              session: s, state: state(name), pid: running[name],
                              at: Date(timeIntervalSince1970: max(last(name), c.at ?? 0)), checkout: f.checkout, prURL: f.prURL))
        }

        for r in reviews {
            let s = session(r.id, own: nil, folder: r.root)
            let there = FileManager.default.fileExists(atPath: r.dir)
            out.append(Thread(id: r.id, kind: .review, title: r.title, folder: r.root, root: r.root,
                              worktrees: there ? [Worktree(repo: r.repo, repoDir: r.repoDir, dir: r.dir, branch: r.branch, root: r.root)] : [],
                              session: s, state: state(r.id), pid: running[r.id],
                              at: Date(timeIntervalSince1970: max(last(r.id), r.at)), prURL: r.url, review: r))
        }

        if let start {
            let started = Dictionary(work.filter { $0.started && $0.root == start }.map { ($0.thread, $0) }, uniquingKeysWith: { a, _ in a })
            // Claude may remove its worktrees after merging: what was said stays until you delete it
            let talked = status.keys.filter { !$0.hasPrefix("chat:") && !$0.hasPrefix("review:") && session($0, own: nil, folder: start) != nil }
            for name in Set(made.keys).union(started.keys).union(talked) where !known.contains(name) {
                let wts = made[name] ?? [], w = started[name]
                let s = session(name, own: nil, folder: start)
                let f = facts(s, start)
                let about = w?.about.flatMap { TicketName.words(typed: $0, ticket: name) } ?? f.title
                    ?? wts.first.flatMap { TicketName.words(in: $0.branch, ticket: name) }
                // One nothing has happened in yet is as old as its worktrees
                let at = [last(name), w?.at ?? 0].max().flatMap { $0 > 0 ? $0 : nil } ?? wts.compactMap { Self.made($0.dir) }.max() ?? 0
                out.append(Thread(id: name, kind: .ticket, title: name, name: about, folder: start, root: start,
                                  worktrees: wts, session: s, state: state(name), pid: running[name],
                                  at: Date(timeIntervalSince1970: at), prURL: f.prURL,
                                  branch: w?.branch, about: w?.about))
            }
        }
        let labels = labels(), names = names()
        for i in out.indices {
            if let n = names[out[i].id] { out[i].name = n }
            out[i].title = out[i].name ?? out[i].title
            if out[i].kind != .ticket { out[i].name = out[i].title }
            out[i].label = labels[out[i].id]
            guard out[i].pid != nil, let s = status[out[i].id] else { continue }
            out[i].ready = s.state == "done"
            if [.working, .needsInput].contains(out[i].state), let session = out[i].session,
               Self.isCancelled(paths.transcript(session: session, folder: out[i].folder), since: s.at ?? 0) { out[i].state = .idle }
            out[i].asks = out[i].state == .needsInput && s.asks == true
            out[i].turn = s.turn.map { Date(timeIntervalSince1970: $0) }
            if out[i].ready || out[i].state != .idle { out[i].since = (s.since ?? s.at).map { Date(timeIntervalSince1970: $0) } }
        }
        return out
    }

    /// Whether you stopped its Claude with Esc, which no hook reports.
    static func isCancelled(_ transcript: URL, since: Double) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: transcript) else { return false }
        defer { try? h.close() }
        guard let size = try? h.seekToEnd(), (try? h.seek(toOffset: size - min(size, 1 << 16))) != nil, let data = try? h.readToEnd() else { return false }
        for line in data.split(separator: UInt8(ascii: "\n")).reversed() {
            guard let j = try? JSONSerialization.jsonObject(with: line) as? [String: Any], ["user", "assistant"].contains(j["type"] as? String),
                  j["isSidechain"] as? Bool != true else { continue }
            let content = (j["message"] as? [String: Any])?["content"]
            let text = content as? String ?? (content as? [[String: Any]])?.first?["text"] as? String ?? ""
            let at = (j["timestamp"] as? String).flatMap { try? Date($0, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
            return text.hasPrefix("[Request interrupted by user") && (at?.timeIntervalSince1970 ?? 0) >= since
        }
        return false
    }

    private static func made(_ dir: String) -> Double? {
        (try? FileManager.default.attributesOfItem(atPath: dir)[.creationDate] as? Date)?.timeIntervalSince1970.rounded(.down)
    }

    /// Whether its conversation was written to after its own Claude last said something: then you've
    /// resumed it in a terminal, where it may still be open.
    public func wentOnElsewhere(_ t: Thread) -> Bool {
        guard let s = t.session, let heard = lastHeard(t.id),
              let wrote = try? FileManager.default.attributesOfItem(atPath: paths.transcript(session: s, folder: t.folder).path)[.modificationDate] as? Date else { return false }
        return wrote.timeIntervalSince(heard) > 30
    }

    /// When its Claude's hooks last said something.
    public func lastHeard(_ id: String) -> Date? {
        (try? JSONDecoder().decode(StatusRecord.self, from: Data(contentsOf: paths.status.appending(path: id.replacingOccurrences(of: "/", with: "_") + ".json"))))?
            .at.map { Date(timeIntervalSince1970: $0) }
    }

    /// Your own names, by chat, ticket or review.
    public func names() -> [String: String] {
        (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: paths.names))) ?? [:]
    }

    /// Without a name it's called what it would be by itself.
    public func setName(_ name: String?, on id: String) throws {
        var all = names()
        all[id] = name
        try FileManager.default.createDirectory(at: paths.data, withIntermediateDirectories: true)
        try JSONEncoder().encode(all).write(to: paths.names, options: .atomic)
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

    public func newChat(root: String, title: String) throws -> Thread {
        let id = String(Int(Date().timeIntervalSince1970 * 1000), radix: 36)
        let at = Date().timeIntervalSince1970.rounded(.down)
        try FileManager.default.createDirectory(at: paths.chats, withIntermediateDirectories: true)
        try JSONEncoder().encode(ChatRecord(id: id, title: title, root: root, at: at))
            .write(to: paths.chats.appending(path: "\(id).json"), options: .atomic)
        return Thread(id: "chat:\(id)", kind: .chat, title: title, folder: root, root: root, worktrees: [],
                      session: nil, state: .stopped, pid: nil, at: Date(timeIntervalSince1970: at))
    }

    /// A ticket without repos: its Claude works out which it needs.
    public func startTicket(_ t: TicketName, typed: String) throws {
        guard let start else { return }
        var w = Work.read(t.name, paths) ?? Work(thread: t.name, root: start)
        w.started = true
        w.root = start
        w.branch = t.isBranch ? t.branch : w.branch
        w.about = String(typed.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        try w.save(paths)
    }

    /// The ticket takes over the chat's conversation and label. The chat's Claude has to have exited.
    public func move(chat t: Thread, to ticket: String) throws {
        let fm = FileManager.default
        // Read again: its last hook may have named a newer conversation
        if let session = threads(running: [:]).first(where: { $0.id == t.id })?.session {
            let value: [String: Any] = ["thread": ticket, "state": "ended", "session": session, "at": Int(Date().timeIntervalSince1970)]
            try fm.createDirectory(at: paths.status, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: value)
                .write(to: paths.status.appending(path: ticket.replacingOccurrences(of: "/", with: "_") + ".json"), options: .atomic)
        }
        if let n = names()[t.id] { try setName(n, on: ticket); try setName(nil, on: t.id) }
        if let l = labels()[t.id] { try setLabel(l, on: ticket); try setLabel(nil, on: t.id) }
        try fm.removeItem(at: paths.chats.appending(path: "\(t.id.dropFirst("chat:".count)).json"))
        try? fm.removeItem(at: paths.status.appending(path: "\(t.id).json"))
        try? fm.removeItem(at: Work.file(t.id, paths))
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
