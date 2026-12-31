import Foundation

/// Claude's prompt on the screen, between its two lines, to move the cursor to where you click. Claude
/// takes only arrow keys, so it's about how many presses away that is.
public struct Prompt: Equatable {
    public struct Cell: Equatable {
        public let text: String, width: Int, dim: Bool
        public init(_ text: String, width: Int = 1, dim: Bool = false) { self.text = text; self.width = width; self.dim = dim }
    }
    public struct Spot: Equatable {
        public let row: Int, col: Int
        public init(row: Int, col: Int) { self.row = row; self.col = col }
    }

    /// The columns its characters start at, by row, and where each row ends.
    private let columns: [[Int]], ends: [Int]
    private let text: [String]
    private let top: Int, wide: Int
    private static let indent = 2

    /// Nil when the cursor isn't in a prompt with something in it.
    public init?(screen: [[Cell]], cursor: Spot) {
        func isLine(_ r: Int) -> Bool { screen.indices.contains(r) && screen[r].prefix(3).map(\.text) == ["─", "─", "─"] }
        guard screen.indices.contains(cursor.row), cursor.col >= Self.indent else { return nil }
        var top = cursor.row, bottom = cursor.row
        while top >= 0, !isLine(top) { top -= 1 }
        while bottom < screen.count, !isLine(bottom) { bottom += 1 }
        top += 1
        guard isLine(top - 1), isLine(bottom), top < bottom, ["❯", "!"].contains(screen[top].first?.text) else { return nil }
        let rows = screen[top..<bottom].map { row in
            row.indices.dropFirst(Self.indent).filter { row[$0].width > 0 }
        }
        columns = zip(rows, screen[top..<bottom]).enumerated().map { i, r in
            let last = r.0.last { !r.1[$0].text.allSatisfy { $0.isWhitespace || $0 == "\0" } } ?? -1
            // Spaces at the end show only by where the cursor is
            return r.0.filter { $0 <= last || (top + i == cursor.row && $0 < cursor.col) }
        }
        ends = zip(columns, screen[top..<bottom]).map { c, row in c.last.map { $0 + row[$0].width } ?? Self.indent }
        text = zip(columns, screen[top..<bottom]).map { c, row in c.map { row[$0].text }.joined() }
        self.top = top
        wide = screen[top].count
        // Empty, or only a suggestion, which → would accept
        let dim = zip(columns, screen[top..<bottom]).flatMap { c, row in c.map { row[$0].dim } }
        guard dim.contains(false) else { return nil }
    }

    /// Whether the prompt is on the screen. A question or an approval takes its place until you've answered.
    public static func isShown(on rows: [String]) -> Bool {
        let lines = rows.indices.filter { rows[$0].hasPrefix("───") }
        return zip(lines, lines.dropFirst()).contains { $1 > $0 + 1 && ["❯", "!"].contains(rows[$0 + 1].first) }
    }

    /// → presses to get there, or ← when negative. Nil outside the prompt.
    public func presses(from: Spot, to: Spot) -> Int? {
        guard let a = place(from), let b = place(to) else { return nil }
        return b - a
    }

    public func sameText(as other: Prompt) -> Bool {
        text.joined().filter { !$0.isWhitespace } == other.text.joined().filter { !$0.isWhitespace }
    }

    private func place(_ s: Spot) -> Int? {
        let r = s.row - top
        guard columns.indices.contains(r) else { return nil }
        // A row that ends short of the edge was broken at a space or a new line, which is a press too
        let before = (0..<r).reduce(0) { $0 + columns[$1].count + (ends[$1] < wide - 2 ? 1 : 0) }
        let col = max(s.col, Self.indent)
        return before + (columns[r].lastIndex { $0 <= col }.map { col >= ends[r] ? columns[r].count : $0 } ?? 0)
    }
}
