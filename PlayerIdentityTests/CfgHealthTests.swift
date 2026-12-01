import XCTest
@testable import PlayerIdentity

/// §92 config health check: the rule table (with and without server limits), the white list, effective values, A2S_RULES
/// success and failure, the §91 write path for applying, hidden suggestions and the CLI. No game, no network.
@MainActor
final class CfgHealthTests: XCTestCase {
    private func bytes(_ text: String) -> [UInt8] { Array(text.utf8) }

    private func values(_ pairs: [(CfgHealthKey, Double)]) -> CfgHealthValues {
        CfgHealthValues(entries: Dictionary(uniqueKeysWithValues: pairs.map { ($0.0, .init(value: $0.1, source: .config)) }))
    }

    /// Healthy defaults for everything not under test.
    private func healthy(_ overrides: [CfgHealthKey: Double] = [:]) -> CfgHealthValues {
        var base: [CfgHealthKey: Double] = [.rate: 25_000, .clUpdaterate: 60, .clCmdrate: 60, .exInterp: 0.01, .clCmdbackup: 4, .fpsMax: 100, .clDlmax: 1024]
        for (key, value) in overrides { base[key] = value }
        return values(base.map { ($0.key, $0.value) })
    }

    private func check(_ overrides: [CfgHealthKey: Double], limits: CfgServerLimits? = nil, quality: CfgHealthQuality? = nil) -> [CfgRecommendation] {
        CfgHealth.evaluate(values: healthy(overrides), limits: limits, quality: quality)
    }

    private func one(_ key: CfgHealthKey, _ overrides: [CfgHealthKey: Double], limits: CfgServerLimits? = nil, quality: CfgHealthQuality? = nil) -> CfgRecommendation? {
        check(overrides, limits: limits, quality: quality).first { $0.key == key }
    }

    // MARK: rule table (§92.4, criterion 1)

    func testAHealthyConfigHasNoSuggestions() {
        XCTAssertEqual(check([:]), [])
        XCTAssertEqual(check([:], limits: CfgServerLimits(maxRate: 25_000, minRate: 5000, maxUpdateRate: 101, minUpdateRate: 10)), [])
    }

    func testRate() {
        XCTAssertEqual(one(.rate, [.rate: 19_999])?.recommended, 25_000)
        XCTAssertNil(one(.rate, [.rate: 20_000]))                                                         // the boundary
        XCTAssertEqual(one(.rate, [.rate: 19_999])?.severity, .suggestion)
        XCTAssertEqual(one(.rate, [.rate: 9_999])?.severity, .warning)
        XCTAssertEqual(one(.rate, [.rate: 19_999])?.source, .general)
        // the server's lower sv_maxrate wins
        let capped = CfgServerLimits(maxRate: 15_000)
        let rec = one(.rate, [.rate: 10_000], limits: capped)
        XCTAssertEqual(rec?.recommended, 15_000)
        XCTAssertEqual(rec?.source, .serverRule)
        XCTAssertNil(one(.rate, [.rate: 15_000], limits: capped))                                          // already at the server's ceiling
        XCTAssertNil(one(.rate, [.rate: 16_000], limits: capped))                                          // above it: nothing useful to say
        XCTAssertEqual(one(.rate, [.rate: 10_000], limits: CfgServerLimits(maxRate: 30_000))?.recommended, 25_000)   // a high limit changes nothing
        XCTAssertEqual(one(.rate, [.rate: 10_000], limits: CfgServerLimits(maxRate: 0))?.recommended, 25_000)        // 0 = no limit
        XCTAssertEqual(one(.rate, [.rate: 10_000], limits: CfgServerLimits(maxRate: 15_000))?.source, .serverRule)
    }

