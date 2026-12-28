import Foundation

/// What was said in the conversations Hangar has, for searching. Read once, then only what's new.
public actor Talk {
    private struct Read { var upTo: UInt64 = 0; var said: [String] = [] }
    private var read: [String: Read] = [:]

    public init() {}

    public struct Match: Sendable, Equatable { public var thread: String, line: String }

    /// The latest message with all the words, per conversation.
    public func search(_ query: String, in threads: [Thread], paths: Paths) -> [Match] {
        let words = Search.fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        return threads.sorted { $0.at > $1.at }.compactMap { t in
            guard !Task.isCancelled, let s = t.session else { return nil }
            let said = catchUp(paths.transcript(session: s, folder: t.folder))
            return said.last { m in words.allSatisfy { m.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil } }
                .map { Match(thread: t.id, line: Self.excerpt($0, around: words[0])) }
        }
    }

    private func catchUp(_ file: URL) -> [String] {
        guard let h = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? h.close() }
        var r = read[file.path] ?? Read()
        let size = (try? h.seekToEnd()) ?? 0
        if size < r.upTo { r = Read() }
        try? h.seek(toOffset: r.upTo)
        var rest = Data()
        while let d = try? h.read(upToCount: 1 << 22), !d.isEmpty {
            rest.append(d)
            // A line still being written is read next time
            guard let end = rest.lastIndex(of: UInt8(ascii: "\n")) else { continue }
            let whole = rest[rest.startIndex...end]
            r.said += whole.split(separator: UInt8(ascii: "\n")).compactMap { Self.said(Data($0)) }
            r.upTo += UInt64(whole.count)
            rest = Data(rest[(end + 1)...])
        }
        read[file.path] = r
        return r.said
    }

    /// Yours and Claude's words, not what tools said or Claude Code added.
    static func said(_ line: Data) -> String? {
        guard line.range(of: Data(#""type":"user""#.utf8)) != nil || line.range(of: Data(#""type":"assistant""#.utf8)) != nil,
              let j = try? JSONSerialization.jsonObject(with: line) as? [String: Any], ["user", "assistant"].contains(j["type"] as? String),
              j["isMeta"] as? Bool != true, j["isSidechain"] as? Bool != true, j["isCompactSummary"] as? Bool != true else { return nil }
        let content = (j["message"] as? [String: Any])?["content"]
        let parts = (content as? String).map { [$0] } ?? (content as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }
        let text = parts.filter { !$0.hasPrefix("<system-reminder>") && !$0.hasPrefix("<local-command") && !$0.hasPrefix("<command-") }.joined(separator: "\n")
        return text.isEmpty ? nil : text
    }

    /// One line with the word near its start.
    static func excerpt(_ s: String, around word: String) -> String {
        let one = s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard let r = one.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) else { return String(one.prefix(160)) }
        var from = one.index(r.lowerBound, offsetBy: -40, limitedBy: one.startIndex) ?? one.startIndex
        if from > one.startIndex, let space = one[from..<r.lowerBound].firstIndex(of: " ") { from = one.index(after: space) }
        return (from > one.startIndex ? "… " : "") + one[from...].prefix(160)
    }
}
