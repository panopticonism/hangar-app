import Foundation

/// Where Hangar keeps its state. The VS Code extension uses the same files.
public struct Paths: Sendable {
    public let home: URL
    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) { self.home = home }

    /// Yours, or the throwaway one a test names.
    public static var current: Paths {
        ProcessInfo.processInfo.environment["HANGAR_HOME"].map { Paths(home: URL(filePath: $0)) } ?? Paths()
    }

    public var isReal: Bool { home.path == FileManager.default.homeDirectoryForCurrentUser.path }

    public var cache: URL { home.appending(path: ".cache/hangar") }
    public var chats: URL { cache.appending(path: "chats") }
    public var drafts: URL { cache.appending(path: "drafts") }
    public var reviews: URL { cache.appending(path: "reviews") }
    public var epics: URL { cache.appending(path: "epics") }
    public var agents: URL { cache.appending(path: "agents") }
    public var prompts: URL { cache.appending(path: "prompts") }
    public var status: URL { cache.appending(path: "status.json") }
    public var labels: URL { home.appending(path: ".local/share/hangar/labels.json") }
    public var claudeSettings: URL { home.appending(path: ".claude/settings.json") }
    /// Made by the extension, for links only Hangar can send it.
    public var linkKey: URL { home.appending(path: ".local/share/hangar/link-key") }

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
