import AppKit
import HangarCore
import Observation
import SwiftTerm

typealias Thread = HangarCore.Thread

/// Something you can do with a chat or ticket, besides opening it.
enum Action: Identifiable, Equatable {
    case ticket, changes, pullRequest(PullRequest), issue(Issue), folder, name, label, delete

    var id: String { title }
    var title: String {
        switch self {
        case .ticket: "Move to a new branch"
        case .changes: "Open changes in \(Editor.current?.name ?? "editor")"
        case .pullRequest(let p): "Open pull request #\(p.number)"
        case .issue(let i): i.label.hasPrefix("#") ? "Open issue \(i.label)" : "Open \(i.label) in Linear"
        case .folder: "Open folder in \(Editor.current?.name ?? "editor")"
        case .name: "Rename"
        case .label: "Label"
        case .delete: "Delete"
        }
    }
    var icon: String {
        switch self {
        case .ticket: "arrow.triangle.branch"
        case .changes: "plus.forwardslash.minus"
        case .pullRequest: "arrow.triangle.pull"
        case .issue: "tag"
        case .folder: "folder"
        case .name: "pencil"
        case .label: "bookmark"
        case .delete: "trash"
        }
    }
    /// Pull requests and issues are opened from the row's facts instead.
    var hasButton: Bool { switch self { case .pullRequest, .issue: false; default: true } }
    /// With ⌘. A second pull request or issue is with ⇧ too.
    var key: String {
        switch self { case .ticket: "B"; case .changes: "D"; case .pullRequest: "G"; case .issue: "T"; case .folder: "O"; case .name: "R"; case .label: "L"; case .delete: "⌫" }
    }
}

/// One Claude running in this app, or a shell next to it, and its terminal.
@MainActor
@Observable
final class Session: NSObject, @preconcurrency LocalProcessTerminalViewDelegate {
    let id: String
    let folder: String
    @ObservationIgnored let terminal: LocalProcessTerminalView
    private(set) var running = true
    @ObservationIgnored let began = Date()
    private(set) var exitCode: Int32?
    @ObservationIgnored var onExit: () -> Void = {}

    init(id: String, launch: Launch, size: NSSize, fontSize: CGFloat) {
        self.id = id
        folder = launch.folder
        terminal = LocalProcessTerminalView(frame: NSRect(origin: .zero, size: size))
        super.init()
        terminal.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        terminal.nativeBackgroundColor = Theme.background
        terminal.nativeForegroundColor = Theme.text
        terminal.caretColor = Theme.accent
        terminal.processDelegate = self
        terminal.startProcess(executable: launch.executable, args: launch.args, environment: launch.environment, currentDirectory: launch.folder)
    }

    func stop() { if running { terminal.terminate() } }

    /// Into the prompt, without sending it.
    func paste(_ s: String) { terminal.pasteText(s) }

    /// What closing a terminal window does. Shells ignore the signal that stops Claude.
    func hangUp() {
        guard running, let p = terminal.process, p.shellPid > 0 else { return }
        if isBusy { killpg(tcgetpgrp(p.childfd), SIGHUP) }
        kill(p.shellPid, SIGHUP)
    }

    /// Whether a command is running in the shell.
    var isBusy: Bool {
        guard running, let p = terminal.process, p.shellPid > 0, p.childfd >= 0 else { return false }
        let front = tcgetpgrp(p.childfd)
        return front > 0 && front != p.shellPid
    }

    private func ended(_ code: Int32?) {
        guard running else { return }
        running = false
        exitCode = code
        onExit()
    }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func processTerminated(source: TerminalView, exitCode: Int32?) { ended(exitCode) }
    func processFailedToStart(source: TerminalView, error: LocalProcessError) { ended(-1) }
}

@MainActor
@Observable
final class AppModel {
    enum Screen: Equatable {
        case list
        case conversation(String)
        /// Its Claude runs in another app.
        case elsewhere(Thread, app: URL?)
        /// Choosing a label for a chat or ticket.
        case label(String)
        /// Giving it a name of your own.
        case name(String)
        /// Naming a ticket and picking its repos, for a new conversation or a chat's.
        case newTicket(chat: String?)
    }

    /// What can be started from what's typed.
    enum Offer: Equatable, Identifiable {
        case chat(String), ticket(TicketName?), review(PullRequestLink)
        var id: String { title }
        var title: String {
            switch self {
            case .chat(let t): t.isEmpty ? "New chat with this" : "New chat: \(t)"
            case .ticket(let t): t.map { "New ticket: \($0.name)" } ?? "New ticket with this"
            case .review(let l): "Review pull request \(l.label)"
            }
        }
        var icon: String { switch self { case .chat: "bubble.left"; case .ticket: "tag"; case .review: "eye" } }
    }

    enum Row: Identifiable {
        case thread(Thread), offer(Offer), said(Thread, String), found(Found)
        var id: String { switch self { case .thread(let t): t.id; case .offer(let o): "offer:\(o.id)"; case .said(let t, _): "said:\(t.id)"; case .found(let f): "found:\(f.id)" } }
        var thread: Thread? { if case .thread(let t) = self { t } else { nil } }
    }

