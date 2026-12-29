import AppKit
import HangarCore
import SwiftTerm
import SwiftUI

enum Theme {
    static let background = NSColor(srgbRed: 0.086, green: 0.094, blue: 0.110, alpha: 1)
    static let text = NSColor(srgbRed: 0.90, green: 0.91, blue: 0.93, alpha: 1)
    static let accent = NSColor(srgbRed: 0.36, green: 0.62, blue: 1, alpha: 1)

    static let ink = SwiftUI.Color(nsColor: text)
    static let quiet = SwiftUI.Color.white.opacity(0.58)
    static let rule = SwiftUI.Color.white.opacity(0.09)
    static let label = SwiftUI.Color(.sRGB, red: 0.45, green: 0.84, blue: 0.88)
    static let raised = SwiftUI.Color(.sRGB, red: 0.13, green: 0.14, blue: 0.16)
    static let selected = SwiftUI.Color.white.opacity(0.10)
}

extension AgentState {
    var color: SwiftUI.Color {
        switch self {
        case .needsInput: .orange
        case .working: SwiftUI.Color(nsColor: Theme.accent)
        case .idle: SwiftUI.Color.white.opacity(0.45)
        case .stopped: SwiftUI.Color.white.opacity(0.25)
        }
    }
    var label: String {
        switch self { case .needsInput: "Approval"; case .working: "Working"; case .idle: "Idle"; case .stopped: "" }
    }
}

extension AppModel.Row {
    var heading: String { switch self { case .said: "In conversations"; case .found(let f): f.source.prefix(1).uppercased() + f.source.dropFirst(); default: "" } }
}

extension Thread {
    var color: SwiftUI.Color { ready ? .green : state.color }
    var word: String { ready ? "Ready" : asks ? "Asks" : state.label }
    var icon: String {
        if ready { return "checkmark" }
        switch state { case .needsInput: return asks ? "questionmark" : "hand.raised.fill"; case .working: return "ellipsis"; default: return "circle.fill" }
    }
    /// Whether it's your turn.
    var isYours: Bool { ready || state == .needsInput }
    var hasRepoLines: Bool { worktrees.count > 1 }
    /// How much taller those make it.
    var repoLinesHeight: CGFloat { hasRepoLines ? CGFloat(worktrees.count) * 20 : 0 }
}

/// What its Claude is doing and for how long, in a column of its own. Only what's yours to do stands out.
struct StatusView: View {
    let thread: Thread

    var body: some View {
        HStack(spacing: 8) {
            if thread.state != .stopped {
                HStack(spacing: 5) {
                    Image(systemName: thread.icon).font(.system(size: thread.icon == "circle.fill" ? 5 : 9.5, weight: .bold)).frame(width: 12)
                    Text(thread.word).font(.system(size: 11.5, weight: thread.isYours ? .semibold : .regular))
                }
                .foregroundStyle(thread.isYours || thread.state == .working ? thread.color : Theme.quiet)
                .padding(.leading, 6).padding(.trailing, 8)
                .frame(height: 20)
                .background(RoundedRectangle(cornerRadius: 5).fill(thread.isYours ? thread.color.opacity(0.16) : .clear))
                .fixedSize()
            }
            Spacer(minLength: 0)
            let at = thread.since ?? thread.at
            if at.timeIntervalSince1970 > 0 {
                TimelineView(.periodic(from: .now, by: 30)) { now in
                    Text(Self.short(now.date.timeIntervalSince(at))).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Theme.quiet)
                }
                .help(at.formatted(date: .abbreviated, time: .shortened))
            }
        }
        .frame(width: 124)
    }

    static func short(_ seconds: TimeInterval) -> String {
        let m = Int(seconds) / 60
        return m < 1 ? "now" : m < 60 ? "\(m)m" : m < 1440 ? "\(m / 60)h" : m < 10080 ? "\(m / 1440)d" : "\(m / 10080)w"
    }
}

struct RootView: View {
    let model: AppModel
    let pin: () -> Void

    var body: some View {
        Group {
            switch model.screen {
            case .list: if model.needsStart { SetupView(model: model) } else { ListView(model: model) }
            case .conversation(let id):
                if let s = model.sessions[id] { ConversationView(model: model, session: s, pin: pin) }
            case .label(let id): if let t = model.thread(id) { LabelView(model: model, thread: t) }
            case .name(let id): if let t = model.thread(id) { NameView(model: model, thread: t) }
            case .newTicket(let chat): NewTicketView(model: model, chat: chat.flatMap(model.thread))
            case .elsewhere(let t, let app): ElsewhereView(model: model, thread: t, app: app)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SwiftUI.Color(nsColor: Theme.background))
        .foregroundStyle(Theme.ink)
        .overlay(alignment: .bottom) {
            if let p = model.problem {
                Text(p).font(.system(size: 12)).foregroundStyle(.orange).lineLimit(2)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.raised))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.rule))
                    .padding(.bottom, 44)
            } else if let b = model.busy {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(b).font(.system(size: 12)) }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.raised))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.rule))
                    .padding(.bottom, 44)
            }
        }
        .overlay {
            if let c = model.confirming {
                ZStack {
                    SwiftUI.Color.black.opacity(0.5).onTapGesture { model.confirming = nil }
                    ConfirmView(model: model, confirming: c)
                }
            }
        }
        .ignoresSafeArea()
    }
}

