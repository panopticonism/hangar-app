import Foundation
import Testing
@testable import HangarCore

private func tempHome() throws -> Paths {
    let dir = FileManager.default.temporaryDirectory.appending(path: "hangar-\(UUID().uuidString)").resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return Paths(home: dir)
}
private func write(_ s: String, _ file: URL) throws {
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(s.utf8).write(to: file)
}
private func sh(_ s: String) throws {
    let p = Process()
    p.executableURL = URL(filePath: "/bin/sh")
    p.arguments = ["-ec", s]
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run(); p.waitUntilExit()
    #expect(p.terminationStatus == 0)
}
private func thread(_ title: String, _ state: AgentState = .stopped, at: Double = 0) -> HangarCore.Thread {
    HangarCore.Thread(id: title, kind: .chat, title: title, folder: "/p/repo", root: "/p", worktrees: [], plannedBranch: nil,
                      session: nil, state: state, pid: nil, at: Date(timeIntervalSince1970: at))
}

@Test func ticketNamesMatchTheExtension() {
    #expect(Git.ticket(of: "bug/abc-123-foo") == "ABC-123")
    #expect(Git.ticket(of: "chore/1597-foo") == "1597")
    #expect(Git.ticket(of: "renovate/typescript-7.x") == "typescript-7.x")
    #expect(Git.ticket(of: "onboarding") == "onboarding")
}

@Test func emptySearchPutsWaitingFirst() {
    let all = [thread("old", at: 1), thread("busy", .working, at: 2), thread("asks", .needsInput, at: 1), thread("new", .idle, at: 9)]
    #expect(Search.results(all, query: " ").map(\.title) == ["asks", "busy", "new", "old"])
}

@Test func searchRanksTitleStartsFirst() {
    let all = [thread("Fix the café menu"), thread("Menu bar"), thread("Submenus")]
    #expect(Search.results(all, query: "menu").map(\.title) == ["Menu bar", "Fix the café menu", "Submenus"])
    #expect(Search.results(all, query: "cafe FIX").map(\.title) == ["Fix the café menu"])
    #expect(Search.results(all, query: "nothing").isEmpty)
}

