import CCSCore
import Foundation
import Darwin

// A workspace status line may have its own command. Forward the exact input
// to it, including on malformed or oversized reports, without logging the data.
if CommandLine.arguments.dropFirst().first == "--ccs-status-line" {
    let args = CommandLine.arguments
    guard args.count >= 3, UUID(uuidString: args[2]) != nil else { exit(0) }
    var data = Data()
    while let part = try? FileHandle.standardInput.read(upToCount: 16_384), !part.isEmpty {
        if args.last == "--forward" { try? FileHandle.standardOutput.write(contentsOf: part) }
        if data.count <= 1_048_576 { data.append(part) }
    }
    if let payload = ClaudeLimits.payload(data) {
        DistributedNotificationCenter.default().postNotificationName(ClaudeLimits.notification,
            object: args[2], userInfo: ["limits": payload], deliverImmediately: true)
    }
    exit(0)
}

// Hook failures must never block or alter Claude's tool/approval behavior.
if CommandLine.arguments.dropFirst().elementsEqual(["--ccs-activity-hook"]) {
    var data = Data()
    while data.count <= 1_048_576, let part = try? FileHandle.standardInput.read(upToCount: 16_384), !part.isEmpty { data.append(part) }
    if let payload = ClaudeActivityHook.payload(data) {
        DistributedNotificationCenter.default().postNotificationName(ClaudeActivityHook.notification, object: nil, userInfo: payload, deliverImmediately: true)
    }
    exit(0)
}

private func syncTopicSkill() {
    do { try TopicSkill.install(environment: ProcessInfo.processInfo.environment) }
    catch { FileHandle.standardError.write(Data(("CCS topic skill: " + error.localizedDescription + "\n").utf8)) }
}

func openGUI(provider: ProviderFilter?) throws {
    var args = [try AppInstallation.findApp().path]
    if let provider { args += ["--args", "--provider", provider.rawValue] }
    let result = try ProcessRunner().run("/usr/bin/open", args)
    if result.code != 0 { throw CCSError.message(result.err) }
    let info = provider.map { ["provider": $0.rawValue] }
    DistributedNotificationCenter.default().postNotificationName(Product.showNotification, object: nil, userInfo: info, deliverImmediately: true)
}

do {
    let settings = Settings.load().resolvingProviders(environment: ProcessInfo.processInfo.environment)
    if CommandLine.arguments.dropFirst().first == "topic" {
        try TopicsCLI.run(Array(CommandLine.arguments.dropFirst(2)), service: SessionService(), settings: settings)
        exit(0)
    }
    let options = try Options(arguments: Array(CommandLine.arguments.dropFirst()), settings: settings)
    let service = SessionService(), cli = AppInstallation.cli.path
    switch options.action {
    case .help: print(Options.help)
    case .version: print("ccs \(Product.version)")
    case .gui:
        if let filter = options.provider, filter != .all, !settings.enabledProviders.contains(where: { filter.includes($0) }) {
            throw CCSError.message("\(filter.title) is disabled in CCS Settings. Enable it there to show its sessions in the popup.")
        }
        try openGUI(provider: options.provider)
    case .installCLI:
        print(try CLIInstaller.install(source: AppInstallation.cli).path)
        try TopicSkill.install(environment: ProcessInfo.processInfo.environment)
    case .activate(let id): try service.activate(id: id, fresh: options.fresh, provider: options.provider ?? .all,
                                               enabledProviders: options.provider == nil ? settings.enabledProviders : Provider.allCases)
    case .prune(let folder): try NewSessions(service: service, settings: settings).prune([URL(fileURLWithPath: CCSPaths.expand(folder))])
    case .pruneStale(let folder):
        let root = URL(fileURLWithPath: CCSPaths.expand(folder))
        try NewSessions(service: service, settings: settings).prune(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil), minimumAge: 300)
    case .new:
        syncTopicSkill()
        let explicit = options.provider.flatMap { Provider(rawValue: $0.rawValue) }
        print(try NewSessions(service: service, settings: settings).start(cliPath: cli, provider: explicit).path)
    case .json:
        let scope = options.provider ?? .claude
        let sessions = try service.collect(days: options.days, provider: scope)
        if service.historyFailures.contains(where: { scope.includes($0) }) {
            throw CCSError.message("Could not export complete session history. " + service.issues.filter { scope.includes($0.key) }.map(\.value).joined(separator: " "))
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try scope == .claude ? encoder.encode(sessions.map { ExportSession($0, home: CCSPaths.home) }) : encoder.encode(sessions.map { CombinedExportSession($0, home: CCSPaths.home) })
        print(String(decoding: data, as: UTF8.self))
    case .list:
        let enabled = options.provider == nil ? settings.enabledProviders : Provider.allCases
        for row in sessionRows(try service.collect(days: options.days, provider: options.provider ?? .all, enabledProviders: enabled), query: "", recent: options.recent) {
            let indent = String(repeating: "  ", count: row.depth)
            if let s = row.session {
                let mark = s.isSaved ? "○" : s.status == "unknown" ? "?" : "●"
                print("\(indent)\(mark) [\(s.provider.title)] \(s.displayTitle)\(options.recent ? "  " + shortPath(s.cwd) : "")  \(s.statistics)  \(ageString(s.mtime))")
            } else { print(indent + row.label) }
        }
        let warnings = service.issues.filter { enabled.contains($0.key) && (options.provider ?? .all).includes($0.key) }.sorted { $0.key.rawValue < $1.key.rawValue }.map(\.value)
        for warning in warnings { FileHandle.standardError.write(Data((warning + "\n").utf8)) }
        if service.historyFailures.contains(where: { enabled.contains($0) && (options.provider ?? .all).includes($0) }) { exit(1) }
    case .picker:
        guard isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1 else {
            throw CCSError.message("The picker needs a terminal. Use --list, --json, or --gui.")
        }
        syncTopicSkill()
        if Settings.load().needsProviderSetup && !settings.needsProviderSetup { try settings.save() }
        try TerminalPicker(service: service, settings: settings, days: options.days, recent: options.recent, watch: options.watch, cliPath: cli, provider: options.provider ?? settings.providerFilter,
                           enabledProviders: options.provider == nil ? settings.enabledProviders : Provider.allCases, explicitProvider: options.provider != nil).run()
    }
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(error is CLIUsageError ? 2 : 1)
}
