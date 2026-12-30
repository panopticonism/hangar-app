import Foundation

public enum Search {
    public enum Group: Int, Sendable, CaseIterable {
        case waiting, ready, working, recent, labelled, done
    }

    public static func group(_ t: Thread) -> Group {
        // A label says it can wait, but not a Claude that needs you or has news
        if t.state == .needsInput { return .waiting }
        if t.ready { return .ready }
        if t.label != nil { return .labelled }
        if t.state == .working { return .working }
        return t.finished ? .done : .recent
    }

    public static func heading(_ t: Thread) -> String {
        switch group(t) { case .waiting, .ready: "Needs you"; case .working: "Working"; case .recent: "Recent"; case .labelled: t.label ?? ""; case .done: "Done" }
    }

    /// With no query: Claudes waiting on you, then ones that are done, then working, then the rest, then labelled ones by label,
    /// then finished ones. Newest first in each, but the longest wait first in the ones that need you.
    /// With one: titles starting with it, then every word starting a word, then every word anywhere.
    public static func results(_ threads: [Thread], query: String) -> [Thread] {
        let words = fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else {
            func label(_ t: Thread) -> String { group(t) == .labelled ? t.label ?? "" : "" }
            func order(_ t: Thread) -> Double {
                [.waiting, .ready].contains(group(t)) ? (t.since ?? t.at).timeIntervalSince1970 : -t.at.timeIntervalSince1970
            }
            return threads.sorted { (group($0).rawValue, label($0), order($0), $0.id) < (group($1).rawValue, label($1), order($1), $1.id) }
        }
        let q = words.joined(separator: " ")
        return threads.compactMap { t -> (Thread, Int)? in
            let title = fold(t.title), id = t.kind == .ticket ? fold(t.id) : ""
            let all = ([title, id, fold(t.label ?? ""), fold(t.detail), fold((t.root as NSString).lastPathComponent)] + t.worktrees.map { fold($0.branch) } + (t.review.map { ["review", fold($0.url), "#\($0.number)", fold($0.author)] } ?? [])).joined(separator: " ")
            let starts = title.split { !$0.isLetter && !$0.isNumber }
            if title.hasPrefix(q) || id.hasPrefix(q) { return (t, 0) }
            if words.allSatisfy({ w in starts.contains { $0.hasPrefix(w) } }) { return (t, 1) }
            if words.allSatisfy({ all.contains($0) }) { return (t, 2) }
            return nil
        }
        .sorted { ($0.1, -$0.0.at.timeIntervalSince1970, $0.0.id) < ($1.1, -$1.0.at.timeIntervalSince1970, $1.0.id) }
        .map(\.0)
    }

    /// The ones that need you besides the one you're on: questions and approvals, then finished ones, longest wait first.
    public static func needingYou(_ threads: [Thread], besides current: String?) -> [Thread] {
        results(threads.filter { $0.id != current && [.waiting, .ready].contains(group($0)) }, query: "")
    }

    /// The next of those. `passed` has the ones you've been to, by when they began to wait: you get to all before any comes again.
    public static func next(_ threads: [Thread], after current: String?, passed: inout [String: Date]) -> Thread? {
        let all = needingYou(threads, besides: current)
        if let t = threads.first(where: { $0.id == current }) { passed[t.id] = t.since ?? t.at }
        let fresh = all.first { passed[$0.id] != $0.since ?? $0.at }
        if fresh == nil { passed = [:] }
        return fresh ?? all.first
    }

    static let loosely: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
    static func words(_ query: String) -> [String] { fold(query).split(whereSeparator: \.isWhitespace).map(String.init) }

    /// Where the words are: all of them in a row, or else each by itself.
    public static func ranges(of query: String, in text: String) -> [NSRange] {
        let s = text as NSString
        func all(_ w: String) -> [NSRange] {
            var out: [NSRange] = [], from = 0
            while from < s.length {
                let r = s.range(of: w, options: loosely, range: NSRange(location: from, length: s.length - from))
                guard r.length > 0 else { break }
                out.append(r)
                from = NSMaxRange(r)
            }
            return out
        }
        let words = words(query), together = words.isEmpty ? [] : all(words.joined(separator: " "))
        return together.isEmpty ? Set(words).flatMap(all).sorted { $0.location < $1.location } : together
    }

    static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
}