/// What a chat or ticket is about: its repo and branch, tickets, pull requests with their CI, and changes.
/// Each opens what it names.
/// Lines tags up with where the title's letters look centred, between its capitals and its small letters.
private extension VerticalAlignment {
    enum Letters: AlignmentID { static func defaultValue(in d: ViewDimensions) -> CGFloat { d[VerticalAlignment.center] } }
    static let letters = VerticalAlignment(Letters.self)
}

private extension View {
    func letters(_ size: CGFloat) -> some View {
        let font = NSFont.systemFont(ofSize: size)
        return alignmentGuide(.letters) { $0[.firstTextBaseline] - (font.capHeight + font.xHeight) / 4 }
    }
}

struct FactsView: View {
    let model: AppModel
    let thread: Thread
    /// Whether the shortcuts are about this one now.
    let keys: Bool

    /// Tags go right after the title, everywhere. With several repos, each gets a line of its own under the rest.
    enum Part { case tags, summary, repos }
    var part = Part.summary

    var body: some View {
        Group { switch part { case .tags: tags; case .summary: summary; case .repos: repos } }
            .font(.system(size: 11.5))
            .foregroundStyle(Theme.quiet)
            .lineLimit(1)
    }

    private var tags: some View {
        HStack(spacing: 12) {
            if thread.kind == .review {
                Text("Review").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.label)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Theme.label.opacity(0.16)))
                    .fixedSize()
            }
            // Without an issue to open, the ID still has to be somewhere
            if thread.kind == .ticket, thread.title != thread.id, !model.issues(of: thread).contains(where: { [thread.id, "#\(thread.id)"].contains($0.label) }) {
                Label(thread.id, systemImage: "tag").labelStyle(Tight()).fixedSize()
            }
            ForEach(model.issues(of: thread)) { i in link(.issue(i)) { Label(i.label, systemImage: "tag").labelStyle(Tight()) } }
            if let l = thread.label {
                link(.label) { Label(l, systemImage: "bookmark.fill").labelStyle(Tight()).foregroundStyle(Theme.label) }
            }
        }
    }

    private var summary: some View {
        let changes = model.changes(of: thread)
        let onLines = thread.hasRepoLines ? Set(thread.worktrees.compactMap { model.pullRequests[$0.dir]?.url }) : []
        return HStack(spacing: 12) {
            if !thread.hasRepoLines {
                Label(place, systemImage: thread.worktrees.isEmpty && thread.checkout == nil ? "folder" : "arrow.triangle.branch")
                    .labelStyle(Tight()).layoutPriority(-1)
            }
            ForEach(model.pullRequests(of: thread).filter { !onLines.contains($0.url) }) { pullRequest($0) }
            if changes > 0, !thread.hasRepoLines { changed(changes) }
        }
    }

    private var repos: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            ForEach(thread.worktrees, id: \.dir) { w in
                GridRow {
                    Text(w.repo).foregroundStyle(Theme.ink.opacity(0.85))
                    Label(w.branch, systemImage: "arrow.triangle.branch").labelStyle(Tight()).truncationMode(.middle)
                    HStack(spacing: 12) {
                        if let p = model.pullRequests[w.dir] { pullRequest(p) }
                        if let n = model.changed[w.dir], n > 0 { changed(n) }
                    }
                    .fixedSize()
                }
            }
        }
    }

    private func pullRequest(_ p: PullRequest) -> some View {
        link(.pullRequest(p)) {
            HStack(spacing: 5) {
                Label(String("#\(p.number)"), systemImage: "arrow.triangle.pull").labelStyle(Tight())
                if let ci = p.ci { Image(systemName: ci.icon).foregroundStyle(ci.color); Text(ci.label).foregroundStyle(ci.color) } else { Text(p.word) }
            }
        }
    }

    private func changed(_ n: Int) -> some View {
        link(.changes) { Label("\(n) changed", systemImage: "plus.forwardslash.minus").labelStyle(Tight()) }
    }

    private var place: String {
        if let r = thread.review { return r.author.isEmpty ? r.repo : "\(r.repo) · by \(r.author)" }
        let branches = Set(thread.worktrees.map(\.branch))
        return branches.count == 1 ? "\(thread.detail) · \(branches.first!)" : thread.detail
    }

    private func link(_ a: Action, @ViewBuilder label: () -> some View) -> some View {
        Button { model.act(a, on: thread) } label: {
            HStack(spacing: 5) {
                label()
                // The rest have theirs under their button
                if keys, !a.hasButton, let k = model.shortcut(a, on: thread) { KeyText(key: k) }
            }
            .contentShape(Rectangle())
        }
            .buttonStyle(.plain).fixedSize().help(a.title)
    }
}

