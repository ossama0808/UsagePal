import Foundation
import UsagePalCore
// Temporary probe, replaced by the app.
let t = Date()
let ix = try LogIndex(path: CommandLine.arguments[1])
let accounts = [Account.standard(.claude), .standard(.codex)]
await ix.refresh(accounts); print("first index", Date().timeIntervalSince(t))
let t2 = Date(); await ix.refresh(accounts); print("second", Date().timeIntervalSince(t2))
for a in accounts { do { print(a.provider, try await a.provider == .claude ? ClaudeUsage.fetch(a) : CodexUsage.fetch(a)) } catch { print(a.provider, error) } }
let d = try await ix.days(since: Calendar.current.startOfDay(for: Date()))
for x in d { print(x.day, x.model, x.tokens, x.requests, x.cost ?? -1) }
let w = try await ix.days(since: Date().addingTimeInterval(-7*86400)); print("7d", w.reduce(0) { $0 + $1.tokens })
print("sessions", try await ix.sessions(limit: 10000).count)
var r = rusage(); getrusage(RUSAGE_SELF, &r); print("peak MB", r.ru_maxrss / 1 << 20 == 0 ? r.ru_maxrss / 1048576 : 0)
