import AppKit
import HangarCore

/// The editor changes and folders open in: the one you picked, else the one the extension runs in, else
/// the first one installed.
struct Editor {
    let id: String
    let name: String
    let url: URL

    private static let known = ["com.vscodium", "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "dev.zed.Zed",
                                "com.jetbrains.intellij", "com.jetbrains.WebStorm", "com.jetbrains.pycharm", "com.sublimetext.4", "com.apple.dt.Xcode"]

    static var installed: [Editor] {
        known.compactMap { id in NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { Editor(id: id, name: $0.deletingPathExtension().lastPathComponent, url: $0) } }
    }

    static var current: Editor? {
        let all = installed
        let picked = UserDefaults.standard.string(forKey: "editor")
        let extensionApp = ThreadStore().editorStatus()?.app
        return all.first { $0.id == picked } ?? all.first { $0.url.path == extensionApp } ?? all.first
    }

    /// Hangar's panel never makes Hangar the active app, so macOS won't let the editor come forward by itself.
    @MainActor func focus() {
        let c = NSWorkspace.OpenConfiguration()
        c.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: c)
    }

    /// The command VS Code and its relatives come with. Only it opens a folder and a file in one window,
    /// or compares two files.
    private var tool: URL? {
        let bin = url.appending(path: "Contents/Resources/app/bin")
        return (try? FileManager.default.contentsOfDirectory(atPath: bin.path))?.sorted().first { !$0.contains("tunnel") }.map { bin.appending(path: $0) }
    }

    var compares: Bool { tool != nil }

    /// The folder, with a tab per changed file that shows it before and after. The first one ends up in front.
    /// Returns what went wrong, if anything.
    @MainActor func compare(_ pairs: [Changes.Pair], in dir: String) async -> String? {
        guard let tool else { return nil }
        let again = pairs.count > 1 ? pairs.prefix(1) : []
        let calls = [[dir]] + (pairs + again).map { ["--reuse-window", "--diff", $0.before, $0.after] }
        for (i, args) in calls.enumerated() {
            if let why = await Self.run(tool, args) { return why }
            if i == 0 { focus() }
        }
        return nil
    }

    @MainActor func open(_ paths: [String], failed: @escaping @MainActor (String) -> Void) {
        if let tool {
            Task { if let why = await Self.run(tool, paths) { failed(why) } else { focus() } }
            return
        }
        NSWorkspace.shared.open(paths.map { URL(filePath: $0) }, withApplicationAt: url, configuration: .init()) { _, error in
            guard let message = error?.localizedDescription else { return }
            Task { @MainActor in failed(message) }
        }
    }

    /// Returns what went wrong, if anything.
    private static func run(_ tool: URL, _ args: [String]) async -> String? {
        await withCheckedContinuation { done in
            let p = Process()
            p.executableURL = tool
            p.arguments = args
            p.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("VSCODE_") && !$0.key.hasPrefix("ELECTRON_") }
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { done.resume(returning: $0.terminationStatus == 0 ? nil : "it stopped with status \($0.terminationStatus)") }
            do { try p.run() } catch { p.terminationHandler = nil; done.resume(returning: error.localizedDescription) }
        }
    }
}