private struct Tight: LabelStyle {
    func makeBody(configuration c: Configuration) -> some View { HStack(spacing: 4) { c.icon.font(.system(size: 10)); c.title } }
}

extension PullRequest {
    /// CI matters until it's merged or closed.
    var ci: (icon: String, color: SwiftUI.Color, label: String)? {
        guard isOpen else { return nil }
        return switch checks {
        case .fail: ("xmark.circle.fill", .red, "CI failing")
        case .pending: ("clock.fill", .yellow, "CI running")
        case .pass: ("checkmark.circle.fill", .green, review == "APPROVED" ? "Approved" : review == "CHANGES_REQUESTED" ? "Changes requested" : "CI passed")
        case .none: nil
        }
    }
    var word: String {
        switch state { case .open: "open"; case .draft: "draft"; case .merged: "merged"; case .closed: "closed" }
    }
}

struct KeyText: View {
    let key: String
    var body: some View {
        Text(key).font(.system(size: 10, weight: .medium)).foregroundStyle(SwiftUI.Color.white.opacity(0.62)).fixedSize()
    }
}

/// What you can do with a chat or ticket that its facts don't already open.
struct ActionButtons: View {
    let model: AppModel
    let thread: Thread
    let prominent: Bool
    /// Keeps each button in its column when there are no changes to open.
    var inList = false

    var body: some View {
        HStack(spacing: 2) {
            if !inList { IconButton(icon: "terminal", key: "⌘S", help: "Terminal", prominent: prominent, danger: false) { model.toggleShell() } }
            ForEach(model.actions(for: thread).filter(\.hasButton)) { a in
                IconButton(icon: a == .label && thread.label != nil ? "bookmark.fill" : a.icon, key: "⌘\(a.key)", help: a.title,
                           prominent: prominent, danger: a == .delete) { model.act(a, on: thread) }
                if inList, a == .ticket, thread.places.isEmpty { SwiftUI.Color.clear.frame(width: 34, height: 1) }
            }
        }
    }

    private struct IconButton: View {
        let icon: String, key: String, help: String, prominent: Bool, danger: Bool
        let action: () -> Void
        @State private var over = false

        var body: some View {
            Button(action: action) {
                VStack(spacing: 3) {
                    Image(systemName: icon)
                        .font(.system(size: 13))
                        .foregroundStyle(over ? (danger ? SwiftUI.Color.red : Theme.ink) : SwiftUI.Color.white.opacity(prominent ? 0.75 : 0.32))
                        .frame(height: 16)
                    KeyText(key: key).opacity(prominent ? 1 : 0.45)
                }
                .frame(width: 34, height: 38)
                    .background(RoundedRectangle(cornerRadius: 6).fill(over ? Theme.selected : .clear))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { over = $0 }
            .help(help)
            .accessibilityLabel(help)
        }
    }
}

struct ConfirmView: View {
    @Bindable var model: AppModel
    let confirming: AppModel.Confirming

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.system(size: 15, weight: .medium)).lineLimit(2)
                Text(message).font(.system(size: 12.5)).foregroundStyle(Theme.quiet).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
            Rectangle().fill(Theme.rule).frame(height: 1)
            HStack(spacing: 8) {
                if confirming.canDelete {
                    choice("Cancel", selected: !model.deleteSelected, color: .white.opacity(0.22)) { model.confirming = nil }
                    choice("Delete", selected: model.deleteSelected, color: SwiftUI.Color(.sRGB, red: 0.78, green: 0.22, blue: 0.2)) { model.confirmDelete() }
                } else {
                    choice("OK", selected: true, color: .white.opacity(0.22)) { model.confirming = nil }
                }
            }
            .padding(12)
        }
        .frame(width: 440)
        .background(SwiftUI.Color(nsColor: Theme.background))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(SwiftUI.Color.white.opacity(0.16)))
        .shadow(color: .black.opacity(0.5), radius: 24, y: 10)
    }

    /// The selected one is filled and carries the ⏎ that presses it.
    private func choice(_ title: String, selected: Bool, color: SwiftUI.Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title).fontWeight(selected ? .semibold : .regular)
                if selected { Text("⏎").opacity(0.8) } else if title == "Cancel" { Text("esc").foregroundStyle(Theme.quiet) }
            }
            .font(.system(size: 13))
            .foregroundStyle(selected ? SwiftUI.Color.white : Theme.quiet)
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? color : .clear))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? .clear : Theme.rule))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var title: String {
        switch confirming {
        case .one(let r): r.blocked == nil ? "Delete “\(r.thread.title)”?" : "“\(r.thread.title)” can't be deleted yet"
        case .all(let c): c.removals.isEmpty ? "Nothing can be cleaned up yet" : c.removals.count == 1 ? "Clean up 1 that's done?" : "Clean up \(c.removals.count) that are done?"
        }
    }

    private var message: String {
        switch confirming { case .one(let r): message(r); case .all(let c): message(c) }
    }

    private func message(_ c: Cleanup) -> String {
        func list(_ all: [String]) -> String { all.prefix(8).map { "• \($0)" }.joined(separator: "\n") + (all.count > 8 ? "\nand \(all.count - 8) more" : "") }
        var parts: [String] = []
        if !c.removals.isEmpty {
            parts.append(list(c.removals.map(\.thread.title)))
            parts.append("This deletes their worktrees and local branches, and files git ignores, like .env. Conversations stay in Claude Code's history.")
        }
        if !c.kept.isEmpty { parts.append((c.removals.isEmpty ? "" : "Kept:\n") + list(c.kept.map { "\($0.title): \($0.why)" })) }
        return parts.joined(separator: "\n\n")
    }

    private func message(_ removal: Removal) -> String {
        let t = removal.thread
        if let why = removal.blocked { return why + " Commit and push, or discard it, first." }
        if let r = t.review {
            let lost = removal.losing
            let list = lost.prefix(6).map { "• \($0)" }.joined(separator: "\n") + (lost.count > 6 ? "\nand \(lost.count - 6) more" : "")
            return (model.busyShells.contains { $0.id == t.id } ? "The command in its terminal stops. " : "") + "This deletes its worktree and the local branch \(r.branch). The pull request itself isn't touched."
                + (lost.isEmpty ? "" : "\n\nLost with the worktree:\n\(list)")
        }
        let running = (model.sessions[t.id]?.running == true ? "Its Claude stops. " : "") + (model.busyShells.contains { $0.id == t.id } ? "So does the command in its terminal. " : "")
        let kept = "The conversation stays in Claude Code's history (claude --resume)."
        guard !t.worktrees.isEmpty else { return "\(running)It goes from Hangar. \(kept)" }
        let list = t.worktrees.map { "• \($0.repo): \($0.branch)" }.joined(separator: "\n")
        return "\(running)This deletes these worktrees and their local branches:\n\(list)\n\nTheir commits are all pushed or on another branch. Files git ignores, like .env, go too. \(kept)"
    }
}

