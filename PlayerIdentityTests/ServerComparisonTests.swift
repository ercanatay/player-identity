import XCTest
@testable import PlayerIdentity

/// §88 server comparison: score, exclusions, thresholds, sample counts, heat map, empty charts, export, live limits and
/// the window's selection. Everything injected: no network, no real waiting.
@MainActor
final class ServerComparisonTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

    private func input(_ name: String, banned: Bool = false, unreachable: Bool = false) -> CompareServerInput {
        CompareServerInput(id: UUID(), name: name, banned: banned, unreachable: unreachable)
    }

    private func samples(_ server: CompareServerInput, count: Int, ping: (Int) -> Int?, online: (Int) -> Bool = { _ in true },
                         players: (Int) -> Int? = { _ in 10 }, spacing: TimeInterval = 600, ageOffset: TimeInterval = 0) -> [MetricSample] {
        (0..<count).map { index in
            MetricSample(ts: now.addingTimeInterval(-ageOffset - Double(index) * spacing), serverID: server.id, host: "x",
                         online: online(index), ping: ping(index), players: players(index), maxPlayers: 32)
        }
    }

    private func layer(loss: Double = 0, sent: Int = 30, recv: Int? = nil, median: Double? = 40, p95: Double? = 50,
                       jitter: Double? = 3, noReply: Bool = false) -> LayerStats {
        let received = noReply ? 0 : (recv ?? sent)
        return LayerStats(sent: sent, recv: received, late: 0, lossPct: loss, min: 30, avg: 41, median: median, p95: p95, max: 70,
                          jitter: jitter, spikes: 0)
    }

    private func quality(_ server: CompareServerInput, loss: Double, ago: TimeInterval = 3600, verdict: QualityVerdict = .good) -> QualityRecord {
        QualityRecord(ts: now.addingTimeInterval(-ago), serverID: server.id, host: "x", port: 27015, durationSec: 30, iface: "wifi",
                      layers: QualityLayers(gateway: nil, icmp: nil, a2s: layer(loss: loss)), verdict: verdict, hint: nil)
    }

    // MARK: score and recommendation (§88.5, criterion 1)

    func testScoreFormula() {
        XCTAssertEqual(ComparisonMath.score(p95: 60, lossPct: 0, onlineRatio: 1), 60)
        XCTAssertEqual(ComparisonMath.score(p95: 60, lossPct: 2, onlineRatio: 1), 100)               // + 20 × loss %
        XCTAssertEqual(ComparisonMath.score(p95: 60, lossPct: 0, onlineRatio: 0.94), 110)            // online < 95 %: + 50
        XCTAssertEqual(ComparisonMath.score(p95: 60, lossPct: 0, onlineRatio: 0.95), 60)             // exactly 95 %: no penalty
        XCTAssertEqual(ComparisonMath.score(p95: 60, lossPct: nil, onlineRatio: nil), 60)            // never measured: adds nothing
        XCTAssertNil(ComparisonMath.score(p95: nil, lossPct: 0, onlineRatio: 1))
    }

    func testTheLowestScoreIsRecommendedAndTiesGiveNoWinner() {
        let a = input("A"), b = input("B"), c = input("C")
        let metrics = samples(a, count: 20, ping: { _ in 40 }) + samples(b, count: 20, ping: { _ in 80 }) + samples(c, count: 20, ping: { _ in 120 })
        let result = ComparisonMath.history(servers: [a, b, c], metrics: metrics, quality: [], range: .day, now: now, calendar: utc)
        XCTAssertEqual(result.recommendation, .server(id: a.id, name: "A"))
        XCTAssertEqual(result.columns.map(\.score), [40, 80, 120])
        // within ±5 of each other: no winner
        let close = ComparisonMath.history(servers: [a, b], metrics: samples(a, count: 20, ping: { _ in 40 }) + samples(b, count: 20, ping: { _ in 45 }),
                                           quality: [], range: .day, now: now, calendar: utc)
        XCTAssertEqual(close.recommendation, .noDifference)
        let apart = ComparisonMath.history(servers: [a, b], metrics: samples(a, count: 20, ping: { _ in 40 }) + samples(b, count: 20, ping: { _ in 45.1 > 45 ? 46 : 45 }),
                                           quality: [], range: .day, now: now, calendar: utc)
        XCTAssertEqual(apart.recommendation, .server(id: a.id, name: "A"))        // 6 apart
        // loss counts 20× in the score
        let lossy = ComparisonMath.history(servers: [a, b], metrics: samples(a, count: 20, ping: { _ in 40 }) + samples(b, count: 20, ping: { _ in 60 }),
                                           quality: [quality(a, loss: 3)], range: .day, now: now, calendar: utc)
        XCTAssertEqual(lossy.columns[0].score, 100)
        XCTAssertEqual(lossy.recommendation, .server(id: b.id, name: "B"))
    }

    func testBannedAndUnreachableServersAreNeverRecommended() {
        let good = input("Good"), banned = input("Banned", banned: true), down = input("Down", unreachable: true)
        let metrics = samples(good, count: 20, ping: { _ in 150 }) + samples(banned, count: 20, ping: { _ in 10 }) + samples(down, count: 20, ping: { _ in 12 })
        let result = ComparisonMath.history(servers: [good, banned, down], metrics: metrics, quality: [], range: .day, now: now, calendar: utc)
        XCTAssertEqual(result.recommendation, .server(id: good.id, name: "Good"))          // the cheapest scores are excluded
        XCTAssertEqual(result.columns[1].exclusion, .banned)
        XCTAssertEqual(result.columns[2].exclusion, .unreachable)
        XCTAssertNil(result.columns[0].exclusion)
        XCTAssertEqual(ComparisonMath.history(servers: [banned, down], metrics: metrics, quality: [], range: .day, now: now, calendar: utc).recommendation, .none)
        // an excluded server also does not make "no clear difference"
        let near = samples(good, count: 20, ping: { _ in 40 }) + samples(banned, count: 20, ping: { _ in 41 })
        XCTAssertEqual(ComparisonMath.history(servers: [good, banned], metrics: near, quality: [], range: .day, now: now, calendar: utc).recommendation,
                       .server(id: good.id, name: "Good"))
        L10n.$bundle.withValue(L10n.languageBundle("en")) {
            XCTAssertEqual(CompareExclusion.banned.note, "Banned — not recommended")
            XCTAssertEqual(CompareExclusion.unreachable.note, "Unreachable — not recommended")
        }
    }

    func testExclusionStateFollowsTheCheckAndFallsBackToTheDiagnosis() {
        func state(_ ban: BanStatus?, _ diagnosis: DiagnosisVerdict?) -> String {
            let value = ComparisonMath.exclusionState(banStatus: ban, lastDiagnosis: diagnosis)
            return "\(value.banned)/\(value.unreachable)"
        }
        XCTAssertEqual(state(.ipBanned, nil), "true/false")
        XCTAssertEqual(state(.cidBanned, nil), "true/false")
        XCTAssertEqual(state(.goldSrcBanned, nil), "true/false")
        XCTAssertEqual(state(.unreachable, nil), "false/true")
        XCTAssertEqual(state(.ipOk, .ipBanned), "false/false")            // a fresh clean check beats an old diagnosis
        XCTAssertEqual(state(.ipBanned, .rangeBanned), "true/false")
        XCTAssertEqual(state(nil, .rangeBanned), "true/false")
        XCTAssertEqual(state(.unknown, .cidBanned), "true/false")
        XCTAssertEqual(state(nil, .noBan), "false/false")
        XCTAssertEqual(state(nil, nil), "false/false")
    }

    // MARK: sample counts (§88.3, criterion 3)

    func testFewerThanTenSamplesAreInsufficientData() {
        let few = input("Few"), enough = input("Enough")
        let metrics = samples(few, count: 9, ping: { _ in 30 }) + samples(enough, count: 10, ping: { _ in 90 })
        let result = ComparisonMath.history(servers: [few, enough], metrics: metrics, quality: [], range: .day, now: now, calendar: utc)
        XCTAssertTrue(result.columns[0].insufficient)
        XCTAssertNil(result.columns[0].medianPing)
        XCTAssertNil(result.columns[0].score)
        XCTAssertEqual(result.columns[0].exclusion, .insufficient)
        XCTAssertFalse(result.columns[1].insufficient)
        XCTAssertEqual(result.columns[1].medianPing, 90)
        XCTAssertEqual(result.recommendation, .server(id: enough.id, name: "Enough"))     // only the enough one counts
        L10n.$bundle.withValue(L10n.languageBundle("tr")) { XCTAssertEqual(CompareExclusion.insufficient.note, "Yetersiz veri") }
    }

    func testTheRangeLimitsTheSamples() {
        let a = input("A")
        let recent = samples(a, count: 10, ping: { _ in 50 }, spacing: 60)                       // last 10 minutes
        let older = samples(a, count: 30, ping: { _ in 500 }, spacing: 3600, ageOffset: 2 * 86400)   // 2–3 days ago
        let day = ComparisonMath.history(servers: [a], metrics: recent + older, quality: [], range: .day, now: now, calendar: utc)
        XCTAssertEqual(day.columns[0].sampleCount, 10)
        XCTAssertEqual(day.columns[0].medianPing, 50)
        let week = ComparisonMath.history(servers: [a], metrics: recent + older, quality: [], range: .week, now: now, calendar: utc)
        XCTAssertEqual(week.columns[0].sampleCount, 40)
        XCTAssertEqual(week.columns[0].p95Ping, 500)
        XCTAssertEqual(CompareRange.day.seconds, 86_400)
        XCTAssertEqual(CompareRange.week.seconds, 604_800)
    }

    func testColumnValues() {
        let a = input("A")
        // 20 samples: 5 offline, pings 1…15 for the online ones.
        let metrics = samples(a, count: 20, ping: { $0 < 15 ? $0 + 1 : nil }, online: { $0 < 15 }, players: { $0 })
        let q = [quality(a, loss: 2, ago: 7200, verdict: .fair), quality(a, loss: 4, ago: 60, verdict: .poor)]
        let column = ComparisonMath.history(servers: [a], metrics: metrics, quality: q, range: .day, now: now, calendar: utc).columns[0]
        XCTAssertEqual(column.medianPing, 8)
        XCTAssertEqual(column.p95Ping, 15)
        XCTAssertEqual(column.onlineRatio, 0.75)
        XCTAssertEqual(column.averagePlayers, 9.5)
        XCTAssertEqual(column.lossPct, 3)                              // mean of the quality tests in the range
        XCTAssertEqual(column.verdict, .poor)                          // the newest badge …
        XCTAssertEqual(column.verdictDate, now.addingTimeInterval(-60))   // … and its date
        XCTAssertEqual(column.score, 15 + 60 + 50)                     // p95 + 20 × 3 + online < 95 %
        // a quality test outside the range does not count for the loss, but is still the "last" badge
        let old = ComparisonMath.history(servers: [a], metrics: metrics, quality: [quality(a, loss: 9, ago: 3 * 86400)], range: .day, now: now, calendar: utc).columns[0]
        XCTAssertNil(old.lossPct)
        XCTAssertEqual(old.verdict, .good)
    }

    // MARK: heat map (§88.4)

    func testHeatMapAveragesPlayersPerHourAndGraysThinRows() {
        let rich = input("Rich"), thin = input("Thin")
        // 50 samples, one per 30 minutes, players = hour-of-day based
        func at(_ hour: Int, minute: Int = 0, day: Int = 0, server: CompareServerInput, players: Int) -> MetricSample {
            let base = utc.startOfDay(for: now).addingTimeInterval(-Double(day) * 86400)
            return MetricSample(ts: base.addingTimeInterval(Double(hour) * 3600 + Double(minute) * 60), serverID: server.id, host: "x",
                                online: true, ping: 20, players: players, maxPlayers: 32)
        }
        var metrics: [MetricSample] = []
        for day in 1...3 { for hour in 0..<24 { metrics.append(at(hour, day: day, server: rich, players: hour == 20 ? 30 : 5)) } }
        metrics.append(at(20, minute: 30, day: 1, server: rich, players: 20))                 // hour 20 averages (30+30+30+20)/4
        for hour in 0..<10 { metrics.append(at(hour, day: 1, server: thin, players: 7)) }
        let result = ComparisonMath.history(servers: [rich, thin], metrics: metrics, quality: [], range: .week, now: now, calendar: utc)
        XCTAssertEqual(result.heat[0].hours.count, 24)
        XCTAssertEqual(result.heat[0].hours[20], 27.5)
        XCTAssertEqual(result.heat[0].hours[3], 5)
        XCTAssertEqual(result.columns[0].busiestHour, 20)
        XCTAssertEqual(result.heat[0].sampleCount, 73)
        XCTAssertFalse(result.heat[0].isGray)                                             // ≥ 50 samples
        XCTAssertEqual(result.heat[1].sampleCount, 10)
        XCTAssertTrue(result.heat[1].isGray)                                              // < 50 samples
        XCTAssertNil(result.heat[1].hours[15])
        // exactly 50 is not gray, 49 is
        let fifty = (0..<50).map { MetricSample(ts: now.addingTimeInterval(-Double($0) * 60), serverID: rich.id, host: "x", online: true, ping: 1, players: 1, maxPlayers: 2) }
        XCTAssertFalse(ComparisonMath.history(servers: [rich], metrics: fifty, quality: [], range: .day, now: now, calendar: utc).heat[0].isGray)
        XCTAssertTrue(ComparisonMath.history(servers: [rich], metrics: Array(fifty.dropLast()), quality: [], range: .day, now: now, calendar: utc).heat[0].isGray)
        XCTAssertEqual(ComparisonMath.heatmapMinSamples, 50)
        // the heat map always looks at 7 days, whatever the range says
        let eight = samples(rich, count: 60, ping: { _ in 5 }, spacing: 3600 * 3, ageOffset: 8 * 86400)
        XCTAssertEqual(ComparisonMath.history(servers: [rich], metrics: eight, quality: [], range: .day, now: now, calendar: utc).heat[0].sampleCount, 0)
    }

    // MARK: empty charts (criterion 3)

    func testEmptyDataGivesInsufficientColumnsAndRendersWithoutCrashing() throws {
        let a = input("A"), b = input("B")
        let result = ComparisonMath.history(servers: [a, b], metrics: [], quality: [], range: .week, now: now, calendar: utc)
        XCTAssertTrue(result.columns.allSatisfy(\.insufficient))
        XCTAssertTrue(result.columns.allSatisfy { $0.pingSeries.isEmpty })
        XCTAssertTrue(result.heat.allSatisfy { $0.isGray && $0.hours.allSatisfy { $0 == nil } })
        XCTAssertEqual(result.recommendation, .none)
        let data = try XCTUnwrap(L10n.$bundle.withValue(L10n.languageBundle("en")) { CompareImage.png(result: result, model: nil) })
        XCTAssertEqual(Array(data.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])      // a PNG
        XCTAssertFalse(ComparisonExport.csv(result).isEmpty)
        // live with nothing measured yet
        let live = ComparisonMath.live(servers: [a, b], records: [:], metrics: [], range: .day, now: now, calendar: utc)
        XCTAssertTrue(live.columns.allSatisfy(\.insufficient))
        XCTAssertNotNil(L10n.$bundle.withValue(L10n.languageBundle("en")) { CompareImage.png(result: live, model: nil) })
    }

    func testAFullResultRendersToPNG() throws {
        let a = input("A"), b = input("B", banned: true)
        let metrics = samples(a, count: 60, ping: { 30 + $0 % 7 }, spacing: 1800) + samples(b, count: 60, ping: { 20 + $0 % 5 }, spacing: 1800)
        let result = ComparisonMath.history(servers: [a, b], metrics: metrics, quality: [quality(a, loss: 1)], range: .day, now: now, calendar: utc)
        let data = try XCTUnwrap(L10n.$bundle.withValue(L10n.languageBundle("tr")) { CompareImage.png(result: result, model: nil) })
        XCTAssertGreaterThan(data.count, 5_000)
    }

    // MARK: live (§88.3, criterion 2)

    func testLiveUsesTheServerLayerValues() {
        let a = input("A"), b = input("B"), c = input("C")
        let ok = QualityRecord(ts: now, serverID: a.id, host: "x", port: 27015, durationSec: 30, iface: "wifi",
                               layers: QualityLayers(gateway: nil, icmp: nil, a2s: layer(loss: 0, median: 40, p95: 55, jitter: 4)), verdict: .good, hint: .clean)
        let silent = QualityRecord(ts: now, serverID: b.id, host: "x", port: 27015, durationSec: 30, iface: "wifi",
                                   layers: QualityLayers(gateway: nil, icmp: nil, a2s: layer(loss: 100, recv: 0, median: nil, p95: nil, jitter: nil, noReply: true)),
                                   verdict: .unmeasurable, hint: nil)
        let result = ComparisonMath.live(servers: [a, b, c], records: [a.id: ok, b.id: silent], metrics: [], range: .day, now: now, calendar: utc)
        XCTAssertEqual(result.columns[0].medianPing, 40)
        XCTAssertEqual(result.columns[0].p95Ping, 55)
        XCTAssertEqual(result.columns[0].jitter, 4)
        XCTAssertEqual(result.columns[0].score, 55)
        XCTAssertTrue(result.columns[1].insufficient)                 // answered nothing
        XCTAssertTrue(result.columns[2].insufficient)                 // not measured
        XCTAssertEqual(result.recommendation, .server(id: a.id, name: "A"))
        XCTAssertEqual(result.mode, .live)
    }

    private func liveModel(_ env: TestAppEnvironment, time: VirtualTime, probes: ScriptedQualityProbes, servers count: Int) -> AppModel {
        let model = env.makeModel { deps in
            deps.qualityRunner = QualityTestRunner(icmp: probes, a2s: probes, clock: time.clock, now: { Date(timeIntervalSince1970: 1_800_000_000) })
            deps.qualityGateway = QualityTestTests.FixedGateway(info: GatewayInfo(address: ServerAddress.parse("192.0.2.1")!, interface: "en0"))
            deps.qualityKinds = QualityTestTests.FixedKinds()
            deps.interfaceReporter = InterfaceReporter(lister: FakeInterfaceLister([]), egress: FakeEgressRoute("en0"))
        }
        model.gameTrackerEnabled = false
        for index in 0..<count { model.addServer(ServerDraft(label: "S\(index)", host: "192.0.2.\(10 + index)")) }
        return model
    }

    func testLiveRunsOneHertzNoICMPAndAtMostFourStreams() async throws {
        let env = try TestAppEnvironment()
        let time = VirtualTime()
        let probes = ScriptedQualityProbes(clock: time.clock)
        let model = liveModel(env, time: time, probes: probes, servers: 5)
        for server in model.servers.prefix(4) { model.toggleCompareSelection(server.id) }
        XCTAssertTrue(model.canCompare)
        XCTAssertTrue(model.beginComparison())
        let tasks = model.startLiveComparison()
        XCTAssertEqual(tasks.count, 4)
        XCTAssertEqual(model.compareMode, .live)
        XCTAssertTrue(model.isLiveComparing)
        XCTAssertNil(model.startLiveComparison().first)                       // a second press while running does nothing
        await time.drive { for task in tasks { await task.value } }
        let times = probes.times
        XCTAssertTrue(times.icmp.isEmpty && times.gateway.isEmpty, "no ICMP")
        XCTAssertEqual(times.a2s.count, 4 * 30)                              // 30 s × 1 Hz × 4 streams
        // never more than four probes (one per server) in any second
        for start in stride(from: 0.0, through: 29.0, by: 0.25) {
            XCTAssertLessThanOrEqual(times.a2s.filter { $0 >= start && $0 < start + 1 }.count, 4, "at \(start)")
        }
        // each server: 30 probes at least a second apart
        for server in model.servers.prefix(4) {
            let record = try XCTUnwrap(model.qualityResults[server.id]?.record)
            XCTAssertEqual(record.layers.a2s.sent, 30)
            XCTAssertEqual(record.durationSec, 30)
            XCTAssertNil(record.layers.icmp)
            XCTAssertNil(record.layers.gateway)
        }
        XCTAssertEqual(QualityStore(fileURL: AppPaths(home: env.home).qualityFile).load().count, 4)    // written to quality.jsonl
        XCTAssertEqual(model.compareLiveRecords.count, 4)
        let result = await model.loadComparison()
        XCTAssertEqual(result.mode, .live)
        XCTAssertEqual(result.columns.compactMap(\.medianPing), [42, 42, 42, 42])
        XCTAssertEqual(result.columns.first?.pingSeries.count, 30)
        XCTAssertFalse(model.isLiveComparing)
    }

    func testTheRateOfOneServerIsOnePerSecond() async {
        let time = VirtualTime()
        let probes = ScriptedQualityProbes(clock: time.clock)
        let runner = QualityTestRunner(icmp: probes, a2s: probes, clock: time.clock, now: { Date(timeIntervalSince1970: 1_800_000_000) })
        let request = QualityTestRequest(host: "192.0.2.10", port: 27015, address: ServerAddress.parse("192.0.2.10")!, gateway: .unavailable,
                                         interface: .other, durationSeconds: 30, includeICMP: false, serverID: nil, interval: 1.0)
        _ = await time.drive { await runner.run(request) }
        let list = probes.times.a2s.sorted()
        XCTAssertEqual(list.count, 30)
        XCTAssertGreaterThanOrEqual(zip(list.dropFirst(), list).map { $0 - $1 }.min() ?? 0, 1.0 - 0.0001)
        XCTAssertTrue(probes.times.icmp.isEmpty)
        XCTAssertEqual(QualityTestRunner.interval, 0.5)                      // the §86 test keeps 2 Hz
    }

    func testTheGlobalLimitOfFourStreamsCountsOtherTests() async throws {
        let env = try TestAppEnvironment()
        let time = VirtualTime()
        let probes = ScriptedQualityProbes(clock: time.clock)
        let model = liveModel(env, time: time, probes: probes, servers: 5)
        let other = try XCTUnwrap(model.startQualityTest(for: model.servers[4].id, duration: 30))         // one §86 test is running
        for server in model.servers.prefix(4) { model.toggleCompareSelection(server.id) }
        XCTAssertTrue(model.beginComparison())
        let tasks = model.startLiveComparison()
        XCTAssertEqual(tasks.count, 3)                                       // the fourth one is refused: four at once at most
        XCTAssertEqual(model.qualityMessageText(for: model.servers[3].id).map { !$0.isEmpty }, true)
        await time.drive { await other.value; for task in tasks { await task.value } }
        XCTAssertNil(model.qualityResults[model.servers[3].id])
    }

    // MARK: selection and window (§88.2)

    func testCompareIsEnabledForTwoToFourServersOnly() throws {
        let env = try TestAppEnvironment()
        let model = liveModel(env, time: VirtualTime(), probes: ScriptedQualityProbes(clock: VirtualTime().clock), servers: 5)
        XCTAssertFalse(model.canCompare)
        model.toggleCompareSelection(model.servers[0].id)
        XCTAssertFalse(model.canCompare)                                     // 1: disabled
        XCTAssertFalse(model.beginComparison())
        model.toggleCompareSelection(model.servers[1].id)
        XCTAssertTrue(model.canCompare)                                      // 2
        model.toggleCompareSelection(model.servers[2].id)
        model.toggleCompareSelection(model.servers[3].id)
        XCTAssertTrue(model.canCompare)                                      // 4
        model.toggleCompareSelection(model.servers[4].id)
        XCTAssertFalse(model.canCompare)                                     // 5: disabled
        XCTAssertFalse(model.beginComparison())
        model.toggleCompareSelection(model.servers[4].id)
        XCTAssertTrue(model.isInCompareSelection(model.servers[0].id))
        XCTAssertTrue(model.beginComparison())
        XCTAssertEqual(model.compareIDs, model.servers.prefix(4).map(\.id))
        L10n.$bundle.withValue(L10n.languageBundle("tr")) { XCTAssertEqual(L10n.text(.compareHintSelect), "2–4 sunucu seç") }
        // a deleted server leaves the selection
        model.deleteServer(id: model.servers[0].id)
        XCTAssertEqual(model.compareSelectionCount, 3)
    }

    func testTheLastSelectionIsRememberedWhenTheWindowIsReopened() throws {
        let env = try TestAppEnvironment()
        let model = liveModel(env, time: VirtualTime(), probes: ScriptedQualityProbes(clock: VirtualTime().clock), servers: 3)
        model.toggleCompareSelection(model.servers[0].id)
        model.toggleCompareSelection(model.servers[2].id)
        XCTAssertTrue(model.beginComparison())
        model.clearCompareSelection()                                        // the list selection is gone …
        XCTAssertEqual(model.compareIDs, [model.servers[0].id, model.servers[2].id])   // … the comparison is not
        let again = env.makeModel()                                          // a new model on the same defaults
        XCTAssertEqual(again.compareIDs, [model.servers[0].id, model.servers[2].id])
    }

    // MARK: names and export (§88.6)

    func testNamesNeverCarryAnAddress() {
        L10n.$bundle.withValue(L10n.languageBundle("en")) {
            XCTAssertEqual(CompareNaming.displayName(label: "Night server", host: "192.0.2.10", index: 0), "Night server")
            XCTAssertEqual(CompareNaming.displayName(label: "192.0.2.10", host: "192.0.2.10", index: 0), "Server 1")
            XCTAssertEqual(CompareNaming.displayName(label: "192.0.2.10:27015", host: "x", index: 1), "Server 2")
            XCTAssertEqual(CompareNaming.displayName(label: "My 198.51.100.7 box", host: "x", index: 2), "Server 3")
            XCTAssertEqual(CompareNaming.displayName(label: "[2001:db8::1]", host: "x", index: 3), "Server 4")
            XCTAssertEqual(CompareNaming.displayName(label: "play.example.org", host: "play.example.org", index: 0), "Server 1")
            XCTAssertEqual(CompareNaming.displayName(label: "  ", host: "x", index: 0), "Server 1")
            XCTAssertEqual(CompareNaming.displayName(label: "Server: fun", host: "192.0.2.10", index: 0), "Server: fun")
        }
    }

    func testModelInputsAreNamedWithoutAddresses() throws {
        let env = try TestAppEnvironment()
        let model = env.makeModel()
        model.gameTrackerEnabled = false
        model.addServer(ServerDraft(label: "192.0.2.10", host: "192.0.2.10"))
        model.addServer(ServerDraft(label: "Friends", host: "192.0.2.11"))
        model.servers.forEach { model.toggleCompareSelection($0.id) }
        XCTAssertTrue(model.beginComparison())
        let inputs = model.comparisonInputs(history: [])
        L10n.$bundle.withValue(L10n.languageBundle("en")) { XCTAssertEqual(inputs.count, 2) }
        XCTAssertFalse(inputs.contains { $0.name.contains("192.0.2") })
        XCTAssertEqual(inputs[1].name, "Friends")
    }

    func testCSVHasNoAddressesAndEscapes() {
        let a = input("Friends, \"best\""), b = input("=cmd|calc"), c = input("Server 3", banned: true)
        let metrics = samples(a, count: 20, ping: { _ in 40 }) + samples(b, count: 20, ping: { _ in 90 }) + samples(c, count: 20, ping: { _ in 30 })
        let result = ComparisonMath.history(servers: [a, b, c], metrics: metrics, quality: [quality(a, loss: 1)], range: .week, now: now, calendar: utc)
        let csv = ComparisonExport.csv(result)
        let lines = csv.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        XCTAssertEqual(lines.count, 4)
        XCTAssertEqual(lines[0], "server,mode,range,samples,median_ping_ms,p95_ping_ms,online_pct,avg_players,busiest_hour,loss_pct,jitter_ms,last_quality,last_quality_date,score,note")
        XCTAssertTrue(lines[1].hasPrefix("\"Friends, \"\"best\"\"\",history,week,20,40.0,40.0,100.0,10.0,"))
        XCTAssertTrue(lines[2].hasPrefix("'=cmd|calc,"))                                  // no spreadsheet formula
        XCTAssertTrue(lines[3].hasSuffix(",banned"))
        XCTAssertNil(csv.range(of: #"\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}"#, options: .regularExpression))
        XCTAssertTrue(lines[1].contains("good,"))
    }

    func testTheRecommendationLine() {
        L10n.$bundle.withValue(L10n.languageBundle("en")) {
            XCTAssertEqual(ComparisonExport.recommendationText(.server(id: UUID(), name: "A")), "Recommendation: **A** (lowest latency and loss)")
            XCTAssertEqual(ComparisonExport.recommendationText(.noDifference), "No clear difference.")
        }
        L10n.$bundle.withValue(L10n.languageBundle("tr")) {
            XCTAssertEqual(ComparisonExport.recommendationText(.server(id: UUID(), name: "A")), "Öneri: **A** (en düşük gecikme ve kayıp)")
            XCTAssertEqual(ComparisonExport.recommendationText(.noDifference), "Belirgin fark yok.")
        }
    }
}
