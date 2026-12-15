import Foundation
import XCTest
@testable import CCSCore

final class TopicSkillTests: XCTestCase {
    func testInstallsAdoptsLegacyAndUpdatesOnlyManagedCopies() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let env = ["HOME": home.path, "CLAUDE_CONFIG_DIR": home.appendingPathComponent("custom-claude").path]
        let previous = URL(fileURLWithPath: "/first preview/ccs"), updated = URL(fileURLWithPath: "/updated/ccs")
        let files = try TopicSkill.install(environment: env, cli: previous)
        XCTAssertEqual(files.map(\.path), [".agents", "custom-claude"].map { home.appendingPathComponent($0 + "/skills/ccs-topics/SKILL.md").path })
        let initialDate = try files[0].resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        try TopicSkill.install(environment: env, cli: previous)
        XCTAssertEqual(try files[0].resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, initialDate)

        let legacy = TopicSkill.legacyText(command: shellQuote(previous.path))
        try Data(legacy.utf8).write(to: files[1])
        try TopicSkill.install(environment: env, cli: updated)
        let contents = try String(contentsOf: files[1], encoding: .utf8)
        XCTAssertEqual(try String(contentsOf: files[0], encoding: .utf8), contents)
        XCTAssertTrue(contents.contains(shellQuote(updated.path)))
        let edited = contents.replacingOccurrences(of: "To list topics", with: "Our local instructions")
        try Data(edited.utf8).write(to: files[0])
        try FileManager.default.removeItem(at: files[1])
        XCTAssertThrowsError(try TopicSkill.install(environment: env, cli: previous))
        XCTAssertEqual(try String(contentsOf: files[0], encoding: .utf8), edited)
        XCTAssertTrue(try String(contentsOf: files[1], encoding: .utf8).contains(shellQuote(previous.path)))
    }
}