/// The search field, on top of both the list and the labels.
struct SearchField: View {
    let icon: String
    let prompt: String
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 18)).foregroundStyle(Theme.quiet).frame(width: 20)
            TextField(prompt, text: $text).textFieldStyle(.plain).font(.system(size: 20)).focused($focused)
        }
        .padding(.horizontal, 20)
        .frame(height: 60)
        .onAppear { focused = true }
    }
}

/// What you sent from another app.
struct SentView: View {
    let sent: Sent
    var note: String?
    let drop: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if let p = sent.picture {
                    Image(nsImage: p).resizable().aspectRatio(contentMode: .fill).frame(width: 52, height: 36).clipShape(RoundedRectangle(cornerRadius: 4))
                } else {
                    Image(systemName: { if case .text = sent.what { "text.quote" } else { "doc" } }()).font(.system(size: 14)).foregroundStyle(Theme.label).frame(width: 20)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(sent.title).font(.system(size: 12, design: .monospaced)).lineLimit(1)
                    Text(note.map { "\(sent.summary). \($0)" } ?? [sent.summary, sent.age()].compactMap { $0 }.joined(separator: ", ")).font(.system(size: 11.5)).foregroundStyle(Theme.quiet).lineLimit(1)
                }
                Spacer(minLength: 8)
                Button(action: drop) { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.quiet).frame(width: 24, height: 24).contentShape(Rectangle()) }
                    .buttonStyle(.plain).help("Remove").accessibilityLabel("Remove")
            }
            .padding(.horizontal, 20)
            .frame(height: 54)
            .background(Theme.label.opacity(0.07))
            Rectangle().fill(Theme.rule).frame(height: 1)
        }
    }
}

struct Hint: View {
    let key: String
    let what: String
    var body: some View { HStack(spacing: 5) { Text(key).fontWeight(.medium); Text(what).foregroundStyle(Theme.quiet) }.fixedSize() }
}

/// How many need you, and the way to the next.
struct NextButton: View {
    let model: AppModel
    var body: some View {
        let all = model.needingYou
        if let first = all.first {
            Button { model.jump() } label: {
                HStack(spacing: 5) { Text("⌘J").fontWeight(.medium); Text("Next").foregroundStyle(Theme.quiet); Text("\(all.count)").fontWeight(.semibold).foregroundStyle(first.color) }
                    .font(.system(size: 12)).fixedSize().contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Go to the next one that needs you")
        }
    }
}

struct LabelView: View {
    @Bindable var model: AppModel
    let thread: Thread

