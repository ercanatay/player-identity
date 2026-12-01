import XCTest
@testable import PlayerIdentity

/// §88 manual live check (skipped unless `PI_LIVE_COMPARE_OUT` is set): the real A2S probe against the hosts in
/// `PI_LIVE_COMPARE_HOSTS` (`host:port,host:port`; never written to the repository), 30 s at 1 Hz. Writes the table
/// values, `quality.jsonl` lines, a PNG and a CSV to the output folder.
@MainActor
final class ServerComparisonLiveTests: XCTestCase {
    func testLiveComparisonAgainstRealServers() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let out = environment["PI_LIVE_COMPARE_OUT"], !out.isEmpty,
              let hosts = environment["PI_LIVE_COMPARE_HOSTS"], !hosts.isEmpty else { throw XCTSkip("live comparison runs only on request") }
        let directory = URL(fileURLWithPath: out, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let env = try TestAppEnvironment()
        let model = env.makeModel { deps in
            deps.qualityRunner = QualityTestRunner(icmp: SystemICMPEcho(), a2s: UDPA2SProbe())
            deps.qualityGateway = SystemGatewayProvider()
            deps.qualityKinds = SystemInterfaceKindProvider()
            deps.resolver = SystemAddressResolver()
        }
        model.gameTrackerEnabled = false
        for (index, item) in hosts.split(separator: ",").enumerated() {
            let parts = item.split(separator: ":").map(String.init)
            model.addServer(ServerDraft(label: parts[0], host: parts[0], portText: parts.count > 1 ? parts[1] : "27015"))
            _ = index
        }
        model.servers.forEach { model.toggleCompareSelection($0.id) }
        XCTAssertTrue(model.beginComparison())
        let started = Date()
        let tasks = model.startLiveComparison()
        for task in tasks { await task.value }
        let elapsed = Date().timeIntervalSince(started)
        let result = await model.loadComparison()
        try L10n.$bundle.withValue(XCTUnwrap(L10n.languageBundle("en"))) {
            let png = try XCTUnwrap(CompareImage.png(result: result, model: nil))
            try png.write(to: directory.appendingPathComponent("comparison.png"))
            try Data(ComparisonExport.csv(result).utf8).write(to: directory.appendingPathComponent("comparison.csv"))
            var lines = ["elapsed \(Int(elapsed)) s, streams \(tasks.count)", ComparisonExport.recommendationText(result.recommendation)]
            for column in result.columns {
                lines.append("\(column.name): sent \(column.sampleCount) median \(column.medianPing.map { "\($0)" } ?? "-") p95 \(column.p95Ping.map { "\($0)" } ?? "-") "
                             + "loss \(column.lossPct.map { "\($0)" } ?? "-") jitter \(column.jitter.map { "\($0)" } ?? "-") verdict \(column.verdict?.rawValue ?? "-") "
                             + "score \(column.score.map { "\($0)" } ?? "-") note \(column.exclusion.map { ComparisonExport.exclusionCode($0) } ?? "-")")
            }
            try lines.joined(separator: "\n").write(to: directory.appendingPathComponent("summary.txt"), atomically: true, encoding: .utf8)
            let stored = try String(contentsOf: AppPaths(home: env.home).qualityFile, encoding: .utf8)
            try stored.write(to: directory.appendingPathComponent("quality.jsonl"), atomically: true, encoding: .utf8)
        }
    }

    /// A picture of the history mode with synthetic samples (no network) for a visual check.
    func testHistoryPictureWithSyntheticData() throws {
        guard let out = ProcessInfo.processInfo.environment["PI_LIVE_COMPARE_OUT"], !out.isEmpty else { throw XCTSkip("on request only") }
        let directory = URL(fileURLWithPath: out, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = Date()
        let a = CompareServerInput(id: UUID(), name: "Night owls"), b = CompareServerInput(id: UUID(), name: "Daytime"),
            c = CompareServerInput(id: UUID(), name: "Banned one", banned: true), d = CompareServerInput(id: UUID(), name: "Thin")
        var metrics: [MetricSample] = []
        for index in 0..<(7 * 24 * 2) {
            let ts = now.addingTimeInterval(-Double(index) * 1800)
            let hour = Calendar.current.component(.hour, from: ts)
            metrics.append(MetricSample(ts: ts, serverID: a.id, host: "x", online: true, ping: 40 + (index * 7) % 15, players: hour >= 20 || hour < 2 ? 24 : 6, maxPlayers: 32))
            metrics.append(MetricSample(ts: ts, serverID: b.id, host: "x", online: index % 11 != 0, ping: 70 + (index * 5) % 40, players: hour >= 9 && hour < 17 ? 18 : 4, maxPlayers: 32))
            metrics.append(MetricSample(ts: ts, serverID: c.id, host: "x", online: true, ping: 25, players: 10, maxPlayers: 32))
            if index < 12 { metrics.append(MetricSample(ts: ts, serverID: d.id, host: "x", online: true, ping: 30, players: 3, maxPlayers: 32)) }
        }
        let result = ComparisonMath.history(servers: [a, b, c, d], metrics: metrics, quality: [], range: .day, now: now)
        try L10n.$bundle.withValue(XCTUnwrap(L10n.languageBundle("en"))) {
            try XCTUnwrap(CompareImage.png(result: result, model: nil)).write(to: directory.appendingPathComponent("history.png"))
        }
    }
}
