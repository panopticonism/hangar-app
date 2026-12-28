import AppKit
import HangarCore
import Observation
import SwiftTerm

typealias Thread = HangarCore.Thread

/// Something you can do with a chat or ticket, besides opening it.
enum Action: Identifiable, Equatable {
    case changes, pullRequest(PullRequest), issue(Issue), folder, label, delete

    var id: String { title }
    var title: String {
        switch self {
        case .changes: "Open changes in \(Editor.current?.name ?? "editor")"
        case .pullRequest(let p): "Open pull request #\(p.number)"
        case .issue(let i): i.label.hasPrefix("#") ? "Open issue \(i.label)" : "Open \(i.label) in Linear"
        case .folder: "Open folder in \(Editor.current?.name ?? "editor")"
        case .label: "Label…"
        case .delete: "Delete…"
        }
    }
    var icon: String {
        switch self {
        case .changes: "plus.forwardslash.minus"
        case .pullRequest: "arrow.triangle.pull"
        case .issue: "tag"
        case .folder: "folder"
        case .label: "bookmark"
        case .delete: "trash"
        }
    }
    /// Pull requests and issues are opened from the row's facts instead.
    var hasButton: Bool { switch self { case .pullRequest, .issue: false; default: true } }
    /// With ⌘. A second pull request or issue is with ⇧ too.
    var key: String {
        switch self { case .changes: "D"; case .pullRequest: "G"; case .issue: "T"; case .folder: "O"; case .label: "L"; case .delete: "⌫" }
    }
}

/// One Claude running in this app, and its terminal.
@MainActor
@Observable
final class Session: NSObject, @preconcurrency LocalProcessTerminalViewDelegate {
    let id: String
    let folder: String
    @ObservationIgnored let terminal: LocalProcessTerminalView
    private(set) var running = true
    private(set) var exitCode: Int32?
    @ObservationIgnored var onExit: () -> Void = {}

    init(thread: Thread, launch: Launch, size: NSSize, fontSize: CGFloat) {
        id = thread.id
        folder = thread.folder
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
    }

    private(set) var threads: [Thread] = []
    private(set) var loaded = false
    private(set) var roots: [String] = []
    private(set) var sessions: [String: Session] = [:]
    private(set) var screen = Screen.list
    var query = "" { didSet { if query != oldValue { highlighted = 0 } } }
    var highlighted = 0
    var pinned = false
    /// Shown for a few seconds.
    var problem: String? {
        didSet {
            clearing?.cancel()
            guard problem != nil else { return }
            clearing = Task { try? await Task.sleep(for: .seconds(6)); if !Task.isCancelled { problem = nil } }
        }
    }
    /// What you're being asked to delete, and whether Delete (rather than Cancel) is selected.
    var confirming: Removal?
    var deleteSelected = true
    @ObservationIgnored private var beforeLabel: (screen: Screen, query: String, row: Int) = (.list, "", 0)
    /// By link for one a conversation names, by folder for a worktree's branch.
    private(set) var pullRequests: [String: PullRequest] = [:]
    private(set) var changed: [String: Int] = [:]
    private(set) var issues: [String: Issue] = [:]
    @ObservationIgnored private var clearing: Task<Void, Never>?
    @ObservationIgnored private var lookedUp: [String: Date] = [:]
    @ObservationIgnored private var looking = false