    var body: some View {
        VStack(spacing: 0) {
            SearchField(icon: "bookmark", prompt: "Label “\(thread.title)”", text: $model.query)
            Rectangle().fill(Theme.rule).frame(height: 1)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(Array(model.labelChoices.enumerated()), id: \.element.id) { i, c in
                        HStack(spacing: 12) {
                            Image(systemName: c == .remove ? "bookmark.slash" : c == .create(c.title.replacingOccurrences(of: "New label: ", with: "")) ? "plus" : "bookmark.fill")
                                .font(.system(size: 13)).foregroundStyle(c == .remove ? Theme.quiet : Theme.label).frame(width: 18)
                            Text(c.title).font(.system(size: 14))
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 40)
                        .background(RoundedRectangle(cornerRadius: 8).fill(i == model.highlighted ? Theme.selected : .clear))
                        .contentShape(Rectangle())
                        .onTapGesture { model.pickLabel(i) }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isButton)
                    }
                }
                .padding(8)
            }
            Rectangle().fill(Theme.rule).frame(height: 1)
            HStack(spacing: 16) {
                Hint(key: "⏎", what: "Choose"); Hint(key: "esc", what: "Back")
                Spacer()
                Text("Labelled ones move to the bottom until their Claude needs you.").foregroundStyle(Theme.quiet)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 20)
            .frame(height: 34)
        }
    }
}

struct NameView: View {
    @Bindable var model: AppModel
    let thread: Thread

    var body: some View {
        VStack(spacing: 0) {
            SearchField(icon: "pencil", prompt: "Name", text: $model.query)
            Rectangle().fill(Theme.rule).frame(height: 1)
            VStack(alignment: .leading, spacing: 8) {
                let typed = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
                Text(typed.isEmpty ? "Named automatically" : typed)
                    .font(.system(size: 14)).lineLimit(1)
                Text(thread.kind == .ticket ? "\(thread.id) stays in its tag. Leave the name empty to have it named for you." : "Leave it empty to have it named for you.")
                    .font(.system(size: 12)).foregroundStyle(Theme.quiet)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            Spacer()
            Rectangle().fill(Theme.rule).frame(height: 1)
            HStack(spacing: 16) { Hint(key: "⏎", what: "Save"); Hint(key: "esc", what: "Back"); Spacer() }
                .font(.system(size: 12))
                .padding(.horizontal, 20)
                .frame(height: 34)
        }
    }
}

struct NewTicketView: View {
    @Bindable var model: AppModel
    /// The chat it's made from.
    let chat: Thread?

    var body: some View {
        let has = model.ticketHas
        let undecided = has.isEmpty && model.picked.isEmpty
        VStack(spacing: 0) {
            SearchField(icon: chat == nil ? "tag" : "arrow.triangle.branch", prompt: chat == nil ? "Ticket ID, link, branch or a few words" : "Name the branch: a ticket ID, link or a few words", text: $model.query)
            Rectangle().fill(Theme.rule).frame(height: 1)
            if chat == nil, let s = model.sent { SentView(sent: s) { model.dropSent() } }
            VStack(alignment: .leading, spacing: 5) {
                if let t = model.ticket {
                    HStack(spacing: 14) {
                        Label(t.name, systemImage: "tag").labelStyle(Tight()).foregroundStyle(Theme.ink)
                        Label(undecided && !t.isBranch ? "Named when work starts" : t.branch, systemImage: "arrow.triangle.branch").labelStyle(Tight())
                    }
                } else {
                    Text("For example ABC-123 fix login, or a Linear or GitHub issue link")
                }
                if let chat { Text("“\(chat.title)” moves here, with its conversation. Its Claude restarts.") }
            }
            .font(.system(size: 12)).foregroundStyle(Theme.quiet).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20).padding(.vertical, 12)
            Rectangle().fill(Theme.rule).frame(height: 1)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Repos, if you already know them").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.quiet)
                            .padding(.horizontal, 12).padding(.vertical, 2)
                        ForEach(Array(model.repos.enumerated()), id: \.element.dir) { i, r in
                            let on = has.contains(r.dir) || model.picked.contains(r.dir)
                            HStack(spacing: 12) {
                                Image(systemName: on ? "checkmark.square.fill" : "square").font(.system(size: 14))
                                    .foregroundStyle(on ? Theme.label : Theme.quiet).frame(width: 18)
                                Text(r.name).font(.system(size: 14))
                                if has.contains(r.dir) { Text("already in it").font(.system(size: 12)).foregroundStyle(Theme.quiet) }
                                Spacer()
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 34)
                            .background(RoundedRectangle(cornerRadius: 8).fill(i == model.highlighted ? Theme.selected : .clear))
                            .contentShape(Rectangle())
                            .onTapGesture { model.pick(i) }
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
                        }
                    }
                    .padding(8)
                }
                .onChange(of: model.highlighted) { if model.repos.indices.contains(model.highlighted) { proxy.scrollTo(model.repos[model.highlighted].dir) } }
            }
            Rectangle().fill(Theme.rule).frame(height: 1)
            HStack(spacing: 16) {
                Hint(key: "⏎", what: chat == nil ? "Create" : "Move"); Hint(key: "⇥", what: "Pick repo"); Hint(key: "↑↓", what: "Select"); Hint(key: "esc", what: "Back")
                Spacer()
                Text(undecided ? "Claude finds out which repos it needs, and adds them when you start." : "Makes a git worktree in each.").foregroundStyle(Theme.quiet)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 20)
            .frame(height: 34)
        }
    }
}

