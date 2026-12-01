import XCTest
import PlayerIdentityShared

/// §95.7-3 the freshness strip, by `writtenAt`.
final class FreshnessTests: XCTestCase {
    func testTheStripAppearsStrictlyAfterOneHour() {
        let written = Fixtures.t0
        XCTAssertEqual(SnapshotFreshness.staleAfter, 3600)
        XCTAssertFalse(SnapshotFreshness.isStale(writtenAt: written, now: written))
        XCTAssertFalse(SnapshotFreshness.isStale(writtenAt: written, now: written.addingTimeInterval(3599)))
        XCTAssertFalse(SnapshotFreshness.isStale(writtenAt: written, now: written.addingTimeInterval(3600)), "exactly one hour is still fresh")
        XCTAssertTrue(SnapshotFreshness.isStale(writtenAt: written, now: written.addingTimeInterval(3601)))
        XCTAssertFalse(SnapshotFreshness.isStale(writtenAt: written.addingTimeInterval(600), now: written), "a Mac clock ahead is not stale")
        XCTAssertNil(SnapshotFreshness.banner(writtenAt: written, now: written.addingTimeInterval(3600)))
    }

    func testTheStripTextInTurkishAndEnglish() {
        let written = Fixtures.t0
        let now = written.addingTimeInterval(3 * 3600)
        let turkish = CompanionL10n.$bundle.withValue(CompanionTestBundle.language("tr")) { SnapshotFreshness.banner(writtenAt: written, now: now) }
        XCTAssertNotNil(turkish)
        XCTAssertTrue(turkish!.hasPrefix("Mac'ten son veri 3 "), turkish!)
        XCTAssertTrue(turkish!.contains("önce"), turkish!)
        XCTAssertTrue(turkish!.hasSuffix(" — Mac kapalı veya uyuyor olabilir."), turkish!)
        let english = CompanionL10n.$bundle.withValue(CompanionTestBundle.language("en")) { SnapshotFreshness.banner(writtenAt: written, now: now) }
        XCTAssertTrue(english!.hasPrefix("Last data from the Mac 3"), english!)
        XCTAssertTrue(english!.contains("ago"), english!)
    }

    @MainActor
    func testTheModelShowsTheStripOnlyForOldData() async throws {
        let harness = CompanionHarness()
        try harness.macWrites(Fixtures.snapshot())
        await harness.model.chooseFolder(Fixtures.syncFolder)
        XCTAssertNil(harness.model.staleBanner(now: Fixtures.t0.addingTimeInterval(1800)))
        XCTAssertNotNil(harness.model.staleBanner(now: Fixtures.t0.addingTimeInterval(3 * 3600)))
    }
}

/// §95.5 what the background read notifies about.
final class ChangeDetectorTests: XCTestCase {
    private let a = Fixtures.serverA
    private let b = Fixtures.serverB

    private func snap(_ minute: Int, _ servers: [StatusSnapshot.Server], waits: [StatusSnapshot.Wait] = [],
                      incidents: [StatusSnapshot.Incident] = []) -> StatusSnapshot {
        Fixtures.snapshot(writtenAt: Fixtures.t0.addingTimeInterval(TimeInterval(minute * 60)), servers: servers, waits: waits, incidents: incidents)
    }

    func testTheFirstReadIsOnlyABaseline() {
        let (events, state) = ChangeDetector.diff(previous: nil, snapshot: snap(0, [Fixtures.server(a, "A", verdict: "cidBanned")]))
        XCTAssertEqual(events, [])
        XCTAssertEqual(state.decisions[a], .banned)
    }

