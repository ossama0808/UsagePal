import Foundation
import JavaScriptCore

public enum AppFiles {
    public static let directory: String = {
        let d = NSHomeDirectory() + "/Library/Application Support/UsagePal"
        try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: d)
        return d
    }()
}

/// Adds and removes UsagePal's one PermissionRequest hook in a tool's own settings file.
public enum HookInstaller {
    static let marker = "UsagePal/hook.sock"
    public enum Failure: Error, Equatable { case unreadableSettings(String) }

    public static func settingsPath(_ a: Account) -> String { a.directory + (a.provider == .claude ? "/settings.json" : "/hooks.json") }

    /// Curl ships with macOS. If UsagePal isn't running, it fails at once, prints nothing, and the tool asks in the terminal as usual.
    /// The socket sits in a folder only this user can write to, so no other program can pose as UsagePal. -q and --noproxy ignore curl and proxy settings.
    public static func command(_ p: Provider) -> String {
        "/usr/bin/curl -q -sf --noproxy '*' --unix-socket \"$HOME/Library/Application Support/UsagePal/hook.sock\" --connect-timeout 1 -m 3600 "
            + "-H 'Content-Type: application/json' -H 'Expect:' --data-binary @- http://usagepal/\(p.rawValue) 2>/dev/null || true"
    }

    public static func isInstalled(_ a: Account) -> Bool {
        (try? String(contentsOfFile: settingsPath(a), encoding: .utf8))?.contains(marker) == true
    }

    public static func install(_ a: Account) throws { try edit(a, add: command(a.provider)) }
    public static func remove(_ a: Account) throws { if isInstalled(a) { try edit(a, add: nil) } }

    static func edit(_ a: Account, add: String?) throws {
        // Settings are often a link into a dotfiles folder: change the real file, not the link.
        let path = URL(fileURLWithPath: settingsPath(a)).resolvingSymlinksInPath().path
        let fm = FileManager.default
        // A link to a drive that isn't connected: the real settings exist somewhere, so don't replace the link.
        if !fm.fileExists(atPath: path), (try? fm.destinationOfSymbolicLink(atPath: settingsPath(a))) != nil { throw Failure.unreadableSettings(path) }
        let old = fm.fileExists(atPath: path) ? try String(contentsOfFile: path, encoding: .utf8) : nil
        guard let new = rewrite(old ?? "{}", add: add) else { throw Failure.unreadableSettings(path) }
        if new == old { return }
        if let old, !old.contains(marker) { try backUp(old, a) }
        let mode = (try? fm.attributesOfItem(atPath: path))?[.posixPermissions]
        try new.write(toFile: path, atomically: true, encoding: .utf8)
        if let mode { try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: path) }
    }

    private static func backUp(_ s: String, _ a: Account) throws {
        let d = AppFiles.directory + "/backups"
        try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let f = "\(d)/\(a.provider.rawValue)-\(((a.directory as NSString).lastPathComponent))-settings.json"
        try s.write(toFile: f, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f)
    }

    /// JavaScript's JSON keeps the user's key order, which Foundation's doesn't. Nil when the text isn't a JSON object.
    static func rewrite(_ text: String, add: String?) -> String? {
        let c = JSContext()!
        c.setObject(text, forKeyedSubscript: "text" as NSString)
        c.setObject(marker, forKeyedSubscript: "marker" as NSString)
        c.setObject(add ?? NSNull(), forKeyedSubscript: "add" as NSString)
        let r = c.evaluateScript("""
        (function () {
          const o = JSON.parse(text.trim() || "{}");
          if (!o || typeof o !== "object" || Array.isArray(o)) return null;
          const E = "PermissionRequest", had = !!o.hooks;
          if (had && (typeof o.hooks !== "object" || Array.isArray(o.hooks))) return null;
          if (had && o.hooks[E] !== undefined && !Array.isArray(o.hooks[E])) return null;
          const groups = ((o.hooks || {})[E] || [])
            .map(g => ({ g, kept: (g.hooks || []).filter(h => !String(h.command || "").includes(marker)) }))
            .filter(x => x.kept.length || !(x.g.hooks || []).length)
            .map(x => Object.assign({}, x.g, x.g.hooks ? { hooks: x.kept } : {}));
          if (add) groups.push({ matcher: "*", hooks: [{ type: "command", command: add, timeout: 3600 }] });
          if (groups.length) { o.hooks = o.hooks || {}; o.hooks[E] = groups; }
          else if (had) { delete o.hooks[E]; if (!Object.keys(o.hooks).length) delete o.hooks; }
          return JSON.stringify(o, null, 2) + (text.endsWith("\\n") || text === "{}" ? "\\n" : "");
        })()
        """)
        return c.exception == nil && r?.isString == true ? r?.toString() : nil
    }
}