/// The first thing Hangar shows, until it knows where to start.
struct SetupView: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72)
                Text("Where should Hangar start?").font(.system(size: 20, weight: .semibold))
                Text("Pick the folder your repos are in, or a single repo. New chats start there, and its git worktrees show up as tickets.")
                    .font(.system(size: 13)).foregroundStyle(Theme.quiet).lineSpacing(3)
                    .multilineTextAlignment(.center).frame(width: 400)
                Button { model.chooseStart() } label: {
                    HStack(spacing: 8) { Text("Choose Folder").fontWeight(.semibold); Text("⏎").opacity(0.8) }
                        .font(.system(size: 13)).foregroundStyle(.white)
                        .padding(.horizontal, 20).frame(height: 34)
                        .background(RoundedRectangle(cornerRadius: 8).fill(SwiftUI.Color.white.opacity(0.22)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Rectangle().fill(Theme.rule).frame(height: 1)
            HStack(spacing: 16) {
                Hint(key: "esc", what: "Hide")
                Spacer()
                Text("You can change it later in Settings.").foregroundStyle(Theme.quiet)
                Hint(key: "⌘,", what: "Settings")
            }
            .font(.system(size: 12))
            .padding(.horizontal, 20)
            .frame(height: 34)
        }
    }
}

struct ListView: View {
    @Bindable var model: AppModel

    var body: some View {
        let rows = model.rows
        VStack(spacing: 0) {
            SearchField(icon: "magnifyingglass", prompt: model.sent == nil ? "Search chats and tickets, start a new one, or paste a pull request" : "Say what to do with it, or pick where it goes", text: $model.query)
            Rectangle().fill(Theme.rule).frame(height: 1)
            if let s = model.sent { SentView(sent: s) { model.dropSent() } }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
                            switch r {
                            case .offer(let o): row(i, icon: o.icon, title: o.title, thread: nil)
                            case .said(let t, let line):
                                if i == 0 || rows[i - 1].heading != r.heading { heading(r.heading) }
                                row(i, icon: "text.bubble", title: t.title, thread: nil, note: line)
                            case .found(let f):
                                if i == 0 || rows[i - 1].heading != r.heading { heading(r.heading) }
                                row(i, icon: "doc.text", title: f.title, thread: nil, folder: f.folder, note: f.line)
                            case .thread: EmptyView()
                            }
                            if let t = r.thread {
                            if model.newChatTitle == nil, i == 0 || rows[i - 1].thread.map(Search.heading) != Search.heading(t) {
                                HStack {
                                    Text(Search.heading(t)).font(.system(size: 11, weight: .semibold))
                                    Spacer()
                                    if Search.group(t) == .done {
                                        Button { model.askToCleanUp() } label: {
                                            HStack(spacing: 5) { Text("Clean up").font(.system(size: 11)); KeyText(key: "⇧⌘⌫") }.contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .help("Delete everything that's done")
                                    }
                                }
                                    .foregroundStyle(Theme.quiet)
                                    .padding(.horizontal, 12)
                                    .padding(.top, i == 0 ? 2 : 10)
                                    .padding(.bottom, 2)
                            }
                            row(i, icon: t.kind == .chat ? "bubble.left" : t.kind == .ticket ? "tag" : "eye", title: t.title, thread: t)
                            }
                        }
                        ForEach(model.troubles.sorted { $0.key < $1.key }, id: \.key) { _, why in
                            Text(why).font(.system(size: 11.5)).foregroundStyle(Theme.quiet).padding(.horizontal, 12).padding(.top, 10)
                        }
                        if rows.isEmpty, model.loaded {
                            Text("No chats yet. Type a message to start one.").foregroundStyle(Theme.quiet).padding(12)
                        }
                    }
                    .padding(8)
                }
                .onChange(of: model.highlighted) {
                    let ids = model.rows.map(\.id)
                    if ids.indices.contains(model.highlighted) { proxy.scrollTo(ids[model.highlighted]) }
                }
            }
            Rectangle().fill(Theme.rule).frame(height: 1)
            HStack(spacing: 16) {
                if model.rows.indices.contains(model.highlighted), case .found(let f) = model.rows[model.highlighted] {
                    if f.url != nil { Hint(key: "⏎", what: "Open"); Hint(key: "⇥", what: "Attach") } else { Hint(key: "⏎", what: "Attach") }
                } else { Hint(key: "⏎", what: "Open") }
                Hint(key: "↑↓", what: "Move"); Hint(key: "esc", what: !model.query.isEmpty ? "Clear" : model.sent != nil ? "Remove" : "Hide")
                Spacer()
                Hint(key: model.newChatTitle == nil ? "⌘N" : "⌘⏎", what: "New chat"); Hint(key: "⇧⌘N", what: "New ticket"); Hint(key: "⌘P", what: model.pinned ? "Unpin" : "Pin")
                Hint(key: "⌘,", what: "Settings")
            }
            .font(.system(size: 12))
            .padding(.horizontal, 20)
            .frame(height: 34)
        }
    }

    private func heading(_ s: String) -> some View {
        Text(s).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.quiet).padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 2)
    }

    private func row(_ i: Int, icon: String, title: String, thread: Thread?, folder: String = "", note: String? = nil) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 13)).foregroundStyle(Theme.quiet).frame(width: 18)
            VStack(alignment: .leading, spacing: 4) {
                let keys = i == model.highlighted
                HStack(alignment: .letters, spacing: 14) {
                    Text(title).font(.system(size: 14)).lineLimit(1).letters(14).layoutPriority(folder.isEmpty ? 0 : 1)
                    if !folder.isEmpty { Text(folder).font(.system(size: 12)).foregroundStyle(Theme.quiet).lineLimit(1).truncationMode(.head).letters(12) }
                    if let thread {
                        FactsView(model: model, thread: thread, keys: keys, part: .tags)
                        if thread.hasRepoLines { FactsView(model: model, thread: thread, keys: keys) }
                    }
                }
                if let note, !note.isEmpty { Text(note).font(.system(size: 12)).foregroundStyle(Theme.quiet).lineLimit(1) }
                if let thread {
                    if thread.hasRepoLines { FactsView(model: model, thread: thread, keys: keys, part: .repos).padding(.top, 2) }
                    else { FactsView(model: model, thread: thread, keys: keys) }
                }
            }
            Spacer(minLength: 8)
            if let thread { StatusView(thread: thread) }
            if let thread {
                // Lined up on the right, whether or not there's a repo with changes to open
                ActionButtons(model: model, thread: thread, prominent: i == model.highlighted, inList: true)
                    .frame(width: 214, alignment: .trailing)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: thread.map { $0.hasRepoLines ? 38 + $0.repoLinesHeight : 54 } ?? (note?.isEmpty == false ? 54 : 40))
        .background(RoundedRectangle(cornerRadius: 8).fill(i == model.highlighted ? Theme.selected : .clear))
        .contentShape(Rectangle())
        .onTapGesture { model.openRow(i) }
        .contextMenu {
            if let t = thread {
                Button("Open") { model.open(t.id) }
                Divider()
                ForEach(model.actions(for: t)) { a in Button(a.title, role: a == .delete ? .destructive : nil) { model.act(a, on: t) } }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(i == model.highlighted ? [.isButton, .isSelected] : .isButton)
    }
}