    func testBanDecisionChangesAreNotifiedUncertainReadingsAreNot() {
        var state = ChangeDetector.diff(previous: nil, snapshot: snap(0, [Fixtures.server(a, "A", verdict: "cidOk"),
                                                                       Fixtures.server(b, "B", verdict: nil)])).state
        func step(_ minute: Int, _ a: String?, _ b: String?) -> [CompanionEvent] {
            let result = ChangeDetector.diff(previous: state, snapshot: snap(minute, [Fixtures.server(self.a, "A", verdict: a),
                                                                                       Fixtures.server(self.b, "B", verdict: b)]))
            state = result.state
            return result.events
        }
        XCTAssertEqual(step(1, "unreachable", nil), [], "unreachable is no decision")
        XCTAssertEqual(step(2, "cidOk", "cidOk"), [], "back to the same decision; a first 'no block' is no news")
        XCTAssertEqual(step(3, "ipBanned", "cidOk"), [.banDecisionChanged(serverID: a, label: "A", group: .banned)])
        XCTAssertEqual(step(4, "goldSrcUnverified", "cidOk"), [], "uncertain keeps the last decision")
        XCTAssertEqual(step(5, "cidBanned", "cidOk"), [], "still banned (another kind of ban is the same decision)")
        XCTAssertEqual(step(6, "cidNotApplicable", "goldSrcBanned"),
                       [.banDecisionChanged(serverID: a, label: "A", group: .clear), .banDecisionChanged(serverID: b, label: "B", group: .banned)])
        XCTAssertEqual(step(6, "cidOk", "cidOk"), [], "the same writtenAt: the same file, nothing new")
    }

    func testANewServerIsABaselineButAFirstBanOfAKnownServerIsNews() {
        var state = ChangeDetector.diff(previous: nil, snapshot: snap(0, [Fixtures.server(a, "A", verdict: nil)])).state
        var result = ChangeDetector.diff(previous: state, snapshot: snap(1, [Fixtures.server(a, "A", verdict: nil),
                                                                           Fixtures.server(b, "B", verdict: "cidBanned")]))
        XCTAssertEqual(result.events, [], "B just appeared")
        state = result.state
        result = ChangeDetector.diff(previous: state, snapshot: snap(2, [Fixtures.server(a, "A", verdict: "cidBanned"),
                                                                       Fixtures.server(b, "B", verdict: "cidBanned")]))
        XCTAssertEqual(result.events, [.banDecisionChanged(serverID: a, label: "A", group: .banned)])
    }

    func testOutagesStartAndEndOnce() {
        let open = StatusSnapshot.Incident(id: UUID(), serverID: b, start: Fixtures.t0, end: nil, durationSec: nil, lastMap: nil)
        var closed = open
        closed.end = Fixtures.t0.addingTimeInterval(840)
        closed.durationSec = 840
        let quick = StatusSnapshot.Incident(id: UUID(), serverID: b, start: Fixtures.t0.addingTimeInterval(900),
                                            end: Fixtures.t0.addingTimeInterval(960), durationSec: 60, lastMap: "x")
        let servers = [Fixtures.server(b, "Mine", verdict: "cidOk", owner: true)]
        var state = ChangeDetector.diff(previous: nil, snapshot: snap(0, servers)).state
        var result = ChangeDetector.diff(previous: state, snapshot: snap(1, servers, incidents: [open]))
        XCTAssertEqual(result.events, [.outageStarted(incidentID: open.id, serverID: b, label: "Mine")])
        state = result.state
        result = ChangeDetector.diff(previous: state, snapshot: snap(2, servers, incidents: [open]))
        XCTAssertEqual(result.events, [], "still open: no second notice")
        state = result.state
        result = ChangeDetector.diff(previous: state, snapshot: snap(3, servers, incidents: [closed, quick]))
        XCTAssertEqual(result.events, [.outageEnded(incidentID: open.id, serverID: b, label: "Mine", durationSec: 840),
                                       .outageEnded(incidentID: quick.id, serverID: b, label: "Mine", durationSec: 60)],
                       "an outage that started and ended between two reads is reported once, as ended")
        state = result.state
        result = ChangeDetector.diff(previous: state, snapshot: snap(4, servers, incidents: [closed, quick]))
        XCTAssertEqual(result.events, [])
    }

