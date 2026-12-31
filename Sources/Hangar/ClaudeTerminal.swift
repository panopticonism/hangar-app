import AppKit
import HangarCore
import SwiftTerm

/// Claude's terminal. A click in the prompt puts the cursor there.
final class ClaudeTerminal: LocalProcessTerminalView {
    private var pressed: NSPoint?
    private var moving: Task<Void, Never>?

    override func mouseDown(with event: NSEvent) {
        moving?.cancel()
        let plain = event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        pressed = event.clickCount == 1 && plain ? event.locationInWindow : nil
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        guard let p = pressed, hypot(event.locationInWindow.x - p.x, event.locationInWindow.y - p.y) < 4 else { return }
        pressed = nil
        moveCursor(to: convert(p, from: nil))
    }

    /// In full screen Claude does the selecting, and copies by itself. ⌘C would replace that with nothing.
    override func copy(_ sender: Any) {
        if getSelection()?.isEmpty == false { super.copy(sender) }
    }

    private func moveCursor(to point: NSPoint) {
        let cell = caretFrame.size
        guard cell.width > 0, cell.height > 0, let start = look() else { return }
        let to = Prompt.Spot(row: Int((bounds.height - point.y) / cell.height), col: Int(point.x / cell.width))
        moving = Task { [weak self] in
            var last = Int.max
            // Looks again after each move, as something like a folded paste is one press but many letters
            for _ in 0..<5 {
                guard let self, !Task.isCancelled, let now = self.look(), now.prompt.sameText(as: start.prompt),
                      let n = now.prompt.presses(from: now.cursor, to: to), n != 0, abs(n) < last else { return }
                last = abs(n)
                self.send(txt: String(repeating: (now.application ? "\u{1b}O" : "\u{1b}[") + (n > 0 ? "C" : "D"), count: abs(n)))
                var seen = now.cursor
                for _ in 0..<12 {
                    try? await Task.sleep(for: .milliseconds(40))
                    guard let c = self.look()?.cursor else { break }
                    if c == seen, c != now.cursor { break }
                    seen = c
                }
            }
        }
    }

    var showsPrompt: Bool {
        guard let s = terminalContentSnapshot(region: .history(maximumScrollbackRows: 0)) else { return false }
        return Prompt.isShown(on: s.rows.map { $0.cells.map(\.text).joined() })
    }

    func look() -> (prompt: Prompt, cursor: Prompt.Spot, application: Bool)? {
        // In full screen Claude gets the click itself
        guard let s = terminalContentSnapshot(region: .viewport), s.inputState.mouseMode == .off else { return nil }
        let cursor = Prompt.Spot(row: s.cursorRow - s.capturedRange.lowerBound, col: s.cursorColumn)
        let screen = s.rows.map { $0.cells.map { Prompt.Cell($0.text, width: $0.width, dim: $0.attribute.style.contains(.dim)) } }
        return Prompt(screen: screen, cursor: cursor).map { ($0, cursor, s.inputState.applicationCursor) }
    }
}
