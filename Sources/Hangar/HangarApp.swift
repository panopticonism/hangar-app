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

    static func main() {
        // Run by Claude Code, not by you: see Hook
        let args = CommandLine.arguments
        if args.count == 3, args[1] == "hook" {
            if let ticket = ProcessInfo.processInfo.environment["HANGAR_TICKET"], !ticket.isEmpty {
                Hook.record(args[2], ticket: ticket, input: FileHandle.standardInput.readDataToEndOfFile(), paths: .current)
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
        let icon = Bundle.main.image(forResource: "menubar") ?? NSImage(systemSymbolName: "square.stack", accessibilityDescription: nil)
        icon?.size = NSSize(width: 18, height: 18)
        icon?.isTemplate = true
        statusItem.button?.image = icon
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
        HotKey.register()
        model.start()
        panel.show()
        #if DEBUG
        SelfTest.run(panel: panel.window, model: model, statusItem: statusItem)
        #endif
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
        model.stopAll()
        return .terminateNow
    }

    private func showCount() {
        let waiting = model.threads.filter { $0.state == .needsInput }.count
        statusItem.button?.title = waiting > 0 ? " \(waiting)" : ""
        statusItem.button?.toolTip = waiting > 0 ? "\(waiting) waiting on you" : "Hangar (right-click for settings)"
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
        let projects = NSMenu()
        for dir in model.roots {
            let it = item((dir as NSString).lastPathComponent, #selector(pickProject(_:)))
            it.representedObject = dir
            it.toolTip = dir
            it.state = dir == model.project ? .on : .off
            projects.addItem(it)
        }
        if !model.roots.isEmpty { projects.addItem(.separator()) }
        projects.addItem(item("Add Project…", #selector(addProject)))
        for dir in model.roots where model.canRemoveProject(dir) {
            let it = item("Remove “\((dir as NSString).lastPathComponent)” From Hangar", #selector(removeProject(_:)))
            it.representedObject = dir
            projects.addItem(it)
        }
        let project = NSMenuItem(title: "New Chats Go In", action: nil, keyEquivalent: "")
        project.submenu = projects
        menu.addItem(project)
        let shortcuts = NSMenu()
        for (i, k) in HotKey.choices.enumerated() {
            let it = item(k.label, #selector(pickShortcut(_:)))
            it.tag = i
            it.state = i == HotKey.selected ? .on : .off
            shortcuts.addItem(it)
        }
        let sub = NSMenuItem(title: HotKey.failed ? "Shortcut (in use by another app)" : "Shortcut", action: nil, keyEquivalent: "")
        sub.submenu = shortcuts
        menu.addItem(sub)
        let editors = NSMenu()
        for e in Editor.installed {
            let it = item(e.name, #selector(pickEditor(_:)))
            it.representedObject = e.id
            it.state = e.id == Editor.current?.id ? .on : .off
            editors.addItem(it)
        }
        let editor = NSMenuItem(title: "Editor", action: nil, keyEquivalent: "")
        editor.submenu = editors
        menu.addItem(editor)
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
        open.message = "Pick a repo, or the folder your repos are in."
        open.prompt = "Add Project"
        NSApp.activate()
        open.begin { [weak self] answer in
            MainActor.assumeIsolated {
                if answer == .OK, let url = open.url { picked(url) }
                self?.panel.show()
            }
        }
    }

    @objc private func pickProject(_ sender: NSMenuItem) { if let dir = sender.representedObject as? String { model.pickProject(dir) } }
    @objc private func addProject() { model.addProject() }
    @objc private func removeProject(_ sender: NSMenuItem) { if let dir = sender.representedObject as? String { model.removeProject(dir) } }
    @objc private func openPanel() { panel.show() }
    @objc private func pickShortcut(_ sender: NSMenuItem) { HotKey.selected = sender.tag; HotKey.register() }
    @objc private func pickEditor(_ sender: NSMenuItem) { UserDefaults.standard.set(sender.representedObject as? String, forKey: "editor") }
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