    func testASlotOpeningIsNotifiedOnTheFullToFreeChange() {
        let id = UUID()
        func wait(_ players: Int?, need: Int = 1) -> StatusSnapshot.Wait {
            .init(id: id, serverID: a, label: "A", host: "192.0.2.30", port: 27015, startedAt: Fixtures.t0, needSlots: need,
                  players: players, maxPlayers: 16, map: nil)
        }
        let servers = [Fixtures.server(a, "A", verdict: "cidOk")]
        var state = ChangeDetector.diff(previous: nil, snapshot: snap(0, servers, waits: [wait(16)])).state
        func step(_ minute: Int, _ players: Int?, need: Int = 1) -> [CompanionEvent] {
            let result = ChangeDetector.diff(previous: state, snapshot: snap(minute, servers, waits: [wait(players, need: need)]))
            state = result.state
            return result.events
        }
        XCTAssertEqual(step(1, nil), [], "unknown players: nothing is assumed")
        XCTAssertEqual(step(2, 15, need: 2), [], "one free, two needed")
        XCTAssertEqual(step(3, 14, need: 2), [.slotOpened(waitID: id, label: "A", players: 14, maxPlayers: 16)])
        XCTAssertEqual(step(4, 13, need: 2), [], "still free")
        XCTAssertEqual(step(5, 16, need: 2), [])
        XCTAssertEqual(step(6, 15, need: 1), [.slotOpened(waitID: id, label: "A", players: 15, maxPlayers: 16)], "full → free again")
    }

    func testNotificationTexts() {
        let tr = CompanionTestBundle.language("tr")
        CompanionL10n.$bundle.withValue(tr) {
            let ban = CompanionNotification(.banDecisionChanged(serverID: a, label: "Night", group: .banned))
            XCTAssertEqual(ban.body, "Night: ban kararı değişti — Banlı")
            XCTAssertEqual(ban.identifier, "pi.ban.\(a.uuidString).banned")
            XCTAssertEqual(CompanionNotification(.outageStarted(incidentID: b, serverID: a, label: "Mine")).body, "Mine: kesinti başladı")
            let ended = CompanionNotification(.outageEnded(incidentID: b, serverID: a, label: "Mine", durationSec: 840)).body
            XCTAssertTrue(ended.hasPrefix("Mine: kesinti bitti (14"), ended)
            XCTAssertEqual(CompanionNotification(.slotOpened(waitID: b, label: "Night", players: 15, maxPlayers: 16)).body,
                           "Night sunucusunda yer açıldı (15/16)")
        }
        CompanionL10n.$bundle.withValue(CompanionTestBundle.language("en")) {
            XCTAssertEqual(CompanionNotification(.slotOpened(waitID: b, label: "Night", players: 15, maxPlayers: 16)).body,
                           "A slot opened on Night (15/16)")
        }
    }

    @MainActor
    func testOnlyTheBackgroundRefreshNotifiesTheForegroundMovesTheBaseline() async throws {
        let harness = CompanionHarness()
        try harness.macWrites(Fixtures.snapshot())
        await harness.model.chooseFolder(Fixtures.syncFolder)
        // a change seen on screen (pull to refresh) is not notified later
        try harness.macWrites(Fixtures.snapshot(writtenAt: Fixtures.t0.addingTimeInterval(60),
                                                servers: [Fixtures.server(a, "Night", verdict: "cidBanned")]))
        await harness.model.reload()
        let none = await harness.model.backgroundRefresh()
        XCTAssertEqual(none, [])
        try harness.macWrites(Fixtures.snapshot(writtenAt: Fixtures.t0.addingTimeInterval(120),
                                                servers: [Fixtures.server(a, "Night", verdict: "cidOk")]))
        let notes = await harness.model.backgroundRefresh()
        XCTAssertEqual(notes.map(\.identifier), ["pi.ban.\(a.uuidString).clear"])
        // the baseline survives a new model (it is in the preferences)
        XCTAssertNotNil(harness.preferences.data(forKey: CompanionPreferenceKey.watchState))
    }
}
