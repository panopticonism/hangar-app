#if DEBUG
import AppKit
import HangarCore

/// Drives the panel with key events and saves pictures of it, for checking the app without a screen.
/// HANGAR_SCRIPT="type:hello|key:36|cmd:k|wait:2|shot:/tmp/a.png|quit" swift run Hangar
@MainActor
enum SelfTest {
    static let active = ProcessInfo.processInfo.environment["HANGAR_SCRIPT"] != nil

    /// One pixel is left on the screen: macOS doesn't paint a window that's all the way off.
    static func place(_ w: NSWindow) -> NSPoint {
        let s = NSScreen.screens.map(\.frame).min { $0.minX < $1.minX } ?? .zero
        return NSPoint(x: s.minX - w.frame.width + 1, y: s.minY)
    }

    static var copied: (NSPasteboard) -> Void = { _ in }
    private static let board = NSPasteboard(name: .init("hangar-selftest-copy"))

    static func run(panel: NSWindow, model: AppModel, statusItem: NSStatusItem) {
        guard let script = ProcessInfo.processInfo.environment["HANGAR_SCRIPT"] else { return }
        setvbuf(stdout, nil, _IOLBF, 0)
        model.pretend = { print("opens:", $0) }
        Task {
            for step in script.split(separator: "|") {
                let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
                let arg = parts.count > 1 ? parts[1] : ""
                switch parts[0] {
                case "wait": try? await Task.sleep(for: .seconds(Double(arg) ?? 1))
                case "type": for c in arg { press(panel, code: 0xFF, chars: String(c)) }
                case "key": press(panel, code: UInt16(arg) ?? 0, chars: arg == "36" ? "\r" : arg == "53" ? "\u{1b}" : arg == "48" ? "\t" : arg == "126" ? "\u{F700}" : "\u{F701}")
                case "shiftreturn": press(panel, code: 36, chars: "\r", mods: .shift)
                case "cmd": press(panel, code: 0xFF, chars: arg, mods: .command)
                case "scrolltext":
                    func find(_ v: NSView) -> ReadingText.Scroll? { v as? ReadingText.Scroll ?? v.subviews.lazy.compactMap(find).first }
                    if let s = panel.contentView.flatMap(find) { s.contentView.scroll(to: NSPoint(x: 0, y: Double(arg) ?? 0)); s.reflectScrolledClipView(s.contentView) }
                case "cmddown": press(panel, code: 125, chars: "\u{F701}", mods: .command)
                case "shiftcmd": press(panel, code: 0xFF, chars: arg, mods: [.command, .shift])
                case "folder": model.askForFolder = { $0(URL(filePath: arg)) }
                case "states": print("states:", model.threads.map { "\($0.title): \($0.state)" }, "start:", model.start ?? "-")
                case "query": model.query = arg
                case "send": if let s = Sent(text: (try? String(contentsOfFile: arg, encoding: .utf8)) ?? "", app: "Slack") { model.receive(s) }
                case "copy": board.clearContents(); if let i = NSImage(contentsOfFile: arg) { board.writeObjects([i]) } else { board.setString(arg, forType: .string) }
                case "nocopy": board.clearContents()
                case "secret": board.declareTypes([.string, .init("org.nspasteboard.ConcealedType")], owner: nil); board.setString(arg, forType: .string)
                case "open": copied(board); print(arg, "sent:", model.sent?.title ?? "-", "|", model.sent?.summary ?? "-", "| query:", model.query, "| says:", model.problem ?? "-", "| both keys ok:", !HotKey.failed && !HotKey.sendFailed)
                case "source": model.toggleSource(arg)
                case "searchable": print("searchable:", model.searchable)
                case "clip":
                    let pb = NSPasteboard(name: .init("hangar-selftest"))
                    pb.clearContents()
                    if let i = NSImage(contentsOfFile: arg) { pb.writeObjects([i]) } else { pb.setString(arg, forType: .string) }
                    print("taken along:", model.paste(from: pb))
                case "click":
                    guard let t = panel.firstResponder as? ClaudeTerminal else { print("click: no Claude"); break }
                    let at = arg.split(separator: ",").compactMap { Double($0) }, c = t.caretFrame.size
                    let p = t.convert(NSPoint(x: (at[0] + 0.5) * c.width, y: t.bounds.height - (at[1] + 0.5) * c.height), to: nil)
                    for k in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        if let e = NSEvent.mouseEvent(with: k, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
                    }
                case "drag", "wheel":
                    guard let t = panel.firstResponder as? ClaudeTerminal else { print("no Claude"); break }
                    let at = arg.split(separator: ",").compactMap { Double($0) }, c = t.caretFrame.size
                    func spot(_ x: Double, _ y: Double) -> NSPoint { t.convert(NSPoint(x: (x + 0.5) * c.width, y: t.bounds.height - (y + 0.5) * c.height), to: nil) }
                    if parts[0] == "wheel" {
                        for _ in 0..<Int(at[0]) {
                            if let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(at[1]), wheel2: 0, wheel3: 0).flatMap(NSEvent.init(cgEvent:)) { t.scrollWheel(with: e) }
                            try? await Task.sleep(for: .milliseconds(16))
                        }
                    } else {
                        for (k, p) in [(NSEvent.EventType.leftMouseDown, spot(at[0], at[1])), (.leftMouseDragged, spot((at[0] + at[2]) / 2, at[1])), (.leftMouseDragged, spot(at[2], at[1])), (.leftMouseUp, spot(at[2], at[1]))] {
                            if let e = NSEvent.mouseEvent(with: k, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
                            try? await Task.sleep(for: .milliseconds(40))
                        }
                    }
                case "shellheight": UserDefaults.standard.set(Double(arg) ?? 240, forKey: "shellHeight")
                case "pull":
                    // From a spot, counted from the window's top left, this far up
                    let at = arg.split(separator: ",").compactMap { Double($0) }, top = panel.frame.height
                    for (k, up) in [(NSEvent.EventType.leftMouseDown, 0), (.leftMouseDragged, at[2] / 2), (.leftMouseDragged, at[2]), (.leftMouseUp, at[2])] {
                        if let e = NSEvent.mouseEvent(with: k, location: NSPoint(x: at[0], y: top - at[1] + up), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
                        try? await Task.sleep(for: .milliseconds(60))
                    }
                    print("pulled at", arg, "height:", UserDefaults.standard.double(forKey: "shellHeight"))
                case "copies": print("clipboard changes:", NSPasteboard.general.changeCount)
                case "top": print(arg, (panel.firstResponder as? ClaudeTerminal)?.visibleRowsText(3..<4).first ?? "-")
                case "caret": print(arg, (panel.firstResponder as? ClaudeTerminal)?.look().map { "caret \($0.cursor.col),\($0.cursor.row)" } ?? "no prompt")
                case "delete": press(panel, code: 51, chars: "\u{7f}", mods: .command)
                case "menu":
                    let at = NSPoint(x: 200, y: panel.frame.height - 116)
                    for t in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
                        if let e = NSEvent.mouseEvent(with: t, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
                    }
                case "cleanup": press(panel, code: 51, chars: "\u{7f}", mods: [.command, .shift])
                case "rows": for t in model.results { print("-", t.title, "|", t.detail, "|", model.actions(for: t).map(\.title), "| changed", model.changes(of: t), "|", model.pullRequests(of: t).map { "\($0.number) \($0.state) \($0.checks)" }) }
                case "aside": model.stepAside()
                case "iconclick": statusItem.button?.performClick(nil)
                case "problem": print("problem:", model.problem ?? "-")
                case "shot": shoot(panel.windowNumber, to: arg)
                case "menushot":
                    Task {
                        try? await Task.sleep(for: .milliseconds(500))
                        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
                        let menu = all.first { $0[kCGWindowOwnerPID as String] as? Int32 == getpid() && $0[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.popUpMenuWindow)) }
                        if let n = menu?[kCGWindowNumber as String] as? Int { shoot(n, to: arg) } else { print("no menu") }
                        statusItem.menu?.cancelTracking()
                    }
                    press(panel, code: 0xFF, chars: ",", mods: .command)
                case "say": print(arg, "front:", NSWorkspace.shared.frontmostApplication?.localizedName ?? "-", "visible:", panel.isVisible, "key:", panel.isKeyWindow, "query:", model.query, "pinned:", model.pinned, "on top:", panel.level == .floating, "shortcut ok:", !HotKey.failed, "screen:", model.screen, "responder:", panel.firstResponder.map { String(describing: type(of: $0)) } ?? "-", "frame:", panel.frame)
                case "icon":
                    let b = statusItem.button
                    print("icon visible:", statusItem.isVisible, "image:", b?.image?.size as Any, "frame:", b?.window?.frame as Any, "occluded:", b?.window.map { !$0.occlusionState.contains(.visible) } as Any)
                case "iconshot": 
                    if let b = statusItem.button, let r = b.bitmapImageRepForCachingDisplay(in: b.bounds) {
                        b.cacheDisplay(in: b.bounds, to: r)
                        try? r.representation(using: .png, properties: [:])?.write(to: URL(filePath: arg))
                        print("icon:", b.toolTip ?? "-", b.window?.frame ?? .zero)
                    }
                case "quit": NSApp.terminate(nil)
                default: break
                }
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
    }

    private static func press(_ w: NSWindow, code: UInt16, chars: String, mods: NSEvent.ModifierFlags = []) {
        guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: w.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                       isARepeat: false, keyCode: code) else { return }
        NSApp.postEvent(e, atStart: false)
    }

    /// What the window server shows for the window; an app may always capture its own.
    private static func shoot(_ window: Int, to path: String) {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
              let image = unsafeBitCast(f, to: Capture.self)(.null, 8, UInt32(window), 1)?.takeRetainedValue() else { print("no picture"); return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(filePath: path))
    }
}
#endif