    private(set) var threads: [Thread] = []
    /// What you sent from another app, until you've picked where it goes.
    private(set) var sent: Sent?
    /// What goes into a conversation's prompt as soon as its Claude can take it.
    private(set) var held: [String: Sent] = [:]
    /// What the last search found besides titles: in conversations, and in each source, or why it couldn't.
    private(set) var said: [Talk.Match] = []
    private(set) var found: [String: [Found]] = [:]
    private(set) var troubles: [String: String] = [:]
    @ObservationIgnored private var searching: Task<Void, Never>?
    @ObservationIgnored private let talk = Talk()
    @ObservationIgnored private var sources: [String: Source] = [:]
    private(set) var loaded = false
    /// Where Hangar starts. Until there is one, the list asks for it.
    private(set) var start: String?
    var needsStart: Bool { loaded && start == nil && screen == .list }
    private(set) var sessions: [String: Session] = [:]
    /// The shells by chat or ticket, then by folder.
    private(set) var shells: [String: [String: Session]] = [:]
    /// Which folder's shell shows under a conversation, if any.
    private(set) var shellShown: [String: String] = [:]
    @ObservationIgnored private var lastShell: [String: String] = [:]
    /// Set while a shell that comes up should get the keyboard.
    @ObservationIgnored var shellTakesKeys = false
    @ObservationIgnored var focus: (NSView) -> Void = { _ in }
    @ObservationIgnored var hasFocus: (NSView) -> Bool = { _ in false }
    private(set) var screen = Screen.list
    var query = "" { didSet { if query != oldValue, !isNamingTicket { highlighted = 0 }; if query != oldValue { searchFurther() } } }
    var highlighted = 0
    var pinned = false
    /// Shown for a few seconds.
    var problem: String? {
        didSet {
            clearing?.cancel()
            guard problem != nil else { return }
            clearing = Task { try? await Task.sleep(for: .seconds(10)); if !Task.isCancelled { problem = nil } }
        }
    }
    @ObservationIgnored private var passed: [String: Date] = [:]
    /// What you're being asked to delete, and whether Delete (rather than Cancel) is selected.
    var confirming: Confirming?
    enum Confirming: Equatable {
        case one(Removal), all(Cleanup)
        var canDelete: Bool { switch self { case .one(let r): r.blocked == nil; case .all(let c): !c.removals.isEmpty } }
    }
    var deleteSelected = true
    /// What's being made, while it takes a moment.
    private(set) var busy: String?
    /// The repos a new ticket can have, and the picked ones by folder.
    private(set) var repos: [Repo] = []
    private(set) var picked: Set<String> = []
    @ObservationIgnored private var before: (screen: Screen, query: String, row: Int) = (.list, "", 0)
    /// By link for one a conversation names, by folder for a worktree's branch.
    private(set) var pullRequests: [String: PullRequest] = [:]
    private(set) var changed: [String: Int] = [:]
    private(set) var issues: [String: Issue] = [:]
    @ObservationIgnored private var clearing: Task<Void, Never>?
    @ObservationIgnored private var lookedUp: [String: Date] = [:]
    @ObservationIgnored private var looking = false

    @ObservationIgnored var onChange: () -> Void = {}
    /// Whether the panel is in front of you.
    @ObservationIgnored var isWatched: () -> Bool = { false }
    /// When each Claude you've looked at since had finished.
    @ObservationIgnored private var seen: [String: Date] = [:]
    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var refreshDue = false
    @ObservationIgnored var onScreen: () -> Void = {}
    /// Gets the panel out of the way of what's opening, and back when that fails.
    @ObservationIgnored var stepAside: () -> Void = {}
    @ObservationIgnored var comeBack: () -> Void = {}
    @ObservationIgnored var terminalSize: () -> NSSize = { NSSize(width: 900, height: 600) }
    @ObservationIgnored var visible = false { didSet { if visible { refresh() } } }
    @ObservationIgnored private var lastConversation: String?
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var opening = false
    #if DEBUG
    @ObservationIgnored private let store = ThreadStore(paths: .current)
    #else
    @ObservationIgnored private let store = ThreadStore()
    #endif

    var fontSize: CGFloat {
        get { let v = UserDefaults.standard.double(forKey: "fontSize"); return v == 0 ? 13 : v }
        set {
            let v = min(max(newValue, 9), 24)
            UserDefaults.standard.set(v, forKey: "fontSize")
            for s in Array(sessions.values) + shells.values.flatMap(\.values) { s.terminal.font = .monospacedSystemFont(ofSize: v, weight: .regular) }
        }
    }

    // MARK: The list