    func testUpdaterate() {
        XCTAssertEqual(one(.clUpdaterate, [.clUpdaterate: 29, .clCmdrate: 29])?.recommended, 60)           // unlimited server: the usual 60
        XCTAssertNil(one(.clUpdaterate, [.clUpdaterate: 30, .clCmdrate: 30]))                              // the boundary
        XCTAssertEqual(one(.clUpdaterate, [.clUpdaterate: 29, .clCmdrate: 29], limits: CfgServerLimits(maxUpdateRate: 101))?.recommended, 101)
        XCTAssertEqual(one(.clUpdaterate, [.clUpdaterate: 29, .clCmdrate: 29], limits: CfgServerLimits(maxUpdateRate: 101))?.source, .serverRule)
        // above the server's ceiling: no use
        let high = one(.clUpdaterate, [.clUpdaterate: 101, .clCmdrate: 101], limits: CfgServerLimits(maxUpdateRate: 60))
        XCTAssertEqual(high?.recommended, 60)
        XCTAssertEqual(high?.source, .serverRule)
        XCTAssertNil(one(.clUpdaterate, [.clUpdaterate: 100, .clCmdrate: 100]))                            // no limit known: 100 is fine
        XCTAssertNil(one(.clUpdaterate, [.clUpdaterate: 60], limits: CfgServerLimits(maxUpdateRate: 60)))
        // a limit below 30: the low value is raised only up to the limit
        XCTAssertEqual(one(.clUpdaterate, [.clUpdaterate: 15, .clCmdrate: 15], limits: CfgServerLimits(maxUpdateRate: 20))?.recommended, 20)
        XCTAssertEqual(one(.clUpdaterate, [.clUpdaterate: 25, .clCmdrate: 25], limits: CfgServerLimits(maxUpdateRate: 20))?.recommended, 20)   // above the ceiling
        XCTAssertNil(one(.clUpdaterate, [.clUpdaterate: 20, .clCmdrate: 20], limits: CfgServerLimits(maxUpdateRate: 20)))
        XCTAssertEqual(one(.clUpdaterate, [.clUpdaterate: 19, .clCmdrate: 19])?.severity, .warning)
        XCTAssertEqual(one(.clUpdaterate, [.clUpdaterate: 25, .clCmdrate: 25])?.severity, .suggestion)
        XCTAssertNil(one(.clUpdaterate, [.clUpdaterate: 120], limits: CfgServerLimits(maxUpdateRate: 0)))  // 0 = no limit
    }

    func testCmdrate() {
        XCTAssertEqual(one(.clCmdrate, [.clUpdaterate: 60, .clCmdrate: 59])?.recommended, 60)             // below cl_updaterate
        XCTAssertNil(one(.clCmdrate, [.clUpdaterate: 60, .clCmdrate: 60]))
        let high = one(.clCmdrate, [.clUpdaterate: 101, .clCmdrate: 106])
        XCTAssertEqual(high?.recommended, 101)                                                             // the same as the update rate …
        XCTAssertEqual(high?.severity, .warning)
        XCTAssertNil(one(.clCmdrate, [.clUpdaterate: 100, .clCmdrate: 105]))                               // 105 is allowed
        XCTAssertEqual(one(.clCmdrate, [.clUpdaterate: 120, .clCmdrate: 110])?.recommended, 105)          // … at most 105
        XCTAssertEqual(one(.clCmdrate, [.clUpdaterate: 120, .clCmdrate: 100])?.recommended, 105)
    }

    func testExInterp() {
        XCTAssertEqual(one(.exInterp, [.exInterp: 0.1, .clUpdaterate: 30, .clCmdrate: 30])?.recommended, 0.01)
        XCTAssertEqual(one(.exInterp, [.exInterp: 0.2])?.recommended, 0.01)
        XCTAssertNil(one(.exInterp, [.exInterp: 0.09]))                                                    // below 0.1
        XCTAssertNil(one(.exInterp, [.exInterp: 0.1, .clUpdaterate: 29, .clCmdrate: 29]))                  // low update rate: not this rule
        XCTAssertNil(one(.exInterp, [.exInterp: 0.01]))
        XCTAssertEqual(CfgHealth.format(0.01), "0.01")
        XCTAssertEqual(CfgHealth.format(25_000), "25000")
    }

    func testFpsMax() {
        XCTAssertEqual(one(.fpsMax, [.fpsMax: 59, .clCmdrate: 60, .clUpdaterate: 60])?.recommended, 100)  // 100 is the standard
        XCTAssertEqual(one(.fpsMax, [.fpsMax: 59, .clCmdrate: 60, .clUpdaterate: 60])?.severity, .warning)
        XCTAssertEqual(one(.fpsMax, [.fpsMax: 100, .clCmdrate: 105, .clUpdaterate: 105])?.recommended, 105)   // at least cl_cmdrate
        XCTAssertNil(one(.fpsMax, [.fpsMax: 105, .clCmdrate: 105, .clUpdaterate: 105]))
        XCTAssertNil(one(.fpsMax, [.fpsMax: 0]))                                                           // 0 = unlimited
        XCTAssertNil(one(.fpsMax, [.fpsMax: 100, .clCmdrate: 100]))
        XCTAssertEqual(one(.fpsMax, [.fpsMax: 80, .clCmdrate: 100, .clUpdaterate: 100])?.severity, .suggestion)
    }

