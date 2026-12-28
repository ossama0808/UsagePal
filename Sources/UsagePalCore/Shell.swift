import Foundation

public enum Shell {
    public struct Result: Sendable { public var status: Int32; public var out: Data; public var timedOut: Bool }

    /// Quotes one shell word. Literal matching matters: an apostrophe followed by a combining accent is a
    /// single character to Swift, and would otherwise slip through and end the quoting.
    public static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''", options: .literal) + "'"
    }

    /// A script for the user's terminal. Adds the usual tool folders, because a login shell doesn't read .zshrc, where many people set PATH.
    public static func script(_ command: String, tool: String) -> String {
        let extra = (find(tool).map { ($0 as NSString).deletingLastPathComponent + ":" } ?? "") + toolPath
        return "#!/bin/zsh -l\nrm -f -- \"$0\"\nexport PATH=\"$PATH:\"\(quote(extra))\n\(command)\n"
    }

    static let toolPath: String = {
        let h = NSHomeDirectory()
        return ["\(h)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(h)/.bun/bin", "\(h)/.npm-global/bin",
                "\(h)/.volta/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"].joined(separator: ":")
    }()

    /// Apps opened from Finder have no shell PATH, so look in the usual places, then ask the login shell.
    public static func find(_ tool: String) -> String? {
        for d in toolPath.split(separator: ":") {
            let p = "\(d)/\(tool)"
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        let r = run("/bin/zsh", ["-lic", "command -v \"$1\"", "zsh", tool], timeout: 5)
        let p = String(decoding: r?.out ?? Data(), as: UTF8.self).split(separator: "\n").last.map(String.init) ?? ""
        return p.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: p) ? p : nil
    }

    public static func environment(for tool: String? = nil) -> [String: String] {
        var e = ProcessInfo.processInfo.environment
        var path = toolPath
        if let tool { path = (tool as NSString).deletingLastPathComponent + ":" + path }
        e["PATH"] = path
        return e
    }

    public static func run(_ path: String, _ args: [String], env: [String: String]? = nil, cwd: String? = nil,
                           input: Data? = nil, timeout: TimeInterval) -> Result? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.environment = env ?? environment()
        if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        let out = Pipe(), inp = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = input == nil ? FileHandle.nullDevice : inp
        let done = DispatchSemaphore(value: 0), read = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        ignoreBrokenPipe(inp)
        do { try p.run() } catch { return nil }
        let box = Box()
        DispatchQueue.global().async { box.data = out.fileHandleForReading.readDataToEndOfFile(); read.signal() }
        if let input {
            DispatchQueue.global().async {
                try? inp.fileHandleForWriting.write(contentsOf: input)
                try? inp.fileHandleForWriting.close()
            }
        }
        let timedOut = done.wait(timeout: .now() + timeout) == .timedOut
        if timedOut {
            p.terminate()
            if done.wait(timeout: .now() + 2) == .timedOut { kill(p.processIdentifier, SIGKILL); done.wait() }
        }
        // A grandchild can keep the pipe open after its parent exits, so never wait on it forever.
        guard read.wait(timeout: .now() + 2) == .success else { return Result(status: -1, out: Data(), timedOut: true) }
        return Result(status: p.terminationStatus, out: box.data, timedOut: timedOut)
    }

    /// Without this, writing to a program that has already exited kills UsagePal.
    static func ignoreBrokenPipe(_ p: Pipe) { _ = fcntl(p.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) }

    private final class Box: @unchecked Sendable { var data = Data() }
}
