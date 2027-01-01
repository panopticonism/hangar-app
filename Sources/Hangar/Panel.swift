import AppKit
import Carbon.HIToolbox
import SwiftUI

final class Panel: NSPanel {
    #if DEBUG
    override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { SelfTest.active ? r : super.constrainFrameRect(r, to: screen) }
    #endif
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The floating panel, the same size everywhere. It takes the keyboard without
/// making Hangar the active app, so hiding it leaves you where you were.
@MainActor
final class PanelController: NSObject, NSWindowDelegate {
    private let model: AppModel
    private let panel: Panel
    var window: NSWindow { panel }
    /// Opens the menu bar icon's settings.
    var showSettings: () -> Void = {}
    /// The app to go back to, when opening Hangar made it the active one.
    var returnTo: NSRunningApplication?
    private var placing = false
    private var hiddenAt = Date.distantPast
    /// Whether the keyboard was last in the panel, and not in another window next to it.
    private var inUse = false
    private var monitor: Any?
    private var clicks: Any?
    static let size = NSSize(width: 1040, height: 680), minSize = NSSize(width: 860, height: 480)

    init(model: AppModel) {
        self.model = model
        panel = Panel(contentRect: NSRect(origin: .zero, size: Self.size),
                      styleMask: [.nonactivatingPanel, .titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        panel.title = "Hangar"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { panel.standardWindowButton(b)?.isHidden = true }
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .utilityWindow
        panel.backgroundColor = Theme.background
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.delegate = self
        let host = NSHostingView(rootView: RootView(model: model, pin: { [weak self] in self?.togglePin() }, settings: { [weak self] in self?.showSettings() }))
        // The window decides the size, not the content
        host.sizingOptions = []
        panel.contentView = host
        applyLevel(behind: false)
        model.stepAside = { [weak self] in self?.stepAside() }
        model.comeBack = { [weak self] in self?.show() }
        model.isWatched = { [weak self] in self.map { $0.panel.isKeyWindow && $0.panel.occlusionState.contains(.visible) } ?? false }
        model.focus = { [weak self] in _ = self?.panel.makeFirstResponder($0) }
        model.hasFocus = { [weak self] in self?.panel.firstResponder === $0 }
        model.onScreen = { [weak self] in self?.place() }
        model.terminalSize = { [weak self] in
            guard let self else { return Self.size }
            let s = self.size
            return NSSize(width: s.width - (self.model.expanded && self.inConversation ? 0 : MainView.listWidth) - TerminalHost.leading - TerminalHost.inset, height: s.height - 170)
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.window === self.panel else { return e }
            return self.handle(e) ? nil : e
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.spaceChanged() }
        }
        // Typing goes to Claude after a click in its terminal, so you're in that conversation then
        clicks = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] e in
            if let self, e.window === self.panel, self.model.screen == .list, self.model.confirming == nil, let t = self.model.current, let s = self.model.sessions[t.id],
               s.terminal.window === self.panel, s.terminal.bounds.contains(s.terminal.convert(e.locationInWindow, from: nil)) { self.model.openRow(self.model.highlighted) }
            return e
        }
    }

    func toggle() { panel.isKeyWindow && panel.occlusionState.contains(.visible) ? hide() : show() }

    /// A click on the menu bar icon has already closed an unpinned panel by the time it's handled.
    func toggleFromMenuBar() { if Date().timeIntervalSince(hiddenAt) > 0.3 { toggle() } }