    func testCmdbackupNeedsALossyLastTest() {
        let lossy = CfgHealthQuality(lossPct: 3, jitter: 4)
        XCTAssertNil(one(.clCmdbackup, [.clCmdbackup: 2]))                                                 // never tested: no rule
        XCTAssertNil(one(.clCmdbackup, [.clCmdbackup: 2], quality: CfgHealthQuality(lossPct: 1.9, jitter: nil)))
        XCTAssertEqual(one(.clCmdbackup, [.clCmdbackup: 2], quality: CfgHealthQuality(lossPct: 2, jitter: nil))?.recommended, 4)   // the boundary
        XCTAssertEqual(one(.clCmdbackup, [.clCmdbackup: 3], quality: lossy)?.recommended, 4)
        XCTAssertNil(one(.clCmdbackup, [.clCmdbackup: 4], quality: lossy))                                 // already 4
        let bad = one(.clCmdbackup, [.clCmdbackup: 2], quality: CfgHealthQuality(lossPct: 6, jitter: 30))
        XCTAssertEqual(bad?.recommended, 6)
        XCTAssertEqual(bad?.severity, .warning)
        XCTAssertEqual(CfgHealthKey.clCmdbackup.engineDefault, 2)
    }

    func testDlmax() {
        XCTAssertEqual(one(.clDlmax, [.clDlmax: 511])?.recommended, 1024)
        XCTAssertEqual(one(.clDlmax, [.clDlmax: 511])?.severity, .info)
        XCTAssertNil(one(.clDlmax, [.clDlmax: 512]))
        XCTAssertNil(one(.clDlmax, [.clDlmax: 4096]))
    }

    func testEngineDefaultsAreChecked() {
        // nothing set anywhere: the engine defaults decide (rate 3500, cl_updaterate 20, cl_dlmax 128 are poor)
        let report = CfgHealthService.report(files: [:], server: .notRequested, quality: nil)
        XCTAssertEqual(Set(report.recommendations.map(\.key)), [.rate, .clUpdaterate, .clDlmax])
        XCTAssertTrue(report.recommendations.allSatisfy { $0.currentSource == .engineDefault })
        XCTAssertEqual(report.recommendations.first { $0.key == .rate }?.current, 3500)
        XCTAssertEqual(report.recommendations.first { $0.key == .rate }?.severity, .warning)
        XCTAssertTrue(report.hasRecommendations)
    }

    // MARK: white list (§92.8-4)

    func testRulesExistOnlyForTheSevenWhitelistedSettings() {
        XCTAssertEqual(CfgHealthKey.whitelist, ["rate", "cl_updaterate", "cl_cmdrate", "ex_interp", "cl_cmdbackup", "fps_max", "cl_dlmax"])
        XCTAssertEqual(CfgHealthKey.allCases.count, 7)
        // whatever the numbers, only whitelisted keys ever come out
        var seen = Set<String>()
        for rate in [0.0, 3500, 19_999, 30_000] { for upd in [5.0, 20, 29, 30, 101, 200] { for cmd in [10.0, 30, 100, 105, 106, 300] {
            for fps in [0.0, 30, 72, 100, 500] { for interp in [0.0, 0.01, 0.1, 0.5] { for backup in [0.0, 2, 4, 6] { for dl in [0.0, 128, 512] {
                let recs = CfgHealth.evaluate(values: values([(.rate, rate), (.clUpdaterate, upd), (.clCmdrate, cmd), (.fpsMax, fps), (.exInterp, interp),
                                                              (.clCmdbackup, backup), (.clDlmax, dl)]),
                                              limits: CfgServerLimits(maxRate: 12_000, minRate: 1000, maxUpdateRate: 60, minUpdateRate: 10),
                                              quality: CfgHealthQuality(lossPct: 4, jitter: 9))
                recs.forEach { seen.insert($0.key.rawValue) }
            } } } } } } }
        XCTAssertTrue(seen.isSubset(of: CfgHealthKey.whitelist))
        XCTAssertEqual(seen, CfgHealthKey.whitelist)                                                      // and every one of them can fire
        // visual-advantage cvars in the files never produce a rule
        let files: [CfgFile: [UInt8]] = [.config: bytes("gamma \"5\"\nbrightness \"9\"\ntexgamma 1\ncl_himodels 1\nr_detailtextures 0\nsv_cheats 1\nrate 25000\ncl_updaterate 60\ncl_cmdrate 60\nex_interp 0.01\ncl_cmdbackup 4\nfps_max 100\ncl_dlmax 1024\n")]
        XCTAssertEqual(CfgHealthService.report(files: files, server: .notRequested, quality: nil).recommendations, [])
        // and the planner changes nothing but a whitelisted cvar
        let plan = CfgHealthPlanner.plan([CfgRecommendation(key: .rate, severity: .suggestion, current: 1, currentSource: .config, recommended: 30_000, reason: .rate, source: .general)], files: files)
        XCTAssertEqual(CfgDiff.semantic(old: plan.originals, new: plan.files).map(\.key), ["rate"])
    }