struct ConversationView: View {
    static let headerHeight: CGFloat = 50
    let model: AppModel
    let session: Session
    let pin: () -> Void

    var body: some View {
        let t = model.thread(session.id)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { model.toggleSearch() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold))
                        Text("⌘K").font(.system(size: 12, weight: .medium))
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(RoundedRectangle(cornerRadius: 6).fill(SwiftUI.Color.white.opacity(0.08)))
                    .contentShape(Rectangle())
                }
                .fixedSize()
                .help("Back to the list. Claude keeps running.")
                .accessibilityLabel("Back to the list")
                .padding(.trailing, 4)
                Circle().fill((session.running ? t?.state ?? .idle : .stopped).color).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .letters, spacing: 14) {
                        Text(t?.title ?? "New chat").font(.system(size: 13, weight: .semibold)).lineLimit(1).letters(13)
                        if let t {
                            FactsView(model: model, thread: t, keys: true, part: .tags)
                            if t.hasRepoLines { FactsView(model: model, thread: t, keys: true) }
                        }
                    }
                    if let t, !t.hasRepoLines { FactsView(model: model, thread: t, keys: true) }
                }
                Spacer()
                if let t { ActionButtons(model: model, thread: t, prominent: true) }
                NextButton(model: model)
                Button(action: pin) {
                    Image(systemName: model.pinned ? "pin.fill" : "pin")
                        .foregroundStyle(model.pinned ? SwiftUI.Color(nsColor: Theme.accent) : Theme.quiet)
                }
                .help(model.pinned ? "Unpin (⌘P)" : "Keep open when you click elsewhere (⌘P)")
                .accessibilityLabel(model.pinned ? "Unpin" : "Pin")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .frame(height: Self.headerHeight - 1)
            if let t, t.hasRepoLines {
                FactsView(model: model, thread: t, keys: true, part: .repos)
                    .buttonStyle(.plain)
                    .padding(.leading, 98).padding(.trailing, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: t.repoLinesHeight, alignment: .top)
            }
            Rectangle().fill(Theme.rule).frame(height: 1)
            if let s = model.held[session.id] {
                SentView(sent: s, note: t?.state == .needsInput ? "It goes in the prompt once you've answered." : "It goes in the prompt when Claude is ready.") { model.dropHeld(session.id) }
            }
            TerminalHost(terminal: session.terminal).frame(minHeight: 120)
            if !session.running {
                HStack {
                    Text("Claude stopped\(session.exitCode.map { " (code \($0))" } ?? "").")
                    Text("⏎ starts it again, ⌘K goes back.").foregroundStyle(Theme.quiet)
                    Spacer()
                }
                .font(.system(size: 12))
                .padding(.horizontal, 16)
                .frame(height: 34)
            }
            if let shell = model.shell, let t { ShellPane(model: model, thread: t, shell: shell).layoutPriority(1) }
        }
    }
}

