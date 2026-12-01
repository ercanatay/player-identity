import XCTest
@testable import PlayerIdentity

/// Scripted A2S_INFO answers of the owner monitor; counts the queries it was asked.
final class ScriptedOwnerQuery: OwnerQuerying, @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [OwnerProbe] = []
    private var asked = 0
    private var fallbackProbe = OwnerProbe(ok: true, ping: 30, players: 4, maxPlayers: 16, map: "de_dust")

    var count: Int { lock.withLock { asked } }
    func script(_ probes: [OwnerProbe], then fallback: OwnerProbe? = nil) {
        lock.withLock {
            queue = probes
            if let fallback { fallbackProbe = fallback }
        }
    }

    func query(host: String, port: Int) async -> OwnerProbe {
        lock.withLock {
            asked += 1
            return queue.isEmpty ? fallbackProbe : queue.removeFirst()
        }
    }
}

/// "Is my own internet up" answer of the tests, and how often it was asked.
final class LocalInternet: @unchecked Sendable {
    private let lock = NSLock()
    private var up = true
    private var asked = 0
    var isUp: Bool {
        get { lock.withLock { up } }
        set { lock.withLock { up = newValue } }
    }
    var calls: Int { lock.withLock { asked } }
    func check() -> Bool { lock.withLock { asked += 1; return up } }
}

