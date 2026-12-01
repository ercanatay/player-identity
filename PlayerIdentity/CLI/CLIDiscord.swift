import Foundation

// §93.6 `playeridentityctl report <host[:port]> [--source ban|diagnose|quality|route|all] [--format discord|text]
// [--lang en|app] [--full-ip]`: prints the report. It sends nothing (no webhook), reads the saved record and the local result
// files, and never includes a raw identity, a LAN address, a user / computer name or a file path. Exit 0.

extension CLIRunner {
    static func discordReport(target text: String, options: DiscordReportOptions, context: CLIContext) async -> CLIResult {
        let target: CLIServerTarget
        let snapshot: Snapshot?
        switch serverTarget(text, command: "report", json: false, context: context) {
        case .success(let value): (target, snapshot) = value
        case .failure(let failure): return failure.result
        }
        let home = context.snapshotURL.deletingLastPathComponent()
        let entry = snapshot?.servers.first { $0.id == target.serverID }
        var input = DiscordReportInput(label: target.label, host: target.host, port: target.port, now: context.now())
        input.playerName = snapshot.map(\.displayName).flatMap { $0.isEmpty ? nil : $0 }
        input.publicIP = snapshot.flatMap { $0.network.publicIP.isEmpty ? nil : $0.network.publicIP }
        input.banStatus = entry?.banCheck?.status
        input.banCheckedAt = entry?.banCheck?.checkedAt
        input.appeal = entry?.appeal
        input.cidNotApplicable = entry?.banCheck?.info?.serverProtocol == .goldsrc48
        var cid: String? = target.savedCID.isEmpty ? nil : target.savedCID
        let rawID = localRawID(context: context)
        if cid == nil, case .address(let address)? = HostValidator.classify(target.host), let rawID { cid = CIDCalculator.cid(rawID: rawID, address: address) }
        if !input.cidNotApplicable { input.cid = cid }
        let history = HistoryStore(fileURL: context.historyURL).load()
        if let last = history.filter({ $0.kind == .diagnose && $0.serverID == target.serverID }).max(by: { $0.ts < $1.ts }) {
            input.diagnosisVerdict = last.new.flatMap(DiagnosisVerdict.init(rawValue:))
            input.diagnosisAt = last.ts
        }
        input.quality = QualityStore(fileURL: home.appendingPathComponent("quality.jsonl", isDirectory: false))
            .recent(serverID: target.serverID, host: target.host, port: target.port, limit: 1).first
        input.route = RouteStore(fileURL: home.appendingPathComponent("routes.jsonl", isDirectory: false)).latest(serverID: target.serverID, target: target.host)
        var forbidden = [NSUserName(), NSFullUserName(), NSHomeDirectory(), context.paths.home.path, ProcessInfo.processInfo.hostName,
                         Host.current().localizedName ?? ""]
        if let snapshot { forbidden.append(snapshot.rawID); forbidden += snapshot.network.lanIPs }
        if let rawID { forbidden.append(HexID.format(rawID)) }
        input.forbidden = forbidden.filter { $0.count >= 3 }
        // The CLI has no app language: both choices use the English texts it carries.
        var effective = options
        effective.language = .app
        let result = await withEnglish(context) { DiscordReport.build(input, options: effective) }
        return CLIResult(exitCode: 0, stdout: result.parts.joined(separator: "\n\n") + "\n", stderr: "")
    }

    private static func withEnglish<T>(_ context: CLIContext, _ body: () -> T) async -> T {
        guard let bundle = context.englishBundle else { return body() }
        return L10n.$bundle.withValue(bundle) { body() }
    }
}
