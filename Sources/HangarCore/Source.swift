import Foundation

/// An MCP server that's set up in Claude Code. Its address and secrets stay there and are read when needed.
public struct Server: Sendable, Equatable {
    enum Kind: Equatable { case http(URL, [String: String]), command(String, [String], [String: String]) }
    public var name: String
    var kind: Kind

    /// Yours, and the start folder's own. Not the ones a repo brings along: nobody has approved those here.
    public static func all(_ paths: Paths, start: String?, environment: [String: String] = ProcessInfo.processInfo.environment) -> [Server] {
        guard let data = try? Data(contentsOf: paths.home.appending(path: ".claude.json")),
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let own = start.flatMap { ((j["projects"] as? [String: Any])?[$0] as? [String: Any])?["mcpServers"] as? [String: Any] } ?? [:]
        return ((j["mcpServers"] as? [String: Any]) ?? [:]).merging(own) { $1 }
            .compactMap { Server(name: $0, $1 as? [String: Any] ?? [:], environment) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    init?(name: String, _ j: [String: Any], _ env: [String: String]) {
        func filled(_ s: String) -> String {
            s.replacing(#/\$\{([A-Za-z_][A-Za-z0-9_]*)(?::-([^}]*))?\}/#) { env[String($0.1)] ?? $0.2.map(String.init) ?? "" }
        }
        func values(_ key: String) -> [String: String] { (j[key] as? [String: String] ?? [:]).mapValues(filled) }
        self.name = name
        switch j["type"] as? String ?? (j["command"] == nil ? "http" : "stdio") {
        case "http":
            guard let url = (j["url"] as? String).flatMap({ URL(string: filled($0)) }), ["http", "https"].contains(url.scheme) else { return nil }
            kind = .http(url, values("headers"))
        case "stdio":
            guard let c = j["command"] as? String, !c.isEmpty else { return nil }
            kind = .command(filled(c), (j["args"] as? [String] ?? []).map(filled), values("env"))
        default: return nil
        }
    }
}

/// Something a server found.
public struct Found: Sendable, Equatable, Identifiable {
    public var id: String
    public var source: String
    public var title: String
    /// The folder it's in, when its name is a path.
    public var folder = ""
    public var line: String
    /// What the server calls it, and its address there.
    public var name = "", uri = ""
    /// When it's from, and where it opens, if the server says so.
    public var date: Date?
    public var url: URL?
    /// What a Claude gets.
    public var text: String
}

/// A conversation with one MCP server.
public actor Source {
    public nonisolated let server: Server
    private var ready = false
    private var next = 0
    private var tools: [[String: Any]]?
    // Over HTTP
    private var session: String?
    private lazy var web = URLSession(configuration: .ephemeral, delegate: StayPut(), delegateQueue: nil)
    // As a program of its own
    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var waiting: [Int: CheckedContinuation<[String: Any], Error>] = [:]

    public init(_ server: Server) { self.server = server }

    public func stop() { ended(process); process = nil }

    /// The tool it searches with, and what that calls the words to look for: only one that says it changes nothing.
    public func searchTool() async throws -> SearchTool {
        let tools = try await call("tools/list")["tools"] as? [[String: Any]] ?? []
        self.tools = tools
        guard let t = Self.pick(tools) else { throw Problem(text: "\(server.name) has no search Hangar can use.") }
        return t
    }

    public struct SearchTool: Codable, Sendable, Equatable { public var name: String, argument: String }

    static func pick(_ tools: [[String: Any]]) -> SearchTool? {
        tools.compactMap { t -> (SearchTool, Int)? in
            guard let name = t["name"] as? String, (t["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool == true,
                  let schema = t["inputSchema"] as? [String: Any], let properties = schema["properties"] as? [String: Any],
                  let argument = ["query", "q", "search", "text", "keywords"].first(where: { (properties[$0] as? [String: Any])?["type"] as? String == "string" }),
                  Set(schema["required"] as? [String] ?? []).isSubset(of: [argument]) else { return nil }
            let n = name.lowercased()
            return n.contains("search") ? (SearchTool(name: name, argument: argument), n.hasPrefix("search") ? 0 : 1) : nil
        }.min { $0.1 < $1.1 }?.0
    }

    public func search(_ query: String, with tool: SearchTool) async throws -> [Found] {
        let r = try await call("tools/call", ["name": tool.name, "arguments": [tool.argument: query]])
        let content = r["content"] as? [[String: Any]] ?? []
        guard r["isError"] as? Bool != true else { throw Problem(text: "\(server.name) couldn't search.") }
        return Self.found(content, source: server.name)
    }

    /// The tool that opens what the search tool finds: search_notes has read_note, search has fetch.
    static func reader(_ tools: [[String: Any]], for search: SearchTool) -> (tool: SearchTool, inParts: Bool)? {
        func parts(_ s: String) -> [String] { s.lowercased().split { !$0.isLetter && !$0.isNumber }.map { $0.hasSuffix("s") ? String($0.dropLast()) : String($0) } }
        let of = parts(search.name).filter { $0 != "search" }, verbs = ["read", "get", "fetch", "open"]
        for t in tools {
            guard let name = t["name"] as? String, (t["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool == true,
                  let schema = t["inputSchema"] as? [String: Any], let properties = schema["properties"] as? [String: [String: Any]],
                  let required = schema["required"] as? [String], required.count == 1, ["path", "id", "uri", "url", "name"].contains(required[0]),
                  properties[required[0]]?["type"] as? String == "string" else { continue }
            let p = parts(name)
            guard p.contains(where: verbs.contains), p.filter({ !verbs.contains($0) }) == of else { continue }
            return (SearchTool(name: name, argument: required[0]), properties["offset"]?["type"] as? String == "integer")
        }
        return nil
    }

    /// What's behind a result, or its next part. Nil when the server has no way to open it.
    public func read(_ f: Found, foundWith search: SearchTool, from offset: Int? = nil) async throws -> String? {
        if tools == nil { tools = try await call("tools/list")["tools"] as? [[String: Any]] ?? [] }
        guard let (tool, inParts) = Self.reader(tools ?? [], for: search), offset == nil || inParts else { return nil }
        var arguments: [String: Any] = [tool.argument: ["uri", "url"].contains(tool.argument) || f.name.isEmpty ? f.uri : f.name]
        if let offset { arguments["offset"] = offset }
        let r = try await call("tools/call", ["name": tool.name, "arguments": arguments])
        guard r["isError"] as? Bool != true else { throw Problem(text: "\(server.name) couldn't open it.") }
        return (r["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n\n")
    }

    /// A link is a result of its own. Without any, everything it says is one.
    static func found(_ content: [[String: Any]], source: String) -> [Found] {
        func line(_ s: String) -> String { String(s.trimmingCharacters(in: CharacterSet(charactersIn: "#*-• \t")).prefix(300)) }
        let links = content.filter { $0["type"] as? String == "resource_link" }.compactMap { c -> Found? in
            guard let uri = c["uri"] as? String, let title = c["title"] as? String ?? c["name"] as? String else { return nil }
            let about = c["description"] as? String ?? ""
            // A file could be a program, and opening it would run it
            let url = URL(string: uri).flatMap { ["file", nil].contains($0.scheme?.lowercased()) ? nil : $0 }
            let date = ((c["annotations"] as? [String: Any])?["lastModified"] as? String).flatMap { try? Date($0, strategy: .iso8601) }
            let name = c["name"] as? String ?? ""
            let folder = c["title"] is String && !name.contains("://") ? name.split(separator: "/").dropLast().joined(separator: "/") : ""
            return Found(id: "\(source):\(uri)", source: source, title: line(title), folder: line(folder), line: line(about.split(separator: "\n").first.map(String.init) ?? ""), name: name, uri: uri, date: date, url: url,
                         text: [title, uri, about].filter { !$0.isEmpty }.joined(separator: "\n"))
        }
        if !links.isEmpty { return links }
        let text = content.compactMap { $0["text"] as? String }.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = text.split(separator: "\n").map { line(String($0)) }.filter { !$0.isEmpty }
        // "No notes match …", "Nothing matches …"
        guard let first = lines.first, lines.count > 1 || !["no ", "nothing ", "0 "].contains(where: first.lowercased().hasPrefix) else { return [] }
        return [Found(id: "\(source):", source: source, title: first, line: lines.dropFirst().prefix(2).joined(separator: "  "), text: text)]
    }

    // MARK: JSON-RPC

    private func call(_ method: String, _ params: [String: Any] = [:]) async throws -> [String: Any] {
        if case .command = server.kind, process?.isRunning != true { ready = false }
        if !ready {
            _ = try await send("initialize", ["protocolVersion": "2025-06-18", "capabilities": [String: Any](), "clientInfo": ["name": "hangar", "version": "1"]])
            try await tell("notifications/initialized")
            ready = true
        }
        do { return try await send(method, params) } catch {
            // It may have forgotten who we are
            ready = false; session = nil
            throw error
        }
    }

    private func send(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        next += 1
        let id = next
        let message = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "method": method, "params": params], options: .withoutEscapingSlashes)
        let answer: [String: Any]
        switch server.kind {
        case .http(let url, let headers): answer = try await post(message, id: id, to: url, headers)
        case .command: answer = try await write(message, id: id)
        }
        if let r = answer["result"] as? [String: Any] { return r }
        throw Problem(text: "\(server.name) couldn't answer.")
    }

    private func tell(_ method: String) async throws {
        let message = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "method": method], options: .withoutEscapingSlashes)
        switch server.kind {
        case .http(let url, let headers): _ = try await post(message, id: nil, to: url, headers)
        case .command: try input?.write(contentsOf: message + Data("\n".utf8))
        }
    }

    private func post(_ body: Data, id: Int?, to url: URL, _ headers: [String: String]) async throws -> [String: Any] {
        var r = URLRequest(url: url, timeoutInterval: 8)
        r.httpMethod = "POST"
        r.httpBody = body
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if ready || id == nil { r.setValue("2025-06-18", forHTTPHeaderField: "MCP-Protocol-Version") }
        if let session { r.setValue(session, forHTTPHeaderField: "Mcp-Session-Id") }
        let bytes: URLSession.AsyncBytes, response: URLResponse
        do { (bytes, response) = try await web.bytes(for: r) } catch is CancellationError { throw CancellationError() } catch let e as URLError where e.code == .cancelled { throw CancellationError() } catch {
            throw Problem(text: "\(server.name) can't be reached.")
        }
        guard let h = response as? HTTPURLResponse else { throw Problem(text: "\(server.name) can't be reached.") }
        if [401, 403].contains(h.statusCode) { throw Problem(text: "\(server.name) wants you to sign in, which only works in Claude Code.") }
        guard (200..<300).contains(h.statusCode) else { throw Problem(text: "\(server.name) answered with an error (\(h.statusCode)).") }
        if let s = h.value(forHTTPHeaderField: "Mcp-Session-Id") { session = s }
        guard let id else { return [:] }
        let isStream = h.value(forHTTPHeaderField: "Content-Type")?.contains("text/event-stream") == true
        var all = "", size = 0
        for try await line in bytes.lines {
            size += line.utf8.count
            guard size < 4_000_000 else { break }
            guard isStream else { all += line + "\n"; continue }
            guard line.hasPrefix("data:") else { continue }
            if let j = Self.object(Data(line.dropFirst(5).utf8)), j["id"] as? Int == id { return j }
        }
        guard let j = Self.object(Data(all.utf8)) else { throw Problem(text: "\(server.name) didn't answer.") }
        return j
    }

    private static func object(_ d: Data) -> [String: Any]? { try? JSONSerialization.jsonObject(with: d) as? [String: Any] }

    private func write(_ message: Data, id: Int) async throws -> [String: Any] {
        if process?.isRunning != true { try launch() }
        let timer = Task { try await Task.sleep(for: .seconds(15)); fail(id, Problem(text: "\(server.name) didn't answer.")) }
        defer { timer.cancel() }
        return try await withCheckedThrowingContinuation { c in
            waiting[id] = c
            do { try input?.write(contentsOf: message + Data("\n".utf8)) } catch { fail(id, Problem(text: "\(server.name) stopped.")) }
        }
    }

    private func fail(_ id: Int, _ e: Error) { waiting.removeValue(forKey: id)?.resume(throwing: e) }

    private func launch() throws {
        guard case .command(let command, let args, let env) = server.kind else { return }
        let p = Process(), i = Pipe(), o = Pipe()
        // A login shell, for the PATH you have in a terminal
        p.executableURL = URL(filePath: "/bin/zsh")
        p.arguments = ["-l", "-c", #"exec "$@""#, "hangar", command] + args
        p.environment = Launch.environment(from: ProcessInfo.processInfo.environment, name: "").filter { $0.key != Running.marker }.merging(env) { $1 }
        p.standardInput = i
        p.standardOutput = o
        p.standardError = FileHandle.nullDevice
        // Writing to one that has just stopped would otherwise end Hangar too
        _ = fcntl(i.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        p.terminationHandler = { [weak self] p in Task { await self?.ended(p) } }
        let (chunks, feed) = AsyncStream.makeStream(of: Data.self)
        o.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; feed.finish() } else { feed.yield(d) }
        }
        do { try p.run() } catch { throw Problem(text: "\(server.name) didn't start.") }
        process = p
        input = i.fileHandleForWriting
        buffer = Data()
        Task { [weak self] in for await d in chunks { await self?.heard(d) } }
    }

    private func heard(_ d: Data) {
        buffer.append(d)
        while let end = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            let line = Data(buffer[buffer.startIndex..<end])
            buffer = Data(buffer[(end + 1)...])
            if let j = Self.object(line), let id = j["id"] as? Int, j["method"] == nil { waiting.removeValue(forKey: id)?.resume(returning: j) }
        }
    }

    private func ended(_ p: Process?) {
        guard let p, p === process else { return }
        if p.isRunning { p.terminate() }
        for id in waiting.keys { fail(id, Problem(text: "\(server.name) stopped.")) }
        ready = false
    }
}

/// Doesn't follow a server elsewhere, with your token along.
private final class StayPut: NSObject, URLSessionTaskDelegate {
    func urlSession(_: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest _: URLRequest) async -> URLRequest? { nil }
}
