import HangarCore
import SwiftUI

/// The search on top, the list on the left and the Claude of what's selected in it on the right.
struct MainView: View {
    static let listWidth: CGFloat = 260
    @Bindable var model: AppModel
    let pin: () -> Void
    let settings: () -> Void

    private var searching: Bool { model.screen == .list }
    private var alone: Bool { if case .conversation = model.screen { model.expanded || model.shellIsFull } else { false } }

    var body: some View {
        VStack(spacing: 0) {
            if !alone {
                HStack(spacing: 2) {
                    if searching {
                        SearchField(icon: "magnifyingglass", prompt: model.sent == nil ? "Search, start something, or paste a link" : "Say what to do with it, or pick where it goes", text: $model.query)
                    } else {
                        Button { model.toggleSearch() } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "magnifyingglass").font(.system(size: 18)).frame(width: 20)
                                Text("Search").font(.system(size: 20))
                                Text("⌘K").font(.system(size: 12, weight: .medium))
                                Spacer()
                            }
                            .foregroundStyle(SwiftUI.Color.white.opacity(0.35))
                            .padding(.horizontal, 20).frame(height: 60).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if case .conversation = model.screen { expand }
                    pinButton
                    IconButton(icon: "gearshape", key: "⌘,", help: "Settings", lit: false, action: settings)
                }
                .padding(.trailing, 14)
                rule
                if let s = model.sent { SentView(sent: s) { model.dropSent() } }
            }
            HStack(spacing: 0) {
                if !alone {
                    ListView(model: model).frame(width: Self.listWidth)
                    Rectangle().fill(Theme.rule).frame(width: 1)
                }
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            rule
            HStack(spacing: 0) {
                HStack(spacing: 14) {
                    if searching {
                        if case .found? = model.shown {} else { Hint(key: "⏎", what: enter) }; Hint(key: "↑↓", what: "Move")
                        if model.searchAnswers != nil { Hint(key: "esc", what: "Back") } else if !model.query.isEmpty { Hint(key: "esc", what: "Clear") } else if model.sent != nil { Hint(key: "esc", what: "Remove") } else { Hint(key: "⌘N", what: "New chat") }
                    } else {
                        Button { model.toggleSearch() } label: { Hint(key: "⌘K", what: "List").contentShape(Rectangle()) }.buttonStyle(.plain)
                        NextButton(model: model)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 20)
                .frame(width: Self.listWidth + 1)
                if let t = model.current { ActionBar(model: model, thread: t).padding(.horizontal, 20).frame(maxWidth: .infinity, alignment: .leading) } else if case .found(let f)? = model.shown { FoundBar(model: model, found: f).padding(.horizontal, 20); Spacer() } else { Spacer() }
            }
            .font(.system(size: 12))
            .frame(height: 36)
        }
    }

    private var rule: some View { Rectangle().fill(Theme.rule).frame(height: 1) }
    private var expand: some View {
        IconButton(icon: "sidebar.left", key: "⌘E", help: alone ? "Show the list" : "Hide the list", lit: false) { model.toggleList() }
    }
    private var pinButton: some View {
        IconButton(icon: model.pinned ? "pin.fill" : "pin", key: "⌘P", help: model.pinned ? "Unpin" : "Keep on top", lit: model.pinned, action: pin)
    }
    private var enter: String {
        if case .search? = model.shown { return "Search" }
        return model.shown?.thread?.asks == true ? "Answer" : "Open"
    }

    @ViewBuilder private var detail: some View {
        switch model.shown {
        case .thread(let t): conversation(t)
        case .said(let t, _)?: VStack(spacing: 0) { DetailHeader(model: model, thread: t); rule; ReaderView(model: model, row: .said(t, "")) }
        case .offer(let o): OfferView(model: model, offer: o)
        case .found(let f): FoundView(model: model, row: .found(f), found: f)
        case .search: SearchView(places: model.searchPlaces)
        case nil:
            Text(model.loaded && model.threads.isEmpty ? "No chats yet. Type a message to start one." : "").foregroundStyle(Theme.quiet)
        }
    }

    private func conversation(_ t: Thread) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                DetailHeader(model: model, thread: t)
                if alone { HStack(spacing: 2) { expand; pinButton }.padding(.top, 6).padding(.trailing, 14) }
            }
            rule
            if let s = model.held[t.id] {
                SentView(sent: s, note: t.state == .needsInput ? "It goes in the prompt once you've answered." : "It goes in the prompt when Claude is ready.") { model.dropHeld(t.id) }
            }
            if case .elsewhere(let e, let app) = model.screen {
                ElsewhereView(model: model, thread: e, app: app)
            } else {
                let full = model.shellIsFull
                // Out of sight it stays as it is: gone, it would take the keyboard when it comes back
                ClaudeView(model: model, thread: t).id(t.id)
                    .frame(minHeight: full ? 0 : 120, maxHeight: full ? 0 : .infinity).opacity(full ? 0 : 1).allowsHitTesting(!full)
                if !full, let session = model.sessions[t.id], !session.running {
                    HStack {
                        Text("Claude stopped\(session.exitCode.map { " (code \($0))" } ?? "").")
                        Text("⏎ starts it again.").foregroundStyle(Theme.quiet)
                        Spacer()
                    }
                    .font(.system(size: 12)).padding(.horizontal, 20).frame(height: 34)
                }
                if let shell = model.shell { ShellPane(model: model, thread: t, shell: shell).layoutPriority(1) }
            }
        }
    }
}