/// §94 server owner mode: outage state machine, 5-minute summaries, retention, double-query prevention, status page, CLI.
@MainActor
final class OwnerModeTests: XCTestCase {
    /// A multiple of 300 s: the first 5-minute slot starts here.
    private let t0 = Date(timeIntervalSince1970: 1_793_001_000)
    private let serverID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!

    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }
    private func ok(_ ping: Int? = 40, players: Int? = 5, map: String = "de_dust") -> OwnerProbe {
        OwnerProbe(ok: true, ping: ping, players: players, maxPlayers: 16, map: map)
    }

    private func observe(_ tracker: OwnerTracker, _ probe: OwnerProbe, at seconds: TimeInterval, settings: OwnerSettings = OwnerSettings(),
                         internet: LocalInternet = LocalInternet()) async -> [OwnerTracker.Event] {
        await tracker.observe(probe, at: at(seconds), settings: settings, localOnline: { internet.check() })
    }

    private func started(_ events: [OwnerTracker.Event]) -> OwnerIncident? {
        for case .incidentStarted(let incident) in events { return incident }
        return nil
    }

    private func ended(_ events: [OwnerTracker.Event]) -> (OwnerIncident, Bool)? {
        for case .incidentEnded(let incident, let interrupted) in events { return (incident, interrupted) }
        return nil
    }

    private func gaps(_ events: [OwnerTracker.Event]) -> [OwnerGap] {
        events.compactMap { if case .gap(let gap) = $0 { return gap } else { return nil } }
    }

    // MARK: outage detection (§94.4, AC 1)

    func testAnOutageStartsAtTheThirdFailureAfterTheLocalInternetIsConfirmed() async {
        let tracker = OwnerTracker(serverID: serverID)
        let internet = LocalInternet()
        _ = await observe(tracker, ok(), at: 0, internet: internet)
        var events = await observe(tracker, .silent, at: 60, internet: internet)
        events += await observe(tracker, .silent, at: 120, internet: internet)
        XCTAssertNil(started(events))
        XCTAssertEqual(internet.calls, 0, "the local internet is checked only when an outage is about to be announced")
        events = await observe(tracker, .silent, at: 180, internet: internet)
        let incident = try? XCTUnwrap(started(events))
        XCTAssertEqual(incident?.start, at(60), "the outage starts at the first failed check")
        XCTAssertEqual(incident?.confirmedLocalOnline, true)
        XCTAssertEqual(incident?.lastMap, "de_dust")
        XCTAssertEqual(incident?.lastPlayers, 5)
        XCTAssertNil(incident?.end)
        XCTAssertEqual(internet.calls, 1)
        // more failures are part of the same outage and ask nothing more
        let more = await observe(tracker, .silent, at: 240, internet: internet)
        XCTAssertNil(started(more))
        XCTAssertEqual(internet.calls, 1)
        XCTAssertNotNil(tracker.incident)
    }

    func testFewerFailuresThanTheThresholdNeverMakeAnOutage() async {
        let tracker = OwnerTracker(serverID: serverID)
        _ = await observe(tracker, .silent, at: 0)
        _ = await observe(tracker, .silent, at: 60)
        let events = await observe(tracker, ok(), at: 120)
        XCTAssertNil(started(events))
        XCTAssertNil(tracker.incident)
        // the interrupted run starts again from zero
        _ = await observe(tracker, .silent, at: 180)
        let again = await observe(tracker, .silent, at: 240)
        XCTAssertNil(started(again))
    }

    func testTheThresholdIsAdjustable() async {
        var two = OwnerSettings()
        two.failThreshold = 2
        let quick = OwnerTracker(serverID: serverID)
        _ = await observe(quick, .silent, at: 0, settings: two)
        let r1 = await observe(quick, .silent, at: 60, settings: two)
        XCTAssertNotNil(started(r1))
        var ten = OwnerSettings()
        ten.failThreshold = 10
        let slow = OwnerTracker(serverID: serverID)
        for index in 0..<9 {
            let r2 = await observe(slow, .silent, at: TimeInterval(index * 60), settings: ten)
            XCTAssertNil(started(r2))
        }
        let r3 = await observe(slow, .silent, at: 540, settings: ten)
        XCTAssertNotNil(started(r3))
        XCTAssertEqual(OwnerSettings(failThreshold: 99).clamped.failThreshold, 10)
        XCTAssertEqual(OwnerSettings(failThreshold: 0).clamped.failThreshold, 2)
        XCTAssertEqual(OwnerSettings(interval: 5).clamped.interval, 30)
        XCTAssertEqual(OwnerSettings(interval: 9999).clamped.interval, 300)
    }

    func testWhenTheLocalInternetIsDownNoOutageIsAnnounced() async {
        let tracker = OwnerTracker(serverID: serverID)
        let internet = LocalInternet()
        internet.isUp = false
        _ = await observe(tracker, ok(), at: 0, internet: internet)
        _ = await observe(tracker, .silent, at: 60, internet: internet)
        _ = await observe(tracker, .silent, at: 120, internet: internet)
        let events = await observe(tracker, .silent, at: 180, internet: internet)
        XCTAssertNil(started(events))
        XCTAssertNil(tracker.incident)
        let gap = try? XCTUnwrap(gaps(events).first)
        XCTAssertEqual(gap?.reason, .local)
        XCTAssertEqual(gap?.start, at(60))
        XCTAssertEqual(gap?.end, at(180))
        // those failed checks never happened: not in the summaries (so not in the uptime)
        let summaries = tracker.flush()
        XCTAssertEqual(summaries.map(\.samples), [1])
        XCTAssertEqual(summaries.first?.okSamples, 1)
        // the connection returns, the server is still silent: three new failures are needed
        internet.isUp = true
        _ = await observe(tracker, .silent, at: 240, internet: internet)
        _ = await observe(tracker, .silent, at: 300, internet: internet)
        let real = await observe(tracker, .silent, at: 360, internet: internet)
        XCTAssertEqual(started(real)?.start, at(240))
    }

    func testAnOutageEndsAfterTwoSuccessesInARow() async {
        let tracker = OwnerTracker(serverID: serverID)
        for index in 0..<3 { _ = await observe(tracker, .silent, at: TimeInterval(index * 60)) }
        XCTAssertNotNil(tracker.incident)
        let r4 = await observe(tracker, ok(), at: 180)
        XCTAssertNil(ended(r4), "one success is not enough")
        XCTAssertNotNil(tracker.incident)
        let r5 = await observe(tracker, .silent, at: 240)
        XCTAssertNil(ended(r5), "a failure resets the run")
        let r6 = await observe(tracker, ok(), at: 300)
        XCTAssertNil(ended(r6))
        let events = await observe(tracker, ok(), at: 360)
        let result = try? XCTUnwrap(ended(events))
        XCTAssertEqual(result?.0.end, at(300), "the outage ends at the first success of the closing run")
        XCTAssertEqual(result?.0.durationSec, 300)
        XCTAssertEqual(result?.1, false)
        XCTAssertNil(tracker.incident)
    }

    func testSleepOrAClosedAppIsNoMeasurementNotAnOutage() async {
        let tracker = OwnerTracker(serverID: serverID)
        _ = await observe(tracker, ok(), at: 0)
        _ = await observe(tracker, ok(), at: 60)
        tracker.nextGapReason = .sleep
        // an hour later, one failure: the hour is a gap, and nothing says the server was down in it
        let events = await observe(tracker, .silent, at: 3660)
        XCTAssertNil(started(events))
        let gap = try? XCTUnwrap(gaps(events).first)
        XCTAssertEqual(gap?.reason, .sleep)
        XCTAssertEqual(gap?.start, at(60))
        XCTAssertEqual(gap?.end, at(3660))
        // the app closed (no sleep note): the reason is "closed"
        let other = OwnerTracker(serverID: serverID)
        _ = await observe(other, ok(), at: 0)
        let r7 = await observe(other, ok(), at: 7200)
        XCTAssertEqual(gaps(r7).first?.reason, .closed)
        // the uptime never counts the hour: only measured checks are in the summaries
        var summaries = tracker.flush()
        for case .summaries(let list) in events { summaries += list }
        XCTAssertEqual(summaries.map(\.samples).reduce(0, +), 2, "the unconfirmed failure after the hour is not counted either")
        // a normal pace is no gap (an interval of 60 s tolerates 3 × 60 s)
        let calm = OwnerTracker(serverID: serverID)
        _ = await observe(calm, ok(), at: 0)
        let r8 = await observe(calm, ok(), at: 170)
        XCTAssertTrue(gaps(r8).isEmpty)
        let r9 = await observe(calm, ok(), at: 170 + 181)
        XCTAssertFalse(gaps(r9).isEmpty)
    }

    func testAnOpenOutageIsEndedAtTheLastMeasurementWhenTheMacSleeps() async {
        let tracker = OwnerTracker(serverID: serverID)
        for index in 0..<4 { _ = await observe(tracker, .silent, at: TimeInterval(index * 60)) }
        XCTAssertNotNil(tracker.incident)
        tracker.nextGapReason = .sleep
        let events = await observe(tracker, .silent, at: 5000)
        let result = try? XCTUnwrap(ended(events))
        XCTAssertEqual(result?.1, true, "interrupted: no \"back\" alert")
        XCTAssertEqual(result?.0.end, at(180))
        XCTAssertEqual(result?.0.durationSec, 180)
        XCTAssertNil(tracker.incident)
        XCTAssertEqual(gaps(events).first?.reason, .sleep)
    }

    func testNearlySimultaneousChecksAreOneMoment() async {
        let tracker = OwnerTracker(serverID: serverID)
        _ = await observe(tracker, .silent, at: 0)
        let r10 = await observe(tracker, .silent, at: 3)
        XCTAssertTrue(r10.isEmpty)
        let r11 = await observe(tracker, .silent, at: 4)
        XCTAssertTrue(r11.isEmpty)
        _ = await observe(tracker, .silent, at: 60)
        XCTAssertNil(tracker.incident, "three quick checks are not three failures in a row")
    }

    // MARK: 5-minute summaries (§94.3, AC 2)

    func testFiveMinuteSummary() async throws {
        let tracker = OwnerTracker(serverID: serverID)
        let pings = [10, 20, 30, 40, 50]
        let maps = ["de_dust", "de_dust", "de_dust", "cs_office", "cs_office"]
        var events: [OwnerTracker.Event] = []
        for index in 0..<5 {
            events += await observe(tracker, ok(pings[index], players: index + 1, map: maps[index]), at: TimeInterval(index * 60))
        }
        XCTAssertTrue(events.allSatisfy { if case .summaries = $0 { return false } else { return true } }, "the slot is still open")
        let next = await observe(tracker, ok(60, players: 1), at: 300)
        let summary = try XCTUnwrap(next.compactMap { event -> OwnerSummary? in if case .summaries(let list) = event { return list.first } else { return nil } }.first)
        XCTAssertEqual(summary.ts, t0)
        XCTAssertEqual(summary.serverID, serverID)
        XCTAssertEqual(summary.samples, 5)
        XCTAssertEqual(summary.okSamples, 5)
        XCTAssertEqual(summary.pingMin, 10)
        XCTAssertEqual(summary.pingMax, 50)
        XCTAssertEqual(try XCTUnwrap(summary.pingAvg), 30, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(summary.playersAvg), 3, accuracy: 0.001)
        XCTAssertEqual(summary.playersMax, 5)
        XCTAssertEqual(summary.maps, ["de_dust": 3, "cs_office": 2])
        // the schema of the line
        let data = try HistoryCoding.makeEncoder().encode(summary)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["ts", "serverID", "samples", "okSamples", "pingMin", "pingAvg", "pingMax", "playersAvg", "playersMax", "maps"])
    }

    func testAFailedCheckCountsInTheSummaryButNotItsPing() async throws {
        let tracker = OwnerTracker(serverID: serverID)
        _ = await observe(tracker, ok(100), at: 0)
        _ = await observe(tracker, .silent, at: 60)
        _ = await observe(tracker, ok(200), at: 120)             // the blip: the failure was real
        let summary = try XCTUnwrap(tracker.flush().first)
        XCTAssertEqual(summary.samples, 3)
        XCTAssertEqual(summary.okSamples, 2)
        XCTAssertEqual(try XCTUnwrap(summary.pingAvg), 150, accuracy: 0.001)
    }

    func testAnUnconfirmedFailureHoldsTheSlotBack() async {
        let tracker = OwnerTracker(serverID: serverID)
        _ = await observe(tracker, ok(), at: 240)
        _ = await observe(tracker, .silent, at: 270)             // pending in slot 0
        let events = await observe(tracker, .silent, at: 330)    // slot 1; slot 0 cannot be finished yet
        XCTAssertTrue(events.allSatisfy { if case .summaries = $0 { return false } else { return true } })
        let after = await observe(tracker, ok(), at: 390)
        let list = after.compactMap { event -> [OwnerSummary]? in if case .summaries(let list) = event { return list } else { return nil } }.first
        XCTAssertEqual(list?.first?.ts, t0)
        XCTAssertEqual(list?.first?.samples, 2)                  // the ok check and the failed one that was real
    }

    func testMergingPartialSlots() {
        let a = OwnerSummary(ts: t0, serverID: serverID, samples: 2, okSamples: 2, pingMin: 10, pingAvg: 20, pingMax: 30, playersAvg: 2, playersMax: 3, maps: ["a": 2])
        let b = OwnerSummary(ts: t0, serverID: serverID, samples: 3, okSamples: 2, pingMin: 5, pingAvg: 50, pingMax: 90, playersAvg: 6, playersMax: 8, maps: ["a": 1, "b": 1])
        let c = OwnerSummary(ts: at(300), serverID: serverID, samples: 1, okSamples: 1, pingMin: 1, pingAvg: 1, pingMax: 1, playersAvg: 1, playersMax: 1, maps: [:])
        let merged = OwnerAnalysis.merged([b, c, a])
        XCTAssertEqual(merged.count, 2)
        let first = merged[0]
        XCTAssertEqual(first.samples, 5)
        XCTAssertEqual(first.okSamples, 4)
        XCTAssertEqual(first.pingMin, 5)
        XCTAssertEqual(first.pingMax, 90)
        XCTAssertEqual(try XCTUnwrap(first.pingAvg), 35, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(first.playersAvg), 4, accuracy: 0.001)
        XCTAssertEqual(first.maps, ["a": 3, "b": 1])
    }

    func testNinetyDayRetention() throws {
        let temp = try TempDirectory()
        let store = OwnerStore(paths: AppPaths(home: temp.url))
        let now = t0
        let old = now.addingTimeInterval(-91 * 86400)
        let fresh = now.addingTimeInterval(-89 * 86400)
        func line(_ date: Date) -> OwnerSummary {
            OwnerSummary(ts: date, serverID: serverID, samples: 1, okSamples: 1, pingMin: 1, pingAvg: 1, pingMax: 1, playersAvg: 1, playersMax: 1, maps: [:])
        }
        try store.summaries.append([line(old), line(fresh), line(now)])
        func incident(_ start: Date, end: Date?) -> OwnerIncident {
            OwnerIncident(id: UUID(), serverID: serverID, start: start, end: end, durationSec: nil, lastMap: nil, lastPlayers: nil, confirmedLocalOnline: true)
        }
        try store.incidents.append([incident(old, end: old.addingTimeInterval(60)), incident(fresh, end: fresh.addingTimeInterval(60)), incident(now, end: nil)])
        try store.gaps.append([OwnerGap(id: UUID(), serverID: serverID, start: old, end: old.addingTimeInterval(60), reason: .sleep),
                               OwnerGap(id: UUID(), serverID: serverID, start: fresh, end: fresh.addingTimeInterval(60), reason: .local)])
        XCTAssertEqual(store.prune(now: now), 3)
        XCTAssertEqual(store.summaries.load().map(\.ts), [fresh, now].map { Date(timeIntervalSince1970: $0.timeIntervalSince1970.rounded()) })
        XCTAssertEqual(store.incidents.load().count, 2)
        XCTAssertEqual(store.gaps.load().count, 1)
        XCTAssertEqual(store.prune(now: now), 0, "nothing more to drop")
        XCTAssertEqual(OwnerStore.maxAge, 90 * 24 * 60 * 60)
    }

    // MARK: alerts (§94.4)

    func testHighResponseTimeAlertsOnceUntilItRecovers() async {
        let tracker = OwnerTracker(serverID: serverID)
        var alerts = 0
        func count(_ events: [OwnerTracker.Event]) { alerts += events.filter { if case .highPing = $0 { return true } else { return false } }.count }
        count(await observe(tracker, ok(300), at: 0))
        count(await observe(tracker, ok(300), at: 60))
        XCTAssertEqual(alerts, 0, "three checks are needed for a p95")
        count(await observe(tracker, ok(300), at: 120))
        XCTAssertEqual(alerts, 1)
        count(await observe(tracker, ok(300), at: 180))
        XCTAssertEqual(alerts, 1, "no second alert while it stays high")
        for index in 0..<6 { count(await observe(tracker, ok(20), at: TimeInterval(1000 + index * 60))) }      // five minutes of low pings
        XCTAssertEqual(alerts, 1)
        count(await observe(tracker, ok(900), at: 1400))
        count(await observe(tracker, ok(900), at: 1460))
        count(await observe(tracker, ok(900), at: 1520))
        XCTAssertEqual(alerts, 2, "re-armed after it recovered")
        var off = OwnerSettings()
        off.highPingEnabled = false
        let quiet = OwnerTracker(serverID: serverID)
        for index in 0..<5 { count(await observe(quiet, ok(900), at: TimeInterval(index * 60), settings: off)) }
        XCTAssertEqual(alerts, 2)
        XCTAssertEqual(OwnerTracker.percentile95([10, 20, 30, 40, 50, 60, 70, 80, 90, 100]), 100)
        XCTAssertEqual(OwnerTracker.percentile95([5]), 5)
    }

    func testEmptyServerAlertIsOffByDefaultAndFiresAfterNHours() async {
        var on = OwnerSettings()
        on.emptyEnabled = true
        on.emptyHours = 1
        let tracker = OwnerTracker(serverID: serverID)
        var fired: [Int] = []
        for index in 0..<70 {
            for case .emptyServer(let hours) in await observe(tracker, ok(30, players: 0), at: TimeInterval(index * 60), settings: on) { fired.append(hours) }
        }
        XCTAssertEqual(fired, [1], "once, after an hour without players")
        let off = OwnerTracker(serverID: serverID)
        for index in 0..<70 {
            for case .emptyServer in await observe(off, ok(30, players: 0), at: TimeInterval(index * 60)) { XCTFail("off by default") }
        }
        XCTAssertFalse(OwnerSettings().emptyEnabled)
        XCTAssertTrue(OwnerSettings().highPingEnabled)
        XCTAssertEqual(OwnerSettings().highPingMs, 200)
    }

    // MARK: monitor (§94.3, AC 4)

    private func makeMonitor(_ temp: TempDirectory, query: ScriptedOwnerQuery, internet: LocalInternet, clock: TestClock) -> OwnerMonitor {
        OwnerMonitor(store: OwnerStore(paths: AppPaths(home: temp.url)), query: query, localOnline: { internet.check() }, now: { clock.now })
    }

    private var target: OwnerMonitor.Target { OwnerMonitor.Target(id: serverID, label: "Night", host: "192.0.2.10", port: 27015) }

    func testNoSecondQueryWhenTheNormalMonitoringCheckedInTheLastMinute() async throws {
        let temp = try TempDirectory()
        let clock = TestClock(t0)
        let query = ScriptedOwnerQuery()
        let monitor = makeMonitor(temp, query: query, internet: LocalInternet(), clock: clock)
        monitor.setTargets([target])
        // the watch / refresh check counts as the check of this minute
        _ = await monitor.observeExternal(serverID: serverID, probe: ok())
        clock.advance(30)
        var result = await monitor.tick()
        XCTAssertEqual(query.count, 0)
        XCTAssertTrue(result.samples.isEmpty)
        XCTAssertEqual(monitor.queriesSent, 0)
        clock.advance(31)                                         // 61 s after that check
        result = await monitor.tick()
        XCTAssertEqual(query.count, 1)
        XCTAssertEqual(result.samples.count, 1, "only the monitor's own query is written to metrics.jsonl")
        // its own query is also the minute's check
        clock.advance(20)
        result = await monitor.tick()
        XCTAssertEqual(query.count, 1)
        XCTAssertTrue(result.samples.isEmpty)
        // a server that is not marked is ignored
        let r12 = await monitor.observeExternal(serverID: UUID(), probe: .silent)
        XCTAssertTrue(r12.isEmpty)
        XCTAssertEqual(OwnerMonitor.reuseWindow, 60)
    }

    func testMonitorAnnouncesAndRecordsAnOutageAndItsEnd() async throws {
        let temp = try TempDirectory()
        let clock = TestClock(t0)
        let query = ScriptedOwnerQuery()
        let internet = LocalInternet()
        let monitor = makeMonitor(temp, query: query, internet: internet, clock: clock)
        monitor.setTargets([target])
        query.script([ok(), .silent, .silent, .silent, ok(), ok()], then: ok())
        var alerts: [OwnerMonitor.Alert] = []
        for _ in 0..<6 {
            alerts += await monitor.tick().alerts
            clock.advance(61)
        }
        XCTAssertEqual(alerts.count, 2)
        guard case .down(let failed) = alerts[0].kind, case .up(let seconds) = alerts[1].kind else { return XCTFail("\(alerts)") }
        XCTAssertEqual(failed, 3)
        XCTAssertEqual(seconds, 61 * 3, "from the first failed check to the first success of the closing run")
        XCTAssertEqual(alerts[0].label, "Night")
        let stored = OwnerStore(paths: AppPaths(home: temp.url)).incidents.load()
        XCTAssertEqual(stored.count, 1, "the open line was replaced by the closed one")
        XCTAssertNotNil(stored[0].end)
        XCTAssertEqual(stored[0].durationSec, 61 * 3)
        XCTAssertEqual(stored[0].lastMap, "de_dust")
        XCTAssertTrue(stored[0].confirmedLocalOnline)
        XCTAssertEqual(internet.calls, 1)
    }

    func testMonitorDoesNotAnnounceWhileTheLocalInternetIsDown() async throws {
        let temp = try TempDirectory()
        let clock = TestClock(t0)
        let query = ScriptedOwnerQuery()
        let internet = LocalInternet()
        internet.isUp = false
        query.script([], then: .silent)
        let monitor = makeMonitor(temp, query: query, internet: internet, clock: clock)
        monitor.setTargets([target])
        var alerts: [OwnerMonitor.Alert] = []
        for _ in 0..<3 { alerts += await monitor.tick().alerts; clock.advance(61) }
        XCTAssertTrue(alerts.isEmpty)
        let store = OwnerStore(paths: AppPaths(home: temp.url))
        XCTAssertTrue(store.incidents.load().isEmpty)
        XCTAssertEqual(store.gaps.load().map(\.reason), [.local])
    }

    func testAnOutageLeftOpenByAClosedAppIsEndedAtTheNextStart() throws {
        let temp = try TempDirectory()
        let paths = AppPaths(home: temp.url)
        let store = OwnerStore(paths: paths)
        try store.summaries.append([OwnerSummary(ts: t0, serverID: serverID, samples: 5, okSamples: 0, pingMin: nil, pingAvg: nil, pingMax: nil, playersAvg: nil, playersMax: nil, maps: [:])])
        try store.incidents.append([OwnerIncident(id: UUID(), serverID: serverID, start: at(60), end: nil, durationSec: nil, lastMap: "x", lastPlayers: 1, confirmedLocalOnline: true)])
        let clock = TestClock(at(100_000))
        let monitor = makeMonitor(temp, query: ScriptedOwnerQuery(), internet: LocalInternet(), clock: clock)
        monitor.setTargets([target])
        let closed = try XCTUnwrap(store.incidents.load().first)
        XCTAssertEqual(closed.end, at(300), "ended at the end of the last summary, not at the time of the restart")
        XCTAssertEqual(closed.durationSec, 240)
    }

    func testSleepAndQuitWriteThePartialSlotAndTheNextSilenceIsASleepGap() async throws {
        let temp = try TempDirectory()
        let clock = TestClock(t0)
        let query = ScriptedOwnerQuery()
        let monitor = makeMonitor(temp, query: query, internet: LocalInternet(), clock: clock)
        monitor.setTargets([target])
        _ = await monitor.tick()
        let store = OwnerStore(paths: AppPaths(home: temp.url))
        XCTAssertTrue(store.summaries.load().isEmpty, "the slot is not over")
        monitor.noteSleep()
        XCTAssertEqual(store.summaries.load().map(\.samples), [1])
        clock.advance(3 * 3600)
        _ = await monitor.tick()
        XCTAssertEqual(store.gaps.load().map(\.reason), [.sleep])
        monitor.writeBuckets()
        XCTAssertEqual(OwnerAnalysis.merged(store.summaries.load()).map(\.samples), [1, 1])
        // removing the server writes what is left and ends an open outage
        monitor.setTargets([])
        XCTAssertFalse(monitor.isMonitoring)
    }

    // MARK: report numbers (§94.6)

    func testUptimeIgnoresNoMeasurementAndReportsCoverage() {
        var list: [OwnerSummary] = []
        // 12 slots (one hour) measured: 10 fully up, 2 half down
        for index in 0..<12 {
            let up = index < 10
            list.append(OwnerSummary(ts: at(TimeInterval(index * 300)), serverID: serverID, samples: 4, okSamples: up ? 4 : 2, pingMin: 10, pingAvg: 20,
                                     pingMax: 30, playersAvg: 5, playersMax: 8, maps: ["a": 4]))
        }
        let now = at(12 * 300)
        let result = OwnerAnalysis.uptime(list, serverID: serverID, now: now, window: 86400)
        XCTAssertEqual(result.samples, 48)
        XCTAssertEqual(result.okSamples, 44)
        XCTAssertEqual(try XCTUnwrap(result.percent), 44.0 / 48.0, accuracy: 0.0001)
        XCTAssertEqual(result.coverage, 12.0 / 288.0, accuracy: 0.0001, "an hour of a day was measured")
        XCTAssertNil(OwnerAnalysis.uptime([], serverID: serverID, now: now, window: 86400).percent)
        // another server's lines are not counted
        XCTAssertEqual(OwnerAnalysis.uptime(list, serverID: UUID(), now: now, window: 86400).samples, 0)
        XCTAssertEqual(OwnerText.percent(1), "100%")
        XCTAssertEqual(OwnerText.percent(0.99876), "99.88%")
        XCTAssertEqual(OwnerText.percent(nil), "—")
    }

    func testHeatMapPeakAndMapShare() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let monday10 = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 10)))     // a Monday
        let sunday23 = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 29, hour: 23)))
        let list = [
            OwnerSummary(ts: monday10, serverID: serverID, samples: 5, okSamples: 5, pingMin: 1, pingAvg: 1, pingMax: 1, playersAvg: 4, playersMax: 6, maps: ["a": 5]),
            OwnerSummary(ts: monday10.addingTimeInterval(300), serverID: serverID, samples: 5, okSamples: 5, pingMin: 1, pingAvg: 1, pingMax: 1, playersAvg: 8, playersMax: 12, maps: ["a": 2, "b": 3]),
            OwnerSummary(ts: sunday23, serverID: serverID, samples: 2, okSamples: 2, pingMin: 1, pingAvg: 1, pingMax: 1, playersAvg: 1, playersMax: 2, maps: ["b": 2]),
        ]
        let now = monday10.addingTimeInterval(3600)
        let map = OwnerAnalysis.heatmap(list, serverID: serverID, now: now, calendar: calendar)
        XCTAssertEqual(map.count, 7)
        XCTAssertEqual(map[0].count, 24)
        XCTAssertEqual(try XCTUnwrap(map[0][10]), 6, accuracy: 0.0001, "Monday 10:00: the average of 4 and 8")
        XCTAssertEqual(try XCTUnwrap(map[6][23]), 1, accuracy: 0.0001, "Sunday is the last row")
        XCTAssertNil(map[2][3])
        let peak = try XCTUnwrap(OwnerAnalysis.peak(list, serverID: serverID, now: now, window: 30 * 86400))
        XCTAssertEqual(peak.players, 12)
        XCTAssertEqual(peak.at, monday10.addingTimeInterval(300))
        let share = OwnerAnalysis.mapShare(list, serverID: serverID, now: now, window: 30 * 86400)
        XCTAssertEqual(share.map(\.map), ["a", "b"])
        XCTAssertEqual(share[0].share, 7.0 / 12.0, accuracy: 0.0001)
        XCTAssertEqual(share[1].share, 5.0 / 12.0, accuracy: 0.0001)
    }

    // MARK: status page (§94.7, AC 3)

    /// An address a browser could request: a scheme with `//`, a protocol-relative `//host`, or an `xmlns`.
    private static func hasURL(_ html: String) -> Bool {
        html.contains("http:") || html.contains("https:") || html.contains("//") || html.contains("xmlns") || html.contains("src=") || html.contains("href=")
    }

    private func page(name: String = "Night Server", hide: Bool = false) -> OwnerStatusData {
        var summaries: [OwnerSummary] = []
        for index in 0..<24 {
            summaries.append(OwnerSummary(ts: at(TimeInterval(-index * 3600)), serverID: serverID, samples: 5, okSamples: 5, pingMin: 10, pingAvg: 20, pingMax: 30,
                                          playersAvg: Double(index % 7), playersMax: index % 7 + 2, maps: ["de_dust": 5]))
        }
        var incidents: [OwnerIncident] = []
        for index in 0..<12 {
            let start: TimeInterval = TimeInterval(-index * 7200 - 100_000)
            incidents.append(OwnerIncident(id: UUID(), serverID: serverID, start: at(start), end: at(start + 840), durationSec: 840,
                                           lastMap: "de_<dust>", lastPlayers: 3, confirmedLocalOnline: true))
        }
        return OwnerExport.statusData(server: OwnerServerInfo(label: name, host: "192.0.2.10", port: 27015), summaries: summaries,
                                      incidents: incidents, serverID: serverID, now: at(600), hideAddress: hide)
    }

    func testStatusPageHasNoExternalRequestAndCarriesTheCSP() {
        let html = OwnerExport.statusHTML(page())
        XCTAssertFalse(Self.hasURL(html), "no URL of any kind: nothing can be requested")
        XCTAssertFalse(html.lowercased().contains("<script"))
        XCTAssertFalse(html.lowercased().contains("<link"))
        XCTAssertFalse(html.lowercased().contains("<img"))
        XCTAssertFalse(html.contains("@import"))
        XCTAssertFalse(html.contains("url("))
        XCTAssertTrue(html.contains(#"<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:">"#))
        XCTAssertEqual(OwnerExport.contentSecurityPolicy, "default-src 'none'; style-src 'unsafe-inline'; img-src data:")
        XCTAssertTrue(html.contains("<svg"), "the player chart is an inline SVG")
        XCTAssertTrue(html.contains("<polyline"))
        XCTAssertTrue(html.contains("Night Server"))
        XCTAssertTrue(html.contains("192.0.2.10:27015"))
        XCTAssertEqual(html.components(separatedBy: "<tr><td>").count - 1, 10, "the last ten outages")
        XCTAssertTrue(html.contains("de_&lt;dust&gt;"), "text is escaped")
    }

    func testStatusPageEscapesNamesAndCanHideTheAddress() {
        let hidden = OwnerExport.statusHTML(page(name: "<script>alert(1)</script> & \"co\"", hide: true))
        XCTAssertFalse(hidden.contains("<script>"))
        XCTAssertTrue(hidden.contains("&lt;script&gt;alert(1)&lt;/script&gt; &amp; &quot;co&quot;"))
        XCTAssertFalse(hidden.contains("192.0.2.10"))
        XCTAssertFalse(hidden.contains("27015"))
        XCTAssertNil(page(hide: true).address)
        let json = OwnerExport.statusJSON(page(hide: true))
        XCTAssertFalse(json.contains("192.0.2.10"))
        XCTAssertFalse(json.contains("\"address\""))
        let shown = OwnerExport.statusJSON(page())
        XCTAssertTrue(shown.contains("192.0.2.10:27015"))
    }

    func testStatusPageStateAndNumbers() throws {
        let up = page()
        XCTAssertEqual(up.state, .up)
        XCTAssertEqual(up.incidents.count, 10)
        XCTAssertEqual(up.uptime30, 1)
        XCTAssertEqual(up.players.count, 24)
        let open = OwnerIncident(id: UUID(), serverID: serverID, start: at(-60), end: nil, durationSec: nil, lastMap: nil, lastPlayers: nil, confirmedLocalOnline: true)
        let down = OwnerExport.statusData(server: OwnerServerInfo(label: "x", host: "h", port: 1), summaries: [], incidents: [open], serverID: serverID,
                                          now: at(0), hideAddress: false)
        XCTAssertEqual(down.state, .down)
        let unknown = OwnerExport.statusData(server: OwnerServerInfo(label: "x", host: "h", port: 1), summaries: [], incidents: [], serverID: serverID, now: at(0), hideAddress: false)
        XCTAssertEqual(unknown.state, .unknown)
        XCTAssertTrue(OwnerExport.statusHTML(unknown).contains("—"))
        // the JSON is valid and has no identity-like field
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(OwnerExport.statusJSON(up).utf8)) as? [String: Any])
        for key in object.keys { XCTAssertFalse(["cid", "rawID", "publicIP", "ip", "user"].contains(key), key) }
        XCTAssertEqual(object["status"] as? String, "up")
    }

    func testWritingTheStatusPage() throws {
        let temp = try TempDirectory()
        let folder = temp.url.appendingPathComponent("site", isDirectory: true)
        let urls = try OwnerExport.writeStatusPage(page(), to: folder).get()
        XCTAssertEqual(urls.map(\.lastPathComponent), ["status.html", "status.json"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("status.json").path))
        let file = temp.url.appendingPathComponent("out/index.html")
        let more = try OwnerExport.writeStatusPage(page(), to: file).get()
        XCTAssertEqual(more.map(\.lastPathComponent), ["index.html", "status.json"])
    }

    func testCSVAndJSONExports() throws {
        let summaries = [OwnerSummary(ts: t0, serverID: serverID, samples: 5, okSamples: 4, pingMin: 10, pingAvg: 20.5, pingMax: 30, playersAvg: 3, playersMax: 5,
                                      maps: ["b": 1, "a, x": 3])]
        let csv = OwnerExport.csv(summaries)
        let rows = csv.split(separator: "\r\n").isEmpty ? csv.split(separator: "\n") : csv.split(separator: "\r\n")
        XCTAssertEqual(String(rows[0]), OwnerExport.csvColumns.joined(separator: ","))
        XCTAssertTrue(csv.contains("20.50"))
        XCTAssertTrue(csv.contains("\"a, x:3;b:1\""), "a cell with a comma is quoted")
        let json = OwnerExport.json(server: OwnerServerInfo(label: "Night", host: "192.0.2.10", port: 27015), serverID: serverID, summaries: summaries,
                                    incidents: [], gaps: [], now: at(600))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual((object["uptime"] as? [[String: Any]])?.count, 4)
        XCTAssertEqual((object["summaries"] as? [[String: Any]])?.count, 1)
    }

    // MARK: app model

    private func make(_ configure: (inout AppDependencies) -> Void = { _ in }) throws -> (TestAppEnvironment, AppModel) {
        let env = try TestAppEnvironment()
        let model = env.makeModel(configure: configure)
        model.gameTrackerEnabled = false
        model.addServer(ServerDraft(label: "Night", host: "192.0.2.10"))
        model.save()
        return (env, model)
    }

    func testMarkingNeedsTheMenuBarModeAndIsLimitedToTen() throws {
        let sleeper = ManualSleeper()
        let (_, model) = try make { $0.sleeper = sleeper }
        let id = model.servers[0].id
        XCTAssertFalse(model.menuBarEnabled)
        XCTAssertEqual(model.setOwner(true, for: id), .needsMenuBar)
        XCTAssertFalse(model.isOwner(id), "nothing is marked until the question is answered")
        XCTAssertEqual(model.setOwner(true, for: id, enableMenuBar: true), .enabled)
        XCTAssertTrue(model.isOwner(id))
        XCTAssertTrue(model.menuBarEnabled)
        XCTAssertEqual(model.setOwner(true, for: UUID()), .unknownServer)
        // ten at most
        for index in 0..<10 { model.addServer(ServerDraft(label: "S\(index)", host: "192.0.2.\(20 + index)")) }
        var results: [AppModel.OwnerEnableResult] = []
        for entry in model.servers.dropFirst() { results.append(model.setOwner(true, for: entry.id)) }
        XCTAssertEqual(model.ownerServers.count, 10)
        XCTAssertEqual(results.filter { $0 == .limitReached }.count, 1)
        // unmarking frees a place
        XCTAssertEqual(model.setOwner(false, for: id), .enabled)
        XCTAssertFalse(model.isOwner(id))
        model.removeOwnerTestLoops()
    }

    func testTheOwnerMarkIsSavedAndOldRecordsStayReadable() throws {
        let (env, model) = try make()
        let id = model.servers[0].id
        XCTAssertEqual(model.setOwner(true, for: id, enableMenuBar: true), .enabled)
        model.save()
        let reloaded = env.makeModel()
        XCTAssertEqual(reloaded.servers.first?.owner, true)
        // a record from before §94 has no such key
        let legacy = #"{"id":"11111111-1111-1111-1111-111111111111","label":"x","host":"h","port":27015,"cid":""}"#
        XCTAssertEqual(try JSONDecoder().decode(ServerEntry.self, from: Data(legacy.utf8)).owner, false)
        // and an unmarked server writes no key
        let plain = try JSONEncoder().encode(ServerEntry(label: "x", host: "h"))
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("\"owner\""))
        reloaded.removeOwnerTestLoops()
        model.removeOwnerTestLoops()
    }

    func testTheEditSheetAppliesTheMarkWithItsMenuBarAnswer() throws {
        let (_, model) = try make()
        let id = model.servers[0].id
        var draft = ServerDraft(entry: model.servers[0])
        draft.owner = true
        model.updateServer(id: id, with: draft)
        XCTAssertFalse(model.isOwner(id), "the menu bar mode was not agreed to")
        draft.ownerEnableMenuBar = true
        model.updateServer(id: id, with: draft)
        XCTAssertTrue(model.isOwner(id))
        XCTAssertTrue(model.menuBarEnabled)
        XCTAssertTrue(ServerDraft(entry: model.servers[0]).owner)
        model.removeOwnerTestLoops()
    }

    /// Waits until the monitoring loop of the model has finished its first round and sleeps.
    private func settle(_ sleeper: ManualSleeper, _ model: AppModel, _ query: ScriptedOwnerQuery) async {
        for _ in 0..<2000 {
            if sleeper.waiting >= 1, query.count >= 1 { break }
            await Task.yield()
        }
        await model.waitForOwner()
    }

    func testOwnerAlertsReachTheUserAndFollowQuietHoursUnlessTold() async throws {
        let sleeper = ManualSleeper()
        let notifier = FakeNotifier(status: .authorized)
        let query = ScriptedOwnerQuery()
        query.script([], then: .silent)
        let internet = LocalInternet()
        let (env, model) = try make { deps in
            deps.sleeper = sleeper
            deps.ownerQuery = query
            deps.ownerLocalCheck = { internet.check() }
            deps.notifier = notifier
        }
        let id = model.servers[0].id
        XCTAssertEqual(model.setOwner(true, for: id, enableMenuBar: true), .enabled)
        await settle(sleeper, model, query)
        XCTAssertGreaterThanOrEqual(query.count, 1, "the loop started a round")
        // three failed checks in a row: the outage notification
        model.quietHoursEnabled = true
        model.quietHoursStart = "00:00"
        model.quietHoursEnd = "23:59"
        for _ in 0..<3 {
            env.clock.advance(61)
            await model.ownerTick()
        }
        XCTAssertTrue(notifier.posts.isEmpty, "quiet hours hold owner alerts back by default")
        XCTAssertEqual(OwnerStore(paths: AppPaths(home: env.home)).incidents.load().count, 1, "the outage is recorded all the same")
        // the switch lets them through
        model.ownerSettings.ignoreQuietHours = true
        query.script([], then: OwnerProbe(ok: true, ping: 30, players: 4, maxPlayers: 16, map: "de_dust"))
        for _ in 0..<2 {
            env.clock.advance(61)
            await model.ownerTick()
        }
        XCTAssertEqual(notifier.posts.count, 1)
        XCTAssertEqual(notifier.posts.first?.serverID, id)
        XCTAssertTrue(notifier.posts[0].body.contains("Night"))
        XCTAssertFalse(model.ownerSettings.hideAddress)
        model.removeOwnerTestLoops()
    }

    func testChecksOfTheNormalMonitoringAreNotRepeatedAndPartialSlotsAreWrittenAtQuit() async throws {
        let sleeper = ManualSleeper()
        let query = ScriptedOwnerQuery()
        let (env, model) = try make { deps in
            deps.sleeper = sleeper
            deps.ownerQuery = query
        }
        let id = model.servers[0].id
        XCTAssertEqual(model.setOwner(true, for: id, enableMenuBar: true), .enabled)
        await settle(sleeper, model, query)
        let before = query.count
        // the refresh (the normal monitoring) checks the server: that is this minute's check
        env.clock.advance(120)
        await model.refresh().value
        await model.waitForOwner()
        await model.ownerTick()
        XCTAssertEqual(query.count, before, "no second query within 60 s of the refresh's check")
        env.clock.advance(61)
        await model.ownerTick()
        XCTAssertEqual(query.count, before + 1)
        // the raw samples of the monitor are in metrics.jsonl
        let metrics = await model.loadMetrics()
        XCTAssertTrue(metrics.contains { $0.serverID == id })
        model.flushOwnerForQuit()
        let written = OwnerStore(paths: AppPaths(home: env.home)).summaries.load()
        XCTAssertGreaterThanOrEqual(written.map(\.samples).reduce(0, +), 2)
        model.removeOwnerTestLoops()
    }

    func testOwnerSettingsAreClampedAndRemembered() throws {
        let (env, model) = try make()
        model.ownerSettings.interval = 5
        model.ownerSettings.failThreshold = 50
        model.ownerSettings.emptyEnabled = true
        model.ownerSettings.ignoreQuietHours = true
        XCTAssertEqual(model.ownerSettings.interval, 30)
        XCTAssertEqual(model.ownerSettings.failThreshold, 10)
        let reloaded = env.makeModel()
        XCTAssertEqual(reloaded.ownerSettings.interval, 30)
        XCTAssertEqual(reloaded.ownerSettings.failThreshold, 10)
        XCTAssertTrue(reloaded.ownerSettings.emptyEnabled)
        XCTAssertTrue(reloaded.ownerSettings.ignoreQuietHours)
    }

    func testOwnerFilesTravelInTheFullBackupAndTheStatusPageHasNoIdentity() async throws {
        let (env, model) = try make()
        let id = model.servers[0].id
        let paths = AppPaths(home: env.home)
        let store = OwnerStore(paths: paths)
        try store.summaries.append([OwnerSummary(ts: t0, serverID: id, samples: 5, okSamples: 5, pingMin: 10, pingAvg: 20, pingMax: 30, playersAvg: 3, playersMax: 5, maps: ["a": 5])])
        try store.incidents.append([OwnerIncident(id: UUID(), serverID: id, start: t0, end: at(60), durationSec: 60, lastMap: "a", lastPlayers: 1, confirmedLocalOnline: true)])
        try store.gaps.append([OwnerGap(id: UUID(), serverID: id, start: at(100), end: at(200), reason: .sleep)])
        let backup = try FullBackupStore(paths: paths, appVersion: "2.34.0").archive(kind: .manual, now: t0).data
        for name in ["owner-metrics.jsonl", "owner-incidents.jsonl", "owner-gaps.jsonl"] {
            XCTAssertNotNil(backup.range(of: Data(name.utf8)), name)
        }
        let r13 = await model.ownerExport(for: id, format: .html)
        let html = try XCTUnwrap(r13)
        XCTAssertFalse(Self.hasURL(html))
        XCTAssertFalse(html.contains("203.0.113.7"), "the user's public IP")
        XCTAssertFalse(html.lowercased().contains("10331c2dce4c91db"), "the raw identity")
        XCTAssertFalse(html.contains(NSUserName()))
        XCTAssertFalse(html.contains(env.home.path))
        let r14 = await model.ownerExport(for: id, format: .csv)
        let csv = try XCTUnwrap(r14)
        XCTAssertTrue(csv.contains(id.uuidString))
        let r15 = await model.ownerExport(for: id, format: .json)
        let json = try XCTUnwrap(r15)
        XCTAssertFalse(json.contains("203.0.113.7"))
        let destination = env.temp.url.appendingPathComponent("public", isDirectory: true)
        let written = await model.exportOwnerStatusPage(for: id, to: destination)
        XCTAssertEqual(try written.get().count, 2)
    }

    /// Live evidence (skipped unless `PI_LIVE_OWNER_DIR` is set): a simulated 25 minutes with a fake A2S server that goes
    /// silent for four checks; writes `profile.json` and the owner files into the folder so the CLI can be run on them.
    func testLiveSimulationWritesOwnerFiles() async throws {
        guard let path = ProcessInfo.processInfo.environment["PI_LIVE_OWNER_DIR"], !path.isEmpty else { throw XCTSkip("PI_LIVE_OWNER_DIR is not set") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let entry = ServerEntry(id: serverID, label: "Night Server", host: "192.0.2.10", owner: true)
        let snapshot = Snapshot(savedAt: t0, gamedir: "valve", dataRoot: "/x", displayName: "Player One", model: "gordon", rawID: "10331C2DCE4C91DB",
                                identitySource: "x", network: NetworkInfo(publicIP: "203.0.113.77", lanIPs: ["192.168.50.20"], checkedAt: t0), servers: [entry])
        try SnapshotStore(fileURL: dir.appendingPathComponent("profile.json")).save(snapshot)
        let clock = TestClock(t0)
        let query = ScriptedOwnerQuery()
        var script: [OwnerProbe] = []
        for index in 0..<24 {
            script.append((8..<12).contains(index) ? .silent : ok(25 + index, players: index % 9, map: index < 14 ? "de_dust2" : "cs_office"))
        }
        query.script(script, then: ok())
        let monitor = OwnerMonitor(store: OwnerStore(directory: dir), query: query, localOnline: { true }, now: { clock.now })
        monitor.setTargets([target])
        for _ in 0..<24 {
            _ = await monitor.tick()
            clock.advance(61)
        }
        monitor.writeBuckets()
        XCTAssertFalse(OwnerStore(directory: dir).summaries.load().isEmpty)
        XCTAssertEqual(OwnerStore(directory: dir).incidents.load().count, 1)
    }

    // MARK: CLI (§94.8)

    func testCLIParsing() {
        XCTAssertEqual(CLIParser.parse(["owner", "status"]), .success(.owner(.status(server: nil), json: false)))
        XCTAssertEqual(CLIParser.parse(["owner", "status", "--json", "--server", "2"]), .success(.owner(.status(server: "2"), json: true)))
        XCTAssertEqual(CLIParser.parse(["owner", "incidents"]), .success(.owner(.incidents(server: nil, days: 30), json: false)))
        XCTAssertEqual(CLIParser.parse(["owner", "incidents", "--days", "7"]), .success(.owner(.incidents(server: nil, days: 7), json: false)))
        XCTAssertEqual(CLIParser.parse(["owner", "export", "--format", "html", "--out", "/tmp/x", "--hide-address"]),
                       .success(.owner(.export(server: nil, format: .html, out: "/tmp/x", hideAddress: true), json: false)))
        for bad in [["owner"], ["owner", "nope"], ["owner", "status", "--days", "3"], ["owner", "incidents", "--days", "0"], ["owner", "incidents", "--days", "400"],
                    ["owner", "export", "--out", "x"], ["owner", "export", "--format", "csv"], ["owner", "export", "--format", "xml", "--out", "x"],
                    ["owner", "status", "--hide-address"], ["owner", "export", "--format", "csv", "--out", "x", "--json"], ["status", "--hide-address"],
                    ["owner", "status", "extra"], ["owner", "status", "--server", " "]] {
            guard case .failure = CLIParser.parse(bad) else { return XCTFail("\(bad) must be refused") }
        }
    }

    private func cliContext(_ temp: TempDirectory, owners: Int = 1, extra: Bool = false) throws -> (CLIContext, OwnerStore) {
        let paths = AppPaths(home: temp.url)
        var servers = [ServerEntry(id: serverID, label: "Night", host: "192.0.2.10", owner: true),
                       ServerEntry(label: "Plain", host: "192.0.2.11")]
        if owners > 1 { servers.append(ServerEntry(label: "Second", host: "192.0.2.12", owner: true)) }
        if owners == 0 { servers = servers.map { var copy = $0; copy.owner = false; return copy } }
        _ = extra
        let snapshot = Snapshot(savedAt: t0, gamedir: "valve", dataRoot: paths.defaultDataRoot.path, displayName: "Player One", model: "gordon",
                                rawID: "10331C2DCE4C91DB", identitySource: "x",
                                network: NetworkInfo(publicIP: "203.0.113.77", lanIPs: ["192.168.50.20"], checkedAt: t0), servers: servers)
        try SnapshotStore(fileURL: paths.snapshotFile).save(snapshot)
        let store = OwnerStore(paths: paths)
        let now = at(86_400)
        try store.summaries.append((0..<24).map { index in
            OwnerSummary(ts: at(TimeInterval(index * 3600)), serverID: serverID, samples: 10, okSamples: index == 3 ? 5 : 10, pingMin: 10, pingAvg: 20, pingMax: 30,
                         playersAvg: 4, playersMax: 6, maps: ["de_dust": 10])
        })
        try store.incidents.append([OwnerIncident(id: UUID(), serverID: serverID, start: at(3 * 3600), end: at(3 * 3600 + 840), durationSec: 840, lastMap: "de_dust", lastPlayers: 3, confirmedLocalOnline: true)])
        let stamp = now
        let context = CLIContext(version: "2.34.0", build: "66", paths: paths, environment: [:], fileSystem: LocalFileSystem(), resolver: FakeAddressResolver(),
                                 udpTransport: FakeServer.healthy(clock: TestClock(stamp)), now: { stamp })
        return (context, store)
    }

    func testCLIStatusIncidentsAndExport() async throws {
        let temp = try TempDirectory()
        let (context, _) = try cliContext(temp)
        let status = await CLIRunner.run(arguments: ["owner", "status"], context: context)
        XCTAssertEqual(status.exitCode, 0, status.stderr)
        XCTAssertTrue(status.stdout.contains("Night (192.0.2.10:27015)"))
        XCTAssertTrue(status.stdout.contains("24h"))
        XCTAssertFalse(status.stdout.contains("Plain"), "only the servers marked \"My server\"")
        let json = await CLIRunner.run(arguments: ["owner", "status", "--json"], context: context)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.stdout.utf8)) as? [String: Any])
        XCTAssertEqual((object["servers"] as? [[String: Any]])?.count, 1)
        let incidents = await CLIRunner.run(arguments: ["owner", "incidents", "--days", "3"], context: context)
        XCTAssertEqual(incidents.exitCode, 0)
        XCTAssertTrue(incidents.stdout.contains("14 min"))
        XCTAssertTrue(incidents.stdout.contains("de_dust"))
        let none = await CLIRunner.run(arguments: ["owner", "incidents", "--days", "1", "--server", "192.0.2.10"], context: context)
        XCTAssertEqual(none.exitCode, 0)
        // exports
        let out = temp.url.appendingPathComponent("exports", isDirectory: true)
        let csv = await CLIRunner.run(arguments: ["owner", "export", "--format", "csv", "--out", out.appendingPathComponent("o.csv").path], context: context)
        XCTAssertEqual(csv.exitCode, 0, csv.stderr)
        XCTAssertTrue(try String(contentsOf: out.appendingPathComponent("o.csv"), encoding: .utf8).hasPrefix("ts,serverID,samples"))
        let jsonOut = await CLIRunner.run(arguments: ["owner", "export", "--format", "json", "--out", out.appendingPathComponent("o.json").path], context: context)
        XCTAssertEqual(jsonOut.exitCode, 0)
        let html = await CLIRunner.run(arguments: ["owner", "export", "--format", "html", "--out", out.appendingPathComponent("site").path], context: context)
        XCTAssertEqual(html.exitCode, 0, html.stderr)
        let page = try String(contentsOf: out.appendingPathComponent("site/status.html"), encoding: .utf8)
        XCTAssertFalse(Self.hasURL(page))
        XCTAssertTrue(page.contains("Content-Security-Policy"))
        XCTAssertTrue(page.contains("192.0.2.10:27015"))
        for secret in ["203.0.113.77", "192.168.50.20", "10331C2DCE4C91DB", "Player One"] {
            XCTAssertFalse(page.contains(secret), secret)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.appendingPathComponent("site/status.json").path))
        let hidden = await CLIRunner.run(arguments: ["owner", "export", "--format", "html", "--out", out.appendingPathComponent("h/status.html").path, "--hide-address"], context: context)
        XCTAssertEqual(hidden.exitCode, 0)
        XCTAssertFalse(try String(contentsOf: out.appendingPathComponent("h/status.html"), encoding: .utf8).contains("192.0.2.10"))
    }

    func testCLIRefusalsAndExitCodes() async throws {
        let temp = try TempDirectory()
        let (context, _) = try cliContext(temp)
        let unmarked = await CLIRunner.run(arguments: ["owner", "status", "--server", "192.0.2.11"], context: context)
        XCTAssertEqual(unmarked.exitCode, 3)
        let unknown = await CLIRunner.run(arguments: ["owner", "status", "--server", "198.51.100.1"], context: context)
        XCTAssertEqual(unknown.exitCode, 3)
        let none = try TempDirectory()
        let (empty, _) = try cliContext(none, owners: 0)
        let result = await CLIRunner.run(arguments: ["owner", "status"], context: empty)
        XCTAssertEqual(result.exitCode, 3)
        XCTAssertTrue(result.stderr.contains("My server"))
        let two = try TempDirectory()
        let (several, _) = try cliContext(two, owners: 2)
        let ambiguous = await CLIRunner.run(arguments: ["owner", "export", "--format", "csv", "--out", two.url.appendingPathComponent("x.csv").path], context: several)
        XCTAssertEqual(ambiguous.exitCode, 1)
        let blocked = await CLIRunner.run(arguments: ["owner", "export", "--format", "csv", "--out", "/dev/null/nope/x.csv"], context: context)
        XCTAssertEqual(blocked.exitCode, 2)
    }
}

private extension AppModel {
    /// Stops the monitoring loop a test started (the model is dropped at the end of the test).
    func removeOwnerTestLoops() {
        for entry in ownerServers { setOwner(false, for: entry.id) }
    }
}