    // MARK: effective values (§92.3)

    func testEffectiveValuesFollowUserconfigThenConfigThenTheEngine() {
        let files: [CfgFile: [UInt8]] = [
            .config: bytes("rate 5000\ncl_updaterate 40\ncl_cmdrate abc\nex_interp 0.2\n"),
            .userconfig: bytes("rate \"30000\"\nex_interp 0.01\nfps_max 120\n"),
        ]
        let read = CfgHealthValues.read(files)
        XCTAssertEqual(read[.rate], .init(value: 30_000, source: .userconfig))                             // userconfig wins
        XCTAssertEqual(read[.clUpdaterate], .init(value: 40, source: .config))
        XCTAssertEqual(read[.exInterp], .init(value: 0.01, source: .userconfig))
        XCTAssertEqual(read[.fpsMax].source, .userconfig)
        XCTAssertEqual(read[.clCmdrate], .init(value: 30, source: .engineDefault))                         // not a number: the default
        XCTAssertEqual(read[.clDlmax], .init(value: 128, source: .engineDefault))
        let last = CfgHealthValues.read([.config: bytes("rate 1000\nrate 2000\n")])
        XCTAssertEqual(last[.rate].value, 2000)                                                            // the last line wins
        XCTAssertEqual(CfgValueSource.userconfig.title, "userconfig.cfg")
    }

    // MARK: A2S_RULES (§92.3, criterion 2)

    private func limits(_ rules: [(String, String)]) -> CfgServerLimits? {
        CfgServerLimits(rules: ServerRulesResult(rules: rules.map { ServerRule(name: $0.0, value: $0.1) }, truncated: false))
    }

    func testServerLimitsAreReadFromTheRules() {
        XCTAssertEqual(limits([("sv_maxrate", "20000"), ("sv_minrate", "2500"), ("sv_maxupdaterate", "101"), ("sv_minupdaterate", "10"), ("mp_timelimit", "20")]),
                       CfgServerLimits(maxRate: 20_000, minRate: 2500, maxUpdateRate: 101, minUpdateRate: 10))
        XCTAssertEqual(limits([("SV_MAXRATE", "15000")])?.maxRate, 15_000)                                // names are not case sensitive
        XCTAssertNil(limits([("mp_timelimit", "20")]))                                                    // none of the four
        XCTAssertNil(limits([("sv_maxrate", "x")])?.maxRate)
        XCTAssertEqual(limits([("sv_maxrate", "0")])?.rateCeiling, nil)
        XCTAssertEqual(limits([("sv_maxrate", "20000")])?.summary, "sv_maxrate 20000")
    }

    private func transport(rules: [UInt8]?, clock: TestClock) -> FakeUDPTransport {
        FakeUDPTransport(clock: clock, responder: A2SQueryFixture.server(rules: rules))
    }

    func testRulesReadSuccessfullyChangeTheSuggestions() async {
        let clock = TestClock()
        let rules = A2SQueryFixture.rules([("sv_maxrate", "15000"), ("sv_maxupdaterate", "60"), ("sv_minupdaterate", "10")])
        let status = await CfgHealthService.serverStatus(endpoint: UDPEndpoint(address: ServerAddress.parse("192.0.2.10")!, port: 27015),
                                                         transport: transport(rules: rules, clock: clock), now: { clock.now })
        XCTAssertEqual(status, .read(CfgServerLimits(maxRate: 15_000, minRate: nil, maxUpdateRate: 60, minUpdateRate: 10)))
        let files: [CfgFile: [UInt8]] = [.config: bytes("rate 10000\ncl_updaterate 101\ncl_cmdrate 101\nex_interp 0.01\ncl_cmdbackup 4\nfps_max 100\ncl_dlmax 1024\n")]
        let report = CfgHealthService.report(files: files, server: status, quality: nil)
        XCTAssertEqual(report.recommendations.map(\.key), [.rate, .clUpdaterate, .fpsMax])                // cl_cmdrate 101 = cl_updaterate 101: fine
        XCTAssertEqual(report.recommendations.first { $0.key == .rate }?.recommended, 15_000)
        XCTAssertEqual(report.recommendations.first { $0.key == .rate }?.source, .serverRule)
        XCTAssertEqual(report.recommendations.first { $0.key == .clUpdaterate }?.recommended, 60)
        XCTAssertEqual(report.recommendations.first { $0.key == .clUpdaterate }?.source, .serverRule)
        XCTAssertEqual(report.recommendations.first { $0.key == .fpsMax }?.source, .general)
    }