/// What the selected one is about, over its conversation.
private struct DetailHeader: View {
    let model: AppModel
    let thread: Thread

    var body: some View {
        let lines = model.lines(of: thread).count
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .letters, spacing: 14) {
                Text(thread.title).font(.system(size: 15, weight: .semibold)).lineLimit(1).letters(15)
                FactsView(model: model, thread: thread, part: .tags)
                if lines > 1 { FactsView(model: model, thread: thread) }
                Spacer(minLength: 8)
                StatusView(thread: thread)
            }
            if lines > 1 {
                // A tall stack scrolls, or it would leave Claude no room
                ScrollView { FactsView(model: model, thread: thread, part: .repos).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20) }
                    .padding(.horizontal, -20)
                    .frame(height: CGFloat(min(lines, 7)) * 20 - 6 + (lines > 7 ? 10 : 0))
                    .scrollBounceBehavior(.basedOnSize)
            } else { FactsView(model: model, thread: thread) }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20).padding(.vertical, 13)
    }
}

/// Everything you can do with the selected one, with its shortcut.
private struct ActionBar: View {
    let model: AppModel
    let thread: Thread

    private struct Item: Identifiable { var id: String { key }; let key: String, name: String, icon: String, help: String, run: () -> Void }

    private var items: [Item] {
        var seen = Set<String>()
        var all = model.actions(for: thread).filter { seen.insert($0.key).inserted }
            .map { a in Item(key: "⌘\(a.key)", name: a.short, icon: a.icon, help: help(a)) { model.choose(a, on: thread) } }
        if case .conversation = model.screen { all.insert(Item(key: "⌘S", name: "Terminal", icon: "terminal", help: "Terminal") { model.toggleShell() }, at: all.count - 3) }
        return all
    }

    private func help(_ a: Action) -> String { model.targets(a.key, of: thread).count > 1 ? "Pick one to open" : a.title }

    var body: some View {
        if let p = model.picking, p.thread == thread.id {
            HStack(spacing: 14) {
                Text(question(p.key))
                Hint(key: keys(model.targets(p.key, of: thread).map(\.number)), what: "Open")
                Button { model.stopPicking() } label: { Hint(key: "esc", what: "Cancel").contentShape(Rectangle()) }.buttonStyle(.plain)
            }
        } else {
            let items = items
            ViewThatFits(in: .horizontal) { bar(items, words: true); bar(items, words: false) }
        }
    }

    private func question(_ key: String) -> String {
        switch key { case "D": "Which changes?"; case "O": "Which folder?"; case "G": "Which pull request?"; default: "Which issue?" }
    }

