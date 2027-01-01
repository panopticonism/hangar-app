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

extension AppModel {
    /// Of a place a search looks in.
    static func name(of place: String) -> String { place.isEmpty ? "Conversations" : place.prefix(1).uppercased() + place.dropFirst() }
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
}

/// What its Claude is doing and for how long. Only what's yours to do stands out.
struct StatusView: View {
    let thread: Thread

    var body: some View {
        HStack(spacing: 8) {
            if thread.isYours || thread.state == .working {
                HStack(spacing: 5) {
                    Image(systemName: thread.icon).font(.system(size: 9.5, weight: .bold)).frame(width: 12)
                    Text(thread.word).font(.system(size: 11.5, weight: thread.isYours ? .semibold : .regular))
                }
                .foregroundStyle(thread.color)
                .padding(.leading, 6).padding(.trailing, 8)
                .frame(height: 20)
                .background(RoundedRectangle(cornerRadius: 5).fill(thread.isYours ? thread.color.opacity(0.16) : .clear))
                .fixedSize()
            }
            AgeText(thread: thread)
        }
    }

    static func short(_ seconds: TimeInterval) -> String {
        let m = Int(seconds) / 60
        return m < 1 ? "now" : m < 60 ? "\(m)m" : m < 1440 ? "\(m / 60)h" : m < 10080 ? "\(m / 1440)d" : "\(m / 10080)w"
    }
}

struct RootView: View {
    let model: AppModel
    let pin: () -> Void
    let settings: () -> Void

