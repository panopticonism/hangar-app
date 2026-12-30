import Foundation

/// Where Hangar keeps its state.
public struct Paths: Sendable {
    public let home: URL
    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) { self.home = home }

    /// Yours, or the throwaway one a test names.
    public static var current: Paths {
        ProcessInfo.processInfo.environment["HANGAR_HOME"].map { Paths(home: URL(filePath: $0)) } ?? Paths()
    }

    public var isReal: Bool { home.path == FileManager.default.homeDirectoryForCurrentUser.path }

    public var data: URL { home.appending(path: "Library/Application Support/Hangar") }
    public var chats: URL { data.appending(path: "chats") }
    public var reviews: URL { data.appending(path: "reviews") }
    /// Tickets started before they had a repo, and the branches each Claude made.
    public var work: URL { data.appending(path: "work") }
    /// The commands that are making worktrees right now.
    public var making: URL { data.appending(path: "making") }
    /// What each Claude is doing, from its hooks.
    public var status: URL { data.appending(path: "status") }
    public var prompts: URL { data.appending(path: "prompts") }
    public var changes: URL { data.appending(path: "changes") }
    /// Pictures and long texts you sent from other apps.
    public var sent: URL { data.appending(path: "sent") }
    public var names: URL { data.appending(path: "names.json") }
    public var labels: URL { data.appending(path: "labels.json") }
    public var settings: URL { data.appending(path: "settings.json") }

    /// Claude Code names a folder's history after its path, with everything but letters and digits as "-".
    public func transcript(session: String, folder: String) -> URL {
        let slug = String(folder.utf16.map { u in
            let c = Character(UnicodeScalar(u) ?? "-")
            return c.isASCII && (c.isLetter || c.isNumber) ? c : "-"
        })
        return home.appending(path: ".claude/projects/\(slug)/\(session).jsonl")
    }
}

func jsonRecords<T: Decodable>(_ type: T.Type, in dir: URL) -> [T] {
    let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
    return files.filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasPrefix(".") }
        .compactMap { try? JSONDecoder().decode(T.self, from: Data(contentsOf: $0)) }
}
