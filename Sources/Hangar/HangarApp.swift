import AppKit
import HangarCore
import ServiceManagement

@main
@MainActor
final class HangarApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private static let delegate = HangarApp()
    private let model = AppModel()
    private lazy var panel = PanelController(model: model)
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private let icon = Bundle.main.image(forResource: "menubar") ?? NSImage(systemSymbolName: "square.stack", accessibilityDescription: nil)
    /// Without what's inside, for the door to light up.
    private let litIcon = Bundle.main.image(forResource: "menubar-lit")
    private let door = Door()
    /// The last active app besides Hangar.
    private var lastApp: NSRunningApplication?

    static func main() {
        // Run by Claude Code, not by you: see Hook
        let args = CommandLine.arguments
        if args.count == 3, args[1] == "hook" {
            if let thread = ProcessInfo.processInfo.environment[Running.marker], !thread.isEmpty {
                Hook.record(args[2], thread: thread, input: FileHandle.standardInput.readDataToEndOfFile(), paths: .current)
            }
            return
        }
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        NSApp.mainMenu = mainMenu()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        for i in [icon, litIcon] { i?.size = NSSize(width: 18, height: 18); i?.isTemplate = true }
        statusItem.button?.image = icon
        door.isHidden = true
        statusItem.button?.addSubview(door)
        statusItem.button?.imagePosition = .imageLeading
        statusItem.button?.setAccessibilityLabel("Hangar")
        statusItem.button?.target = self
        statusItem.button?.action = #selector(clickedIcon)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        menu.delegate = self
        model.onChange = { [weak self] in self?.showCount() }
        panel.showSettings = { [weak self] in self?.openSettings() }
        model.askForFolder = { [weak self] in self?.askForFolder($0) }
        HotKey.onPress = { [weak self] in self?.panel.toggle() }
        HotKey.onSend = { [weak self] in self?.openWithCopy(.general) }
        HotKey.register()
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.watchCopies(.general) } }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        lastApp = NSWorkspace.shared.frontmostApplication
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { if let app, app != .current { self?.lastApp = app } }
        }
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        model.begin()
        panel.show()
        #if DEBUG
        SelfTest.copied = { [weak self] in self?.openWithCopy($0) }
        SelfTest.run(panel: panel.window, model: model, statusItem: statusItem)
        #endif
    }

    /// The last copy, and the app that was in front then. Looks only at how many copies there have been, not at what they are.
    private var copy: (count: Int, app: String?, at: Date?) = (NSPasteboard.general.changeCount, nil, nil)

    private func watchCopies(_ pb: NSPasteboard) {
        guard pb.changeCount != copy.count else { return }
        let app = NSWorkspace.shared.frontmostApplication
        copy = (pb.changeCount, app == .current ? nil : app?.localizedName, Date())
    }

    /// Brings what you last copied, or says why it can't.
    func openWithCopy(_ pb: NSPasteboard) {
        watchCopies(pb)
        // Password managers mark what they copy
        let secret = pb.types?.contains { ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"].contains($0.rawValue) } == true
        var s = secret ? nil : Sent(pb, app: copy.app, paths: .current)
        s?.copied = copy.at
        if let s { model.receive(s) }
        panel.show()
        if s == nil { model.problem = secret ? "The app you copied from marked that as private, so it wasn't pasted." : "Nothing to paste. Copy something first (⌘C), then press \(HotKey.sendLabel)." }
    }

    /// "Send to Hangar" in every app's Services menu: see Info.plist.
    @objc func sendToHangar(_ pb: NSPasteboard, userData _: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        // macOS has made Hangar the active app by now
        guard let s = Sent(pb, app: lastApp?.localizedName, paths: .current) else {
            error.pointee = "Nothing Hangar can use is selected."
            return
        }
        model.receive(s)
        panel.show()
        panel.returnTo = lastApp
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        panel.show()
        return false
    }

    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        let busy = model.threads.filter { model.sessions[$0.id]?.running == true && [.working, .needsInput].contains($0.state) }
        if !busy.isEmpty {
            let alert = NSAlert()
            alert.messageText = busy.count == 1 ? "A Claude is still working. Quit anyway?" : "\(busy.count) Claudes are still working. Quit anyway?"
            alert.informativeText = busy.map(\.title).joined(separator: "\n") + "\n\nQuitting stops them. Their conversations are kept and resume when you open them again."
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate()
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        }
        let shells = model.busyShells
        if busy.isEmpty, !shells.isEmpty {
            let alert = NSAlert()
            alert.messageText = "A command is still running in a terminal. Quit anyway?"
            alert.informativeText = shells.map(\.title).joined(separator: "\n") + "\n\nQuitting stops it."
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate()
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        }
        model.stopAll()
        return .terminateNow
    }

    private func showCount() {
        let waiting = model.threads.filter { $0.state == .needsInput }.count
        let ready = model.threads.filter { $0.ready && $0.state != .needsInput }.count
        guard let b = statusItem.button else { return }
        let lit = waiting + ready > 0
        b.image = lit ? litIcon ?? icon : icon
        b.title = lit ? " \(waiting + ready)" : ""
        let what = [waiting > 0 ? "\(waiting) waiting on you" : nil, ready > 0 ? "\(ready) ready for you" : nil].compactMap { $0 }.joined(separator: ", ")
        b.toolTip = lit ? what : "Hangar (right-click for settings)"
        b.setAccessibilityLabel(lit ? "Hangar, \(what)" : "Hangar")
        door.color = waiting > 0 ? .systemOrange : .systemGreen
        door.isHidden = !lit
        b.layoutSubtreeIfNeeded()
        door.frame = (b.cell as? NSButtonCell)?.imageRect(forBounds: b.bounds) ?? .zero
    }

    /// The icon's lit doorway. The icon itself is a template, which macOS colours to suit the menu bar.
    private final class Door: NSView {
        var color = NSColor.systemGreen { didSet { needsDisplay = true } }
        override var isFlipped: Bool { true }
        override func hitTest(_: NSPoint) -> NSView? { nil }
        override func draw(_: NSRect) {
            let u = bounds.width / 24
            let p = NSBezierPath()
            p.move(to: NSPoint(x: 7 * u, y: 21.5 * u))
            p.line(to: NSPoint(x: 7 * u, y: 13 * u))
            p.appendArc(withCenter: NSPoint(x: 12 * u, y: 13 * u), radius: 5 * u, startAngle: 180, endAngle: 0, clockwise: false)
            p.line(to: NSPoint(x: 17 * u, y: 21.5 * u))
            p.close()
            color.setFill()
            p.fill()
        }
    }

    // MARK: Menus

    /// A click opens Hangar; a right-click, or one with ⌃, its settings.
    @objc private func clickedIcon() {
        guard let e = NSApp.currentEvent, e.type == .rightMouseUp || e.modifierFlags.contains(.control) else { panel.toggleFromMenuBar(); return }
        openSettings()
    }

    private func openSettings() {
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(item("Open Hangar", #selector(openPanel)))
        menu.addItem(.separator())
        let start = item(model.start.map { "Start Folder: \(($0 as NSString).lastPathComponent)" } ?? "Start Folder", #selector(chooseStart))
        start.toolTip = model.start
        menu.addItem(start)
        let shortcuts = NSMenu()
        for (i, k) in HotKey.choices.enumerated() {
            let it = item(k.label, #selector(pickShortcut(_:)))
            it.tag = i
            it.state = i == HotKey.selected ? .on : .off
            shortcuts.addItem(it)
        }
        let sub = NSMenuItem(title: HotKey.failed ? "Open Hangar From Any App (\(HotKey.choices[HotKey.selected].label) is taken by another app)" : "Open Hangar From Any App: \(HotKey.choices[HotKey.selected].label)", action: nil, keyEquivalent: "")
        sub.submenu = shortcuts
        menu.addItem(sub)
        let send = item("Paste Into Hangar From Any App: \(HotKey.sendLabel)\(HotKey.sendFailed ? " (taken by another app)" : "")", #selector(toggleSend))
        send.state = HotKey.sends ? .on : .off
        menu.addItem(send)
        let editors = NSMenu()
        for e in Editor.installed {
            let it = item(e.name, #selector(pickEditor(_:)))
            it.representedObject = e.id
            it.state = e.id == Editor.current?.id ? .on : .off
            editors.addItem(it)
        }
        let editor = NSMenuItem(title: "Open Code In: \(Editor.current?.name ?? "No Editor Found")", action: nil, keyEquivalent: "")
        editor.submenu = editors
        menu.addItem(editor)
        let search = NSMenu()
        for s in model.searchable {
            let it = item(s.name, #selector(pickSource(_:)))
            it.representedObject = s.name
            it.state = s.on ? .on : .off
            search.addItem(it)
        }
        if search.items.isEmpty { search.addItem(NSMenuItem(title: "No MCP servers in Claude Code", action: nil, keyEquivalent: "")) }
        let on = search.items.filter { $0.state == .on }.map(\.title)
        let also = NSMenuItem(title: on.isEmpty ? "Include in Search" : "Include in Search: \(on.joined(separator: ", "))", action: nil, keyEquivalent: "")
        also.submenu = search
        menu.addItem(also)
        let pins = item("Keep Claude's Prompt in View", #selector(togglePinsPrompt))
        pins.state = model.pinsPrompt ? .on : .off
        pins.toolTip = "For conversations you open from now on"
        menu.addItem(pins)
        let login = item("Open at Login", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Hangar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = self
        return i
    }

    private func askForFolder(_ picked: @escaping @MainActor (URL) -> Void) {
        panel.hide()
        let open = NSOpenPanel()
        open.canChooseDirectories = true
        open.canChooseFiles = false
        open.message = "Pick the folder your repos are in, or a single repo."
        open.prompt = "Start Here"
        if let dir = model.start { open.directoryURL = URL(filePath: dir) }
        NSApp.activate()
        open.begin { [weak self] answer in
            MainActor.assumeIsolated {
                if answer == .OK, let url = open.url { picked(url) }
                self?.panel.show()
            }
        }
    }

    @objc private func chooseStart() { model.chooseStart() }
    @objc private func openPanel() { panel.show() }
    @objc private func pickShortcut(_ sender: NSMenuItem) { HotKey.selected = sender.tag; HotKey.register() }
    @objc private func togglePinsPrompt() { model.pinsPrompt.toggle() }
    @objc private func toggleSend() { HotKey.sends.toggle(); HotKey.register() }
    @objc private func pickEditor(_ sender: NSMenuItem) { UserDefaults.standard.set(sender.representedObject as? String, forKey: "editor") }
    @objc private func pickSource(_ sender: NSMenuItem) { if let name = sender.representedObject as? String { model.toggleSource(name) } }
    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch {
            NSApp.activate()
            NSAlert(error: error).runModal()
        }
    }

    /// Never shown, but text fields and the terminal get copy and paste through it.
    private func mainMenu() -> NSMenu {
        let main = NSMenu()
        let app = NSMenuItem(), edit = NSMenuItem()
        app.submenu = NSMenu()
        app.submenu?.addItem(withTitle: "Quit Hangar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        edit.submenu = NSMenu(title: "Edit")
        edit.submenu?.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.submenu?.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.submenu?.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.submenu?.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.submenu?.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(app)
        main.addItem(edit)
        return main
    }
}