    /// "1–3" for a run, "1 2 4" with gaps. Past 9 there's no key, only a click.
    private func keys(_ all: [Int]) -> String {
        let n = all.filter { $0 < 10 }
        guard let a = n.first, let b = n.last else { return "" }
        return n.count > 2 && b - a == n.count - 1 ? "\(a)–\(b)" : n.map(String.init).joined(separator: " ")
    }

    private func bar(_ items: [Item], words: Bool) -> some View {
        HStack(spacing: 14) {
            ForEach(items) { i in
                Button(action: i.run) {
                    Group {
                        if words { Hint(key: i.key, what: i.name) } else { HStack(spacing: 5) { Text(i.key).fontWeight(.medium); Image(systemName: i.icon).foregroundStyle(Theme.quiet) }.fixedSize() }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(i.help).accessibilityLabel(i.help)
            }
        }
    }
}

struct ListView: View {
    let model: AppModel

    var body: some View {
        let rows = model.rows, selected = model.selected
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    if let answers = model.searchAnswers {
                        ForEach(Array(answers.enumerated()), id: \.element.place) { n, a in
                            headingText(AppModel.name(of: a.place), first: n == 0)
                            switch a.answer {
                            case .searching: note("Searching")
                            case .failed(let why): note(why)
                            case .rows(let found):
                                if found.isEmpty { note("Nothing found") }
                                let before = answers[..<n].reduce(0) { if case .rows(let r) = $1.answer { $0 + r.count } else { $0 } }
                                ForEach(Array(found.enumerated()), id: \.element.id) { i, r in row(r, before + i, selected) }
                            }
                        }
                    } else {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
                            let title = heading(r)
                            if !title.isEmpty, i == 0 || heading(rows[i - 1]) != title {
                                if r.thread.map(Search.group) == .done { doneHeading } else { headingText(title, first: i == 0) }
                            }
                            row(r, i, selected)
                        }
                    }
                    if model.newChatTitle == nil, !rows.contains(where: { $0.thread.map(Search.group) == .done }), !model.done.isEmpty { doneHeading }
                }
                .padding(8)
            }
            .onChange(of: selected) { if rows.indices.contains(selected) { proxy.scrollTo(rows[selected].id) } }
        }
    }

    private func row(_ r: AppModel.Row, _ i: Int, _ selected: Int) -> some View {
        RowView(model: model, row: r, selected: i == selected)
            .onTapGesture { model.clickRow(i) }
            .contextMenu {
                if let t = r.thread {
                    Button("Open") { model.open(t.id) }
                    Divider()
                    ForEach(model.actions(for: t)) { a in Button(a.title, role: a == .delete ? .destructive : nil) { if [.changes, .folder].contains(a) { model.choose(a, on: t) } else { model.act(a, on: t) } } }
                }
            }
    }

    private func heading(_ r: AppModel.Row) -> String { model.newChatTitle == nil ? r.thread.map(Search.heading) ?? "" : "" }

    private func headingText(_ s: String, first: Bool) -> some View {
        Text(s).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.quiet)
            .padding(.horizontal, 12).padding(.top, first ? 4 : 12).padding(.bottom, 3)
    }

    private func note(_ s: String) -> some View {
        Text(s).font(.system(size: 12)).foregroundStyle(Theme.quiet).padding(.horizontal, 12).padding(.vertical, 5)
    }

    private var doneHeading: some View {
        HStack(spacing: 5) {
            Button { model.showsDone.toggle() } label: {
                HStack(spacing: 5) {
                    Text("Done").fontWeight(.semibold); Text("\(model.done.count)")
                    Image(systemName: model.showsDone ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .bold))
                }
                .contentShape(Rectangle())
            }
            .help(model.showsDone ? "Hide what's done" : "Show what's done")
            Spacer()
            Button { model.askToCleanUp() } label: { HStack(spacing: 5) { KeyText(key: "⇧⌘⌫"); Text("Clean up") }.contentShape(Rectangle()) }
                .help("Delete everything that's done")
        }
        .buttonStyle(.plain)
        .font(.system(size: 11)).foregroundStyle(Theme.quiet)
        .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 3)
    }
}