    var results: [Thread] { Search.results(threads, query: query) }
    var newChatTitle: String? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return q.isEmpty ? nil : q
    }
    /// Under the results once something is typed, the likeliest first.
    var offers: [Offer] {
        guard let typed = newChatTitle else { return sent == nil ? [] : [.chat(""), .ticket(nil)] }
        if let link = PullRequestLink(typed) { return [.review(link), .chat(typed)] }
        guard typed.count <= 80 || typed.hasPrefix("https://"), let ticket = TicketName(typed) else { return [.chat(typed)] }
        return ticket.isExact ? [.ticket(ticket), .chat(typed)] : [.chat(typed), .ticket(ticket)]
    }
    /// With something sent and nothing typed, starting something new comes first.
    var rows: [Row] {
        let found = results.map(Row.thread), new = offers.map(Row.offer)
        if newChatTitle == nil { return new + found }
        let shown = Set(results.map(\.id))
        let said = said.filter { !shown.contains($0.thread) }.prefix(3).compactMap { m in thread(m.thread).map { Row.said($0, m.line) } }
        return found + new + said + self.found.sorted { $0.key < $1.key }.flatMap { $0.value.prefix(3) }.map(Row.found)
    }
    var rowCount: Int { rows.count }
    func thread(_ id: String) -> Thread? { threads.first { $0.id == id } }

    func move(_ by: Int) {
        let count = switch screen { case .label: labelChoices.count; case .newTicket: repos.count; default: rowCount }
        guard count > 0 else { return }
        highlighted = min(max(highlighted + by, 0), count - 1)
    }

    func openRow(_ i: Int) {
        let r = rows
        guard r.indices.contains(i) else { return }
        switch r[i] {
        case .thread(let t), .said(let t, _): if give(to: t) { open(t.id) }
        case .found(let f): if let url = f.url { stepAside(); NSWorkspace.shared.open(url) } else { attach(i) }
        case .offer(.chat(let t)): newChat(t)
        case .offer(.ticket): nameTicket()
        case .offer(.review(let l)): review(l)
        }
    }

    // MARK: Searching further

    private enum Further: Sendable { case said([Talk.Match]), found(String, [Found]), failed(String, String?) }

    /// Inside conversations and in the sources you've picked, once you stop typing. A few words only: longer ones are a message, not a search.
    private func searchFurther() {
        searching?.cancel()
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard screen == .list, q.count > 2, q.count <= 60, q.split(whereSeparator: \.isWhitespace).count <= 6, !q.contains("://") else {
            (said, found, troubles) = ([], [:], [:])
            return
        }
        let threads = threads, paths = store.paths, picked = sent == nil ? store.sources : [:], start = start
        searching = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let servers = picked.isEmpty ? [] : await Task.detached { Server.all(paths, start: start) }.value
            found = found.filter { picked[$0.key] != nil }
            await withTaskGroup(of: Further.self) { group in
                // Side by side: the first look into a long conversation takes a few seconds
                group.addTask { [talk] in .said(await talk.search(q, in: threads, paths: paths)) }
                for s in servers {
                    guard let tool = picked[s.name] else { continue }
                    let source = source(s)
                    group.addTask { do { return .found(s.name, try await source.search(q, with: tool)) } catch { return .failed(s.name, (error as? Problem)?.text) } }
                }
                for await r in group where !Task.isCancelled {
                    keepingRow {
                        switch r {
                        case .said(let m): said = m
                        case .found(let name, let f): found[name] = f; troubles[name] = nil
                        case .failed(let name, let why): found[name] = nil; troubles[name] = why
                        }
                    }
                }
            }
        }
    }

    /// What comes in late doesn't move the highlight to another row.
    private func keepingRow(_ change: () -> Void) {
        let before = rows, id = before.indices.contains(highlighted) ? before[highlighted].id : nil
        change()
        if let i = rows.firstIndex(where: { $0.id == id }) { highlighted = i } else { highlighted = min(highlighted, max(0, rowCount - 1)) }
    }

    private func source(_ s: Server) -> Source {
        if let have = sources[s.name], have.server == s { return have }
        if let old = sources[s.name] { Task { await old.stop() } }
        let new = Source(s)
        sources[s.name] = new
        return new
    }

    /// The servers there are to pick from, and whether each is searched.
    var searchable: [(name: String, on: Bool)] {
        let on = store.sources
        return Server.all(store.paths, start: start).map { ($0.name, on[$0.name] != nil) }
    }

    func toggleSource(_ name: String) {
        guard store.sources[name] == nil else {
            do { try store.setSource(name, nil) } catch { problem = "Couldn't save that: \(error.localizedDescription)" }
            if let s = sources.removeValue(forKey: name) { Task { await s.stop() } }
            found[name] = nil; troubles[name] = nil
            return
        }
        guard busy == nil, let server = Server.all(store.paths, start: start).first(where: { $0.name == name }) else { return }
        busy = "Asking \(name) how to search"
        comeBack()
        Task {
            defer { busy = nil }
            do {
                try store.setSource(name, try await source(server).searchTool())
                searchFurther()
            } catch { problem = (error as? Problem)?.text ?? "Couldn't save that: \(error.localizedDescription)" }
        }
    }

    /// Takes something a source found along, like something sent.
    func attach(_ i: Int) {
        guard rows.indices.contains(i), case .found(let f) = rows[i], let s = Sent(text: f.text, app: f.source) else { return }
        query = ""
        sent = s.fitted(store.paths)
        highlighted = 0
    }

    // MARK: Sent from other apps

    func receive(_ s: Sent) {
        show(.list)
        if let link = s.link { sent = nil; query = link } else { sent = s.fitted(store.paths); highlighted = 0 }
    }

    /// Takes a copied picture, files or several lines along. Anything shorter is typed text.
    func paste(from pb: NSPasteboard) -> Bool {
        let isFile = pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        if !isFile, let t = pb.string(forType: .string), !t.trimmingCharacters(in: .whitespacesAndNewlines).contains(where: \.isNewline), t.count <= 300 { return false }
        guard let s = Sent(pb, app: nil, paths: store.paths) else { return false }
        sent = s.fitted(store.paths)
        highlighted = 0
        return true
    }

    func dropSent() { sent = nil; highlighted = 0 }
    func dropHeld(_ id: String) { held[id] = nil }

    private func takeSent() -> Sent? {
        defer { sent = nil }
        return sent
    }

    /// What was sent goes to this one, if anything was. False if it can't.
    private func give(to t: Thread) -> Bool {
        guard sent != nil else { return true }
        if t.pid != nil, sessions[t.id]?.running != true {
            problem = "Its Claude is running in another app, so this can't go there."
            return false
        }
        held[t.id] = takeSent()
        return true
    }

    /// Into the prompt, for you to add to and send. Not while its Claude asks something: there, a pasted "1" could be an answer.
    private func deliver() {
        for (id, s) in held {
            guard let session = sessions[id], session.running, let t = thread(id), t.state != .needsInput,
                  let heard = store.lastHeard(id), heard.timeIntervalSince(session.began) > -1 else { continue }
            held[id] = nil
            s.pastes.forEach(session.paste)
        }
    }

    // MARK: Refreshing

    func begin() {
        Sent.tidy(store.paths)
        refresh()
        watchHooks()
        // Often while you're looking; otherwise only the menu bar's count depends on it
        Task { [weak self] in
            var tick = 0
            while let self {
                try? await Task.sleep(for: .seconds(2))
                tick += 1
                if self.visible || tick % 5 == 0 { self.refresh() }
            }
        }
    }

    /// Shows what a Claude reports straight away, at most every other second.
    private func watchHooks() {
        let dir = store.paths.status
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fd = Darwin.open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let w = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        w.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.refreshDue else { return }
                self.refreshDue = true
                Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    while self.refreshing { try? await Task.sleep(for: .milliseconds(100)) }
                    self.refresh()
                    try? await Task.sleep(for: .milliseconds(1700))
                    // Whatever came in meanwhile
                    self.refreshDue = false
                    self.refresh()
                }
            }
        }
        w.setCancelHandler { close(fd) }
        w.resume()
        watcher = w
    }

    func refresh() {
        guard !refreshing else { return }
        refreshing = true
        Task {
            await load()
            refreshing = false
        }
    }

    private func load() async {
        let store = store
        let (found, start) = await Task.detached { (store.threads(running: Running.claudes()), store.start) }.value
        // The row you're on stays under the highlight when the order changes
        let shown = rows, current = screen == .list && shown.indices.contains(highlighted) ? shown[highlighted].id : nil
        let next = found.map { t in
            var t = t
            // Started here, but still in its shell or not reported by its hooks yet
            if t.state == .stopped, sessions[t.id]?.running == true { t.state = .idle }
            if t.ready, screen == .conversation(t.id), isWatched() { seen[t.id] = t.at }
            if seen[t.id] == t.at { t.ready = false }
            t.finished = isFinished(t)
            return t
        }
        if next != threads { threads = next }
        if start != self.start { self.start = start }
        loaded = true
        lookUp()
        if highlighted > 0, let current, let i = rows.firstIndex(where: { $0.id == current }), i != highlighted { highlighted = i }
        deliver()
        onChange()
    }

    /// The keys of everything you can do with it, as shown: "⌘G", "⇧⌘G".
    func shortcut(_ a: Action, on t: Thread) -> String? {
        let same = actions(for: t).filter { $0.key == a.key }
        switch same.firstIndex(of: a) { case 0: return "⌘\(a.key)"; case 1: return "⇧⌘\(a.key)"; default: return nil }
    }

    // MARK: Pull requests, CI and changes

    func pullRequests(of t: Thread) -> [PullRequest] {
        var seen = Set<URL>()
        return ((t.review == nil ? t.worktrees.map(\.dir) : []) + [t.prURL].compactMap { $0 }).compactMap { pullRequests[$0] }.filter { seen.insert($0.url).inserted }
    }
    func issues(of t: Thread) -> [Issue] {
        let linked = pullRequests(of: t).flatMap(\.issues)
        var seen = Set<String>()
        // The link from the pull request is the exact one, so it goes first
        return (linked + [issues[t.id]].compactMap { $0 }).filter { seen.insert($0.label).inserted }
    }
    func changes(of t: Thread) -> Int { t.places.reduce(0) { $0 + (changed[$1.dir] ?? 0) } }

    func actions(for t: Thread) -> [Action] {
        (t.kind == .chat && t.folder == start && t.worktrees.isEmpty ? [.ticket] : []) + (t.places.isEmpty ? [] : [.changes]) + pullRequests(of: t).map(Action.pullRequest) + issues(of: t).map(Action.issue) + [.folder, .name, .label, .delete]
    }

    /// Asks git and GitHub about what's listed. Open pull requests are looked at every minute or so while
    /// you're looking, finished ones rarely.
    private func lookUp() {
        guard !looking else { return }
        let now = Date()
        var due: [(key: String, url: String?, dir: String?)] = []
        func want(_ key: String, url: String?, dir: String?) {
            let wait: TimeInterval = pullRequests[key].map { $0.isOpen ? 60 : 1800 } ?? 120
            if now.timeIntervalSince(lookedUp[key] ?? .distantPast) > (visible ? wait : max(wait, 600)) { due.append((key, url, dir)) }
        }
        for t in threads {
            for w in t.worktrees where t.review == nil { want(w.dir, url: nil, dir: w.dir) }
            if let u = t.prURL { want(u, url: u, dir: nil) }
        }
        let dirs = visible ? Set(threads.flatMap { $0.places.map(\.dir) }) : []
        let workspace = UserDefaults.standard.string(forKey: "linearWorkspace")
        let tickets = threads.filter { $0.kind == .ticket && (issues[$0.id] == nil) }.map { ($0.id, $0.worktrees.first?.repoDir) }
        guard !(due.isEmpty && dirs.isEmpty && tickets.isEmpty) else { return }
        looking = true
        Task {
            defer { looking = false }
            let counts = await Task.detached { dirs.reduce(into: [String: Int]()) { $0[$1] = Changes.count(in: $1) } }.value
            if !dirs.isEmpty, counts != changed { changed = counts }
            let named = await Task.detached {
                tickets.reduce(into: [String: Issue]()) { $0[$1.0] = PullRequest.issue(ticket: $1.0, repoDir: $1.1, linearWorkspace: workspace) }
            }.value
            if !named.isEmpty { issues.merge(named) { $1 } }
            for start in stride(from: 0, to: due.count, by: 4) {
                await withTaskGroup(of: (String, PullRequest.Lookup).self) { group in
                    for d in due[start..<min(start + 4, due.count)] {
                        group.addTask { (d.key, PullRequest.look(url: d.url, dir: d.dir)) }
                    }
                    for await (key, found) in group {
                        lookedUp[key] = Date()
                        switch found {
                        case .found(let p):
                            if pullRequests[key] != p { pullRequests[key] = p }
                            // The workspace every ticket's link needs
                            if let i = p.issues.first(where: { $0.url.host() == "linear.app" }), i.url.pathComponents.count > 2,
                               i.url.pathComponents[1] != workspace {
                                UserDefaults.standard.set(i.url.pathComponents[1], forKey: "linearWorkspace")
                                issues = [:]
                            }
                        case .none: pullRequests[key] = nil
                        // Offline or signed out: what was last seen stays
                        case .failed: break
                        }
                    }
                }
            }
        }
    }

    // MARK: Actions

    /// The chat or ticket the shortcuts are about: the one on screen, or the highlighted row.
    var current: Thread? {
        switch screen {
        case .conversation(let id), .label(let id), .name(let id): thread(id)
        case .elsewhere(let t, _): t
        case .newTicket: nil
        case .list: { let r = rows; return r.indices.contains(highlighted) ? r[highlighted].thread : nil }()
        }
    }

    /// Whether there was one with that key.
    func act(shortcut: String) -> Bool {
        guard let t = current, let a = actions(for: t).first(where: { self.shortcut($0, on: t) == shortcut }) else { return false }
        act(a, on: t)
        return true
    }

    func act(_ a: Action, on t: Thread) {
        confirming = nil
        switch a {
        case .pullRequest(let p): stepAside(); NSWorkspace.shared.open(p.url)
        case .issue(let i): stepAside(); NSWorkspace.shared.open(i.url)
        case .folder:
            let dirs = t.places.isEmpty ? [t.checkout?.dir ?? t.folder] : t.places.map(\.dir)
            for d in dirs { openInEditor([d]) }
        case .changes: openChanges(t)
        case .ticket: nameTicket(from: t)
        case .label: chooseLabel(t)
        case .name: rename(t)
        case .delete: askToDelete(t)
        }
    }

    private func openInEditor(_ paths: [String]) {
        guard let e = Editor.current else { problem = "No editor found. Pick one from the menu bar icon."; return }
        stepAside()
        e.open(paths) { [weak self] in self?.couldntOpen(e, $0) }
    }

    private func couldntOpen(_ e: Editor, _ why: String) {
        problem = "Couldn't open \(e.name): \(why)"
        comeBack()
    }

    /// Side by side, a tab per file, where the editor can. With too many files for tabs, or in another
    /// editor, as one patch next to the repo.
    private func openChanges(_ t: Thread) {
        guard let e = Editor.current else { problem = "No editor found. Pick one from the menu bar icon."; return }
        let bases = Dictionary(t.worktrees.compactMap { w in (pullRequest(for: w, of: t)?.base ?? t.review?.base).map { (w.dir, $0) } }, uniquingKeysWith: { a, _ in a })
        let folder = store.paths.changes
        let compares = e.compares
        Task {
            var none = true
            for p in t.places {
                let (pairs, patch) = await Task.detached { () -> ([Changes.Pair], String?) in
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    // Worktrees of different tickets can have the same name
                    let own = folder.appending(path: Changes.name(for: p.dir))
                    if compares, let pairs = Changes.pairs(of: p.dir, base: bases[p.dir], into: own, limit: 15) { return (pairs, nil) }
                    let patch = Changes.patch(of: p.dir, base: bases[p.dir])
                    let file = folder.appending(path: "\(p.name) changes.diff")
                    guard !patch.isEmpty, (try? Data(patch.utf8).write(to: file, options: .atomic)) != nil else { return ([], nil) }
                    return ([], file.path)
                }.value
                if !pairs.isEmpty {
                    none = false
                    stepAside()
                    if let why = await e.compare(pairs, in: p.dir) { couldntOpen(e, why); return }
                } else if let patch { none = false; openInEditor([p.dir, patch]) }
            }
            if none { problem = "No changes in \(t.places.map(\.name).joined(separator: ", "))." }
        }
    }

    // MARK: Labels

    enum LabelChoice: Equatable, Identifiable {
        case use(String), create(String), remove
        var id: String { title }
        var title: String {
            switch self { case .use(let l): l; case .create(let l): "New label: \(l)"; case .remove: "Remove label" }
        }
    }

    /// The labels in use and a few to start with, narrowed by what's typed, which can also be a new one.
    var labelChoices: [LabelChoice] {
        guard case .label(let id) = screen else { return [] }
        let now = thread(id)?.label
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let used = Set(threads.compactMap(\.label))
        let start = ["Waiting on someone", "Blocked", "Later"]
        let all = start + used.subtracting(start).sorted()
        let fits = all.filter { $0 != now && (typed.isEmpty || $0.localizedCaseInsensitiveContains(typed)) }.map(LabelChoice.use)
        let isNew = !typed.isEmpty && !all.contains { $0.localizedCaseInsensitiveCompare(typed) == .orderedSame }
        return (typed.isEmpty && now != nil ? [.remove] : []) + fits + (isNew ? [.create(String(typed.prefix(40)))] : [])
    }

    private func chooseLabel(_ t: Thread) {
        before = (screen, query, highlighted)
        screen = .label(t.id)
        query = ""
        highlighted = 0
        onScreen()
    }

    func pickLabel(_ i: Int) {
        guard case .label(let id) = screen, labelChoices.indices.contains(i) else { return }
        let label: String? = switch labelChoices[i] { case .use(let l), .create(let l): l; case .remove: nil }
        do {
            try store.setLabel(label, on: id)
            if let i = threads.firstIndex(where: { $0.id == id }) { threads[i].label = label }
        } catch { problem = "Couldn't save the label: \(error.localizedDescription)" }
        goBack()
    }

    /// From choosing a label or naming a ticket.
    func goBack() {
        switch screen { case .label, .name, .newTicket: break; default: return }
        screen = before.screen
        query = before.query
        highlighted = min(before.row, max(0, rowCount - 1))
        onScreen()
    }

    // MARK: Names

    private func rename(_ t: Thread) {
        before = (screen, query, highlighted)
        screen = .name(t.id)
        query = t.name ?? ""
        onScreen()
    }

    /// Without one, it goes back to what it's called by itself.
    func saveName() {
        guard case .name(let id) = screen else { return }
        let typed = query.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if typed != thread(id)?.name ?? "" {
            do { try store.setName(typed.isEmpty ? nil : String(typed.prefix(100)), on: id) } catch { problem = "Couldn't save the name: \(error.localizedDescription)" }
        }
        goBack()
        refresh()
    }

    // MARK: New tickets

    private var isNamingTicket: Bool { if case .newTicket = screen { true } else { false } }

    /// What's typed, on the branch the ticket already has if only its ID was.
    var ticket: TicketName? {
        guard var t = TicketName(query) else { return nil }
        if t.isBare, let b = thread(t.name)?.worktrees.first?.branch { t.branch = b }
        return t
    }
    /// The repos the ticket already has a worktree in.
    var ticketHas: Set<String> { Set(ticket.flatMap { thread($0.name) }?.worktrees.map(\.repoDir) ?? []) }

    /// Starts with what's typed in the search.
    func nameTicket(from chat: Thread? = nil) {
        guard let start else { chooseStart(); return }
        guard busy == nil else { return }
        if let chat, chat.pid != nil, sessions[chat.id]?.running != true {
            problem = "Its Claude is running in another app. Exit it there first."
            return
        }
        before = (screen, query, highlighted)
        let typed = chat == nil && screen == .list ? query : ""
        screen = .newTicket(chat: chat?.id)
        query = typed
        highlighted = 0
        repos = []
        picked = []
        onScreen()
        Task {
            let found = await Task.detached { Git.repos(in: start) }.value
            guard isNamingTicket else { return }
            repos = found
            if found.count == 1 { picked = [found[0].dir] } else if let c = chat?.checkout, c.hasGit { picked = [c.dir] }
            if let i = found.firstIndex(where: { picked.contains($0.dir) }) { highlighted = i }
        }
    }

    func pick(_ i: Int) {
        guard repos.indices.contains(i) else { return }
        highlighted = i
        let dir = repos[i].dir
        guard !ticketHas.contains(dir) else { return }
        if picked.remove(dir) == nil { picked.insert(dir) }
    }

    func makeTicket() {
        guard case .newTicket(let chat) = screen, busy == nil else { return }
        guard let ticket else { problem = "Type a ticket ID, a few words, or a branch."; return }
        let has = ticketHas, new = repos.filter { picked.contains($0.dir) && !has.contains($0.dir) }
        let typed = query, undecided = has.isEmpty && new.isEmpty
        if chat != nil, let there = thread(ticket.name), there.session != nil || there.pid != nil {
            problem = "\(ticket.name) already has a conversation of its own."
            return
        }
        busy = "Making \(ticket.name)"
        Task {
            defer { busy = nil }
            if undecided {
                do { try store.startTicket(ticket, typed: typed) } catch { problem = "Couldn't save the ticket: \(error.localizedDescription)"; return }
            }
            if let p = await Task.detached(operation: { Create.ticket(branch: ticket.branch, in: new) }).value { problem = p.text; return }
            if let chat {
                guard await stop(chat) else { problem = "Its Claude didn't stop, so it's still a chat. \(ticket.name) is made."; await load(); return }
                await load()
                do {
                    guard let t = thread(chat) else { throw Problem(text: "") }
                    try store.move(chat: t, to: ticket.name)
                } catch { problem = "Couldn't move the conversation, so it's still a chat. \(ticket.name) is made."; return }
                sessions[chat] = nil
                shells[ticket.name] = shells.removeValue(forKey: chat)
                shellShown[ticket.name] = shellShown.removeValue(forKey: chat)
                if lastConversation == chat { lastConversation = nil }
            }
            await load()
            let here = isNamingTicket
            if here { show(.list) }
            guard let t = thread(ticket.name) else { problem = "\(ticket.name) is made, but isn't listed yet."; return }
            let new = t.session == nil && t.pid == nil && sessions[t.id]?.running != true
            if chat == nil, new, let s = takeSent() { start(t, message: s.message(with: t.name ?? ""), showing: here); return }
            if chat == nil, !give(to: t) { return }
            if here { open(t.id) } else if sessions[t.id]?.running != true, t.pid == nil { start(t, showing: false) }
        }
    }

    // MARK: Reviews

    func review(_ link: PullRequestLink) {
        guard let root = start else { chooseStart(); return }
        if let t = thread(link.id) { if give(to: t) { open(t.id) }; return }
        guard busy == nil else { return }
        busy = "Checking out \(link.label)"
        query = ""
        let paths = store.paths
        Task {
            defer { busy = nil }
            switch await Task.detached(operation: { Review.start(link, root: root, paths: paths) }).value {
            case .failure(let p): problem = p.text
            case .success(let r):
                await load()
                guard let t = thread(r.id) else { return }
                // You may be somewhere else by now
                let ask = "Review pull request #\(r.number)."
                start(t, message: takeSent()?.message(with: ask) ?? ask, showing: screen == .list && query.isEmpty)
            }
        }
    }

    // MARK: Deleting

    private func askToDelete(_ t: Thread) {
        if t.pid != nil, sessions[t.id]?.running != true {
            problem = "Its Claude is running in another app. Exit it there first."
            return
        }
        let heads = heads(of: t)
        Task {
            let plan = await Task.detached { Removal.plan(t, heads: heads) }.value
            deleteSelected = true
            confirming = .one(plan)
        }
    }

    private func heads(of t: Thread) -> [String: String] {
        t.worktrees.reduce(into: [:]) { $0[$1.dir] = pullRequest(for: $1, of: t)?.head }
    }

    private func pullRequest(for w: Worktree, of t: Thread) -> PullRequest? { pullRequests[t.review?.url ?? w.dir] }

    /// Whether its Claude has exited, if it ran here.
    private func stop(_ id: String) async -> Bool {
        guard let s = sessions[id], s.running else { return true }
        s.stop()
        for _ in 0..<50 where s.running { try? await Task.sleep(for: .milliseconds(100)) }
        guard !s.running else { return false }
        // Its last hook still writes what it's doing
        try? await Task.sleep(for: .milliseconds(700))
        return true
    }

    /// A chat can go on after its pull request, so only tickets and reviews finish.
    private func isFinished(_ t: Thread) -> Bool {
        if let r = t.review { return pullRequests[r.url].map { !$0.isOpen } ?? false }
        return !t.worktrees.isEmpty && changes(of: t) == 0 && t.worktrees.allSatisfy { pullRequests[$0.dir].map { !$0.isOpen } ?? false }
    }

    func askToCleanUp() {
        guard busy == nil else { return }
        let done = threads.filter { Search.group($0) == .done }
        guard !done.isEmpty else { problem = "Nothing to clean up. Tickets and reviews are done when their pull requests are merged or closed."; return }
        busy = "Checking what's safe to delete"
        Task {
            defer { busy = nil }
            // A closed one can have been opened again
            for t in done {
                for (key, dir) in t.review.map({ [($0.url, nil)] }) ?? t.worktrees.map({ ($0.dir, Optional($0.dir)) }) where pullRequests[key]?.state == .closed {
                    if case .found(let p) = await Task.detached(operation: { PullRequest.look(url: dir == nil ? key : nil, dir: dir) }).value { pullRequests[key] = p }
                }
            }
            let elsewhere = done.filter { $0.pid != nil && sessions[$0.id]?.running != true }
            let running = busyShells.filter { t in done.contains { $0.id == t.id } && !elsewhere.contains { $0.id == t.id } }
            let safe = done.filter { t in isFinished(t) && !(elsewhere + running).contains { $0.id == t.id } }
            let heads = safe.reduce(into: [String: String]()) { $0.merge(self.heads(of: $1)) { a, _ in a } }
            var plan = await Task.detached { Cleanup.plan(safe, heads: heads) }.value
            plan.kept += elsewhere.map { .init(title: $0.title, why: "Its Claude is running in another app.") }
            plan.kept += running.map { .init(title: $0.title, why: "A command is running in its terminal.") }
            guard screen == .list, visible, confirming == nil else { return }
            deleteSelected = true
            confirming = .all(plan)
        }
    }

    func confirmDelete() {
        guard let c = confirming, c.canDelete else { confirming = nil; return }
        confirming = nil
        switch c {
        case .one(let r):
            Task {
                if let p = await delete(r) { problem = p }
                refresh()
            }
        case .all(let c):
            guard busy == nil else { return }
            busy = "Cleaning up"
            Task {
                defer { busy = nil }
                var failed: [String] = []
                for r in c.removals {
                    // Unless you've gone back to it meanwhile
                    guard let t = thread(r.thread.id), Search.group(t) == .done, screen != .conversation(t.id) else { continue }
                    if let p = await delete(r) { failed.append("\(r.thread.title): \(p)") }
                }
                if let first = failed.first { problem = failed.count == 1 ? first : "\(first) \(failed.count - 1) more couldn't be deleted either." }
                refresh()
            }
        }
    }

    /// Returns what went wrong, if anything.
    private func delete(_ r: Removal) async -> String? {
        let id = r.thread.id, heads = heads(of: r.thread), paths = store.paths
        guard await stop(id) else { return "Its Claude didn't stop, so nothing was deleted." }
        // Someone may have opened it elsewhere while you were asked
        if await Task.detached(operation: { Running.claudes()[id] }).value != nil {
            return "Its Claude is running in another app, so nothing was deleted."
        }
        sessions[id] = nil
        held[id] = nil
        closeShells(of: id)
        if lastConversation == id { lastConversation = nil }
        if current?.id == id, screen != .list { show(.list) }
        if let failed = await Task.detached(operation: { r.run(paths: paths, heads: heads) }).value { return failed }
        try? store.setLabel(nil, on: id)
        try? store.setName(nil, on: id)
        threads.removeAll { $0.id == id }
        highlighted = min(highlighted, max(0, rowCount - 1))
        return nil
    }

    // MARK: Conversations

    func open(_ id: String) {
        if sessions[id]?.running == true { show(.conversation(id)); return }
        guard !opening else { return }
        opening = true
        Task {
            defer { opening = false }
            // Looked up now, not from the last refresh: two Claudes on one conversation would each
            // save over the other
            await load()
            guard let t = thread(id) else { problem = "That chat is gone."; return }
            if let pid = t.pid { show(.elsewhere(t, app: Running.app(of: pid))) } else { start(t) }
        }
    }

    // MARK: The start folder

    /// Asks for a folder, and gives back the one that was picked.
    @ObservationIgnored var askForFolder: (@escaping @MainActor (URL) -> Void) -> Void = { _ in }

    func chooseStart() {
        askForFolder { [weak self] url in
            guard let self else { return }
            let dir = url.resolvingSymlinksInPath().path
            guard dir != "/", dir != FileManager.default.homeDirectoryForCurrentUser.path else {
                problem = "That's everything you have. Pick the folder your repos are in, or a single repo."
                return
            }
            do {
                try store.setStart(dir)
                start = dir
                refresh()
            } catch { problem = "Couldn't save that: \(error.localizedDescription)" }
        }
    }

    /// Starts a chat, sending it `message` if there is one.
    func newChat(_ message: String? = nil) {
        guard let root = start else { chooseStart(); return }
        do {
            let with = screen == .list ? sent : nil
            let words = message.flatMap { $0.isEmpty ? nil : $0 }
            let t = try store.newChat(root: root, title: (words ?? with?.title).map { String($0.prefix(60)) } ?? "New chat")
            if with != nil { sent = nil }
            threads.append(t)
            start(t, message: with?.message(with: words ?? "") ?? words)
        } catch { problem = "Couldn't make the chat: \(error.localizedDescription)" }
    }

    private func start(_ t: Thread, message: String? = nil, showing: Bool = true) {
        do {
            let launch = try Launch(t, paths: store.paths, firstMessage: message, program: Bundle.main.executablePath)
            let s = Session(id: t.id, launch: launch, size: terminalSize(), fontSize: fontSize)
            s.onExit = { [weak self, weak s] in
                guard let self, let s else { return }
                // After /exit there's nothing left to see; after a failure, what it said stays up
                if s.exitCode == 0 {
                    self.sessions[s.id] = nil
                    if self.lastConversation == s.id { self.lastConversation = nil }
                    if self.screen == .conversation(s.id) { self.show(.list) }
                }
                self.refresh()
            }
            sessions[t.id] = s
            if showing { show(.conversation(t.id)) } else { refresh() }
        } catch { problem = "Couldn't start Claude: \(error.localizedDescription)" }
    }

    func show(_ next: Screen) {
        problem = nil
        confirming = nil
        if case .conversation(let id) = next { lastConversation = id }
        shellTakesKeys = false
        if next == .list || screen == .list { query = ""; highlighted = 0 }
        screen = next
        onScreen()
        refresh()
    }

    /// The chat, ticket or review on the screen.
    private var onScreenNow: String? {
        switch screen { case .conversation(let id): id; case .elsewhere(let t, _): t.id; default: nil }
    }
    var needingYou: [Thread] { Search.needingYou(threads, besides: onScreenNow) }

    /// ⌘J: to the next one that needs you.
    func jump() {
        guard !opening else { return }
        if let t = Search.next(threads, after: onScreenNow, passed: &passed) { open(t.id) }
        else { problem = onScreenNow == nil ? "Nothing needs you right now." : "Nothing else needs you right now." }
    }

    /// ⌘K: to the search, and from there back to the conversation you came from.
    func toggleSearch() {
        if screen != .list { show(.list) } else if let id = lastConversation, sessions[id] != nil { show(.conversation(id)) }
    }

    /// Brings up the app that runs this Claude.
    func showElsewhere(_ t: Thread, app: URL?) {
        guard let app else { return }
        stepAside()
        NSWorkspace.shared.openApplication(at: app, configuration: .init())
    }

    func stopAll() {
        sessions.values.forEach { $0.stop() }
        shells.keys.forEach(closeShells)
        for s in sources.values { Task { await s.stop() } }
    }

    // MARK: Shells

    /// Where a shell can be: its worktrees, or the repo or folder it works in. One that's open stays, wherever it is.
    func shellFolders(of t: Thread) -> [Repo] {
        let places = t.places.isEmpty ? [t.checkout ?? Repo(name: (t.folder as NSString).lastPathComponent, dir: t.folder)] : t.places
        let open = (shells[t.id] ?? [:]).keys.filter { d in !places.contains { $0.dir == d } }.sorted()
        return places + open.map { Repo(name: ($0 as NSString).lastPathComponent, dir: $0) }
    }

    var shell: Session? {
        guard case .conversation(let id) = screen, let dir = shellShown[id] else { return nil }
        return shells[id]?[dir]
    }

    /// ⌘S: opens the shell and goes to it, and from there hides it again. What runs in it goes on.
    func toggleShell() {
        guard case .conversation(let id) = screen, let t = thread(id) else { return }
        if let shell {
            if hasFocus(shell.terminal) { hideShell(id) } else { focus(shell.terminal) }
            return
        }
        let all = shellFolders(of: t).map(\.dir)
        if let dir = lastShell[id].flatMap({ all.contains($0) ? $0 : nil }) ?? all.first { showShell(dir, of: id) }
    }

    /// ⇧⌘S: the next repo's.
    func nextShell() {
        guard case .conversation(let id) = screen, let t = thread(id) else { return }
        let all = shellFolders(of: t).map(\.dir)
        guard let now = shellShown[id], let i = all.firstIndex(of: now) else { toggleShell(); return }
        showShell(all[(i + 1) % all.count], of: id)
    }

    func showShell(_ dir: String, of id: String) {
        if shells[id]?[dir] == nil {
            guard FileManager.default.fileExists(atPath: dir) else { problem = "\(dir) is gone."; return }
            let size = terminalSize()
            let s = Session(id: id, launch: .shell(in: dir), size: NSSize(width: size.width, height: size.height * 0.4), fontSize: fontSize)
            s.onExit = { [weak self, weak s] in
                guard let self, let s, let (id, _) = self.shells.first(where: { $0.value[dir] === s }) else { return }
                self.shells[id]?[dir] = nil
                if self.shellShown[id] == dir { self.hideShell(id) }
            }
            shells[id, default: [:]][dir] = s
        }
        shellTakesKeys = true
        lastShell[id] = dir
        shellShown[id] = dir
        if let t = shells[id]?[dir]?.terminal, t.window != nil { focus(t) }
    }

    private func hideShell(_ id: String) {
        shellShown[id] = nil
        shellTakesKeys = false
        if screen == .conversation(id), let s = sessions[id] { focus(s.terminal) }
    }

    private func closeShells(of id: String) {
        let all = shells.removeValue(forKey: id) ?? [:]
        shellShown[id] = nil
        lastShell[id] = nil
        all.values.forEach { $0.hangUp() }
    }

    /// The chats and tickets with a command still running in a shell.
    var busyShells: [Thread] { threads.filter { shells[$0.id]?.values.contains(where: \.isBusy) == true } }
}