/// A shell under the conversation. Its bar drags to make it higher or lower.
struct ShellPane: View {
    let model: AppModel
    let thread: Thread
    let shell: Session
    @AppStorage("shellHeight") private var height = 240.0
    @State private var from: Double?

    var body: some View {
        let folders = model.shellFolders(of: thread)
        VStack(spacing: 0) {
            Rectangle().fill(Theme.rule).frame(height: 1)
            HStack(spacing: 4) {
                Image(systemName: "terminal").font(.system(size: 11)).foregroundStyle(Theme.quiet).padding(.trailing, 4)
                ForEach(folders, id: \.dir) { f in
                    Button { model.showShell(f.dir, of: thread.id) } label: {
                        Text(f.name).font(.system(size: 12, weight: f.dir == shell.folder ? .semibold : .regular))
                            .foregroundStyle(f.dir == shell.folder ? Theme.ink : Theme.quiet)
                            .padding(.horizontal, 7).frame(height: 20)
                            .background(RoundedRectangle(cornerRadius: 5).fill(f.dir == shell.folder && folders.count > 1 ? Theme.selected : .clear))
                            .contentShape(Rectangle())
                    }
                    .help(f.dir)
                }
                Spacer()
                HStack(spacing: 16) {
                    if folders.count > 1 { Hint(key: "⇧⌘S", what: "Next repo") }
                    Button { model.focus(shell.terminal); model.toggleShell() } label: { Hint(key: "⌘S", what: "Hide").contentShape(Rectangle()) }
                }
                .font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .frame(height: 30)
            .background(SwiftUI.Color.white.opacity(0.04))
            .contentShape(Rectangle())
            .onHover { if $0 { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { d in
                    let start = from ?? height
                    from = start
                    height = min(max(start - d.translation.height, 90), 700)
                }
                .onEnded { _ in from = nil })
            TerminalHost(terminal: shell.terminal, takesKeys: { model.shellTakesKeys })
        }
        .frame(minHeight: 100, idealHeight: height, maxHeight: height)
    }
}

/// Shows a session's terminal, which outlives this view: Claude keeps running while you search.
struct TerminalHost: NSViewRepresentable {
    static let inset: CGFloat = 10
    let terminal: LocalProcessTerminalView
    /// Whether it gets the keyboard when it comes up.
    var takesKeys: () -> Bool = { true }

    final class Container: NSView {
        var takesKeys: () -> Bool = { true }
        var terminal: LocalProcessTerminalView? {
            didSet {
                guard terminal !== oldValue else { return }
                if oldValue?.superview === self { oldValue?.removeFromSuperview() }
                if let terminal { addSubview(terminal) }
                needsLayout = true
                focus()
            }
        }
        override func layout() {
            super.layout()
            // Never squeezed to nothing on the way: every size reaches Claude, which redraws for it
            guard bounds.width > 100, bounds.height > 60 else { return }
            let i = TerminalHost.inset
            let f = NSRect(x: i, y: i, width: bounds.width - 2 * i, height: bounds.height - i)
            if terminal?.frame != f { terminal?.frame = f }
        }
        override func viewDidMoveToWindow() { focus() }
        private func focus() {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.takesKeys(), let t = self.terminal, let w = t.window else { return }
                w.makeFirstResponder(t)
            }
        }
    }

    func makeNSView(context _: Context) -> Container { Container() }
    func updateNSView(_ v: Container, context _: Context) { v.takesKeys = takesKeys; v.terminal = terminal }
}

struct ElsewhereView: View {
    let model: AppModel
    let thread: Thread
    let app: URL?

    var body: some View {
        let name = app?.deletingPathExtension().lastPathComponent
        VStack(spacing: 14) {
            Text(thread.title).font(.system(size: 17, weight: .semibold)).multilineTextAlignment(.center)
            Text("Its Claude is already running in \(name ?? "another app"). Exit it there to open it here.")
                .foregroundStyle(Theme.quiet)
                .multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button("Back") { model.show(.list) }
                if let name { Button("Show in \(name)") { model.showElsewhere(thread, app: app) }.buttonStyle(.borderedProminent) }
            }
            .padding(.top, 6)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