/// How it's doing, what it's called, and the one thing worth knowing about it.
private struct RowView: View {
    let model: AppModel
    let row: AppModel.Row
    let selected: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            sign.frame(width: 16)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title).font(.system(size: 13.5)).lineLimit(1)
                    Spacer(minLength: 0)
                    if let t = row.thread { AgeText(thread: t) } else if case .offer(.chat) = row { KeyText(key: "⌘⏎") } else if case .search = row { KeyText(key: "⌘F") } else if case .found(let f) = row, let d = f.date { Text(StatusView.short(Date().timeIntervalSince(d))).font(.system(size: 11.5)).foregroundStyle(Theme.quiet).fixedSize() }
                }
                if let d = detail { d.font(.system(size: 11.5)).foregroundStyle(Theme.quiet).lineLimit(1) }
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: detail == nil ? 36 : 46, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Theme.selected : .clear))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private var sign: some View {
        switch row {
        case .thread(let t):
            if t.isYours || t.state == .working {
                Image(systemName: t.icon).font(.system(size: 11, weight: .bold)).foregroundStyle(t.color).help(t.word)
            } else { quiet(t.kind == .chat ? "bubble.left" : t.kind == .ticket ? "tag" : "eye") }
        case .offer: Image(systemName: "plus").font(.system(size: 11, weight: .bold)).foregroundStyle(SwiftUI.Color(nsColor: Theme.accent))
        case .search: Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .bold)).foregroundStyle(SwiftUI.Color(nsColor: Theme.accent))
        case .said: quiet("text.bubble")
        case .found: quiet("doc.text")
        }
    }

    private func quiet(_ icon: String) -> some View { Image(systemName: icon).font(.system(size: 11)).foregroundStyle(SwiftUI.Color.white.opacity(0.4)) }

    private var title: String {
        switch row {
        case .thread(let t), .said(let t, _): t.title
        case .found(let f): f.title
        case .search: "Search inside"
        case .offer(.chat): "New chat"
        case .offer(.ticket): "New ticket"
        case .offer(.review): "Review pull request"
        }
    }

    private var detail: Text? {
        switch row {
        case .search: return Text(model.searchPlaces.map(AppModel.name).joined(separator: ", "))
        case .said(_, let line): return Text(line)
        case .found(let f): let s = [f.folder, f.line].first { !$0.isEmpty }; return s.map { Text($0) }
        case .offer(.chat(let s)): return Text(s.isEmpty ? "With what you copied" : s)
        case .offer(.ticket(let n)): return Text(n?.name ?? "With what you copied")
        case .offer(.review(let l)): return Text(l.label)
        case .thread(let t):
            var parts: [Text] = []
            if t.kind == .review { parts.append(Text(t.review.map { $0.author.isEmpty ? "Review" : "Review · by \($0.author)" } ?? "Review")) }
            else if t.kind == .ticket, t.title != t.id { parts.append(Text(t.id)) }
            else { parts.append(Text(t.detail)) }
            if let n = news(t) { parts.append(n) }
            return parts.dropFirst().reduce(parts[0]) { Text("\($0) · \($1)") }
        }
    }

    private func news(_ t: Thread) -> Text? {
        let open = model.pullRequests(of: t).filter(\.isOpen), changes = model.changes(of: t)
        // The worst comes first: with one failing, that the rest passed doesn't help
        for c in [PullRequest.Checks.fail, .pending] {
            let n = open.filter { $0.checks == c }.count
            guard n > 0, let ci = open.first(where: { $0.checks == c })?.ci else { continue }
            let text = Text(open.count > 1 ? "\(ci.label) in \(n) of \(open.count)" : ci.label)
            return c == .fail ? text.foregroundStyle(ci.color) : text
        }
        if changes > 0 { return Text("\(changes) changed") }
        if let ci = open.first?.ci { return Text(ci.label) }
        return model.pullRequests(of: t).first.map { Text($0.word) }
    }
}

