import Darwin
import Foundation

/// The Claudes running for Hangar on this Mac, whichever app started them.
public enum Running {
    /// Set for each Claude Hangar starts, to the name of its chat or ticket.
    public static let marker = "HANGAR_THREAD"

    /// Chat or ticket name → its Claude's process.
    public static func claudes() -> [String: pid_t] {
        var out: [String: pid_t] = [:]
        for pid in allPids() {
            guard let (args, env) = argsAndEnvironment(of: pid) else { continue }
            // What Claude starts (shells, MCP servers) inherits the name
            let isClaude = args.first.map { ($0 as NSString).lastPathComponent } == "claude"
            // What your .zshrc leaves running has the shell's arguments, but only the shell leads its session
            guard let name = isClaude ? env[marker] : getsid(pid) == pid ? Launch.starting(args) : nil, !name.isEmpty else { continue }
            // A Claude started by this one's shell inherits it too: the first is the oldest
            out[name] = min(out[name] ?? pid, pid)
        }
        return out
    }

    /// The .app a process runs in, looking up through its parents.
    public static func app(of pid: pid_t) -> URL? {
        var p = pid
        while p > 1 {
            var buf = [CChar](repeating: 0, count: 4096)
            if proc_pidpath(p, &buf, UInt32(buf.count)) > 0 {
                let path = String(cString: buf)
                // Claude Code comes in an app bundle of its own, which isn't where it's shown
                if !path.contains("/claude/versions/"), let r = path.range(of: ".app/") { return URL(filePath: String(path[..<r.lowerBound]) + ".app") }
            }
            var info = proc_bsdinfo()
            guard proc_pidinfo(p, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { return nil }
            p = pid_t(info.pbi_ppid)
        }
        return nil
    }

    static func allPids() -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return pids.prefix(Int(max(0, n))).filter { $0 > 0 }
    }

    static func argsAndEnvironment(of pid: pid_t) -> ([String], [String: String])? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return nil }
        return parse(Array(buf.prefix(size)))
    }

    /// argc, the executable's path, padding, then the arguments and the environment, each ending in a zero.
    static func parse(_ buf: [UInt8]) -> ([String], [String: String])? {
        let argc = Int(buf.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var i = 4
        while i < buf.count, buf[i] != 0 { i += 1 }
        while i < buf.count, buf[i] == 0 { i += 1 }
        var strings: [String] = []
        while i < buf.count {
            let end = buf[i...].firstIndex(of: 0) ?? buf.count
            if end == i, strings.count >= argc { break }
            strings.append(String(decoding: buf[i..<end], as: UTF8.self))
            i = end + 1
        }
        guard argc >= 0, strings.count >= argc else { return nil }
        var env: [String: String] = [:]
        for s in strings.dropFirst(argc) {
            if let eq = s.firstIndex(of: "=") { env[String(s[..<eq])] = String(s[s.index(after: eq)...]) }
        }
        return (Array(strings.prefix(argc)), env)
    }
}
