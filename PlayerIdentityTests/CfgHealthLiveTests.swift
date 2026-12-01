import XCTest
@testable import PlayerIdentity

/// §92 manual live check (skipped unless `PI_LIVE_CFG_OUT` is set): a temporary copy of a real `config.cfg`
/// (`PI_LIVE_CFG_SRC`), the check in general and against a real server (`PI_LIVE_CFG_HOST`, `host:port`; never written to
/// the repository) with the real A2S_RULES query, then one confirmed apply through the §91 path. Writes a summary.
@MainActor
final class CfgHealthLiveTests: XCTestCase {
    func testLiveHealthCheckAndConfirmedApply() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let out = environment["PI_LIVE_CFG_OUT"], !out.isEmpty, let source = environment["PI_LIVE_CFG_SRC"], !source.isEmpty,
              let host = environment["PI_LIVE_CFG_HOST"], !host.isEmpty else { throw XCTSkip("live check runs only on request") }
        let directory = URL(fileURLWithPath: out, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let env = try TestAppEnvironment()
        let config = try Data(contentsOf: URL(fileURLWithPath: source))
        try config.write(to: env.valveDir.appendingPathComponent("config.cfg"))
        let model = env.makeModel(game: FakeGameDetector(running: false)) { $0.udpTransport = BSDUDPTransport(); $0.resolver = SystemAddressResolver() }
        model.gameTrackerEnabled = false
        let parts = host.split(separator: ":").map(String.init)
        model.addServer(ServerDraft(label: "Live", host: parts[0], portText: parts.count > 1 ? parts[1] : "27015"))
        await model.refresh().value
        var lines: [String] = []
        func describe(_ report: CfgHealthReport, _ title: String) {
            lines.append("== \(title): server=\(report.server) hidden=\(report.hiddenCount) quality=\(String(describing: report.quality))")
            for r in report.recommendations {
                lines.append("  [\(r.severity)] \(r.key.rawValue): \(CfgHealth.format(r.current)) (\(r.currentSource)) -> \(r.recommendedText) (\(r.source == .serverRule ? "server rule" : "general")) — \(r.reason.text)")
            }
        }
        let general = await model.cfgHealthReport(serverID: nil)
        describe(general, "general")
        let live = await model.cfgHealthReport(serverID: model.servers[0].id)
        describe(live, "server")
        let before = try Data(contentsOf: env.valveDir.appendingPathComponent("config.cfg"))
        if let first = general.recommendations.first {
            let plan = model.cfgHealthPlan([first])
            lines.append("preview: " + plan.changes.map { "\($0.key) \($0.shownOld ?? "-") -> \($0.shownNew ?? "-")" }.joined(separator: ", "))
            let outcome = try model.applyCfgHealth([first]).get()
            let appbak = try Data(contentsOf: env.valveDir.appendingPathComponent("config.cfg.appbak"))
            lines.append("applied \(first.key.rawValue): snapshot=\(outcome.snapshot?.id ?? "-") reason=\(String(describing: outcome.snapshot?.reason)) appbak==before: \(appbak == before)")
            lines.append("gamedir files: " + (try FileManager.default.contentsOfDirectory(atPath: env.valveDir.path)).sorted().joined(separator: ", "))
            let after = await model.cfgHealthReport(serverID: nil)
            lines.append("after apply, \(first.key.rawValue) still suggested: \(after.recommendations.contains { $0.key == first.key })")
        }
        try lines.joined(separator: "\n").write(to: directory.appendingPathComponent("summary.txt"), atomically: true, encoding: .utf8)
    }
}