struct AgeText: View {
    let thread: Thread
    var body: some View {
        let at = thread.since ?? thread.at
        if at.timeIntervalSince1970 > 0 {
            TimelineView(.periodic(from: .now, by: 30)) { now in
                Text(StatusView.short(now.date.timeIntervalSince(at))).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Theme.quiet).fixedSize()
            }
            .help(at.formatted(date: .abbreviated, time: .shortened))
        }
    }
}

/// Its Claude. Stopping on a row starts it, going past doesn't, and it shows once it has drawn itself.
private struct ClaudeView: View {
    let model: AppModel
    let thread: Thread
    @State private var app: URL?

    var body: some View {
        let session = model.sessions[thread.id]
        let starts = model.startsByLooking(thread) || model.opening == thread.id
        ZStack {
            if let session {
                TerminalHost(terminal: session.terminal, takesKeys: { model.screen != .list && !(model.shell != nil && model.shellTakesKeys) }, resized: { model.lastSize = $0 })
                    .opacity(session.drawn ? 1 : 0)
            } else if thread.pid != nil {
                ElsewhereView(model: model, thread: thread, app: app, back: false)
            } else if !starts, !model.changing.contains(thread.id) { Hint(key: "⏎", what: thread.session == nil ? "Start" : "Continue").font(.system(size: 13)) }
            if session.map({ !$0.drawn }) ?? (thread.pid == nil && starts) { StartingView().transition(.opacity) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.18), value: session?.drawn)
        .task(id: "\(thread.pid ?? 0)|\(model.visible)|\(model.query)|\(model.opening ?? "")|\(session == nil)|\(model.changing.contains(thread.id))") {
            guard session == nil else { return }
            app = thread.pid.flatMap(Running.app)
            // Longer while you type: it may be a message rather than a search
            try? await Task.sleep(for: .milliseconds(model.query.isEmpty ? 250 : 1200))
            if !Task.isCancelled { model.wake(thread.id) }
        }
    }
}

/// Only for a wait long enough to notice.
private struct StartingView: View {
    @State private var shown = false
    var body: some View {
        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Starting Claude").font(.system(size: 12.5)).foregroundStyle(Theme.quiet) }
            .opacity(shown ? 1 : 0)
            .task { try? await Task.sleep(for: .milliseconds(450)); withAnimation(.easeIn(duration: 0.2)) { shown = true } }
    }
}

/// What starting something does, before you do.
private struct OfferView: View {
    let model: AppModel
    let offer: AppModel.Offer

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch offer {
            case .chat(let s):
                Text("New chat").font(.system(size: 15, weight: .semibold))
                if !s.isEmpty { Text(s) }
                Text("Starts in \(place). You can move it to a branch later.").foregroundStyle(Theme.quiet)
            case .ticket(let n):
                Text("New ticket\(n.map { ": \($0.name)" } ?? "")").font(.system(size: 15, weight: .semibold))
                Text("Gets a branch and a worktree in each repo you pick, or lets Claude find out which it needs.").foregroundStyle(Theme.quiet)
            case .review(let l):
                Text("Review \(l.label)").font(.system(size: 15, weight: .semibold))
                Text("Claude checks it out in a worktree of its own and tells you what it found.").foregroundStyle(Theme.quiet)
            }
        }
        .font(.system(size: 13)).lineSpacing(3)
        .frame(maxWidth: 560, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(20)
    }

    private var place: String { ((model.start ?? "") as NSString).lastPathComponent }
}

/// What searching looks in, before you do.
private struct SearchView: View {
    let places: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Search inside").font(.system(size: 15, weight: .semibold))
            Text("Looks for these words in what was said in your conversations\(others.isEmpty ? "" : ", and in \(others.formatted(.list(type: .and)))").").foregroundStyle(Theme.quiet)
        }
        .font(.system(size: 13)).lineSpacing(3)
        .frame(maxWidth: 560, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(20)
    }

    private var others: [String] { places.dropFirst().map(AppModel.name) }
}