    func testFailingRulesFallBackToGeneralValuesAndSaySo() async throws {
        let clock = TestClock()
        for rules: [UInt8]? in [nil, [0xFF, 0xFF, 0xFF, 0xFF, 0x45, 0x01]] {                              // silence, a broken reply
            let status = await CfgHealthService.serverStatus(endpoint: UDPEndpoint(address: ServerAddress.parse("192.0.2.10")!, port: 27015),
                                                             transport: transport(rules: rules, clock: clock), now: { clock.now })
            XCTAssertEqual(status, .failed)
            let report = CfgHealthService.report(files: [.config: bytes("rate 10000\ncl_updaterate 20\n")], server: status, quality: nil)
            XCTAssertEqual(report.server, .failed)
            XCTAssertEqual(report.recommendations.first { $0.key == .rate }?.recommended, 25_000)           // the general value …
            XCTAssertEqual(report.recommendations.first { $0.key == .rate }?.source, .general)               // … and it says "general"
        }
        L10n.$bundle.withValue(L10n.languageBundle("tr")) { XCTAssertEqual(L10n.text(.cfghealthRulesFailed), "Sunucu kuralları okunamadı; genel değerler kullanıldı.") }
        L10n.$bundle.withValue(L10n.languageBundle("en")) { XCTAssertEqual(L10n.text(.cfghealthRulesFailed), "Server rules could not be read; general values were used.") }
        // the model reports an unresolvable server as failed, too
        let env = try TestAppEnvironment()
        let model = env.makeModel(udp: transport(rules: nil, clock: env.clock))
        model.gameTrackerEnabled = false
        model.addServer(ServerDraft(label: "S", host: "192.0.2.10"))
        let report = await model.cfgHealthReport(serverID: model.servers[0].id)
        XCTAssertEqual(report.server, .failed)
        let general = await model.cfgHealthReport(serverID: nil)
        XCTAssertEqual(general.server, .notRequested)
    }

    func testTheWarningHeaderIsAlwaysTheSame() {
        L10n.$bundle.withValue(L10n.languageBundle("tr")) {
            XCTAssertEqual(CfgHealth.warningHeader, "Bunlar öneridir; sunucunun kuralları önceliklidir. Bazı turnuva sunucuları belirli değerleri zorunlu tutar.")
        }
        L10n.$bundle.withValue(L10n.languageBundle("en")) {
            XCTAssertEqual(CfgHealth.warningHeader, "These are suggestions; the server's rules come first. Some tournament servers require certain values.")
        }
        L10n.$bundle.withValue(L10n.languageBundle("en")) {
            let rec = CfgRecommendation(key: .rate, severity: .warning, current: 3500, currentSource: .engineDefault, recommended: 15_000, reason: .rateServer(15_000), source: .serverRule)
            XCTAssertEqual(rec.severity.title, "Warning")
            XCTAssertEqual(rec.source.title, "server rule")
            XCTAssertEqual(rec.reason.text, "A low rate throttles updates; the server allows at most 15000.")
            XCTAssertEqual(CfgHealthSource.general.title, "general")
            XCTAssertEqual(CfgHealthSeverity.info.title, "Info")
        }
    }

    // MARK: nothing is written without confirmation (§92.8-3)

    private func make(config: String, running: Bool = false) async throws -> (TestAppEnvironment, AppModel, FakeGameDetector, URL) {
        let env = try TestAppEnvironment()
        try Data(bytes(config)).write(to: env.valveDir.appendingPathComponent("config.cfg"))
        let detector = FakeGameDetector(running: running)
        let model = env.makeModel(game: detector)
        model.gameTrackerEnabled = false
        await model.refresh().value
        return (env, model, detector, env.valveDir)
    }