    func show() {
        if !panel.isVisible {
            place(moveToMouse: true)
            // On whoever needs you most
            if model.screen == .list, model.query.isEmpty { model.highlighted = 0 }
        }
        model.visible = true
        applyLevel(behind: false)
        #if DEBUG
        // A scripted run stays out of your way: behind everything, without the keyboard
        if SelfTest.active { panel.setFrameOrigin(SelfTest.place(panel)); panel.orderBack(nil); return }
        #endif
        // Hangar isn't the active app, so it would otherwise stay behind the one that is
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    func hide() {
        panel.orderOut(nil)
        if NSApp.isActive, let app = returnTo { NSApp.yieldActivation(to: app); app.activate() }
        returnTo = nil
        hiddenAt = Date()
        model.confirming = nil
        model.stopPicking()
        model.goBack()
        model.visible = false
    }

    /// If the app something opens in is already the active one, its coming forward doesn't take the keyboard
    /// from the panel, which would stay on top of it. A pinned panel goes behind the other windows until it's used again.
    private func stepAside() {
        returnTo = nil
        inUse = false
        hide()
        if model.pinned { model.visible = true; applyLevel(behind: true); panel.orderBack(nil) }
    }

    private func togglePin() { model.pinned.toggle(); applyLevel(behind: false) }
    /// Floating also when pinned: as a normal window, the active app's windows cover it when you come back to its space.
    private func applyLevel(behind: Bool) { panel.level = behind ? .normal : .floating }

    // MARK: Size and place

    private var size: NSSize {
        let d = UserDefaults.standard
        let w = d.double(forKey: "panelWidth"), h = d.double(forKey: "panelHeight")
        let room = (panel.screen ?? NSScreen.main)?.visibleFrame.size ?? NSSize(width: 1200, height: 800)
        return NSSize(width: min(w == 0 ? Self.size.width : w, room.width), height: min(h == 0 ? Self.size.height : h, room.height))
    }

    private var inConversation: Bool { if case .conversation = model.screen { true } else { false } }

    private func place(moveToMouse: Bool = false) {
        let mouse = NSEvent.mouseLocation
        let screen = (moveToMouse && !model.pinned ? NSScreen.screens.first { $0.frame.contains(mouse) } : panel.screen) ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return }
        let size = size
        // A fresh one opens in the upper part of the screen
        let fresh = !panel.isVisible && !model.pinned
        let top = fresh ? area.maxY - area.height * 0.14 : panel.frame.maxY
        let midX = fresh ? area.midX : panel.frame.midX
        var f = NSRect(x: midX - size.width / 2, y: top - size.height, width: size.width, height: size.height)
        f.origin.x = min(max(f.minX, area.minX), area.maxX - f.width)
        f.origin.y = min(max(f.minY, area.minY), area.maxY - f.height)
        #if DEBUG
        if SelfTest.active { f.origin = SelfTest.place(panel) }
        #endif
        placing = true
        panel.minSize = NSSize(width: min(Self.minSize.width, size.width), height: min(Self.minSize.height, size.height))
        panel.setFrame(f, display: true)
        placing = false
    }

    func windowDidResize(_: Notification) {
        guard !placing else { return }
        UserDefaults.standard.set(panel.frame.width, forKey: "panelWidth")
        UserDefaults.standard.set(panel.frame.height, forKey: "panelHeight")
    }

    func windowDidBecomeKey(_: Notification) { inUse = true; applyLevel(behind: false); model.refresh() }
    func windowDidResignKey(_: Notification) {
        guard model.pinned else { hide(); return }
        Task {
            // Going to another space takes the keyboard too, and then it's still the one in use here
            try? await Task.sleep(for: .seconds(1))
            if panel.isOnActiveSpace, !panel.isKeyWindow { inUse = false }
        }
    }

    /// macOS gives the keyboard to the active app's window in a space you come back to, even with the panel on top of it.
    private func spaceChanged() {
        guard model.pinned, inUse, panel.isVisible, panel.isOnActiveSpace else { return }
        panel.makeKey()
        Task {
            // The app may take it only now
            try? await Task.sleep(for: .milliseconds(300))
            if inUse, panel.isOnActiveSpace, !panel.isKeyWindow { panel.makeKey() }
        }
    }

    // MARK: Keys

