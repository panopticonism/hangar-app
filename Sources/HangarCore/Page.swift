import Foundation

/// What a source has under one of its results, as far as it's been read, and the part of it that shows.
public struct Page: Sendable, Equatable {
    public private(set) var lines: [String] = []
    public private(set) var shown = 0..<0
    /// Where to read on, when there's more than this.
    public private(set) var next: Int?

    public init(_ text: String) { add(text) }

    /// Long pages come in parts, each with a line on top that says so: "[Lines 1-200 of 950. Read on with offset 201.]"
    public mutating func add(_ part: String) {
        var new = part.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        next = nil
        if let first = new.first, first.hasPrefix("[Lines "), first.hasSuffix("]") {
            next = first.firstMatch(of: #/\boffset (\d+)/#).flatMap { Int($0.1) }
            new.removeFirst()
            if new.first == "" { new.removeFirst() }
        }
        while new.last == "" { new.removeLast() }
        lines += new
    }

    public var text: String { lines.joined(separator: "\n") }
    public var excerpt: String { lines[shown].joined(separator: "\n") }
    public var hasMore: Bool { shown.lowerBound > 0 || shown.upperBound < lines.count || next != nil }
    /// Whether what shows begins inside a block of code.
    public var startsInCode: Bool { !lines[..<shown.lowerBound].count { Self.isFence($0) }.isMultiple(of: 2) }

    /// Shows the section the words are in, or the start without them. False if they may be further on.
    @discardableResult public mutating func find(_ query: String, line: String = "") -> Bool {
        let words = Search.words(query)
        func has(_ l: String, _ w: String) -> Bool { l.range(of: w, options: Search.loosely) != nil }
        let hit = (line.isEmpty ? nil : lines.firstIndex { $0.contains(line) })
            ?? lines.firstIndex { l in words.allSatisfy { has(l, $0) } }
            ?? (next == nil ? lines.firstIndex { l in words.contains { has(l, $0) } } : nil)
        let at = hit ?? 0
        // Its section, but no more than fits
        var from = at, to = min(at + 1, lines.count)
        while from > max(0, at - 12), hit != nil, !Self.isHeading(lines[from]) { from -= 1 }
        while to < min(lines.count, at + 28), !Self.isHeading(lines[to]) || hit == nil { to += 1 }
        shown = from..<to
        return hit != nil
    }

    public mutating func more() { shown = max(0, shown.lowerBound - 60)..<min(lines.count, shown.upperBound + 60) }

    static func isHeading(_ l: String) -> Bool { l.firstMatch(of: #/^#{1,6} /#) != nil }
    static func isFence(_ l: String) -> Bool { l.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
}
