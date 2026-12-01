import XCTest
@testable import PlayerIdentity

/// Scripted A2S_INFO answers for the wait: nothing leaves the process.
final class ScriptedWaitQuery: SlotWaitQuerying, @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [SlotWaitObservation]
    private var calls: [(host: String, port: Int)] = []

    init(_ queue: [SlotWaitObservation] = []) { self.queue = queue }

    var count: Int { lock.withLock { calls.count } }
    var hosts: [String] { lock.withLock { calls.map(\.host) } }

    /// The next answers; the last one repeats.
    func script(_ observations: [SlotWaitObservation]) { lock.withLock { queue = observations } }

    func query(host: String, port: Int) async -> SlotWaitObservation {
        lock.withLock {
            calls.append((host, port))
            guard !queue.isEmpty else { return .silent }
            return queue.count > 1 ? queue.removeFirst() : queue[0]
        }
    }
}

/// §89 free-slot wait: the state machine, the rules, the model (cadence, notifications, sleep, persistence), the menu
/// bar, the link, the intent and the CLI. Fake A2S, fake clock, fake notifier, fake game launcher.
@MainActor
final class SlotWaitTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_793_000_000)
    private let app = "/Applications/Xash3D-FWGS.app"

    private func full(_ players: Int = 16, _ maxPlayers: Int = 16, bots: Int = 0, map: String? = "de_dust2") -> SlotWaitObservation {
        .info(players: players, maxPlayers: maxPlayers, bots: bots, map: map)
    }

    private func wait(slots: Int = 1, timeout: SlotWaitTimeout = .minutes30, countBots: Bool = false) -> SlotWait {
        SlotWait(serverID: UUID(), label: "Example", host: "192.0.2.10", port: 27015,
                 settings: SlotWaitSettings(slots: slots, timeout: timeout, countBots: countBots), startedAt: t0)
    }

    // MARK: free slots and the full → free transition (§89.3, criterion 2)

    func testFreeSlotsWithAndWithoutBots() {
        XCTAssertEqual(SlotWait.freeSlots(players: 14, maxPlayers: 16, bots: 3, countBots: false), 2)
        XCTAssertEqual(SlotWait.freeSlots(players: 14, maxPlayers: 16, bots: 3, countBots: true), 5)       // + bots
        XCTAssertEqual(SlotWait.freeSlots(players: 16, maxPlayers: 16, bots: 2, countBots: false), 0)
        XCTAssertEqual(SlotWait.freeSlots(players: 20, maxPlayers: 16, bots: 0, countBots: false), 0)      // never negative
        XCTAssertTrue(SlotWaitRules.isFull(ServerInfo(players: 16, maxPlayers: 16)))
        XCTAssertTrue(SlotWaitRules.isFull(ServerInfo(players: 17, maxPlayers: 16)))
        XCTAssertFalse(SlotWaitRules.isFull(ServerInfo(players: 15, maxPlayers: 16)))
        XCTAssertFalse(SlotWaitRules.isFull(ServerInfo(players: 0, maxPlayers: 0)))
        XCTAssertFalse(SlotWaitRules.isFull(nil))
    }

    func testTheOpeningFiresOnceAndAgainAfterTheServerFilledUp() {
        var w = wait()
        XCTAssertEqual(w.observe(full(16, 16), at: t0.addingTimeInterval(10)), [])
        XCTAssertEqual(w.observe(full(15, 16), at: t0.addingTimeInterval(20)), [.opened])
        XCTAssertEqual(w.observe(full(14, 16), at: t0.addingTimeInterval(30)), [])                          // still free: no repeat
        XCTAssertEqual(w.observe(full(16, 16), at: t0.addingTimeInterval(40)), [])                          // full again (< 60 s)
        XCTAssertEqual(w.observe(full(15, 16), at: t0.addingTimeInterval(50)), [.opened])                  // the next full → free
        XCTAssertEqual(w.players, 15)
        XCTAssertEqual(w.map, "de_dust2")
    }

    func testTheThresholdIsTheNumberOfSlotsNeeded() {
        var w = wait(slots: 3)
        XCTAssertEqual(w.observe(full(15, 16), at: t0.addingTimeInterval(10)), [])                         // 1 free
        XCTAssertEqual(w.observe(full(14, 16), at: t0.addingTimeInterval(20)), [])                         // 2 free
        XCTAssertEqual(w.observe(full(13, 16), at: t0.addingTimeInterval(30)), [.opened])                  // 3 free
        var four = wait(slots: 4)
        XCTAssertEqual(four.observe(full(12, 16), at: t0.addingTimeInterval(10)), [.opened])
        XCTAssertEqual(SlotWaitSettings(slots: 9).slots, 4)
        XCTAssertEqual(SlotWaitSettings(slots: 0).slots, 1)
    }

    func testBotsCountAsFreeOnlyWhenTheSettingIsOn() {
        var off = wait(slots: 2, countBots: false)
        XCTAssertEqual(off.observe(full(16, 16, bots: 3), at: t0.addingTimeInterval(10)), [])              // 0 free, bots not counted
        var on = wait(slots: 2, countBots: true)
        XCTAssertEqual(on.observe(full(16, 16, bots: 3), at: t0.addingTimeInterval(10)), [.opened])        // 0 + 3 bots
        var few = wait(slots: 2, countBots: true)
        XCTAssertEqual(few.observe(full(16, 16, bots: 1), at: t0.addingTimeInterval(10)), [])              // 0 + 1 < 2
    }

    func testRefilledUpdateAfterSixtySecondsWithoutReactionOnce() {
        var w = wait()
        XCTAssertEqual(w.observe(full(15, 16), at: t0.addingTimeInterval(10)), [.opened])
        XCTAssertEqual(w.observe(full(16, 16), at: t0.addingTimeInterval(40)), [])                         // 30 s: still in the window
        XCTAssertEqual(w.observe(full(16, 16), at: t0.addingTimeInterval(80)), [.refilled])                // 70 s, full: update
        XCTAssertEqual(w.observe(full(16, 16), at: t0.addingTimeInterval(90)), [])                         // only once
        XCTAssertEqual(w.observe(full(15, 16), at: t0.addingTimeInterval(100)), [.opened])                 // a new opening notifies again
        XCTAssertEqual(SlotWait.reactionWindow, 60)
    }

    func testKeepWaitingSilencesTheRefillUpdateUntilTheNextOpening() {
        var w = wait()
        XCTAssertEqual(w.observe(full(15, 16), at: t0.addingTimeInterval(10)), [.opened])
        w.keepWaiting()
        XCTAssertEqual(w.observe(full(16, 16), at: t0.addingTimeInterval(100)), [])                        // answered: no update
        XCTAssertEqual(w.observe(full(15, 16), at: t0.addingTimeInterval(110)), [.opened])                 // next full → free
    }

    // MARK: silence (§89.3)

    func testThreeSilentQueriesShowNoAnswerAndFiveMinutesEndTheWait() {
        var w = wait()
        XCTAssertEqual(w.observe(.silent, at: t0.addingTimeInterval(10)), [])
        XCTAssertEqual(w.observe(.silent, at: t0.addingTimeInterval(20)), [])
        XCTAssertFalse(w.isSilent)
        XCTAssertEqual(w.observe(.silent, at: t0.addingTimeInterval(30)), [.silent])                       // the third
        XCTAssertTrue(w.isSilent)
        XCTAssertEqual(w.observe(.silent, at: t0.addingTimeInterval(40)), [])                              // the wait goes on
        XCTAssertEqual(w.observe(.silent, at: t0.addingTimeInterval(30 + 299)), [])                        // 4:59 of silence
        XCTAssertEqual(w.observe(.silent, at: t0.addingTimeInterval(30 + 300)), [.ended(.noResponse)])    // five minutes
        XCTAssertEqual(SlotWait.noResponseLimit, 300)
    }

    func testAnAnswerClearsTheSilence() {
        var w = wait()
        for step in 1...4 { _ = w.observe(.silent, at: t0.addingTimeInterval(Double(step) * 10)) }
        XCTAssertTrue(w.isSilent)
        XCTAssertEqual(w.observe(full(16, 16), at: t0.addingTimeInterval(60)), [])
        XCTAssertFalse(w.isSilent)
        XCTAssertNil(w.silentSince)
        XCTAssertEqual(w.observe(.silent, at: t0.addingTimeInterval(70)), [])                              // counts from zero again
        XCTAssertEqual(w.observe(.silent, at: t0.addingTimeInterval(500)), [])                             // 2 silent: no timer yet
    }

    // MARK: wall clock and sleep (§89.3)

    func testTheTimeLimitIsWallClockTime() {
        var w = wait(timeout: .minutes15)
        XCTAssertEqual(w.deadline, t0.addingTimeInterval(900))
        XCTAssertNil(w.expiry(at: t0.addingTimeInterval(899)))
        XCTAssertEqual(w.expiry(at: t0.addingTimeInterval(900)), .timeout)
        // the deadline wins over whatever a late query saw (also right after waking)
        XCTAssertEqual(w.observe(full(10, 16), at: t0.addingTimeInterval(4000)), [.ended(.timeout)])
        XCTAssertEqual(SlotWaitTimeout.allCases.map(\.rawValue), [900, 1800, 3600, 7200])
        XCTAssertEqual(SlotWaitTimeout.default, .minutes30)
        XCTAssertEqual(w.remaining(at: t0.addingTimeInterval(400)), 500)
        XCTAssertEqual(w.remaining(at: t0.addingTimeInterval(5000)), 0)
    }

    func testResumeAfterSleepDoesNotCountTheSleepAsSilence() {
        var w = wait()
        _ = w.observe(.silent, at: t0.addingTimeInterval(10))
        _ = w.observe(.silent, at: t0.addingTimeInterval(20))
        w.resumeAfterSleep(at: t0.addingTimeInterval(7000))
        XCTAssertEqual(w.consecutiveSilent, 0)
        var silent = wait()
        for step in 1...3 { _ = silent.observe(.silent, at: t0.addingTimeInterval(Double(step) * 10)) }
        silent.resumeAfterSleep(at: t0.addingTimeInterval(1000))
        XCTAssertEqual(silent.silentSince, t0.addingTimeInterval(1000))                                    // the five minutes start over
        XCTAssertEqual(silent.observe(.silent, at: t0.addingTimeInterval(1200)), [])
    }

    // MARK: rules (§89.2, criterion 3)

    func testThreeWaitsAtMostAndOneWaitPerServer() {
        var list: [SlotWait] = []
        for _ in 0..<2 { list.append(wait()) }
        XCTAssertNil(SlotWaitRules.refusal(existing: list, serverID: UUID()))
        XCTAssertEqual(SlotWaitRules.refusal(existing: list, serverID: list[0].serverID), .exists(list[0].id))
        list.append(wait())
        XCTAssertEqual(SlotWaitRules.refusal(existing: list, serverID: UUID()), .limit)
        XCTAssertEqual(SlotWaitRules.refusal(existing: list, serverID: list[2].serverID), .exists(list[2].id))   // shown, not a limit
        XCTAssertEqual(SlotWait.maxConcurrent, 3)
    }

    func testSettingsAndTimeoutNames() {
        XCTAssertEqual(SlotWaitSettings().slots, 1)
        XCTAssertEqual(SlotWaitSettings().timeout, .minutes30)
        XCTAssertFalse(SlotWaitSettings().countBots)
        XCTAssertEqual(SlotWaitSettings().interval, 10)
        XCTAssertEqual(SlotWaitSettings(interval: 1).interval, 5)
        XCTAssertEqual(SlotWaitSettings(interval: 99).interval, 30)
        XCTAssertEqual(SlotWaitTimeout(cliName: "15m"), .minutes15)
        XCTAssertEqual(SlotWaitTimeout(cliName: "2H"), .hours2)
        XCTAssertNil(SlotWaitTimeout(cliName: "45m"))
    }

    // MARK: store, text, notification, routes

    func testWaitsJSONRoundTripAndClear() throws {
        let temp = try TempDirectory()
        let store = SlotWaitStore(fileURL: temp.url.appendingPathComponent("waits.json"))
        XCTAssertEqual(store.load(), [])
        var w = wait(slots: 2, countBots: true)
        _ = w.observe(full(16, 16), at: t0.addingTimeInterval(10))
        try store.save([w])
        XCTAssertEqual(store.load(), [w])
        try store.save([])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path))
        XCTAssertEqual(AppPaths(home: temp.url).waitsFile.lastPathComponent, "waits.json")
    }

    func testNotificationIsTimeSensitiveWithTheThreeActions() {
        L10n.$bundle.withValue(L10n.languageBundle("en")) {
            var w = wait()
            _ = w.observe(full(15, 16, map: "de_dust2"), at: t0.addingTimeInterval(10))
            let content = SlotWaitText.notification(for: w, refilled: false)
            XCTAssertTrue(content.timeSensitive)
            XCTAssertEqual(content.body, "A slot opened on Example (15/16) — map de_dust2")
            XCTAssertEqual(content.slotWaitID, w.id)
            XCTAssertEqual(content.serverID, w.serverID)
            XCTAssertEqual(NotificationActions.categoryIdentifier(content), NotificationActions.waitCategory)
            let info = NotificationActions.userInfo(content)
            XCTAssertEqual(info[NotificationActions.waitKey], w.id.uuidString)
            let update = SlotWaitText.notification(for: w, refilled: true)
            XCTAssertEqual(update.identifier, content.identifier)                                           // replaces the shown one
            XCTAssertEqual(update.body, "The slot filled again; still waiting.")
            XCTAssertEqual(SlotWaitText.line(w, now: t0.addingTimeInterval(60)), "Example — 15/16 — 29:00 left")
            XCTAssertEqual(SlotWaitText.clock(3723), "1:02:03")
        }
        L10n.$bundle.withValue(L10n.languageBundle("tr")) {
            var w = wait()
            _ = w.observe(.info(players: 15, maxPlayers: 16, bots: 0, map: nil), at: t0.addingTimeInterval(10))
            XCTAssertEqual(SlotWaitText.notification(for: w, refilled: false).body, "Example sunucusunda yer açıldı (15/16)")
        }
    }

    func testNotificationAnswersRoute() {
        let wait = UUID(), server = UUID()
        let info: [AnyHashable: Any] = [NotificationActions.waitKey: wait.uuidString, NotificationActions.serverKey: server.uuidString]
        XCTAssertEqual(NotificationActions.route(actionIdentifier: NotificationActions.waitJoinAction, userInfo: info),
                       .slotWait(.join, waitID: wait, serverID: server))
        XCTAssertEqual(NotificationActions.route(actionIdentifier: NotificationActions.waitContinueAction, userInfo: info),
                       .slotWait(.keepWaiting, waitID: wait, serverID: server))
        XCTAssertEqual(NotificationActions.route(actionIdentifier: NotificationActions.waitEndAction, userInfo: info),
                       .slotWait(.end, waitID: wait, serverID: server))
        // a tap on the notification opens the server (nothing joins)
        XCTAssertEqual(NotificationActions.route(actionIdentifier: "com.apple.UNNotificationDefaultActionIdentifier", userInfo: info),
                       .openServer(server))
    }

    func testDeliverySkipsQuietHoursOnlyWhenAskedAndHasNoDedupe() async {
        let notifier = FakeNotifier(status: .authorized)
        let time = t0
        let dispatcher = NotificationDispatcher(notifier: notifier, now: { time })
        let content = SlotWaitText.notification(for: wait(), refilled: false)
        let everyHour = QuietHours(enabled: true, start: "00:00", end: "23:59")
        let nowText = QuietHours.text(minutes: Calendar.current.component(.hour, from: t0) * 60 + Calendar.current.component(.minute, from: t0))
        let around = QuietHours(enabled: true, start: "00:00", end: nowText == "00:00" ? "00:01" : nowText)
        _ = (everyHour, around)
        let quiet = QuietHours(enabled: true, start: QuietHours.text(minutes: (Calendar.current.component(.hour, from: t0) * 60 + 1430) % 1440),
                               end: QuietHours.text(minutes: (Calendar.current.component(.hour, from: t0) * 60 + 90) % 1440))
        XCTAssertTrue(quiet.contains(t0))
        let held = await dispatcher.deliver(content, enabled: true, quiet: quiet)
        XCTAssertEqual(held, .suppressedByQuietHours)
        XCTAssertEqual(notifier.posts.count, 0)
        let first = await dispatcher.deliver(content, enabled: true, quiet: nil)           // a setting that is off: quiet hours do not apply
        let second = await dispatcher.deliver(content, enabled: true, quiet: nil)          // no 10-minute dedupe
        XCTAssertEqual([first, second], [.posted, .posted])
        XCTAssertEqual(notifier.posts.count, 2)
        let off = await dispatcher.deliver(content, enabled: false, quiet: nil)
        XCTAssertEqual(off, .notificationsOff)
    }

    func testTerminationPolicyForWaits() {
        XCTAssertEqual(TerminationPolicy.lastWindowDecision(menuBarVisible: true, activeWaits: 2), .stayRunning)
        XCTAssertEqual(TerminationPolicy.lastWindowDecision(menuBarVisible: false, activeWaits: 1), .askAboutWaits)
        XCTAssertEqual(TerminationPolicy.lastWindowDecision(menuBarVisible: false, activeWaits: 0), .quit)
        XCTAssertTrue(TerminationPolicy.needsWaitConfirmation(activeWaits: 1, alreadyConfirmed: false))
        XCTAssertFalse(TerminationPolicy.needsWaitConfirmation(activeWaits: 1, alreadyConfirmed: true))
        XCTAssertFalse(TerminationPolicy.needsWaitConfirmation(activeWaits: 0, alreadyConfirmed: false))
    }

    // MARK: A2S bots and the wait link

    func testBotsAreReadFromBothReplyLayouts() {
        func strings(_ values: [String]) -> [UInt8] { values.flatMap { Array($0.utf8) + [0] } }
        // Source: protocol, name, map, folder, game, app id (2), players, max, bots, type, environment, visibility, VAC
        let source: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF, 0x49, 49] + strings(["Name", "de_dust2", "valve", "Half-Life"])
            + [0, 0, 16, 16, 3, 0x64, 0x6C, 0, 1]
        let parsed = ServerInfoParser.parse(source)
        XCTAssertEqual(parsed?.players, 16)
        XCTAssertEqual(parsed?.maxPlayers, 16)
        XCTAssertEqual(parsed?.bots, 3)
        // GoldSrc legacy: address, name, map, folder, game, players, max, protocol, type, environment, visibility, mod, VAC, bots
        let legacy: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF, 0x6D] + strings(["192.0.2.10:27015", "Name", "crossfire", "valve", "Half-Life"])
            + [12, 16, 47, 0x64, 0x6C, 0, 0, 1, 2]
        let old = ServerInfoParser.parse(legacy)
        XCTAssertEqual(old?.players, 12)
        XCTAssertEqual(old?.bots, 2)
        // a short Source reply without the field still parses (no bots known)
        let short: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF, 0x49, 49] + strings(["Name", "de_dust2", "valve", "Half-Life"]) + [0, 0, 4, 16]
        XCTAssertEqual(ServerInfoParser.parse(short)?.players, 4)
        XCTAssertNil(ServerInfoParser.parse(short)?.bots)
        // the bot count is no part of the saved record
        XCTAssertEqual(ServerInfo(players: 1, bots: 5), ServerInfo(players: 1, bots: 9))
        XCTAssertEqual(SlotWaitObservation(info: parsed), .info(players: 16, maxPlayers: 16, bots: 3, map: "de_dust2"))
        XCTAssertEqual(SlotWaitObservation(info: nil), .silent)
    }

    func testWaitLinkParsing() throws {
        XCTAssertEqual(try ServerLink.parseWait(XCTUnwrap(URL(string: "playeridentity://wait?host=192.0.2.10&port=27016&slots=2"))).get(),
                       ServerLink.WaitLink(host: "192.0.2.10", port: 27016, slots: 2))
        XCTAssertEqual(try ServerLink.parseWait(XCTUnwrap(URL(string: "playeridentity://wait?host=192.0.2.10:27020"))).get(),
                       ServerLink.WaitLink(host: "192.0.2.10", port: 27020, slots: 1))
        XCTAssertEqual(try ServerLink.parseWait(XCTUnwrap(URL(string: "playeridentity://wait?host=192.0.2.10&slots=9"))).get().slots, 4)
        guard case .failure(.noHost) = ServerLink.parseWait(try XCTUnwrap(URL(string: "playeridentity://wait?slots=2"))) else { return XCTFail() }
        guard case .failure = ServerLink.parseWait(try XCTUnwrap(URL(string: "playeridentity://add?host=192.0.2.10"))) else { return XCTFail() }
        XCTAssertTrue(ServerLink.isWaitLink(try XCTUnwrap(URL(string: "playeridentity://wait?host=a"))))
        XCTAssertFalse(ServerLink.isWaitLink(try XCTUnwrap(URL(string: "playeridentity://add?host=a"))))
    }

    // MARK: the model

    private struct Fixture {
        let env: TestAppEnvironment
        let model: AppModel
        let query: ScriptedWaitQuery
        let notifier: FakeNotifier
        let sleeper: ManualSleeper
        let runner: FakeGameLaunchRunner
        let ids: [UUID]
    }

    /// `servers` full servers (16/16) in a saved record; Xash3D "installed" with a recording runner.
    private func fixture(servers count: Int = 1, ban: BanStatus = .ipOk, observations: [SlotWaitObservation] = [], notifier: FakeNotifier = FakeNotifier(status: .authorized),
                         preseed: (TestAppEnvironment) throws -> Void = { _ in }) throws -> Fixture {
        let env = try TestAppEnvironment()
        let entries = (0..<count).map { index in
            ServerEntry(label: "S\(index)", host: "192.0.2.\(10 + index)",
                        banCheck: BanCheck(status: ban, checkedAt: env.clock.now, detail: "",
                                           info: ServerInfo(map: "de_dust2", players: 16, maxPlayers: 16)))
        }
        let paths = AppPaths(home: env.home)
        let snapshot = Snapshot(savedAt: env.clock.now, gamedir: "valve", dataRoot: paths.defaultDataRoot.path, displayName: "N",
                                model: "gordon", rawID: "0", identitySource: "~/.config/.xash_id",
                                network: NetworkInfo(publicIP: "203.0.113.7", lanIPs: ["192.0.2.10"], checkedAt: env.clock.now),
                                servers: entries)
        try SnapshotStore(fileURL: paths.snapshotFile).save(snapshot)
        try preseed(env)
        let query = ScriptedWaitQuery(observations)
        let sleeper = ManualSleeper()
        let runner = FakeGameLaunchRunner()
        let model = env.makeModel(notifier: notifier) { deps in
            deps.slotWaitQuery = query
            deps.sleeper = sleeper
            deps.gameAppLocator = GameAppLocator(fileSystem: FakeDirectories(directories: [self.app]), homeDirectory: URL(fileURLWithPath: "/Users/test"))
            deps.gameLaunchRunner = runner
        }
        model.gameTrackerEnabled = false
        return Fixture(env: env, model: model, query: query, notifier: notifier, sleeper: sleeper, runner: runner, ids: entries.map(\.id))
    }

    /// Lets the loop tasks run until `condition` holds.
    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(nanoseconds: 2_000_000) }
    }

    func testTheModelOffersTheWaitOnlyWhileTheServerIsFull() throws {
        let f = try fixture(servers: 2)
        XCTAssertTrue(f.model.isServerFull(f.ids[0]))
        XCTAssertTrue(f.model.canOfferSlotWait(for: f.ids[0]))
        let notFull = try fixture(servers: 1)
        let open = ServerInfo(map: "x", players: 3, maxPlayers: 16)
        XCTAssertFalse(SlotWaitRules.isFull(open))
        XCTAssertTrue(notFull.model.isServerFull(notFull.ids[0]))
    }

    func testTheFirstQueryRunsAtOnceAndThenEveryTenSeconds() async throws {
        let f = try fixture(observations: [full(16, 16)])
        guard case .started = f.model.startSlotWait(for: f.ids[0]) else { return XCTFail() }
        await settle { f.query.count >= 1 }
        XCTAssertEqual(f.query.count, 1)                                                                    // at once
        await settle { f.sleeper.waiting == 1 }
        XCTAssertEqual(f.sleeper.requested, [10])                                                           // then every 10 s
        f.sleeper.releaseAll()
        await settle { f.query.count >= 2 && f.sleeper.waiting == 1 }
        XCTAssertEqual(f.query.count, 2)
        f.sleeper.releaseAll()
        await settle { f.query.count >= 3 && f.sleeper.waiting == 1 }
        XCTAssertEqual(f.sleeper.requested, [10, 10, 10])
        XCTAssertEqual(f.query.hosts.first, "192.0.2.10")
        // another interval from the settings (5–30)
        f.model.slotWaitInterval = 99
        XCTAssertEqual(f.model.slotWaitInterval, 30)
        f.model.slotWaitInterval = 2
        XCTAssertEqual(f.model.slotWaitInterval, 5)
        XCTAssertEqual(f.model.defaultSlotWaitSettings().interval, 5)
        f.model.endAllSlotWaitsForQuit()
        XCTAssertTrue(f.runner.commands.isEmpty)
    }

    func testAFreedSlotNotifiesTimeSensitiveAndTheWaitContinuesWithoutLaunching() async throws {
        let f = try fixture(observations: [full(16, 16), full(15, 16, map: "de_dust2")])
        let id = f.ids[0]
        f.model.startSlotWait(for: id, settings: SlotWaitSettings(slots: 1))
        await settle { f.query.count >= 1 }
        await settle { f.sleeper.waiting == 1 }
        f.sleeper.releaseAll()
        await settle { f.notifier.posts.count >= 1 }
        XCTAssertEqual(f.notifier.posts.count, 1)
        let post = try XCTUnwrap(f.notifier.posts.first)
        XCTAssertTrue(post.timeSensitive)
        XCTAssertEqual(post.slotWaitID, f.model.slotWait(for: id)?.id)
        XCTAssertNotNil(f.model.slotWait(for: id))                                                          // the wait goes on
        XCTAssertTrue(f.runner.commands.isEmpty, "the game never starts by itself")
        f.model.endAllSlotWaitsForQuit()
    }

    func testKeepWaitingAndEndAnswersNeverLaunchTheGame() async throws {
        let f = try fixture(observations: [full(15, 16)])
        let id = f.ids[0]
        f.model.startSlotWait(for: id)
        await settle { f.notifier.posts.count >= 1 }
        let waitID = try XCTUnwrap(f.model.slotWait(for: id)?.id)
        XCTAssertTrue(f.model.handleNotificationRoute(.slotWait(.keepWaiting, waitID: waitID, serverID: id)))
        XCTAssertNotNil(f.model.slotWait(for: id))
        XCTAssertNil(f.model.slotWait(for: id)?.notifiedAt)
        XCTAssertTrue(f.model.handleNotificationRoute(.slotWait(.end, waitID: waitID, serverID: id)))
        XCTAssertNil(f.model.slotWait(for: id))
        await f.model.waitForHistory()
        XCTAssertTrue(f.env.historyStore.load().contains { $0.kind == .waitEnded && $0.new == "ended" && $0.serverID == id })
        XCTAssertFalse(f.model.handleNotificationRoute(.slotWait(.end, waitID: waitID, serverID: id)))      // already gone
        XCTAssertTrue(f.runner.commands.isEmpty)
    }

    func testJoinStartsTheNormalJoinFlowOnlyBecauseTheUserPressedIt() async throws {
        let f = try fixture(observations: [full(15, 16)])
        let id = f.ids[0]
        f.model.startSlotWait(for: id)
        await settle { f.notifier.posts.count >= 1 }
        XCTAssertTrue(f.runner.commands.isEmpty)                                                            // the opening alone: no launch
        let waitID = try XCTUnwrap(f.model.slotWait(for: id)?.id)
        XCTAssertTrue(f.model.handleNotificationRoute(.slotWait(.join, waitID: waitID, serverID: id)))
        XCTAssertNil(f.model.slotWait(for: id))                                                              // the wait ended: joined
        await settle { !f.runner.commands.isEmpty }
        XCTAssertEqual(f.runner.commands.count, 1)                                                          // the existing join flow, once
        XCTAssertTrue(f.runner.commands[0].contains("+connect"))
        await f.model.waitForHistory()
        XCTAssertTrue(f.env.historyStore.load().contains { $0.kind == .waitEnded && $0.new == "joined" })
    }

    func testOneWaitPerServerAndThreeAtMost() throws {
        let f = try fixture(servers: 4)
        guard case .started = f.model.startSlotWait(for: f.ids[0]) else { return XCTFail() }
        XCTAssertEqual(f.model.startSlotWait(for: f.ids[0]), .refused(.exists(try XCTUnwrap(f.model.slotWait(for: f.ids[0])?.id))))
        guard case .started = f.model.startSlotWait(for: f.ids[1]) else { return XCTFail() }
        guard case .started = f.model.startSlotWait(for: f.ids[2]) else { return XCTFail() }
        XCTAssertEqual(f.model.startSlotWait(for: f.ids[3]), .refused(.limit))
        XCTAssertEqual(f.model.slotWaits.count, 3)
        XCTAssertEqual(f.model.startSlotWait(for: UUID()), .unknownServer)
        f.model.cancelSlotWait(for: f.ids[1])
        guard case .started = f.model.startSlotWait(for: f.ids[3]) else { return XCTFail("a free place") }
        f.model.endAllSlotWaitsForQuit()
        XCTAssertTrue(f.runner.commands.isEmpty)
    }

    func testTheBanWarningFollowsTheLastBanDecision() async throws {
        let clean = try fixture(ban: .ipOk)
        let banned = try fixture(ban: .ipBanned)
        let isClean = await clean.model.isBannedForWait(clean.ids[0])
        let isBanned = await banned.model.isBannedForWait(banned.ids[0])
        XCTAssertFalse(isClean)
        XCTAssertTrue(isBanned)
        // a range ban only the diagnosis knows about
        let range = try fixture(ban: .ipOk)
        try range.env.historyStore.append([HistoryEntry(ts: range.env.clock.now, kind: .diagnose, serverID: range.ids[0],
                                                        host: "192.0.2.10:27015", old: nil, new: "rangeBanned", note: "")])
        let none = await range.model.isBannedForWait(range.ids[0])
        XCTAssertFalse(none)                                                                                // a fresh clean check wins
        let unknown = try fixture(ban: .unknown)
        try unknown.env.historyStore.append([HistoryEntry(ts: unknown.env.clock.now, kind: .diagnose, serverID: unknown.ids[0],
                                                          host: "192.0.2.10:27015", old: nil, new: "rangeBanned", note: "")])
        let viaDiagnosis = await unknown.model.isBannedForWait(unknown.ids[0])
        XCTAssertTrue(viaDiagnosis)
    }

    func testTheTimeLimitEndsTheWaitWithTimeIsUp() async throws {
        let f = try fixture(observations: [full(16, 16)])
        let id = f.ids[0]
        f.model.startSlotWait(for: id, settings: SlotWaitSettings(timeout: .minutes15))
        await settle { f.query.count >= 1 }
        f.env.clock.advance(901)
        await f.model.stepSlotWait(try XCTUnwrap(f.model.slotWait(for: id)?.id))
        XCTAssertNil(f.model.slotWait(for: id))
        XCTAssertEqual(f.model.slotWaitMessages[id], L10n.format(.waitEndedNotice, "S0", SlotWaitEndReason.timeout.text))
        await f.model.waitForHistory()
        XCTAssertTrue(f.env.historyStore.load().contains { $0.kind == .waitEnded && $0.new == "timeout" })
        XCTAssertEqual(f.query.count, 1)                                                                    // the deadline came before a query
        XCTAssertTrue(f.runner.commands.isEmpty)
    }

    func testSilenceShowsNoAnswerAndEndsAfterFiveMinutes() async throws {
        let f = try fixture(observations: [.silent])
        let id = f.ids[0]
        f.model.startSlotWait(for: id)
        let waitID = try XCTUnwrap(f.model.slotWait(for: id)?.id)
        await settle { f.query.count >= 1 }
        for _ in 0..<2 { f.env.clock.advance(10); await f.model.stepSlotWait(waitID) }
        XCTAssertTrue(try XCTUnwrap(f.model.slotWait(for: id)).isSilent)                                      // "no answer", the wait goes on
        f.env.clock.advance(290)
        await f.model.stepSlotWait(waitID)
        XCTAssertNotNil(f.model.slotWait(for: id))
        f.env.clock.advance(20)
        await f.model.stepSlotWait(waitID)
        XCTAssertNil(f.model.slotWait(for: id))
        XCTAssertEqual(f.model.slotWaitMessages[id], L10n.format(.waitEndedNotice, "S0", SlotWaitEndReason.noResponse.text))
        await f.model.waitForHistory()
        XCTAssertTrue(f.env.historyStore.load().contains { $0.kind == .waitEnded && $0.new == "noResponse" })
    }

    func testSleepStopsTheQueriesAndWakingChecksTheWallClock() async throws {
        let f = try fixture(servers: 2, observations: [full(16, 16)])
        f.model.startSlotWait(for: f.ids[0], settings: SlotWaitSettings(timeout: .minutes15))
        f.model.startSlotWait(for: f.ids[1], settings: SlotWaitSettings(timeout: .hour1))
        await settle { f.query.count >= 2 }
        let before = f.query.count
        f.model.systemWillSleep()
        for wait in f.model.slotWaits { await f.model.stepSlotWait(wait.id) }
        XCTAssertEqual(f.query.count, before, "no query while the Mac sleeps")
        f.env.clock.advance(1200)                                                                           // 20 minutes of sleep
        f.model.systemDidWake()
        XCTAssertNil(f.model.slotWait(for: f.ids[0]))                                                       // 15 min wait: time is up
        XCTAssertNotNil(f.model.slotWait(for: f.ids[1]))                                                    // 1 h wait: goes on
        await settle { f.query.count > before }
        XCTAssertGreaterThan(f.query.count, before)                                                         // with a fresh query
        await f.model.waitForHistory()
        XCTAssertTrue(f.env.historyStore.load().contains { $0.kind == .waitEnded && $0.new == "timeout" && $0.serverID == f.ids[0] })
        f.model.endAllSlotWaitsForQuit()
        XCTAssertTrue(f.runner.commands.isEmpty)
    }

    func testQuietHoursHoldTheNotificationOnlyWhenTheSettingIsOn() async throws {
        func quietNow(_ model: AppModel, at date: Date) {
            let minutes = Calendar.current.component(.hour, from: date) * 60 + Calendar.current.component(.minute, from: date)
            model.quietHoursEnabled = true
            model.quietHoursStart = QuietHours.text(minutes: (minutes + 1380) % 1440)       // 1 h before …
            model.quietHoursEnd = QuietHours.text(minutes: (minutes + 60) % 1440)           // … to 1 h after
        }
        // off (default): the notification comes through the quiet hours
        let free = try fixture(observations: [full(15, 16)])
        quietNow(free.model, at: free.env.clock.now)
        XCTAssertFalse(free.model.waitsFollowQuietHours)
        free.model.startSlotWait(for: free.ids[0])
        await settle { free.notifier.posts.count >= 1 }
        XCTAssertEqual(free.notifier.posts.count, 1)
        free.model.endAllSlotWaitsForQuit()
        // on: held, then told after the quiet hours while the slot is still free
        let held = try fixture(observations: [full(15, 16)])
        quietNow(held.model, at: held.env.clock.now)
        held.model.waitsFollowQuietHours = true
        held.model.startSlotWait(for: held.ids[0], settings: SlotWaitSettings(timeout: .hours2))
        await settle { held.query.count >= 1 }
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(held.notifier.posts.count, 0)
        let waitID = try XCTUnwrap(held.model.slotWait(for: held.ids[0])?.id)
        held.env.clock.advance(3900)
        await held.model.stepSlotWait(waitID)
        XCTAssertEqual(held.notifier.posts.count, 1)
        held.model.endAllSlotWaitsForQuit()
    }

    func testMissingNotificationPermissionIsShownNotSwallowed() async throws {
        let f = try fixture(observations: [full(15, 16)], notifier: FakeNotifier(status: .denied))
        f.model.startSlotWait(for: f.ids[0])
        await settle { f.query.count >= 1 }
        await settle { f.model.slotWaitMessages[f.ids[0]] != nil }
        XCTAssertEqual(f.model.slotWaitMessages[f.ids[0]], L10n.text(.waitNotifOff))
        XCTAssertNotNil(f.model.slotWait(for: f.ids[0]))
        f.model.endAllSlotWaitsForQuit()
    }

    func testWaitsAreWrittenToWaitsJSONAndNeverRestoredAfterACrash() async throws {
        let f = try fixture(observations: [full(16, 16)])
        f.model.startSlotWait(for: f.ids[0])
        let file = AppPaths(home: f.env.home).waitsFile
        XCTAssertEqual(SlotWaitStore(fileURL: file).load().count, 1)                                         // running: on disk
        // "crash": a new model starts on the same data while the file still lists the wait
        let query = ScriptedWaitQuery([full(15, 16)])
        let second = f.env.makeModel { deps in deps.slotWaitQuery = query; deps.sleeper = ManualSleeper() }
        XCTAssertEqual(second.interruptedWaitCount, 1)
        XCTAssertTrue(second.slotWaits.isEmpty, "waits do not continue by themselves")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))                                    // the file is cleared
        await second.waitForHistory()
        XCTAssertTrue(f.env.historyStore.load().contains { $0.kind == .waitEnded && $0.new == "interrupted" })
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(query.count, 0)
        second.dismissInterruptedWaitNotice()
        XCTAssertEqual(second.interruptedWaitCount, 0)
        f.model.endAllSlotWaitsForQuit()
    }

    func testAnEndedWaitAndAQuitLeaveNoFileBehind() throws {
        let f = try fixture(servers: 2)
        let file = AppPaths(home: f.env.home).waitsFile
        f.model.startSlotWait(for: f.ids[0])
        f.model.startSlotWait(for: f.ids[1])
        XCTAssertEqual(SlotWaitStore(fileURL: file).load().count, 2)
        f.model.cancelSlotWait(for: f.ids[0])
        XCTAssertEqual(SlotWaitStore(fileURL: file).load().count, 1)
        f.model.endAllSlotWaitsForQuit()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))                                    // a normal quit is no crash
        XCTAssertFalse(f.model.hasActiveWaits)
    }

    func testDeletingAServerEndsItsWait() async throws {
        let f = try fixture(servers: 2)
        f.model.startSlotWait(for: f.ids[0])
        f.model.deleteServer(id: f.ids[0])
        XCTAssertTrue(f.model.slotWaits.isEmpty)
        await f.model.waitForHistory()
        XCTAssertTrue(f.env.historyStore.load().contains { $0.kind == .waitEnded && $0.new == "serverRemoved" })
    }

    // MARK: menu bar (§89.5)

    func testMenuBarShowsTheWaitsAndTheOffer() throws {
        let f = try fixture(servers: 2)
        f.model.menuBarEnabled = true
        func items() -> [MenuBarQuickItem] { f.model.menuBarQuickItems }
        XCTAssertFalse(items().contains { if case .waits = $0 { return true }; return false })
        XCTAssertEqual(f.model.slotWaitMenuOffer(for: f.ids[0]), .available)
        f.model.startSlotWait(for: f.ids[0])
        XCTAssertEqual(f.model.slotWaitMenuOffer(for: f.ids[0]), .waiting)
        guard case .waits(let lines)? = items().first(where: { if case .waits = $0 { return true }; return false }) else { return XCTFail("waits item") }
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines[0].text.contains("S0"))
        guard case .servers(let choices)? = items().first(where: { if case .servers = $0 { return true }; return false }) else { return XCTFail() }
        XCTAssertTrue(choices[0].items.contains(.waitStart(offer: .waiting)))
        XCTAssertTrue(choices[1].items.contains(.waitStart(offer: .available)))
        f.model.endSlotWait(lines[0].id, reason: .ended)                                                      // the "End" button
        XCTAssertTrue(f.model.slotWaits.isEmpty)
        // three waits running: the offer is no longer available on the others
        let many = try fixture(servers: 4)
        for index in 0..<3 { many.model.startSlotWait(for: many.ids[index]) }
        XCTAssertEqual(many.model.slotWaitMenuOffer(for: many.ids[3]), .hidden)
        many.model.endAllSlotWaitsForQuit()
        f.model.endAllSlotWaitsForQuit()
    }

    func testKeepingTheAppOpenShowsTheMenuBarIconForTheSession() throws {
        let f = try fixture()
        XCTAssertFalse(f.model.menuBarEnabled)
        XCTAssertFalse(f.model.menuBarVisible)
        f.model.keepRunningForWaits()
        XCTAssertTrue(f.model.menuBarVisible)
        XCTAssertFalse(f.model.menuBarEnabled)                                                               // the setting is not changed
        XCTAssertFalse(MenuBarPreferences(defaults: f.env.defaults).showInMenuBar)
        XCTAssertFalse(f.model.menuBarQuickItems.isEmpty)
    }

    // MARK: link, intent

    func testTheWaitLinkOpensTheSheetAndNeverStartsAWait() throws {
        let f = try fixture(servers: 2)
        let url = try XCTUnwrap(URL(string: "playeridentity://wait?host=192.0.2.11&port=27015&slots=3"))
        XCTAssertNil(f.model.handleOpenURL(url))
        XCTAssertEqual(f.model.requestedSlotWait, AppModel.SlotWaitRequest(serverID: f.ids[1], slots: 3))
        XCTAssertTrue(f.model.slotWaits.isEmpty)                                                             // only the confirmation sheet
        f.model.requestedSlotWait = nil
        let unknown = try XCTUnwrap(URL(string: "playeridentity://wait?host=198.51.100.9&port=27015"))
        let outcome = f.model.handleOpenURL(unknown)
        XCTAssertNotNil(outcome?.failure)
        XCTAssertNil(f.model.requestedSlotWait)
        XCTAssertTrue(f.runner.commands.isEmpty)
    }

    func testTheIntentStartsWithDefaultsAndRefusesWhatNeedsAnswers() async throws {
        let f = try fixture(servers: 1)
        let started = await f.model.startSlotWaitForIntent(f.ids[0])
        guard case .success = started else { return XCTFail("\(started)") }
        XCTAssertEqual(f.model.slotWait(for: f.ids[0])?.settings, f.model.defaultSlotWaitSettings())
        let again = await f.model.startSlotWaitForIntent(f.ids[0])
        XCTAssertEqual(again, .failure(.waitRefused))                                                         // a second wait
        let banned = try fixture(ban: .ipBanned)
        let refused = await banned.model.startSlotWaitForIntent(banned.ids[0])
        XCTAssertEqual(refused, .failure(.waitRefused))                                                       // the app asks about a ban
        let missing = await f.model.startSlotWaitForIntent(UUID())
        guard case .failure(.serverNotFound) = missing else { return XCTFail() }
        f.model.endAllSlotWaitsForQuit()
        XCTAssertTrue(f.runner.commands.isEmpty)
    }

    // MARK: CLI (§89.6)

    private func cliContext(query: ScriptedWaitQuery, clock: TestClock, home: URL) -> CLIContext {
        var context = CLIContext(version: "2.32.0", build: "64", paths: AppPaths(home: home), environment: [:],
                                 fileSystem: LocalFileSystem(), resolver: FakeAddressResolver(),
                                 udpTransport: FakeServer.healthy(clock: clock), now: { clock.now })
        context.slotWaitQuery = query
        context.waitSleep = { clock.advance($0) }                                                             // no real waiting
        context.defaultsSuite = "SlotWaitTests-unused"
        return context
    }

    func testCLIParsing() {
        XCTAssertEqual(CLIParser.parse(["wait", "192.0.2.10:27016"]),
                       .success(.wait(host: "192.0.2.10", port: 27016, settings: SlotWaitSettings(), json: false)))
        XCTAssertEqual(CLIParser.parse(["wait", "192.0.2.10", "--slots", "3", "--timeout", "1h", "--interval", "5", "--count-bots", "--json"]),
                       .success(.wait(host: "192.0.2.10", port: 27015,
                                      settings: SlotWaitSettings(slots: 3, timeout: .hour1, countBots: true, interval: 5), json: true)))
        for bad in [["wait"], ["wait", "a", "b"], ["wait", "192.0.2.10", "--slots", "5"], ["wait", "192.0.2.10", "--slots", "0"],
                    ["wait", "192.0.2.10", "--timeout", "45m"], ["wait", "192.0.2.10", "--interval", "4"], ["wait", "192.0.2.10", "--interval", "31"],
                    ["status", "--count-bots"], ["wait", "192.0.2.10", "--duration", "15"]] {
            guard case .failure = CLIParser.parse(bad) else { return XCTFail("\(bad) must be refused") }
        }
    }

    func testCLIExitCodes() async throws {
        let temp = try TempDirectory()
        // a slot opens after two full answers → 0, queries every interval, never a launch
        let clock = TestClock()
        let query = ScriptedWaitQuery([full(16, 16), full(16, 16), full(15, 16, map: "de_dust2")])
        let free = await CLIRunner.run(arguments: ["wait", "192.0.2.10", "--interval", "5", "--json"],
                                       context: cliContext(query: query, clock: clock, home: temp.url))
        XCTAssertEqual(free.exitCode, 0, free.stderr)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(free.stdout.utf8)) as? [String: Any])
        XCTAssertEqual(object["outcome"] as? String, "free")
        XCTAssertEqual(object["players"] as? Int, 15)
        XCTAssertEqual(query.count, 3)
        XCTAssertEqual(clock.now.timeIntervalSince(Date(timeIntervalSince1970: 1_793_000_000)), 10)         // two pauses of 5 s
        // the time is up → 3
        let c2 = TestClock()
        let busy = await CLIRunner.run(arguments: ["wait", "192.0.2.10", "--timeout", "15m", "--interval", "30"],
                                       context: cliContext(query: ScriptedWaitQuery([full(16, 16)]), clock: c2, home: temp.url))
        XCTAssertEqual(busy.exitCode, 3)
        XCTAssertGreaterThanOrEqual(c2.now.timeIntervalSince(Date(timeIntervalSince1970: 1_793_000_000)), 900)
        // the server never answers → 4
        let c3 = TestClock()
        let silent = await CLIRunner.run(arguments: ["wait", "192.0.2.10", "--interval", "30"],
                                         context: cliContext(query: ScriptedWaitQuery([.silent]), clock: c3, home: temp.url))
        XCTAssertEqual(silent.exitCode, 4)
        XCTAssertLessThan(c3.now.timeIntervalSince(Date(timeIntervalSince1970: 1_793_000_000)), 900)
        // bots counted: 16/16 with 2 bots needs 2 → free
        let c4 = TestClock()
        let bots = await CLIRunner.run(arguments: ["wait", "192.0.2.10", "--slots", "2", "--count-bots"],
                                       context: cliContext(query: ScriptedWaitQuery([full(16, 16, bots: 2)]), clock: c4, home: temp.url))
        XCTAssertEqual(bots.exitCode, 0)
        let usage = await CLIRunner.run(arguments: ["wait"], context: cliContext(query: ScriptedWaitQuery(), clock: c4, home: temp.url))
        XCTAssertEqual(usage.exitCode, 1)
    }

    func testNothingStartsTheGameInAnyWaitScenario() async throws {
        // one counting runner over a whole story: start, open, refill, keep waiting, end, timeout
        let f = try fixture(servers: 2, observations: [full(16, 16), full(15, 16), full(16, 16), full(15, 16)])
        f.model.startSlotWait(for: f.ids[0])
        f.model.startSlotWait(for: f.ids[1], settings: SlotWaitSettings(timeout: .minutes15))
        for round in 1...4 {
            await settle { f.sleeper.waiting == 2 }
            f.sleeper.releaseAll()
            await settle { f.query.count >= 2 + 2 * round }
        }
        await settle { f.sleeper.waiting == 2 }
        let first = try XCTUnwrap(f.model.slotWait(for: f.ids[0])?.id)
        f.env.clock.advance(120)
        await f.model.stepSlotWait(first)
        f.model.handleNotificationRoute(.slotWait(.keepWaiting, waitID: first, serverID: f.ids[0]))
        f.env.clock.advance(1000)
        await f.model.stepSlotWait(try XCTUnwrap(f.model.slotWait(for: f.ids[1])?.id))                       // the 15 min wait runs out
        f.model.cancelSlotWait(for: f.ids[0])
        f.model.endAllSlotWaitsForQuit()
        XCTAssertTrue(f.runner.commands.isEmpty, "\(f.runner.commands)")
    }
}
