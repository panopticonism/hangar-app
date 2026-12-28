import Foundation

enum Shell {
    struct Result {
        var status: Int32, data: Data, err: String
        var out: String { String(decoding: data, as: UTF8.self) }
    }

    static func run(_ tool: String, _ args: [String], in dir: String? = nil, timeout: TimeInterval? = nil) -> Result? {
        // Apps opened from Finder have neither Homebrew nor ~/.local/bin on their PATH
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var path = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        #if DEBUG
        // A stand-in for gh, for pictures and tests
        if let tools = ProcessInfo.processInfo.environment["HANGAR_TOOLS"] { path.insert(tools, at: 0) }
        #endif
        guard let exe = path.map({ "\($0)/\(tool)" }).first(where: FileManager.default.isExecutableFile) else { return nil }
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = URL(filePath: exe)
        p.arguments = args
        if let dir { p.currentDirectoryURL = URL(filePath: dir) }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = path.joined(separator: ":")
        env["GH_PROMPT_DISABLED"] = "1"
        env["GIT_TERMINAL_PROMPT"] = "0"
        // Looking at a repo must never get in the way of a Claude committing in it
        env["GIT_OPTIONAL_LOCKS"] = "0"
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = err
        guard (try? p.run()) != nil else { return nil }
        // Queues of their own: with a command on every core, the global one has no thread left and they'd all wait forever
        if let timeout { DispatchQueue(label: "timeout").asyncAfter(deadline: .now() + timeout) { if p.isRunning { p.terminate() } } }
        // Both at once: a full pipe nobody reads would stop the tool
        nonisolated(unsafe) var errors = Data()
        let done = DispatchGroup()
        DispatchQueue(label: "errors").async(group: done) { errors = err.fileHandleForReading.readDataToEndOfFile() }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        done.wait()
        p.waitUntilExit()
        return Result(status: p.terminationStatus, data: data, err: String(decoding: errors, as: UTF8.self))
    }

    /// The output, or nil if it failed.
    static func git(_ dir: String, _ args: String...) -> String? {
        run("git", ["-C", dir] + args).flatMap { $0.status == 0 ? $0.out : nil }
    }
}