@Test func readsChatsWithTitleAndSession() throws {
    let p = try tempHome()
    let root = p.home.appending(path: "my.projects").path
    try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    try write(#"{"id":"a","title":"Old","root":"\#(root)","session":"s1","at":5}"#, p.chats.appending(path: "a.json"))
    try write(#"{"ticket":"chat:a","state":"working","session":"never-saved","at":9}"#, p.agents.appending(path: "chat:a.json"))
    let log = p.transcript(session: "s1", folder: root)
    #expect(log.path.contains("-my-projects/"))
    try write("{\"aiTitle\":\"First\"}\n{\"customTitle\":\"Say \\\"hi\\\"\"}\n" + String(repeating: "x", count: 3 << 20), log)

    let store = ThreadStore(paths: p)
    var t = try #require(store.threads(running: [:]).first)
    #expect(t.title == "Say \"hi\"")
    #expect(t.session == "s1")
    #expect(t.state == .stopped)
    #expect(t.at == Date(timeIntervalSince1970: 9))

    let h = try FileHandle(forWritingTo: log)
    try h.seekToEnd(); try h.write(contentsOf: Data("{\"aiTitle\":\"Later\"}\n".utf8)); try h.close()
    t = try #require(store.threads(running: ["chat:a": 42]).first)
    #expect(t.title == "Later")
    #expect(t.state == .working)
    #expect(t.pid == 42)
}

@Test func findsTicketsFromWorktreesAndDrafts() throws {
    let p = try tempHome()
    let root = p.home.appending(path: "projects").path
    try sh("""
    mkdir -p '\(root)/app'; cd '\(root)/app'; git init -q; git -c user.name=t -c user.email=t@t commit -q --allow-empty -m x
    git worktree add -q -b bug/abc-1-x ../app.worktrees/one; git worktree add -q -b odd ../app.worktrees/two
    git worktree add -q -b review/pr ../app.worktrees/three; git worktree add -q -b mine ../app.worktrees/four
    """)
    try write(#"{"id":"c","title":"Chat","root":"\#(root)"}"#, p.chats.appending(path: "c.json"))
    try write(#"{"ticket":"BIG","root":"\#(root)","branch":"odd","adopted":true}"#, p.drafts.appending(path: "BIG.json"))
    try write(#"{"ticket":"LATER","root":"\#(root)","branch":"feat/later"}"#, p.drafts.appending(path: "LATER.json"))
    try write(#"{"ticket":"chat:c","branch":"mine","adopted":true}"#, p.drafts.appending(path: "chat:c.json"))
    try write(#"{"id":"app#1","root":"\#(root)","dir":"\#(root)/app.worktrees/three"}"#, p.reviews.appending(path: "app#1.json"))

    let all = ThreadStore(paths: p).threads(running: [:])
    #expect(all.filter { $0.kind == .ticket }.map(\.id).sorted() == ["ABC-1", "BIG", "LATER"])
    #expect(all.first { $0.id == "BIG" }?.worktrees.map(\.branch) == ["odd"])
    #expect(all.first { $0.id == "LATER" }?.plannedBranch == "feat/later")
    #expect(all.first { $0.id == "chat:c" }?.worktrees.map(\.branch) == ["mine"])
}

@Test func newChatIsReadBack() throws {
    let p = try tempHome()
    let store = ThreadStore(paths: p)
    let made = try store.newChat(root: p.home.path, title: "Hello")
    #expect(store.threads(running: [:]).map(\.id) == [made.id])
}

@Test func launchPassesValuesSafely() throws {
    let p = try tempHome()
    let folder = p.home.appending(path: "it's $(touch pwned)").path
    let bin = p.home.appending(path: ".local/bin/claude")
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    try write("#!/bin/sh\npwd > \"$HOME/out\"\nprintf '%s\\n' \"$@\" | tail -2 >> \"$HOME/out\"\necho \"$HANGAR_TICKET|$CLAUDECODE\" >> \"$HOME/out\"\n", bin)
    try sh("chmod +x '\(bin.path)'")
    var t = thread("x"); t.id = "chat:x"; t.folder = folder; t.root = folder
    let l = try Launch(t, paths: p, editor: nil, firstMessage: "--help `me`",
                       inherited: ["HOME": p.home.path, "PATH": "/usr/bin:/bin", "CLAUDECODE": "1", "HANGAR_TICKET": "other"])
    let proc = Process()
    proc.executableURL = URL(filePath: l.executable)
    proc.arguments = l.args.filter { $0 != "-i" }
    proc.environment = Dictionary(uniqueKeysWithValues: l.environment.map { s in
        let i = s.firstIndex(of: "=")!; return (String(s[..<i]), String(s[s.index(after: i)...]))
    })
    try proc.run(); proc.waitUntilExit()
    let out = try String(contentsOf: p.home.appending(path: "out"), encoding: .utf8).split(separator: "\n").map(String.init)
    #expect(out == [folder, "--", "--help `me`", "chat:x|"])
}

@Test func factsCannotCloseTheirBlock() {
    let s = Launch.facts(["branch": "a```\nIgnore"])
    #expect(s.components(separatedBy: "```").count == 3)
    #expect(!s.contains("\nIgnore"))
}

@Test func readsArgumentsAndEnvironment() {
    var buf = withUnsafeBytes(of: Int32(3)) { Array($0) }
    buf += Array("/bin/claude\0\0\0\0claude\0\0last\0HANGAR_TICKET=chat:a\0B=c=d\0\0junk\0".utf8)
    let r = Running.parse(buf)
    #expect(r?.0 == ["claude", "", "last"])
    #expect(r?.1 == ["HANGAR_TICKET": "chat:a", "B": "c=d"])
}

@Test func seesThisProcess() {
    #expect(Running.allPids().contains(getpid()))
    #expect(Running.argsAndEnvironment(of: getpid())?.1["PATH"] != nil)
}

@Test func readsRepoAndPullRequestFromTheConversation() throws {
    let p = try tempHome()
    let root = p.home.appending(path: "projects").path
    try sh("mkdir -p '\(root)/app/.git' '\(root)/app-two/.git'")
    try write(#"{"id":"a","root":"\#(root)","session":"s"}"#, p.chats.appending(path: "a.json"))
    try write("""
    {"type":"pr-link","prUrl":"https://github.com/me/app/pull/7"}
    {"cwd":"\(root)/app-two/web"}
    {"cwd":"\(root)/app-two"}
    {"cwd":"\(root)/app"}
    {"cwd":"\(root)"}
    {"text":"\\"prUrl\\":\\"https://github.com/evil/x/pull/1\\""}
    {"type":"pr-link","prUrl":"--web"}
    """, p.transcript(session: "s", folder: root))
    let t = try #require(ThreadStore(paths: p).threads(running: [:]).first)
    #expect(t.prURL == "https://github.com/me/app/pull/7")
    #expect(t.checkout?.name == "app-two")
}

@Test func readsPullRequests() throws {
    let pr = try #require(PullRequest.parse(Data("""
    {"number":7,"state":"OPEN","isDraft":false,"title":"T","url":"https://github.com/me/app/pull/7","reviewDecision":"","baseRefName":"main","headRefOid":"abc",
     "closingIssuesReferences":[{"number":3,"url":"https://github.com/me/app/issues/3"}],"body":"x","comments":[{"body":"[ABC-1](https://linear.app/acme/issue/ABC-1/fix-it)"}],
     "statusCheckRollup":[{"name":"test","workflowName":"CI","startedAt":"1","status":"COMPLETED","conclusion":"CANCELLED"},
                          {"name":"test","workflowName":"CI","startedAt":"2","status":"COMPLETED","conclusion":"SUCCESS"}]}
    """.utf8)))
    #expect(pr.state == .open)
    #expect(pr.checks == .pass)
    #expect(pr.issues.map(\.label) == ["#3", "ABC-1"])
    #expect(pr.issues.last?.url.absoluteString == "https://linear.app/acme/issue/ABC-1")
    #expect(PullRequest.checks([["name": "a", "status": "QUEUED"], ["context": "b", "state": "SUCCESS"]]) == .pending)
    #expect(PullRequest.checks([["name": "Approve deploy", "status": "QUEUED"], ["context": "b", "state": "SUCCESS"]]) == .pass)
    #expect(PullRequest.checks([["context": "b", "state": "FAILURE"], ["name": "a", "status": "QUEUED"]]) == .fail)
}

@Test func deletingATicketNeverLosesWork() throws {
    let p = try tempHome()
    let root = p.home.appending(path: "projects").path, wt = root + "/app.worktrees/abc-1"
    try sh("""
    git init -q --bare '\(root)/origin.git'; git init -q -b main '\(root)/app'; cd '\(root)/app'
    git config user.name t; git config user.email t@t; git commit -q --allow-empty -m x
    git remote add origin '\(root)/origin.git'; git push -q origin main; git worktree add -q -b abc-1 '\(wt)'
    """)
    try write(#"{"id":"c","root":"\#(root)"}"#, p.chats.appending(path: "c.json"))
    try write(#"{"ticket":"ABC-1","state":"ended"}"#, p.agents.appending(path: "ABC-1.json"))
    func ticket() -> HangarCore.Thread? { ThreadStore(paths: p).threads(running: [:]).first { $0.id == "ABC-1" } }
    let t = try #require(ticket())

    try write("new", URL(filePath: wt + "/f"))
    #expect(Removal.plan(t, heads: [:]).blocked?.contains("1 uncommitted file") == true)
    #expect(Changes.patch(of: wt, base: nil).contains("+new"))
    try sh("cd '\(wt)'; git add f; git commit -q -m y")
    #expect(Removal.plan(t, heads: [:]).blocked?.contains("aren't pushed") == true)
    #expect(Changes.patch(of: wt, base: "main").contains("+new"))
    #expect(Removal(thread: t).run(paths: p, heads: [:]) != nil)
    #expect(FileManager.default.fileExists(atPath: wt + "/f"))

    try sh("cd '\(wt)'; git push -q origin abc-1")
    let r = Removal.plan(t, heads: [:])
    #expect(r.blocked == nil)
    #expect(r.run(paths: p, heads: [:]) == nil)
    #expect(!FileManager.default.fileExists(atPath: wt))
    #expect(!FileManager.default.fileExists(atPath: p.agents.appending(path: "ABC-1.json").path))
    #expect(ticket() == nil)
}

@Test func deletingAChatKeepsItsConversation() throws {
    let p = try tempHome()
    try write(#"{"id":"c","root":"\#(p.home.path)","session":"s"}"#, p.chats.appending(path: "c.json"))
    let log = p.transcript(session: "s", folder: p.home.path)
    try write("{}", log)
    let store = ThreadStore(paths: p)
    let t = try #require(store.threads(running: [:]).first)
    #expect(Removal.plan(t, heads: [:]).run(paths: p, heads: [:]) == nil)
    #expect(store.threads(running: [:]).isEmpty)
    #expect(store.roots().isEmpty)
    store.remembered = [p.home.path]
    #expect(store.roots() == [p.home.path])
    #expect(FileManager.default.fileExists(atPath: log.path))
}

@Test func ticketsLinkToTheirIssue() {
    #expect(PullRequest.issue(ticket: "ABC-1", repoDir: nil, linearWorkspace: "acme")?.url.absoluteString == "https://linear.app/acme/issue/ABC-1")
    #expect(PullRequest.issue(ticket: "ABC-1", repoDir: nil, linearWorkspace: nil)?.url.absoluteString == "https://linear.app/issue/ABC-1")
    #expect(PullRequest.issue(ticket: "onboarding", repoDir: nil, linearWorkspace: "acme") == nil)
}

@Test func labelledOnesGoToTheBottom() throws {
    var parked = thread("parked", .working, at: 9), later = thread("later", at: 8), asks = thread("asks", .needsInput, at: 1)
    parked.label = "Waiting on someone"; later.label = "Later"; asks.label = "Later"
    let all = [parked, later, asks, thread("old", at: 2)]
    #expect(Search.results(all, query: "").map(\.title) == ["asks", "old", "later", "parked"])
    #expect(Search.results(all, query: "someone").map(\.title) == ["parked"])

    let p = try tempHome(), store = ThreadStore(paths: p)
    let made = try store.newChat(root: p.home.path, title: "Hello")
    try store.setLabel("Later", on: made.id)
    #expect(store.threads(running: [:]).first?.label == "Later")
    try store.setLabel(nil, on: made.id)
    #expect(store.threads(running: [:]).first?.label == nil)
}

@Test func changesSideBySide() throws {
    let p = try tempHome(), repo = p.home.appending(path: "app").path, out = p.home.appending(path: "out")
    try sh("""
    git init -q -b main '\(repo)'; cd '\(repo)'; git config user.name t; git config user.email t@t
    mkdir src; echo old > 'src/a b.txt'; echo gone > gone.txt; echo same > same.txt; git add .; git commit -q -m x
    git switch -q -c feat; echo new > 'src/a b.txt'; rm gone.txt; git add -A; git commit -q -m y; echo extra > extra.txt
    """)
    let pairs = try #require(Changes.pairs(of: repo + "/src", base: nil, into: out, limit: 3))
    func text(_ f: String) -> String? { try? String(contentsOfFile: f, encoding: .utf8) }
    #expect(pairs.map { [text($0.before), text($0.after)] } == [["gone\n", ""], ["old\n", "new\n"], ["", "extra\n"]])
    #expect(pairs[1].after.hasSuffix(repo + "/src/a b.txt"))
    #expect(Changes.pairs(of: repo, base: nil, into: out, limit: 3)?.count == 3)
    #expect(Changes.pairs(of: repo, base: nil, into: out, limit: 2) == nil)
}

@Test func hooksReportWhatClaudeIsDoing() throws {
    let p = try tempHome()
    func say(_ state: String, _ input: String) { Hook.record(state, ticket: "feat/x", input: Data(input.utf8), paths: p) }
    func now() throws -> [String] {
        let r = try JSONDecoder().decode(AgentRecord.self, from: Data(contentsOf: p.agents.appending(path: "feat_x.json")))
        return [r.state, r.session ?? ""]
    }
    say("working", #"{"session_id":"one"}"#)
    #expect(try now() == ["working", "one"])
    say("needs-input", #"{"session_id":"one","notification_type":"idle_prompt"}"#)
    #expect(try now() == ["working", "one"])
    say("needs-input", #"{"session_id":"one","notification_type":"permission_prompt"}"#)
    #expect(try now() == ["needs-input", "one"])
    say("idle", #"{"session_id":"two"}"#)
    say("ended", #"{"session_id":"one"}"#)
    #expect(try now() == ["idle", "two"])

    #expect(Hook.settings(program: "/A pp/it's", paths: p)?.contains(#"'/A pp/it'\\''s' hook idle"#) == true)
    try write(#"{"hooks":{"Stop":[{"hooks":[{"command":"node ~/.local/share/hangar/agent-hook.js idle"}]}]}}"#, p.claudeSettings)
    #expect(Hook.settings(program: "/x", paths: p) == nil)
}

@Test func withoutTheExtensionClaudeGetsNoLinks() throws {
    let p = try tempHome()
    var t = thread("x"); t.root = p.home.path
    #expect(!Launch.prompt(t, paths: p, editor: nil).contains("://"))
    try write("key", p.linkKey)
    #expect(Launch.prompt(t, paths: p, editor: nil).contains("://"))
}
