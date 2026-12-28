import Foundation
import Testing
@testable import UsagePalCore

/// Read-only check against whatever settings this Mac really has. The files are never written.
@Test(arguments: ["/.claude/settings.json", "/.codex/hooks.json"])
func realSettingsSurviveAddingAndRemovingTheHook(_ file: String) throws {
    guard let text = try? String(contentsOfFile: NSHomeDirectory() + file, encoding: .utf8) else { return }
    let added = try #require(HookInstaller.rewrite(text, add: HookInstaller.command(.claude)))
    let removed = try #require(HookInstaller.rewrite(added, add: nil))
    func object(_ s: String) throws -> NSDictionary { try JSONSerialization.jsonObject(with: Data(s.utf8)) as! NSDictionary }
    #expect(try object(removed) == object(text))
    #expect(try object(added) != object(text))
}