    func testAChecknNeverWritesAndApplyGoesThroughTheSection91Path() async throws {
        let config = "// mine\r\nrate 10000\r\ncl_updaterate 60\r\ncl_cmdrate 60\r\nex_interp 0.1\r\ncl_cmdbackup 4\r\nfps_max 100\r\ncl_dlmax 1024\r\ngamma 3\r\n"
        let (env, model, detector, valve) = try await make(config: config)
        defer { _ = env }
        let before = try Data(contentsOf: valve.appendingPathComponent("config.cfg"))
        let report = await model.cfgHealthReport(serverID: nil)
        XCTAssertEqual(report.recommendations.map(\.key), [.rate, .exInterp])
        let again = await model.cfgHealthReport(serverID: nil)
        XCTAssertEqual(again, report)
        XCTAssertEqual(try Data(contentsOf: valve.appendingPathComponent("config.cfg")), before)           // checking and previewing wrote nothing
        let preview = model.cfgHealthPlan(report.recommendations)
        XCTAssertEqual(preview.changedFiles, [.config])
        XCTAssertEqual(preview.changes.map(\.key).sorted(), ["ex_interp", "rate"])
        XCTAssertEqual(try Data(contentsOf: valve.appendingPathComponent("config.cfg")), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: valve.path).filter { $0.hasSuffix(".appbak") }, [])
        XCTAssertTrue(model.cfgSnapshots.isEmpty)
        // while the game runs the apply is refused: no write, no snapshot, no appbak
        detector.isRunning = true
        guard case .failure(.gameRunning) = model.applyCfgHealth(report.recommendations) else { return XCTFail("refused") }
        XCTAssertEqual(try Data(contentsOf: valve.appendingPathComponent("config.cfg")), before)
        XCTAssertTrue(model.cfgSnapshots.isEmpty)
        detector.isRunning = false
        // the confirmed apply: snapshot, appbak, atomic write; line endings and the other lines stay
        let outcome = try model.applyCfgHealth(report.recommendations).get()
        XCTAssertEqual(outcome.snapshot?.reason, .preWrite)
        XCTAssertEqual(try Data(contentsOf: valve.appendingPathComponent("config.cfg.appbak")), before)
        XCTAssertEqual(String(decoding: try Data(contentsOf: valve.appendingPathComponent("config.cfg")), as: UTF8.self),
                       "// mine\r\nrate \"25000\"\r\ncl_updaterate 60\r\ncl_cmdrate 60\r\nex_interp \"0.01\"\r\ncl_cmdbackup 4\r\nfps_max 100\r\ncl_dlmax 1024\r\ngamma 3\r\n")
        let after = await model.cfgHealthReport(serverID: nil)
        XCTAssertEqual(after.recommendations, [])
    }

    func testApplyWritesWhereTheValueTakesEffect() {
        let rec = { (key: CfgHealthKey, value: Double) in
            CfgRecommendation(key: key, severity: .suggestion, current: 0, currentSource: .config, recommended: value, reason: .rate, source: .general)
        }
        let files: [CfgFile: [UInt8]] = [.config: bytes("rate 1\nfps_max 50\n"), .userconfig: bytes("rate 2\n")]
        let plan = CfgHealthPlanner.plan([rec(.rate, 25_000), rec(.fpsMax, 100), rec(.clDlmax, 1024), rec(.clCmdbackup, 4)], files: files)
        XCTAssertEqual(String(decoding: plan.files[.userconfig] ?? [], as: UTF8.self), "rate \"25000\"\n")        // set in userconfig.cfg: changed there
        XCTAssertEqual(String(decoding: plan.files[.config] ?? [], as: UTF8.self), "rate 1\nfps_max \"100\"\ncl_dlmax \"1024\"\ncl_cmdbackup \"4\"\n")   // set in config.cfg / archived: config.cfg
        // without a file: the §91 table decides (archived → config.cfg)
        let empty = CfgHealthPlanner.plan([rec(.clDlmax, 1024)], files: [:])
        XCTAssertEqual(empty.changedFiles, [.config])
        XCTAssertEqual(CfgTargetTable.target(kind: .cvar, key: "cl_cmdbackup"), .config)
    }

    func testHideASuggestionPerKeyAndPerProfile() async throws {
        let (env, model, _, _) = try await make(config: "rate 10000\ncl_dlmax 100\n")
        defer { _ = env }
        let all = await model.cfgHealthReport(serverID: nil)
        XCTAssertTrue(all.recommendations.contains { $0.key == .rate })
        model.hideCfgHealth(.rate)
        let hiddenReport = await model.cfgHealthReport(serverID: nil)
        XCTAssertFalse(hiddenReport.recommendations.contains { $0.key == .rate })
        XCTAssertTrue(hiddenReport.recommendations.contains { $0.key == .clDlmax })
        XCTAssertEqual(hiddenReport.hiddenCount, 1)
        let withHidden = await model.cfgHealthReport(serverID: nil, includeHidden: true)
        XCTAssertTrue(withHidden.recommendations.contains { $0.key == .rate })
        // another profile is not affected
        XCTAssertNil(model.addProfile(name: "Other", dataRoot: nil, gamedir: "gearbox"))
        let other = try XCTUnwrap(model.profileList.profiles.first { $0.name == "Other" }?.id)
        XCTAssertEqual(CfgHealthHidden(defaults: env.defaults).hidden(profile: other), [])
        XCTAssertEqual(CfgHealthHidden(defaults: env.defaults).hidden(profile: model.profileList.activeID), ["rate"])
        model.unhideCfgHealth()
        let restored = await model.cfgHealthReport(serverID: nil)
        XCTAssertTrue(restored.recommendations.contains { $0.key == .rate })
    }

    func testTheLastQualityTestFeedsTheCmdbackupRule() async throws {
        let (env, model, _, _) = try await make(config: "rate 25000\ncl_updaterate 60\ncl_cmdrate 60\nex_interp 0.01\ncl_cmdbackup 2\nfps_max 100\ncl_dlmax 1024\n")
        defer { _ = env }
        let none = await model.cfgHealthReport(serverID: nil)
        XCTAssertEqual(none.recommendations, [])
        let layer = LayerStats(sent: 60, recv: 57, late: 0, lossPct: 5, min: 30, avg: 40, median: 40, p95: 60, max: 80, jitter: 12, spikes: 0)
        let record = QualityRecord(ts: env.clock.now, serverID: nil, host: "192.0.2.10", port: 27015, durationSec: 30, iface: "wifi",
                                   layers: QualityLayers(gateway: nil, icmp: nil, a2s: layer), verdict: .fair, hint: nil)
        try QualityStore(fileURL: AppPaths(home: env.home).qualityFile).append(record, now: env.clock.now)
        let report = await model.cfgHealthReport(serverID: nil)
        XCTAssertEqual(report.quality, CfgHealthQuality(lossPct: 5, jitter: 12))
        XCTAssertEqual(report.recommendations.map(\.key), [.clCmdbackup])
        XCTAssertEqual(report.recommendations.first?.recommended, 6)
    }

    // MARK: CLI (§92.7)

    private func cli(config: String, transport: FakeUDPTransport? = nil, clock: TestClock = TestClock()) throws -> (CLIContext, URL, TempDirectory) {
        let temp = try TempDirectory()
        let paths = AppPaths(home: temp.url)
        let valve = paths.defaultDataRoot.appendingPathComponent("valve", isDirectory: true)
        try FileManager.default.createDirectory(at: valve, withIntermediateDirectories: true)
        try Data(bytes(config)).write(to: valve.appendingPathComponent("config.cfg"))
        let stamp = Date(timeIntervalSince1970: 1_793_000_000)
        let snapshot = Snapshot(savedAt: stamp, gamedir: "valve", dataRoot: paths.defaultDataRoot.path, displayName: "N", model: "gordon", rawID: "0",
                                identitySource: "x", network: NetworkInfo(publicIP: "203.0.113.7", lanIPs: [], checkedAt: stamp), servers: [])
        try SnapshotStore(fileURL: paths.snapshotFile).save(snapshot)
        var context = CLIContext(version: "2.33.0", build: "65", paths: paths, environment: [:], fileSystem: LocalFileSystem(),
                                 resolver: FakeAddressResolver(), udpTransport: transport ?? FakeServer.healthy(clock: clock), now: { clock.now })
        context.defaultsSuite = "CfgHealthTests-unused"
        return (context, valve, temp)
    }

    func testCLIParsing() {
        XCTAssertEqual(CLIParser.parse(["cfg", "check"]), .success(.cfg(.check(server: nil), json: false)))
        XCTAssertEqual(CLIParser.parse(["cfg", "check", "--json"]), .success(.cfg(.check(server: nil), json: true)))
        XCTAssertEqual(CLIParser.parse(["cfg", "check", "--server", "192.0.2.10:27016", "--json"]),
                       .success(.cfg(.check(server: CLIHostPortValue(host: "192.0.2.10", port: 27016)), json: true)))
        for bad in [["cfg", "check", "extra"], ["cfg", "check", "--yes"], ["cfg", "check", "--keys", "a"], ["cfg", "check", "--server", "bad host!"],
                    ["cfg", "list", "--server", "192.0.2.10"]] {
            guard case .failure = CLIParser.parse(bad) else { return XCTFail("\(bad) must be refused") }
        }
    }

    func testCLIReadsOnlyAndExitsThirteenWithSuggestions() async throws {
        let (context, valve, temp) = try cli(config: "rate 10000\ncl_updaterate 20\ncl_cmdrate 30\nex_interp 0.1\ncl_cmdbackup 2\nfps_max 100\ncl_dlmax 100\n")
        defer { _ = temp }
        let before = try Data(contentsOf: valve.appendingPathComponent("config.cfg"))
        let result = await CLIRunner.run(arguments: ["cfg", "check", "--json"], context: context)
        XCTAssertEqual(result.exitCode, 13)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
        let items = try XCTUnwrap(object["recommendations"] as? [[String: Any]])
        XCTAssertEqual(Set(items.compactMap { $0["key"] as? String }), ["rate", "cl_updaterate", "cl_dlmax"])
        XCTAssertEqual(object["server"] as? String, "general")
        XCTAssertEqual(try Data(contentsOf: valve.appendingPathComponent("config.cfg")), before)           // only reads
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: valve.path), ["config.cfg"])
        let text = await CLIRunner.run(arguments: ["cfg", "check"], context: context)
        XCTAssertEqual(text.exitCode, 13)
        XCTAssertTrue(text.stdout.contains("These are suggestions"))
        XCTAssertTrue(text.stdout.contains("rate: 10000 → 25000"))
        // a clean config: exit 0
        let (clean, _, tempClean) = try cli(config: "rate 25000\ncl_updaterate 60\ncl_cmdrate 60\nex_interp 0.01\ncl_cmdbackup 4\nfps_max 100\ncl_dlmax 1024\n")
        defer { _ = tempClean }
        let none = await CLIRunner.run(arguments: ["cfg", "check"], context: clean)
        XCTAssertEqual(none.exitCode, 0)
        XCTAssertTrue(none.stdout.contains("No suggestions"))
    }

    func testCLIWithAServerUsesItsLimitsOrSaysTheyCouldNotBeRead() async throws {
        let config = "rate 10000\ncl_updaterate 60\ncl_cmdrate 60\nex_interp 0.01\ncl_cmdbackup 4\nfps_max 100\ncl_dlmax 1024\n"
        let clock = TestClock()
        let rules = A2SQueryFixture.rules([("sv_maxrate", "15000")])
        let (ok, _, tempOK) = try cli(config: config, transport: FakeUDPTransport(clock: clock, responder: A2SQueryFixture.server(rules: rules)), clock: clock)
        defer { _ = tempOK }
        let read = await CLIRunner.run(arguments: ["cfg", "check", "--server", "192.0.2.10:27015", "--json"], context: ok)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(read.stdout.utf8)) as? [String: Any])
        XCTAssertEqual(object["server"] as? String, "read")
        XCTAssertEqual((object["recommendations"] as? [[String: Any]])?.first?["recommended"] as? Double, 15_000)
        XCTAssertEqual((object["recommendations"] as? [[String: Any]])?.first?["source"] as? String, "serverRule")
        let (down, _, tempDown) = try cli(config: config, transport: FakeUDPTransport(clock: clock, responder: A2SQueryFixture.server(rules: nil)), clock: clock)
        defer { _ = tempDown }
        let failed = await CLIRunner.run(arguments: ["cfg", "check", "--server", "192.0.2.10:27015"], context: down)
        XCTAssertEqual(failed.exitCode, 13)
        XCTAssertTrue(failed.stdout.contains("server rules could not be read; general values were used"))
        XCTAssertTrue(failed.stdout.contains("rate: 10000 → 25000 (general)"))
        let failedJSON = await CLIRunner.run(arguments: ["cfg", "check", "--server", "192.0.2.10:27015", "--json"], context: down)
        XCTAssertEqual((try XCTUnwrap(JSONSerialization.jsonObject(with: Data(failedJSON.stdout.utf8)) as? [String: Any]))["server"] as? String, "unreadable")
    }
}