    /// Whether Hangar took the key. In a conversation everything without ⌘ is Claude's, Esc included.
    private func handle(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = Int(e.keyCode)
        if let c = model.confirming {
            switch key {
            case kVK_Escape: model.confirming = nil
            case kVK_Tab, kVK_LeftArrow, kVK_RightArrow: if c.canDelete { model.deleteSelected.toggle() }
            case kVK_Return, kVK_ANSI_KeypadEnter: if model.deleteSelected { model.confirmDelete() } else { model.confirming = nil }
            default: break
            }
            return true
        }
        if let p = model.picking, model.current?.id == p.thread {
            // ⌘ may still be down from the shortcut
            if mods.isEmpty || mods == .command || mods == .shift, let n = e.charactersIgnoringModifiers.flatMap(Int.init) { model.pick(number: n); return true }
            if key == kVK_Escape { model.stopPicking(); return true }
            if e.charactersIgnoringModifiers?.uppercased() != p.key || mods != .command { model.stopPicking() }
            // Not meant for Claude either
            if !mods.contains(.command), model.screen != .list { return true }
        }
        if model.needsStart {
            switch key {
            case kVK_Escape: hide(); return true
            case kVK_Return, kVK_ANSI_KeypadEnter: model.chooseStart(); return true
            default: if mods != .command || !["w", "q", ","].contains(e.charactersIgnoringModifiers) { return true }
            }
        }
        if case .label = model.screen {
            if (panel.firstResponder as? NSTextInputClient)?.hasMarkedText() == true { return false }
            switch key {
            case kVK_Escape: model.goBack(); return true
            case kVK_DownArrow: model.move(1); return true
            case kVK_UpArrow: model.move(-1); return true
            case kVK_Return, kVK_ANSI_KeypadEnter: model.pickLabel(model.highlighted); return true
            default:
                // Only editing keys; the rest are about the list you came from
                if mods == .command, !["a", "c", "v", "x", "z", "q", "w"].contains(e.charactersIgnoringModifiers), key != kVK_Delete { return true }
            }
        }
        if case .name = model.screen {
            if (panel.firstResponder as? NSTextInputClient)?.hasMarkedText() == true { return false }
            switch key {
            case kVK_Escape: model.goBack(); return true
            case kVK_Return, kVK_ANSI_KeypadEnter: model.saveName(); return true
            case kVK_Tab: return true
            default:
                if mods.contains(.command), !["a", "c", "v", "x", "z", "q", "w"].contains(e.charactersIgnoringModifiers), key != kVK_Delete { return true }
            }
        }
        if case .newTicket = model.screen {
            if (panel.firstResponder as? NSTextInputClient)?.hasMarkedText() == true { return false }
            switch key {
            case kVK_Escape: model.goBack(); return true
            case kVK_DownArrow: model.move(1); return true
            case kVK_UpArrow: model.move(-1); return true
            case kVK_Tab: model.pick(model.highlighted); return true
            case kVK_Return, kVK_ANSI_KeypadEnter: model.makeTicket(); return true
            default:
                if mods.contains(.command), !["a", "c", "v", "x", "z", "q", "w"].contains(e.charactersIgnoringModifiers), key != kVK_Delete { return true }
            }
        }
        let labelling = switch model.screen { case .label, .name, .newTicket: true; default: false }
        if mods == .command, !(labelling && key == kVK_Delete) {
            if key == kVK_Delete { return model.act(shortcut: "⌘⌫") }
            if let c = e.charactersIgnoringModifiers?.uppercased(), ["B", "D", "G", "T", "O", "R", "L"].contains(c) { _ = model.act(shortcut: "⌘\(c)"); return true }
            switch e.charactersIgnoringModifiers {
            case "k": model.toggleSearch(); return true
            case "j": model.jump(); return true
            case "s": model.toggleShell(); return true
            case "n": model.newChat(); return true
            case "f" where model.screen == .list: if model.searchAnswers == nil { model.search() } else { model.nextMatch() }; return true
            case "p": togglePin(); return true
            case "e": model.toggleList(); return true
            case "w": hide(); return true
            case ",": showSettings(); return true
            case "+", "=": model.fontSize += 1; return true
            case "-": model.fontSize -= 1; return true
            case "0": model.fontSize = 13; return true
            case let c?:
                if model.screen == .list, let n = Int(c), (1...9).contains(n) { model.openRow(n - 1); return true }
            default: break
            }
        }
        if mods == [.command, .shift], model.screen == .list, key == kVK_Delete { model.askToCleanUp(); return true }
        if mods == [.command, .shift], !labelling, e.charactersIgnoringModifiers?.lowercased() == "n" { model.nameTicket(); return true }
        if mods == [.command, .shift], inConversation, e.charactersIgnoringModifiers?.lowercased() == "s" { model.nextShell(); return true }
        if mods == [.command, .shift], inConversation, e.charactersIgnoringModifiers?.lowercased() == "f" { model.toggleFullShell(); return true }
        switch model.screen {
        case .list:
            // Enter and the arrows belong to an input method while it's composing
            if (panel.firstResponder as? NSTextInputClient)?.hasMarkedText() == true { return false }
            switch key {
            case kVK_Escape: if model.searchAnswers != nil { model.leaveSearch() } else if !model.query.isEmpty { model.query = "" } else if model.sent != nil { model.dropSent() } else { hide() }; return true
            case kVK_Tab: model.attach(model.highlighted); return true
            case kVK_ANSI_V where mods == .command: return model.paste(from: .general)
            case kVK_DownArrow where mods == .command && model.searchAnswers != nil: model.readMore(); return true
            case kVK_DownArrow: model.move(1); return true
            case kVK_UpArrow: model.move(-1); return true
            case kVK_Return, kVK_ANSI_KeypadEnter:
                if mods == .command { model.newChat(model.newChatTitle) } else { model.openRow(model.highlighted) }
                return true
            default: return false
            }
        case .label, .name, .newTicket: return false
        case .elsewhere(let t, let app):
            switch key {
            case kVK_Escape: model.show(.list); return true
            case kVK_Return, kVK_ANSI_KeypadEnter: model.showElsewhere(t, app: app); return true
            default: return false
            }
        case .conversation(let id):
            guard let s = model.sessions[id] else { return false }
            // The rest is about Claude
            if let shell = model.shell, panel.firstResponder === shell.terminal { return false }
            if !s.running {
                if key == kVK_Return { model.open(id); return true }
                return false
            }
            // A new line in Claude's prompt
            if key == kVK_Return, mods == .shift { s.terminal.send(txt: "\u{1b}\r"); return true }
            // Claude reads a copied picture itself, on ⌃V
            if mods == .command, e.charactersIgnoringModifiers == "v" {
                let pb = NSPasteboard.general
                if pb.string(forType: .string) == nil, pb.canReadObject(forClasses: [NSImage.self]) {
                    s.terminal.send(txt: "\u{16}")
                    return true
                }
            }
            return false
        }
    }
}
