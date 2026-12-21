import AppKit
import XCTest
import CCSCore
@testable import CCSApp

final class SessionArtifactTests: XCTestCase {
    private func wait(_ condition: () -> Bool) -> Bool {
        let until = Date().addingTimeInterval(5)
        while !condition() && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        return condition()
    }

    func testSwitchRespectsSessionChoiceScopeAndSuccessfulEdits() throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "ccs-test-artifacts-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: home)
        }
        let env = ["HOME": home.path, "PATH": "/usr/bin:/bin", "SHELL": "/bin/zsh"]
        let service = SessionService(environment: env)
        let a = try service.topicLibrary.create("Alpha")
        let b = try service.topicLibrary.create("Beta")
        let engine = Engine(environment: { env }, makeService: { e in
            SessionService(index: SessionIndex(projects: home.appendingPathComponent("projects"), cache: home.appendingPathComponent("cache/index")),
                           runner: { _, _, _, _ in CommandResult(out: "[]") },
                           codex: CodexProvider(environment: e, enabled: false), environment: e)
        })
        let desk = ReportDesk(engine: engine, defaults: defaults)
        defer { _ = desk.prepareForTermination {} }
        func file(_ topic: SessionTopic, _ name: String) throws -> URL {
            let url = URL(fileURLWithPath: topic.folder).appendingPathComponent(name)
            try name.write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        let plan = try file(a, "Plan.md")
        let result = try file(b, "Results.md")
        let previous = try file(b, "Previous.html")
        let manual = try file(b, "By hand.md")
        func start(_ topic: SessionTopic, writes: [URL], presented: [URL] = []) throws -> ReportRunningSession {
            let id = UUID().uuidString
            let log = home.appendingPathComponent(id + ".jsonl")
            var lines = [String]()
            for url in writes {
                let call = UUID().uuidString
                let records: [[String: Any]] = [
                    ["type": "assistant", "message": ["content": [["type": "tool_use", "name": "Write", "id": call,
                                                                     "input": ["file_path": url.path]]]]],
                    ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": call]]]]
                ]
                for record in records { lines.append(String(decoding: try JSONSerialization.data(withJSONObject: record), as: UTF8.self)) }
            }
            if !presented.isEmpty {
                let text = presented.map { "[result](\($0.absoluteString))" }.joined(separator: " ")
                let response = try JSONSerialization.data(withJSONObject: ["type": "assistant", "message": ["content": text]])
                lines.append(String(decoding: response, as: UTF8.self))
            }
            try lines.joined(separator: "\n").write(to: log, atomically: true, encoding: .utf8)
            var record = Session(id: id, cwd: topic.folder, title: id, provider: .claude)
            record.topic = topic
            record.transcriptURL = log
            let item = ReportRunningSession(key: record.key, title: id, folder: topic.folder, provider: "Claude", report: nil)
            item.metadata = record
            XCTAssertTrue(desk.sessions.reserve(item.key))
            try desk.sessions.start(item, command: "exec /bin/cat", environment: env)
            return item
        }
        let first = try start(a, writes: [])
        let batch = try (1...120).map { try file(b, "export-\($0).csv") }
        let second = try start(b, writes: [previous, result, b.brief, plan] + batch, presented: [manual, result, b.brief, plan])
        let third = try start(b, writes: [previous, b.brief] + batch)
        let screen = try XCTUnwrap(NSScreen.main)
        desk.openTerminal(folder: URL(fileURLWithPath: a.folder), screen: screen, destination: .running(first))
        XCTAssertTrue(desk.open(plan, nearby: [], origin: first.key))
        desk.choose(second.key)
        XCTAssertEqual(first.report, plan)
        XCTAssertNil(second.report)
        XCTAssertFalse(desk.artifactVisible)
        XCTAssertTrue(wait { desk.header.topic.title == "Beta" && desk.header.artifact.title == "Results.md" })
        XCTAssertTrue(desk.artifactVisible)
        XCTAssertNil(second.report, "An automatic suggestion is not an explicit user choice")
        XCTAssertEqual(desk.sessions.remembered(for: plan), first.key)

        desk.showArtifactMenu()
        let root = try XCTUnwrap(desk.header.window?.contentView)
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        let browser = try XCTUnwrap(views(root).compactMap { $0 as? WorkspaceBrowser }.first)
        let table = try XCTUnwrap(views(browser).compactMap { $0 as? FileTableView }.first)
        func files() -> [URL] { (0..<table.numberOfRows).compactMap { table.menuForRow?($0)?.url } }
        XCTAssertTrue(wait { files().contains(manual) })
        XCTAssertFalse(files().contains(plan))
        XCTAssertEqual(Set(files().map(\.path)), Set([manual.path, result.path]))
        let filter = try XCTUnwrap(views(browser).compactMap { $0 as? NSSearchField }.first)
        filter.stringValue = "Results"
        browser.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: filter))
        XCTAssertEqual(files(), [result])
        desk.choose(third.key)
        XCTAssertTrue(filter.stringValue.isEmpty, "A session in the same folder still needs a fresh search")
        XCTAssertTrue(wait { files().contains(result) }, "Links remain available across the topic")
        XCTAssertFalse(files().contains(previous))
        XCTAssertFalse(files().contains(where: { $0.pathExtension == "csv" }))
        XCTAssertFalse(desk.artifactVisible)
        XCTAssertNil(desk.header.artifact.fileURL)

        // A later assistant reply can deliberately share a batch. It takes
        // one row, stays searchable in full and never interrupts the terminal.
        let log = try XCTUnwrap(third.metadata?.transcriptURL)
        let links = batch.prefix(8).map { "[Export](\($0.absoluteString))" }.joined(separator: " ")
        var data = try Data(contentsOf: log)
        data.append(0x0A)
        data.append(try JSONSerialization.data(withJSONObject: ["type": "assistant", "message": ["content": links]]))
        try data.write(to: log, options: .atomic)
        browser.onRefreshArtifacts?()
        XCTAssertTrue(wait { files().contains(batch[0]) })
        XCTAssertEqual(files().filter { $0.pathExtension == "csv" }, [batch[0]])
        filter.stringValue = "export-"
        browser.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: filter))
        XCTAssertEqual(Set(files()), Set(batch.prefix(8)))
        XCTAssertFalse(desk.artifactVisible)
        desk.choose(first.key)
        XCTAssertEqual(desk.header.artifact.fileURL, plan)
        XCTAssertEqual(desk.header.topic.title, "Alpha")
        // A subsequent explicit open must win over the queued output search.
        desk.choose(second.key)
        XCTAssertTrue(desk.open(manual, nearby: [], origin: second.key))
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(desk.header.artifact.fileURL, manual)
        desk.toggleArtifact()
        desk.choose(first.key)
        XCTAssertEqual(desk.header.artifact.fileURL, plan)
        desk.choose(second.key)
        XCTAssertFalse(desk.artifactVisible)
        XCTAssertEqual(desk.header.artifact.fileURL, manual)
        desk.toggleArtifact()
        XCTAssertTrue(desk.artifactVisible)
        browser.onSelect?(.artifacts, nil)
        desk.choose(first.key)
        desk.choose(second.key)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertNil(desk.header.artifact.fileURL)
        XCTAssertFalse(desk.artifactVisible)
        XCTAssertNil(second.report)
        XCTAssertNil(desk.sessions.remembered(for: manual))
        XCTAssertTrue(desk.open(b.brief, nearby: [], origin: second.key))
        desk.choose(first.key)
        desk.choose(second.key)
        XCTAssertEqual(desk.header.artifact.fileURL, b.brief)
    }
}