    var body: some View {
        Group {
            switch model.screen {
            case .list where model.needsStart: SetupView(model: model)
            case .list, .conversation, .elsewhere: MainView(model: model, pin: pin, settings: settings)
            case .label(let id): if let t = model.thread(id) { LabelView(model: model, thread: t) }
            case .name(let id): if let t = model.thread(id) { NameView(model: model, thread: t) }
            case .newTicket(let chat): NewTicketView(model: model, chat: chat.flatMap(model.thread))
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
extension VerticalAlignment {
    enum Letters: AlignmentID { static func defaultValue(in d: ViewDimensions) -> CGFloat { d[VerticalAlignment.center] } }
    static let letters = VerticalAlignment(Letters.self)
}

extension View {
    func letters(_ size: CGFloat) -> some View {
        let font = NSFont.systemFont(ofSize: size)
        return alignmentGuide(.letters) { $0[.firstTextBaseline] - (font.capHeight + font.xHeight) / 4 }
    }
}

struct FactsView: View {
    let model: AppModel
    let thread: Thread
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
            ForEach(model.issues(of: thread)) { i in
                HStack(spacing: 4) {
                    Mark(model: model, icon: "tag", number: numbers?[i.url.absoluteString])
                    link(.issue(i)) { Text(i.label) }
                }
                .opacity(faded(i.url.absoluteString))
            }
            if let l = thread.label {
                link(.label) { Label(l, systemImage: "bookmark.fill").labelStyle(Tight()).foregroundStyle(Theme.label) }
            }
        }
    }

    private var summary: some View {
        let changes = model.changes(of: thread)
        let lines = model.lines(of: thread), several = lines.count > 1
        let onLines = several ? Set(lines.compactMap { $0.pullRequest?.url }) : []
        return HStack(spacing: 12) {
            if !several {
                Label(place, systemImage: thread.worktrees.isEmpty && thread.checkout == nil ? "folder" : "arrow.triangle.branch")
                    .labelStyle(Tight()).layoutPriority(-1)
            }
            ForEach(model.pullRequests(of: thread).filter { !onLines.contains($0.url) }) { p in
                pullRequest(p, number: numbers?[p.url.absoluteString])
                .opacity(faded(p.url.absoluteString))
            }
            if changes > 0, !several, let p = thread.places.first { changed(changes, in: p) }
        }
    }

    private var repos: some View {
        let lines = model.lines(of: thread), places = thread.places
        return Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            ForEach(Array(lines.enumerated()), id: \.element.id) { i, l in
                let id = numbers?[l.id] != nil ? l.id : l.pullRequest?.url.absoluteString ?? l.id
                GridRow {
                    Text(i > 0 && lines[i - 1].repoDir == l.repoDir ? "" : l.repo).foregroundStyle(Theme.ink.opacity(0.85))
                    HStack(spacing: 5) {
                        Mark(model: model, icon: l.depth > 0 ? "arrow.turn.down.right" : "arrow.triangle.branch", number: numbers?[id])
                        Text(l.branch).truncationMode(.middle)
                    }
                        .foregroundStyle(l.worktree == nil ? Theme.quiet : Theme.ink.opacity(0.85))
                        .padding(.leading, CGFloat(min(l.depth, 6)) * 14)
                        .help(l.worktree.map { "Worktree: \($0.dir)" } ?? "Part of the stack, without a worktree")
                    HStack(spacing: 12) {
                        if let p = l.pullRequest { pullRequest(p) }
                        if let w = l.worktree, let n = model.changed[w.dir], n > 0, let p = places.first(where: { $0.dir == w.dir }) { changed(n, in: p) }
                    }
                    .fixedSize()
                }
                .frame(height: 14)
                .opacity(faded(id))
            }
        }
    }

    private var numbers: [String: Int]? { model.numbers(on: thread) }
    /// While you pick, what can't be picked steps back.
    private func faded(_ id: String) -> Double { numbers.map { $0[id] == nil ? 0.35 : 1 } ?? 1 }

    private func pullRequest(_ p: PullRequest, number: Int? = nil) -> some View {
        HStack(spacing: 4) {
            Mark(model: model, icon: "arrow.triangle.pull", number: number)
            link(.pullRequest(p)) {
                HStack(spacing: 5) {
                    Text(String("#\(p.number)"))
                    if let ci = p.ci { Image(systemName: ci.icon).foregroundStyle(ci.color); Text(ci.label).foregroundStyle(ci.color) } else { Text(p.word) }
                }
            }
        }
    }

    private func changed(_ n: Int, in p: Repo) -> some View {
        Button { model.openChanges(thread, in: p) } label: { HStack(spacing: 4) { Mark(model: model, icon: "plus.forwardslash.minus", number: nil); Text("\(n) changed") }.contentShape(Rectangle()) }
            .buttonStyle(.plain).fixedSize().help(Action.changes.title)
    }

    private var place: String {
        if let r = thread.review { return r.author.isEmpty ? r.repo : "\(r.repo) · by \(r.author)" }
        let branches = Set(thread.worktrees.map(\.branch))
        return branches.count == 1 ? "\(thread.detail) · \(branches.first!)" : thread.detail
    }

    private func link(_ a: Action, @ViewBuilder label: () -> some View) -> some View {
        Button { model.act(a, on: thread) } label: {
            label().contentShape(Rectangle())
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

/// What something is, or while you pick, the number to press for it. The same size, so nothing moves.
private struct Mark: View {
    let model: AppModel
    let icon: String
    let number: Int?

    var body: some View {
        if let number {
            Button { model.pick(number: number) } label: {
                Text("\(number)").font(.system(size: 10.5, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.ink)
                    .frame(width: 15, height: 15)
                    .background(RoundedRectangle(cornerRadius: 4).fill(SwiftUI.Color.white.opacity(0.16)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else { Image(systemName: icon).font(.system(size: 10)).frame(width: 15, height: 15) }
    }
}

struct KeyText: View {
    let key: String
    var body: some View {
        Text(key).font(.system(size: 10, weight: .medium)).foregroundStyle(SwiftUI.Color.white.opacity(0.62)).fixedSize()
    }
}

struct IconButton: View {
    let icon: String, key: String, help: String, lit: Bool
    let action: () -> Void
    @State private var over = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundStyle(lit ? SwiftUI.Color(nsColor: Theme.accent) : over ? Theme.ink : SwiftUI.Color.white.opacity(0.6))
                    .frame(height: 16)
                KeyText(key: key)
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
        case .all(let c): c.removals.isEmpty ? "Nothing can be cleaned up yet" : c.removals.count == 1 ? "Delete “\(c.removals[0].thread.title)”?" : "Delete the \(c.removals.count) that are done?"
        }
    }

    private var message: String {
        switch confirming { case .one(let r): message(r); case .all(let c): message(c) }
    }

    /// Kept on one line.
    private static let resume = "claude\u{A0}-\u{2060}-\u{2060}resume"

    private func list(_ all: [String], limit: Int = 8) -> String {
        all.prefix(limit).map { "• \($0)" }.joined(separator: "\n") + (all.count > limit ? "\nand \(all.count - limit) more" : "")
    }

    private func message(_ c: Cleanup) -> String {
        let one = c.removals.count == 1
        var parts: [String] = []
        if !one, !c.removals.isEmpty { parts.append(list(c.removals.map(\.thread.title))) }
        if !c.removals.isEmpty {
            parts.append("Removes \(one ? "its" : "their") worktrees and branches from your Mac.")
            parts.append("You can still find the \(one ? "conversation" : "conversations") with \(Self.resume).")
        }
        if !c.kept.isEmpty { parts.append((c.removals.isEmpty ? "" : "Not deleted:\n") + list(c.kept.map { "\($0.title): \($0.why)" })) }
        return parts.joined(separator: "\n\n")
    }

    private func message(_ removal: Removal) -> String {
        let t = removal.thread
        if let why = removal.blocked { return why.hasPrefix("Git can't") ? why : "\(why) Commit and push first, or discard what you don't need." }
        var parts: [String] = []
        let claude = model.sessions[t.id]?.running == true, command = model.busyShells.contains { $0.id == t.id }
        if claude || command {
            let who = claude && command ? "Claude and the command in its terminal" : claude ? "Claude" : "The command in its terminal"
            parts.append(claude && t.state == .working ? "\(who) will stop. Claude is still working." : "\(who) will stop.")
        }
        if let r = t.review {
            parts.append("Removes its worktree and the branch \(r.branch) from your Mac. The pull request isn't touched.")
            if !removal.losing.isEmpty { parts.append("Deleted for good:\n" + list(removal.losing, limit: 6)) }
        } else if !t.worktrees.isEmpty {
            let one = t.worktrees.count == 1
            parts.append("Removes \(one ? "this worktree and its branch" : "these worktrees and their branches") from your Mac:\n" + list(t.worktrees.map { "\($0.repo): \($0.branch)" }))
            parts.append("Your commits are safe: they're pushed or on another branch.")
        }
        if t.session != nil { parts.append("You can still find the conversation with \(Self.resume) in \((t.folder as NSString).lastPathComponent).") }
        return parts.isEmpty ? "It has no conversation yet." : parts.joined(separator: t.worktrees.isEmpty ? " " : "\n\n")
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
        // Set while the panel isn't up yet, it can get lost
        .task { try? await Task.sleep(for: .milliseconds(50)); if !focused { focused = true } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { if $0.object is Panel { focused = true } }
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

/// A shell under the conversation. Its top edge and bar drag to make it higher or lower.
struct ShellPane: View {
    let model: AppModel
    let thread: Thread
    let shell: Session
    @AppStorage("shellHeight") private var height = 240.0
    @State private var shown = 240.0
    @State private var from = 240.0

    var body: some View {
        let folders = model.shellFolders(of: thread), full = model.shellIsFull
        VStack(spacing: 0) {
            if !full { Rectangle().fill(Theme.rule).frame(height: 1) }
            HStack(spacing: 4) {
                Image(systemName: "terminal").font(.system(size: 11)).foregroundStyle(Theme.quiet).padding(.trailing, 4).allowsHitTesting(false)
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
                    if folders.count > 1 { Hint(key: "⇧⌘S", what: "Next repo").allowsHitTesting(false) }
                    Button { model.toggleFullShell() } label: { Hint(key: "⇧⌘F", what: full ? "Exit full screen" : "Full screen").contentShape(Rectangle()) }
                    Button { model.focus(shell.terminal); model.toggleShell() } label: { Hint(key: "⌘S", what: "Hide").contentShape(Rectangle()) }
                }
                .font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .frame(height: 30)
            .background { if !full { grip } }
            .background(SwiftUI.Color.white.opacity(0.04))
            .overlay(alignment: .top) { if !full { Capsule().fill(SwiftUI.Color.white.opacity(0.22)).frame(width: 36, height: 3).padding(.top, 4).allowsHitTesting(false) } }
            TerminalHost(terminal: shell.terminal, takesKeys: { model.shellTakesKeys })
        }
        // Over the line, and a little into the conversation
        .overlay(alignment: .top) { if !full { grip.frame(height: 11).offset(y: -6) } }
        .frame(minHeight: 100, idealHeight: height, maxHeight: full ? .infinity : height)
        .onGeometryChange(for: Double.self) { $0.size.height } action: { shown = $0 }
    }

    /// From what's shown: with little room that's less than what was asked for.
    private var grip: some View {
        Grip(began: { from = shown }, moved: { height = max(from + $0, 100) }, ended: { height = min(height, shown) })
    }
}

/// An edge to drag up and down. SwiftUI's own gestures miss the first click in a window without the
/// keyboard, and the terminals next to it set the pointer back.
struct Grip: NSViewRepresentable {
    let began: () -> Void, moved: (Double) -> Void, ended: () -> Void

    final class Handle: NSView {
        var grip: Grip?
        private var start = 0.0

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        }
        override func cursorUpdate(with _: NSEvent) { NSCursor.resizeUpDown.set() }
        override func mouseEntered(with _: NSEvent) { NSCursor.resizeUpDown.set() }
        override func mouseMoved(with _: NSEvent) { NSCursor.resizeUpDown.set() }
        override func mouseExited(with _: NSEvent) { NSCursor.arrow.set() }
        override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with event: NSEvent) {
            start = event.locationInWindow.y
            grip?.began()
        }
        override func mouseDragged(with event: NSEvent) {
            NSCursor.resizeUpDown.set()
            grip?.moved(event.locationInWindow.y - start)
        }
        override func mouseUp(with _: NSEvent) { grip?.ended() }
    }

    func makeNSView(context _: Context) -> Handle { Handle() }
    func updateNSView(_ v: Handle, context _: Context) { v.grip = self }
}

/// Shows a session's terminal, which outlives this view: Claude keeps running while you search.
struct TerminalHost: NSViewRepresentable {
    static let inset: CGFloat = 10, leading: CGFloat = 20
    let terminal: LocalProcessTerminalView
    /// Whether it gets the keyboard when it comes up.
    var takesKeys: () -> Bool = { true }
    var resized: (NSSize) -> Void = { _ in }

    final class Container: NSView {
        var takesKeys: () -> Bool = { true }
        var resized: (NSSize) -> Void = { _ in }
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
            let f = NSRect(x: TerminalHost.leading, y: i, width: bounds.width - TerminalHost.leading - i, height: bounds.height - i)
            if terminal?.frame != f { terminal?.frame = f }
            resized(f.size)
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
    func updateNSView(_ v: Container, context _: Context) { v.takesKeys = takesKeys; v.resized = resized; v.terminal = terminal }
}

struct ElsewhereView: View {
    let model: AppModel
    let thread: Thread
    let app: URL?
    var back = true

    var body: some View {
        let name = app?.deletingPathExtension().lastPathComponent
        VStack(spacing: 14) {
            Text("Its Claude is already running in \(name ?? "another app"). Exit it there to open it here.")
                .foregroundStyle(Theme.quiet)
                .multilineTextAlignment(.center)
            HStack(spacing: 10) {
                if back { Button("Back") { model.show(.list) } }
                if let name { Button("Show in \(name)") { model.showElsewhere(thread, app: app) }.buttonStyle(.borderedProminent) }
            }
            .padding(.top, 6)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
