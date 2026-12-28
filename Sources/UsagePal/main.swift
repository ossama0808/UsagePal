import Foundation
import UsagePalCore
// Temporary probe for real sessions, replaced by the app.
setvbuf(stdout, nil, _IONBF, 0)
nonisolated(unsafe) var server: PermissionServer!
server = PermissionServer(token: try PermissionServer.loadToken()) { e in
    guard case .asked(let r) = e else { return print("GONE") }
    print("ASKED", r.provider.rawValue, r.tool, r.detail.prefix(200), "questions:", r.questions.map(\.text))
    DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
        let q = r.questions
        print("ANSWERED", server.answer(r.id, q.isEmpty ? .allowOnce : .answers(Dictionary(uniqueKeysWithValues: q.map { ($0.text, $0.options.last!.label) }))))
    }
}
try server.start { print("listening", $0) }
DispatchQueue.main.asyncAfter(deadline: .now() + 85) { exit(0) }
dispatchMain()