    @ObservationIgnored var onChange: () -> Void = {}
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
            for s in sessions.values { s.terminal.font = .monospacedSystemFont(ofSize: v, weight: .regular) }
        }
    }

    // MARK: The list

    var results: [Thread] { Search.results(threads, query: query) }
    var newChatTitle: String? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return q.isEmpty ? nil : q
    }
    /// The results, plus "New chat" once something is typed.
    var rowCount: Int { results.count + (newChatTitle == nil ? 0 : 1) }
    func thread(_ id: String) -> Thread? { threads.first { $0.id == id } }

    func move(_ by: Int) {
        let count = if case .label = screen { labelChoices.count } else { rowCount }
        guard count > 0 else { return }
        highlighted = min(max(highlighted + by, 0), count - 1)
    }

    func openRow(_ i: Int) {
        let r = results
        if r.indices.contains(i) { open(r[i].id) } else if i == r.count, let t = newChatTitle { newChat(t) } else if r.isEmpty, roots.isEmpty { addProject() }
    }

    // MARK: Refreshing

    func start() {
        if store.paths.isReal {
            store.remembered = UserDefaults.standard.stringArray(forKey: "roots") ?? []
            pickedProject = UserDefaults.standard.string(forKey: "project")
        }
        refresh()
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

    func refresh() {
        guard !refreshing else { return }
        refreshing = true
        Task {
            await load()
            refreshing = false
        }
    }

    private func load() async {
        let store = store, changed = projectsChanged
        let (found, roots) = await Task.detached { (store.threads(running: Running.claudes()), store.roots()) }.value
        // The row you're on stays under the highlight when the order changes
        let labelling = if case .label = screen { true } else { false }
        let current = !labelling && results.indices.contains(highlighted) ? results[highlighted].id : nil
        let next = found.map { t in
            var t = t
            // Started here, but still in its shell or not reported by its hooks yet
            if t.state == .stopped, sessions[t.id]?.running == true { t.state = .idle }
            return t
        }
        if next != threads { threads = next }
        if roots != self.roots, changed == projectsChanged {
            setProjects(roots)
        }
        loaded = true
        lookUp()
        if highlighted > 0, let current, let i = results.firstIndex(where: { $0.id == current }), i != highlighted { highlighted = i }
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
        return (t.worktrees.map(\.dir) + [t.prURL].compactMap { $0 }).compactMap { pullRequests[$0] }.filter { seen.insert($0.url).inserted }
    }
    func issues(of t: Thread) -> [Issue] {
        let linked = pullRequests(of: t).flatMap(\.issues)
        var seen = Set<String>()
        // The link from the pull request is the exact one, so it goes first
        return (linked + [issues[t.id]].compactMap { $0 }).filter { seen.insert($0.label).inserted }
    }
    func changes(of t: Thread) -> Int { t.places.reduce(0) { $0 + (changed[$1.dir] ?? 0) } }

    func actions(for t: Thread) -> [Action] {
        (t.places.isEmpty ? [] : [.changes]) + pullRequests(of: t).map(Action.pullRequest) + issues(of: t).map(Action.issue) + [.folder, .label, .delete]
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
            for w in t.worktrees { want(w.dir, url: nil, dir: w.dir) }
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
        case .conversation(let id), .label(let id): thread(id)
        case .elsewhere(let t, _): t
        case .list: results.indices.contains(highlighted) ? results[highlighted] : nil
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
        case .label: chooseLabel(t)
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
        let bases = Dictionary(t.worktrees.compactMap { w in pullRequests[w.dir].map { (w.dir, $0.base) } }, uniquingKeysWith: { a, _ in a })
        let folder = store.paths.cache.appending(path: "changes")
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
        beforeLabel = (screen, query, highlighted)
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
        leaveLabel()
    }

    func leaveLabel() {
        guard case .label = screen else { return }
        screen = beforeLabel.screen
        query = beforeLabel.query
        highlighted = min(beforeLabel.row, max(0, rowCount - 1))
        onScreen()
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
            confirming = plan
        }
    }

    private func heads(of t: Thread) -> [String: String] {
        t.worktrees.reduce(into: [:]) { $0[$1.dir] = pullRequests[$1.dir]?.head }
    }

    func delete(_ r: Removal) {
        confirming = nil
        guard r.blocked == nil else { return }
        let id = r.thread.id, heads = heads(of: r.thread), paths = store.paths
        Task {
            if let s = sessions[id], s.running {
                s.stop()
                for _ in 0..<50 where s.running { try? await Task.sleep(for: .milliseconds(100)) }
                guard !s.running else { problem = "Its Claude didn't stop, so nothing was deleted."; return }
                // Its last hook still writes what it's doing
                try? await Task.sleep(for: .milliseconds(700))
            }
            // Someone may have opened it elsewhere while you were asked
            if await Task.detached(operation: { Running.claudes()[id] }).value != nil {
                problem = "Its Claude is running in another app, so nothing was deleted."
                return
            }
            sessions[id] = nil
            if lastConversation == id { lastConversation = nil }
            if screen != .list { show(.list) }
            if let failed = await Task.detached(operation: { r.run(paths: paths, heads: heads) }).value { problem = failed } else {
                try? store.setLabel(nil, on: id)
                threads.removeAll { $0.id == id }
                highlighted = min(highlighted, max(0, rowCount - 1))
            }
            refresh()
        }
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

    // MARK: Projects

    /// Asks for a folder, and gives back the one that was picked.
    @ObservationIgnored var askForFolder: (@escaping @MainActor (URL) -> Void) -> Void = { _ in }
    /// Goes up when you change the projects, so a refresh from before doesn't undo it.
    @ObservationIgnored private var projectsChanged = 0
    private var pickedProject: String?

    /// Where new chats go: the one you picked, else the one used last.
    var project: String? { pickedProject.flatMap { roots.contains($0) ? $0 : nil } ?? roots.first }

    func pickProject(_ dir: String) {
        pickedProject = dir
        if store.paths.isReal { UserDefaults.standard.set(dir, forKey: "project") }
    }

    func addProject(then: @escaping @MainActor () -> Void = {}) {
        askForFolder { [weak self] url in
            guard let self else { return }
            let dir = url.resolvingSymlinksInPath().path
            guard dir != "/", dir != FileManager.default.homeDirectoryForCurrentUser.path else {
                problem = "That's everything you have. Pick a repo, or the folder your repos are in."
                return
            }
            if !roots.contains(dir) { setProjects(roots + [dir]) }
            pickProject(dir)
            refresh()
            then()
        }
    }

    /// Only one without chats or tickets of its own in Hangar's files, as those bring it back.
    func canRemoveProject(_ dir: String) -> Bool { !store.roots(remembering: []).contains(dir) }
    func removeProject(_ dir: String) {
        setProjects(roots.filter { $0 != dir })
        refresh()
    }

    private func setProjects(_ dirs: [String]) {
        projectsChanged += 1
        roots = dirs
        store.remembered = dirs
        if store.paths.isReal { UserDefaults.standard.set(dirs, forKey: "roots") }
    }

    /// Starts a chat in your project, sending it `message` if there is one.
    func newChat(_ message: String? = nil) {
        guard let root = project else {
            addProject { [weak self] in self?.newChat(message) }
            return
        }
        do {
            let t = try store.newChat(root: root, title: message.map { String($0.prefix(60)) } ?? "New chat")
            threads.append(t)
            start(t, message: message)
        } catch { problem = "Couldn't make the chat: \(error.localizedDescription)" }
    }

    private func start(_ t: Thread, message: String? = nil) {
        do {
            let launch = try Launch(t, paths: store.paths, editor: store.editorStatus(), firstMessage: message, program: Bundle.main.executablePath)
            let s = Session(thread: t, launch: launch, size: terminalSize(), fontSize: fontSize)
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
            show(.conversation(t.id))
        } catch { problem = "Couldn't start Claude: \(error.localizedDescription)" }
    }

    func show(_ next: Screen) {
        problem = nil
        confirming = nil
        if case .conversation(let id) = next { lastConversation = id }
        if next == .list || screen == .list { query = ""; highlighted = 0 }
        screen = next
        onScreen()
        refresh()
    }

    /// ⌘K: to the search, and from there back to the conversation you came from.
    func toggleSearch() {
        if screen != .list { show(.list) } else if let id = lastConversation, sessions[id] != nil { show(.conversation(id)) }
    }

    /// Brings up the app that runs this Claude; the editor also switches to its chat.
    func showElsewhere(_ t: Thread, app: URL?) {
        guard let app else { return }
        stepAside()
        let editor = store.editorStatus()
        if let editor, editor.app == app.path, let url = link("open", [("ticket", t.id)], editor) {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.openApplication(at: app, configuration: .init())
        }
    }

    /// A link to the extension, with the key that says it comes from Hangar.
    private func link(_ action: String, _ values: [(String, String)], _ editor: EditorStatus) -> URL? {
        guard let scheme = editor.scheme, let ext = editor.extension, let key = try? String(contentsOf: store.paths.linkKey, encoding: .utf8) else { return nil }
        var c = URLComponents()
        c.scheme = scheme
        c.host = ext
        c.path = "/\(action)"
        c.queryItems = (values + [("key", key.trimmingCharacters(in: .whitespacesAndNewlines))]).map { URLQueryItem(name: $0.0, value: $0.1) }
        // The other end reads + as a space
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url
    }

    func stopAll() { sessions.values.forEach { $0.stop() } }
}
