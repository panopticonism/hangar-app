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
    /// Next to its shortcut.
    var short: String {
        switch self { case .ticket: "Branch"; case .changes: "Changes"; case .pullRequest: "PR"; case .issue: "Issue"; case .folder: "Folder"; case .name: "Rename"; case .label: "Label"; case .delete: "Delete" }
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
    /// With ⌘.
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
    /// Whether it has drawn its first screen. Until then it's an empty terminal, then one filling up.
    private(set) var drawn = false
    @ObservationIgnored private var settling: Task<Void, Never>?
    @ObservationIgnored private var lastWrote = Date()
    @ObservationIgnored let began = Date()
    private(set) var exitCode: Int32?
    @ObservationIgnored var onExit: () -> Void = {}

    init(id: String, launch: Launch, claude: Bool, size: NSSize, fontSize: CGFloat) {
        self.id = id
        folder = launch.folder
        terminal = claude
            ? ClaudeTerminal(frame: NSRect(origin: .zero, size: size), options: TerminalOptions(scrollback: 10_000))
            : LocalProcessTerminalView(frame: NSRect(origin: .zero, size: size), options: TerminalOptions(scrollback: 10_000))
        super.init()
        // In step with the fingers, a long conversation takes forever. With its prompt in view, Claude does the doubling
        terminal.scrollSensitivity = launch.pinsPrompt ? 1 : 2
        terminal.setProcessOutputHandler { [weak self] in Task { @MainActor in self?.wrote() } }
        terminal.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        terminal.nativeBackgroundColor = Theme.background
        terminal.nativeForegroundColor = Theme.text
        terminal.caretColor = Theme.accent
        terminal.processDelegate = self
        terminal.startProcess(executable: launch.executable, args: launch.args, environment: launch.environment, currentDirectory: launch.folder)
    }

    /// Drawn once it pauses with something to see: at first it only sets up the terminal. One that's
    /// working right away never pauses, so not much later either way.
    private func wrote() {
        lastWrote = Date()
        guard !drawn, settling == nil else { return }
        settling = Task { [weak self] in
            var seen: Date?
            while true {
                try? await Task.sleep(for: .milliseconds(60))
                guard let self, !self.drawn else { return }
                let quiet = -self.lastWrote.timeIntervalSinceNow
                if seen == nil, self.hasText { seen = Date() }
                if seen.map({ quiet > 0.12 || -$0.timeIntervalSinceNow > 0.8 }) ?? (quiet > 6) { break }
            }
            self?.reveal()
        }
    }

    private var hasText: Bool {
        terminal.visibleRowsText(0..<terminal.terminalDimensions.rows).joined().count(where: { !$0.isWhitespace }) >= 40
    }

    private func reveal() {
        drawn = true
        terminal.setProcessOutputHandler(nil)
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
        reveal()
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
        case thread(Thread), offer(Offer), search, said(Thread, String), found(Found)
        var id: String { switch self { case .thread(let t): t.id; case .offer(let o): "offer:\(o.id)"; case .search: "search"; case .said(let t, _): "said:\(t.id)"; case .found(let f): "found:\(f.id)" } }
        var thread: Thread? { if case .thread(let t) = self { t } else { nil } }
    }

    private(set) var threads: [Thread] = []
    /// What you sent from another app, until you've picked where it goes.
    private(set) var sent: Sent?
    /// What goes into a conversation's prompt as soon as its Claude can take it.
    private(set) var held: [String: Sent] = [:]
    /// The words you last searched with, and what came back so far from your conversations ("") and from each source.
    private var searched: String?
    private var answers: [String: Answer] = [:]
    /// What shows of the ones you've stopped on, by row.
    private(set) var readings: [String: Reading] = [:]
    enum Answer { case searching, rows([Row]), failed(String) }
    @ObservationIgnored private var searching: Task<Void, Never>?
    @ObservationIgnored private var attaching: Task<Void, Never>?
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
    /// The ones whose shell has the whole window.
    private var fullShells: Set<String> = []
    /// Set while a shell that comes up should get the keyboard.
    @ObservationIgnored var shellTakesKeys = false
    @ObservationIgnored var focus: (NSView) -> Void = { _ in }
    @ObservationIgnored var hasFocus: (NSView) -> Bool = { _ in false }
    private(set) var screen = Screen.list
    var query = "" { didSet { if query != oldValue, !isNamingTicket { highlighted = 0 }; if query != oldValue { picking = nil; if screen == .list { endSearch() } } } }
    var highlighted = 0
    var pinned = false
    /// Which chat or ticket you're picking one of several for, and the action's key.
    private(set) var picking: (thread: String, key: String)?
    #if DEBUG
    /// Told what would open, instead of opening it.
    @ObservationIgnored var pretend: ((String) -> Void)?
    #endif
    /// Whether a conversation has the whole panel, without the list next to it.
    /// Only for Claudes started from then on.
    @ObservationIgnored var pinsPrompt = UserDefaults.standard.object(forKey: "pinsPrompt") as? Bool ?? true { didSet { UserDefaults.standard.set(pinsPrompt, forKey: "pinsPrompt") } }
    var expanded = UserDefaults.standard.bool(forKey: "expanded") { didSet { UserDefaults.standard.set(expanded, forKey: "expanded") } }
    /// Whether the list has what's done too, instead of how many.
    var showsDone = false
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
    /// The others in the stack of a worktree's pull request, by folder.
    private(set) var stacked: [String: [PullRequest]] = [:]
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
    /// Of the last conversation shown: started at another size, Claude draws everything twice.
    @ObservationIgnored var lastSize: NSSize?
    @ObservationIgnored var terminalSize: () -> NSSize = { NSSize(width: 900, height: 600) }
    var visible = false { didSet { if visible { refresh() } } }
    @ObservationIgnored private var lastConversation: String?
    @ObservationIgnored private var refreshing = false
    /// Which one is being started.
    private(set) var opening: String?
    /// The one you wanted open meanwhile.
    @ObservationIgnored private var openNext: String?
    /// Ones whose Claude you exited: they start again when you open them, not by being looked at.
    private(set) var exited: Set<String> = []
    /// Being made, moved or deleted. No Claude may start in them meanwhile.
    private(set) var changing: Set<String> = []
    @ObservationIgnored private var stackedUp: [String: Date] = [:]
    @ObservationIgnored private var counting = false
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
        if newChatTitle == nil { return new + (showsDone ? found : found.filter { r in r.thread.map { Search.group($0) != .done || $0.id == onScreenNow } ?? true }) }
        if let answers = searchAnswers { return answers.flatMap { a -> [Row] in if case .rows(let r) = a.answer { r } else { [] } } }
        return found + new + (canSearch ? [.search] : [])
    }
    var rowCount: Int { rows.count }
    var done: [Thread] { threads.filter { Search.group($0) == .done } }
    /// The row next to what's on screen.
    var selected: Int {
        guard let id = onScreenNow else { return highlighted }
        return rows.firstIndex { $0.id == id } ?? -1
    }
    /// What the right side shows: the conversation you're in, or the highlighted row.
    var shown: Row? {
        if let id = onScreenNow { return thread(id).map(Row.thread) }
        let r = rows
        return r.indices.contains(highlighted) ? r[highlighted] : nil
    }
    func thread(_ id: String) -> Thread? { threads.first { $0.id == id } }

    func move(_ by: Int) {
        picking = nil
        let count = switch screen { case .label: labelChoices.count; case .newTicket: repos.count; default: rowCount }
        guard count > 0 else { return }
        highlighted = min(max(highlighted + by, 0), count - 1)
    }

    func openRow(_ i: Int) {
        let r = rows
        guard r.indices.contains(i) else { return }
        switch r[i] {
        case .thread(let t), .said(let t, _): if give(to: t) { open(t.id) }
        case .found(let f): if let url = f.url { visit(url) } else { attach(i) }
        case .search: search()
        case .offer(.chat(let t)): newChat(t)
        case .offer(.ticket): nameTicket()
        case .offer(.review(let l)): review(l)
        }
    }

    /// The first click shows it, unless its Claude is here to be typed to; the next one opens it.
    func clickRow(_ i: Int) {
        let r = rows
        guard r.indices.contains(i) else { return }
        picking = nil
        switch r[i] {
        case .offer, .search: openRow(i)
        case .thread(let t) where sent == nil && sessions[t.id]?.running == true: openRow(i)
        default:
            if screen == .list, highlighted == i { openRow(i); return }
            if screen != .list { show(.list) }
            highlighted = i
        }
    }

    // MARK: Searching inside

    var canSearch: Bool { newChatTitle.map { $0.count > 1 && !$0.contains("://") } ?? false }

    /// Where a search looks. What you've copied goes to a conversation, so only those then.
    var searchPlaces: [String] { [""] + (sent == nil ? store.sources.keys.sorted() : []) }

    /// What the search on screen found, by place. Nil while the list is only being narrowed.
    var searchAnswers: [(place: String, answer: Answer)]? {
        guard searched != nil, searched == newChatTitle else { return nil }
        return answers.sorted { $0.key < $1.key }.map { p, a in
            // One of them may have been deleted or have moved on since
            guard case .rows(let r) = a else { return (p, a) }
            return (p, .rows(r.compactMap { if case .said(let t, let line) = $0 { thread(t.id).map { .said($0, line) } } else { $0 } }))
        }
    }

    /// Looks inside conversations and in the sources you've picked. Only when asked: typing just narrows the list.
    func search() {
        guard screen == .list, canSearch, let q = newChatTitle else { return }
        endSearch()
        let threads = threads, paths = store.paths, start = start, places = searchPlaces, tools = store.sources
        searched = q
        answers = Dictionary(uniqueKeysWithValues: places.map { ($0, .searching) })
        highlighted = 0
        searching = Task {
            let servers = places.count == 1 ? [] : await Task.detached { Server.all(paths, start: start) }.value
            guard !Task.isCancelled else { return }
            for p in places.dropFirst() where !servers.contains(where: { $0.name == p }) { answers[p] = .failed("It's no longer set up in Claude Code.") }
            await withTaskGroup(of: Reply.self) { group in
                // Side by side: the first look into a long conversation takes a few seconds
                group.addTask { [talk] in .said(await talk.search(q, in: threads, paths: paths)) }
                for s in servers where places.contains(s.name) {
                    guard let tool = tools[s.name] else { continue }
                    let source = source(s)
                    group.addTask { do { return .found(s.name, try await source.search(q, with: tool)) } catch { return .failed(s.name, (error as? Problem)?.text ?? "\(s.name) couldn't search.") } }
                }
                for await r in group where !Task.isCancelled {
                    keepingRow {
                        switch r {
                        case .said(let m): answers[""] = .rows(m.prefix(20).compactMap { m in thread(m.thread).map { .said($0, m.line) } })
                        case .found(let place, let f): answers[place] = .rows(f.prefix(20).map(Row.found))
                        case .failed(let place, let why): answers[place] = .failed(why)
                        }
                    }
                }
            }
        }
    }

    /// Not a tuple of place and answer: with one, the optimized build crashed here (Swift 6.4).
    private enum Reply: Sendable { case said([Talk.Match]), found(String, [Found]), failed(String, String) }

    /// Back to the list, narrowed by the same words.
    func leaveSearch() {
        endSearch()
        highlighted = 0
    }

    private func endSearch() {
        searching?.cancel()
        searched = nil
        answers = [:]
        readings = [:]
    }

    // MARK: Reading what was found

    /// Reads just the part with the words, once you stop on a row.
    func read(_ row: Row) async {
        guard let q = searched, readings[row.id] == nil else { return }
        readings[row.id] = Reading()
        await fill(row, q)
    }

    /// ⌘↓: more of it, before and after.
    func readMore() {
        guard let row = shown, let q = searched, var r = readings[row.id], r.hasMore, !r.loading else { return }
        r.around = r.around * 3 + 2
        readings[row.id] = r
        Task { await fill(row, q, more: true) }
    }

    /// ⌘F again: the next place the words are in what shows.
    func nextMatch() {
        guard let id = shown?.id, let r = readings[id], r.matches.count > 1 else { return }
        readings[id]?.at = (r.at + 1) % r.matches.count
    }

    private func fill(_ row: Row, _ q: String, more: Bool = false) async {
        guard var r = readings[row.id] else { return }
        switch row {
        case .said(let t, _):
            guard let p = await talk.passage(q, in: t, paths: store.paths, around: r.around) else { r.loading = false; r.problem = "It's no longer there."; break }
            let (text, start) = Markdown.text(p)
            r.show(text, q, startingAt: start)
            r.hasMore = p.hasMore
        case .found(let f):
            do {
                var page: Page
                if let had = r.page { page = had } else if f.url == nil { page = Page(f.text) } else { page = Page(try await part(of: f) ?? f.line) }
                if more {
                    if page.shown.upperBound + 60 > page.lines.count, let n = page.next, let s = try await part(of: f, from: n) { page.add(s) }
                    page.more()
                } else {
                    var parts = 1
                    while !page.find(q, line: f.line), parts < 10, let n = page.next, let s = try await part(of: f, from: n) { page.add(s); parts += 1 }
                }
                r.page = page
                r.show(Markdown.text(page.excerpt, inCode: page.startsInCode), q)
                r.hasMore = page.hasMore
            } catch {
                r.loading = false
                r.problem = (error as? Problem)?.text ?? "\(f.source) couldn't open it."
            }
        default: return
        }
        // Unless you've searched for something else meanwhile
        if searched == q { readings[row.id] = r }
    }

    private func part(of f: Found, from offset: Int? = nil) async throws -> String? {
        guard let source = sources[f.source], let tool = store.sources[f.source] else { return nil }
        return try await source.read(f, foundWith: tool, from: offset)
    }

    /// What comes in late doesn't move the highlight to another row.
    private func keepingRow(_ change: () -> Void) {
        guard screen == .list else { change(); return }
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
            answers[name] = nil
            return
        }
        guard busy == nil, let server = Server.all(store.paths, start: start).first(where: { $0.name == name }) else { return }
        busy = "Asking \(name) how to search"
        comeBack()
        Task {
            defer { busy = nil }
            do {
                try store.setSource(name, try await source(server).searchTool())
                if searchAnswers != nil { search() }
            } catch { problem = (error as? Problem)?.text ?? "Couldn't save that: \(error.localizedDescription)" }
        }
    }

    /// Takes something a source found along, like something sent.
    func attach(_ i: Int) {
        guard rows.indices.contains(i), case .found(let f) = rows[i], attaching == nil else { return }
        guard f.url != nil else { take(f, f.text); return }
        var page = readings[rows[i].id]?.page
        attaching = Task {
            defer { attaching = nil }
            let q = searched
            // All of it this time. If that fails, what the search said is still something
            if page == nil { page = (try? await part(of: f)).flatMap { $0.map { Page($0) } } }
            var parts = 1
            while parts < 30, let n = page?.next, let s = try? await part(of: f, from: n) { page?.add(s); parts += 1 }
            guard searched == q, screen == .list else { return }
            take(f, page.map { "\(f.title)\n\(f.uri)\n\n\($0.text)" } ?? f.text)
        }
    }

    private func take(_ f: Found, _ text: String) {
        guard let s = Sent(text: text, app: f.source) else { return }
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
        guard !changing.contains(t.id) else { problem = "Hangar is still working on it. Try again in a moment."; return false }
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
            if t.state == .needsInput, let s = sessions[t.id], s.running, (s.terminal as? ClaudeTerminal)?.showsPrompt == true { t.answered() }
            if t.ready, screen == .conversation(t.id), isWatched() { seen[t.id] = t.at }
            if seen[t.id] == t.at { t.ready = false }
            t.finished = isFinished(t)
            return t
        }
        // One that was running elsewhere may only be restarting there, so it's yours to start
        for t in threads where t.pid != nil && sessions[t.id] == nil && next.contains(where: { $0.id == t.id && $0.pid == nil }) { exited.insert(t.id) }
        if next != threads { threads = next }
        if case .elsewhere(let t, _) = screen, thread(t.id)?.pid == nil { show(.list) }
        if start != self.start { self.start = start }
        loaded = true
        lookUp()
        if let current, let i = rows.firstIndex(where: { $0.id == current }), i != highlighted { highlighted = i }
        deliver()
        onChange()
    }

    // MARK: Pull requests, CI and changes

    /// Its branches by repo, stacked ones under what they build on.
    func lines(of t: Thread) -> [Line] { t.review == nil ? Line.all(t.worktrees, pullRequests: pullRequests, stacked: stacked) : [] }
    func pullRequests(of t: Thread) -> [PullRequest] {
        var seen = Set<URL>()
        return (lines(of: t).map(\.pullRequest) + [t.prURL.flatMap { pullRequests[$0] }]).compactMap { $0 }.filter { seen.insert($0.url).inserted }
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

    private func countChanges() {
        let dirs = Set(threads.flatMap { $0.places.map(\.dir) })
        guard visible, !counting, !dirs.isEmpty else { return }
        counting = true
        Task {
            let counts = await Task.detached { dirs.reduce(into: [String: Int]()) { $0[$1] = Changes.count(in: $1) } }.value
            counting = false
            if counts != changed { changed = counts }
        }
    }

    /// Asks GitHub about what's listed. Stacks change less often and cost a call per branch. Open pull requests are looked at every minute or so while
    /// you're looking, finished ones rarely.
    private func lookUp() {
        countChanges()
        guard !looking else { return }
        let now = Date()
        var due: [(key: String, url: String?, dir: String?, known: Set<String>, stack: Bool)] = []
        func want(_ key: String, url: String?, dir: String?, known: Set<String> = []) {
            let wait: TimeInterval = pullRequests[key].map { $0.isOpen ? 60 : 1800 } ?? 120
            if now.timeIntervalSince(lookedUp[key] ?? .distantPast) > (visible ? wait : max(wait, 600)) { due.append((key, url, dir, known, now.timeIntervalSince(stackedUp[key] ?? .distantPast) > 240)) }
        }
        for t in threads {
            for w in t.worktrees where t.review == nil { want(w.dir, url: nil, dir: w.dir, known: Set(t.worktrees.filter { $0.repoDir == w.repoDir }.map(\.branch))) }
            if let u = t.prURL { want(u, url: u, dir: nil) }
        }
        let workspace = UserDefaults.standard.string(forKey: "linearWorkspace")
        let tickets = threads.filter { $0.kind == .ticket && (issues[$0.id] == nil) }.map { ($0.id, $0.worktrees.first?.repoDir) }
        guard !(due.isEmpty && tickets.isEmpty) else { return }
        looking = true
        Task {
            defer { looking = false }
            let named = await Task.detached {
                tickets.reduce(into: [String: Issue]()) { $0[$1.0] = PullRequest.issue(ticket: $1.0, repoDir: $1.1, linearWorkspace: workspace) }
            }.value
            if !named.isEmpty { issues.merge(named) { $1 } }
            for start in stride(from: 0, to: due.count, by: 4) {
                await withTaskGroup(of: (String, PullRequest.Lookup, [PullRequest]?).self) { group in
                    for d in due[start..<min(start + 4, due.count)] {
                        group.addTask {
                            let found = PullRequest.look(url: d.url, dir: d.dir)
                            guard case .found(let p) = found, let dir = d.dir else { return (d.key, found, []) }
                            return (d.key, found, !p.isOpen ? [] : d.stack ? PullRequest.stack(of: p, dir: dir, known: d.known) : nil)
                        }
                    }
                    for await (key, found, stack) in group {
                        lookedUp[key] = Date()
                        if case .failed = found {} else if let stack {
                            stackedUp[key] = Date()
                            if stacked[key] ?? [] != stack { stacked[key] = stack }
                        }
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
        case .list: { let r = rows; return r.indices.contains(highlighted) ? { if case .said(let t, _) = $0 { t } else { $0.thread } }(r[highlighted]) : nil }()
        }
    }

    /// Whether there was one with that key.
    func act(shortcut: String) -> Bool {
        guard let t = current, let a = actions(for: t).first(where: { "⌘\($0.key)" == shortcut }) else { return false }
        choose(a, on: t)
        return true
    }

    /// One of several that an action can be about.
    struct Target { var number: Int, id: String, open: @MainActor () -> Void }

    /// Numbered as listed, so a branch has the same number for its pull request, changes and folder.
    func targets(_ key: String, of t: Thread) -> [Target] {
        let lines = lines(of: t)
        switch key {
        case "D", "O":
            let places = t.places
            return lines.enumerated().compactMap { i, l in
                guard let w = l.worktree, let p = places.first(where: { $0.dir == w.dir }) else { return nil }
                return Target(number: i + 1, id: l.id) { [weak self] in if key == "D" { self?.openChanges(t, in: p) } else { self?.openInEditor([p.dir]) } }
            }
        case "G":
            let listed = lines.enumerated().compactMap { i, l in l.pullRequest.map { p in Target(number: i + 1, id: p.url.absoluteString) { [weak self] in self?.visit(p.url) } } }
            let rest = pullRequests(of: t).filter { p in !lines.contains { $0.pullRequest?.url == p.url } }
            return listed + rest.enumerated().map { i, p in Target(number: lines.count + i + 1, id: p.url.absoluteString) { [weak self] in self?.visit(p.url) } }
        case "T":
            return issues(of: t).enumerated().map { i, s in Target(number: i + 1, id: s.url.absoluteString) { [weak self] in self?.visit(s.url) } }
        default: return []
        }
    }

    /// Does it, or asks for a number when there are several it can be about.
    func choose(_ a: Action, on t: Thread) {
        guard targets(a.key, of: t).count > 1 else { act(a, on: t); return }
        if let p = picking, p == (t.id, a.key) { picking = nil; return }
        problem = nil
        // The numbers are on the right side, so it has to be the one there
        if current?.id != t.id {
            if screen != .list { show(.list) }
            guard let i = rows.firstIndex(where: { $0.id == t.id }) else { return }
            highlighted = i
        }
        picking = (t.id, a.key)
    }

    /// The numbers to show on this one, by what they're on.
    func numbers(on t: Thread) -> [String: Int]? {
        guard let p = picking, p.thread == t.id else { return nil }
        return Dictionary(targets(p.key, of: t).map { ($0.id, $0.number) }, uniquingKeysWith: { a, _ in a })
    }

    func pick(number: Int) {
        guard let p = picking, let t = thread(p.thread), let target = targets(p.key, of: t).first(where: { $0.number == number }) else { return }
        picking = nil
        target.open()
    }

    func stopPicking() { picking = nil }

    private func visit(_ url: URL) {
        #if DEBUG
        if let pretend { pretend(url.absoluteString); return }
        #endif
        stepAside()
        NSWorkspace.shared.open(url)
    }

    func act(_ a: Action, on t: Thread) {
        confirming = nil
        switch a {
        case .pullRequest(let p): visit(p.url)
        case .issue(let i): visit(i.url)
        case .folder:
            if t.places.count > 1, let first = targets(a.key, of: t).first { first.open() } else { openInEditor([t.places.first?.dir ?? t.checkout?.dir ?? t.folder]) }
        case .changes:
            if let p = t.places.first { openChanges(t, in: p) }
        case .ticket: nameTicket(from: t)
        case .label: chooseLabel(t)
        case .name: rename(t)
        case .delete: askToDelete(t)
        }
    }

    private func openInEditor(_ paths: [String]) {
        #if DEBUG
        if let pretend { pretend("folder \(paths)"); return }
        #endif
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
    func openChanges(_ t: Thread, in p: Repo) {
        #if DEBUG
        if let pretend { pretend("changes \(p.name)"); return }
        #endif
        guard let e = Editor.current else { problem = "No editor found. Pick one from the menu bar icon."; return }
        let base = t.worktrees.first { $0.dir == p.dir }.flatMap { pullRequest(for: $0, of: t)?.base } ?? t.review?.base
        let folder = store.paths.changes
        let compares = e.compares
        Task {
            let (pairs, patch) = await Task.detached { () -> ([Changes.Pair], String?) in
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                // Worktrees of different tickets can have the same name
                let own = folder.appending(path: Changes.name(for: p.dir))
                if compares, let pairs = Changes.pairs(of: p.dir, base: base, into: own, limit: 15) { return (pairs, nil) }
                let patch = Changes.patch(of: p.dir, base: base)
                let file = folder.appending(path: "\(p.name.replacingOccurrences(of: "/", with: "-")) changes.diff")
                guard !patch.isEmpty, (try? Data(patch.utf8).write(to: file, options: .atomic)) != nil else { return ([], nil) }
                return ([], file.path)
            }.value
            if !pairs.isEmpty {
                stepAside()
                if let why = await e.compare(pairs, in: p.dir) { couldntOpen(e, why) }
            } else if let patch { openInEditor([p.dir, patch]) } else { problem = "No changes in \(p.name)." }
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
        // In this order, so what a search found is still there
        query = before.query
        screen = before.screen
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
        let ids = Set([ticket.name, chat].compactMap { $0 })
        changing.formUnion(ids)
        Task {
            defer { busy = nil; changing.subtract(ids) }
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
                if fullShells.remove(chat) != nil { fullShells.insert(ticket.name) }
                if lastConversation == chat { lastConversation = nil }
            }
            await load()
            let here = isNamingTicket
            if here { show(.list) }
            guard let t = thread(ticket.name) else { problem = "\(ticket.name) is made, but isn't listed yet."; return }
            changing.subtract(ids)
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
        changing.insert(link.id)
        Task {
            defer { busy = nil; changing.remove(link.id) }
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
        // Again and again: the shell it starts in ignores the signal
        for i in 0..<50 where s.running {
            if i % 5 == 0 { s.stop() }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard !s.running else { return false }
        // Its last hook still writes what it's doing
        try? await Task.sleep(for: .milliseconds(700))
        return true
    }

    /// A chat can go on after its pull request, so only tickets and reviews finish.
    private func isFinished(_ t: Thread) -> Bool {
        if let r = t.review { return pullRequests[r.url].map { !$0.isOpen } ?? false }
        // Its worktrees are gone. One that was started without any may still have to get them
        if t.worktrees.isEmpty { return t.about == nil && t.prURL.flatMap { pullRequests[$0] }.map { !$0.isOpen } ?? false }
        return changes(of: t) == 0 && lines(of: t).allSatisfy { $0.pullRequest.map { !$0.isOpen } ?? false }
    }

    func askToCleanUp() {
        guard busy == nil else { return }
        let done = done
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
        guard changing.insert(id).inserted else { return "Hangar is still working on it." }
        defer { changing.remove(id) }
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
        guard !changing.contains(id) else { problem = "Hangar is still working on it. Try again in a moment."; return }
        guard opening == nil else { openNext = id; return }
        launch(id, showing: true)
    }

    /// Starts its Claude to be seen next to the list, once you've stopped on it.
    func wake(_ id: String) {
        guard visible, screen == .list, opening == nil, let t = thread(id), startsByLooking(t) else { return }
        launch(id, showing: false)
    }

    /// Not one without a conversation, one you've exited, or one that's taken.
    func startsByLooking(_ t: Thread) -> Bool {
        t.session != nil && t.pid == nil && sessions[t.id] == nil && !exited.contains(t.id) && !changing.contains(t.id)
    }

    private func launch(_ id: String, showing: Bool) {
        opening = id
        Task {
            defer {
                opening = nil
                if let next = openNext { openNext = nil; open(next) }
            }
            // Looked up now, not from the last refresh: two Claudes on one conversation would each
            // save over the other
            await load()
            guard !changing.contains(id) else { return }
            guard let t = thread(id) else { if showing { problem = "That chat is gone." }; return }
            if sessions[id]?.running == true { if showing { show(.conversation(id)) }; return }
            if !showing {
                guard startsByLooking(t) else { return }
                let store = store
                if await Task.detached(operation: { store.wentOnElsewhere(t) }).value { exited.insert(id); return }
                guard startsByLooking(t) else { return }
            }
            // Reading everything takes a moment, in which another app can have started it
            let pid = await Task.detached { Running.claudes()[id] }.value
            guard sessions[id]?.running != true, !changing.contains(id) else { return }
            if let pid { if showing { show(.elsewhere(t, app: Running.app(of: pid))) } } else { start(t, showing: showing) }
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
        guard sessions[t.id]?.running != true else { if showing { show(.conversation(t.id)) }; return }
        do {
            let launch = try Launch(t, paths: store.paths, firstMessage: message, program: Bundle.main.executablePath, pinsPrompt: pinsPrompt)
            let s = Session(id: t.id, launch: launch, claude: true, size: lastSize ?? terminalSize(), fontSize: fontSize)
            s.onExit = { [weak self, weak s] in
                guard let self, let s, self.sessions[s.id] === s else { return }
                // After /exit there's nothing left to see; after a failure, what it said stays up
                if s.exitCode == 0 {
                    self.sessions[s.id] = nil
                    self.exited.insert(s.id)
                    if self.lastConversation == s.id { self.lastConversation = nil }
                    if self.screen == .conversation(s.id) { self.show(.list) }
                }
                self.refresh()
            }
            sessions[t.id] = s
            exited.remove(t.id)
            if showing { show(.conversation(t.id)) } else { refresh() }
        } catch {
            exited.insert(t.id)
            problem = "Couldn't start Claude: \(error.localizedDescription)"
        }
    }

    func show(_ next: Screen) {
        problem = nil
        confirming = nil
        picking = nil
        if case .conversation(let id) = next { lastConversation = id }
        let from = onScreenNow
        if next == .list || screen == .list { query = ""; highlighted = 0 }
        screen = next
        shellTakesKeys = shellIsFull
        if next == .list, let i = rows.firstIndex(where: { $0.id == from }) { highlighted = i }
        onScreen()
        // It may have been showing next to the list already
        if case .conversation(let id) = next, let t = (shellIsFull ? shell : sessions[id])?.terminal {
            DispatchQueue.main.async { [weak self] in if self?.screen == next, t.window != nil { self?.focus(t) } }
        }
        refresh()
    }

    /// The chat, ticket or review on the screen.
    private var onScreenNow: String? {
        switch screen { case .conversation(let id): id; case .elsewhere(let t, _): t.id; default: nil }
    }
    var needingYou: [Thread] { Search.needingYou(threads, besides: onScreenNow) }

    /// ⌘J: to the next one that needs you.
    func jump() {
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

    var shellIsFull: Bool {
        guard case .conversation(let id) = screen else { return false }
        return shell != nil && fullShells.contains(id)
    }

    /// ⇧⌘F: gives the shell the whole window, and back. Opens it when there's none.
    func toggleFullShell() {
        guard case .conversation(let id) = screen else { return }
        if shell == nil { toggleShell() }
        guard let shell else { return }
        // Both terminals move, and the one that comes up last would get the keyboard
        shellTakesKeys = true
        if fullShells.remove(id) == nil { fullShells.insert(id) }
        focus(shell.terminal)
    }

    /// ⌘E
    func toggleList() {
        guard case .conversation(let id) = screen else { return }
        shellTakesKeys = shell.map { hasFocus($0.terminal) } ?? false
        if shellIsFull { fullShells.remove(id); expanded = false } else { expanded.toggle() }
    }

    func showShell(_ dir: String, of id: String) {
        if shells[id]?[dir] == nil {
            guard FileManager.default.fileExists(atPath: dir) else { problem = "\(dir) is gone."; return }
            let size = terminalSize()
            let s = Session(id: id, launch: .shell(in: dir), claude: false, size: NSSize(width: size.width, height: size.height * 0.4), fontSize: fontSize)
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
        fullShells.remove(id)
        shellTakesKeys = false
        if screen == .conversation(id), let s = sessions[id] { focus(s.terminal) }
    }

    private func closeShells(of id: String) {
        let all = shells.removeValue(forKey: id) ?? [:]
        shellShown[id] = nil
        fullShells.remove(id)
        lastShell[id] = nil
        all.values.forEach { $0.hangUp() }
    }

    /// The chats and tickets with a command still running in a shell.
    var busyShells: [Thread] { threads.filter { shells[$0.id]?.values.contains(where: \.isBusy) == true } }
}
