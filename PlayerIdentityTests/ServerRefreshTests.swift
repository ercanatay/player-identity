import XCTest
@testable import PlayerIdentity

/// §82 live server list (light refresh, automatic refresh, etiquette) and §82.9 sortable columns. Fake transport and
/// clock: no real network and no real waiting.
final class ServerRefreshTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func entry(_ label: String, map: String? = nil, players: Int? = nil, max: Int? = nil, ping: Int? = nil,
                       country: String? = nil, status: BanStatus = .ipOk) -> ServerEntry {
        var entry = ServerEntry(label: label, host: "192.0.2.\(abs(label.hashValue % 200) + 1)", country: country)
        if map != nil || players != nil || ping != nil {
            entry.banCheck = BanCheck(status: status, checkedAt: t0, detail: "",
                                      info: ServerInfo(name: label, map: map, players: players, maxPlayers: max, pingMillis: ping))
        }
        return entry
    }

    private func labels(_ servers: [ServerEntry], _ sort: ServerSort?) -> [String] {
        ServerListSorting.sorted(servers, by: sort).map(\.label)
    }

    // MARK: §82.9 sort cycle

    func testEveryColumnCyclesAscendingDescendingListOrder() {
        for key in ServerSortKey.allCases {
            let first = ServerListSorting.next(nil, tapping: key)
            XCTAssertEqual(first, ServerSort(key: key, ascending: true))
            let second = ServerListSorting.next(first, tapping: key)
            XCTAssertEqual(second, ServerSort(key: key, ascending: false))
            XCTAssertNil(ServerListSorting.next(second, tapping: key))      // back to the list order
        }
    }

    func testOnlyOneSortIsActive() {
        let map = ServerListSorting.next(nil, tapping: .map)
        let players = ServerListSorting.next(map, tapping: .players)
        XCTAssertEqual(players, ServerSort(key: .players, ascending: true))  // a new column starts ascending, the map sort closes
        XCTAssertEqual(ServerListSorting.next(ServerSort(key: .ping, ascending: false), tapping: .country),
                       ServerSort(key: .country, ascending: true))
    }

    func testMapSortIsCaseInsensitiveWithMissingValuesLast() {
        let rows = [entry("a", map: "de_dust2"), entry("b"), entry("c", map: "Aim_map"), entry("d", map: "cs_office"),
                    entry("e", map: "  ")]
        XCTAssertEqual(labels(rows, ServerSort(key: .map, ascending: true)), ["c", "d", "a", "b", "e"])
        XCTAssertEqual(labels(rows, ServerSort(key: .map, ascending: false)), ["a", "d", "c", "b", "e"])
        XCTAssertEqual(labels(rows, nil), ["a", "b", "c", "d", "e"])
    }

    func testPlayersSortIsNumericThenMaxThenListOrder() {
        let rows = [entry("a", players: 9, max: 32), entry("b"), entry("c", players: 10, max: 16), entry("d", players: 9, max: 16),
                    entry("e", players: 9, max: 32), entry("f", players: 2, max: 64)]
        // 9 < 10 numerically (not as text); equal count → smaller max first; equal both → list order; empty last.
        XCTAssertEqual(labels(rows, ServerSort(key: .players, ascending: true)), ["f", "d", "a", "e", "c", "b"])
        XCTAssertEqual(labels(rows, ServerSort(key: .players, ascending: false)), ["c", "a", "e", "d", "f", "b"])
    }

    func testPingSortIsNumericWithMissingValuesLast() {
        let rows = [entry("a", ping: 120), entry("b"), entry("c", ping: 9), entry("d", ping: 14)]
        XCTAssertEqual(labels(rows, ServerSort(key: .ping, ascending: true)), ["c", "d", "a", "b"])
        XCTAssertEqual(labels(rows, ServerSort(key: .ping, ascending: false)), ["a", "d", "c", "b"])
    }

    func testCountrySortKeepsItsBehaviour() {
        let rows = [entry("a", country: "us"), entry("b"), entry("c", country: "de")]
        XCTAssertEqual(labels(rows, ServerSort(key: .country, ascending: true)), ["c", "a", "b"])
        XCTAssertEqual(labels(rows, ServerSort(key: .country, ascending: false)), ["a", "c", "b"])
    }

    // MARK: §82.9 cells and narrow windows

    func testRowValuesAndNarrowFolding() throws {
        try L10n.$bundle.withValue(XCTUnwrap(L10n.languageBundle("en"))) {
            let texts = ServerRowView.cellTexts(entry("a", map: "de_dust2", players: 9, max: 32, ping: 14))
            XCTAssertEqual(texts.map, "de_dust2")
            XCTAssertEqual(texts.players, "9/32")
            XCTAssertEqual(texts.ping, "14 ms")
            let empty = ServerRowView.cellTexts(entry("b"))
            XCTAssertEqual([empty.map, empty.players, empty.ping], ["—", "—", "—"])
            XCTAssertEqual(L10n.text(.serversColumnMap), "Map")
            XCTAssertEqual(L10n.text(.serversColumnPlayers), "Players")
            XCTAssertEqual(L10n.text(.serversColumnPing), "Ping")
        }
        try L10n.$bundle.withValue(XCTUnwrap(L10n.languageBundle("tr"))) {
            XCTAssertEqual(L10n.text(.serversColumnMap), "Harita")
            XCTAssertEqual(L10n.text(.serversColumnPlayers), "Oyuncu")
        }
        // Narrow window: the three columns (and the country) fold into the tooltip.
        XCTAssertFalse(ServersCard.showsInfoColumns(tableWidth: Metrics.Column.compactTable - 1))
        XCTAssertTrue(ServersCard.showsInfoColumns(tableWidth: Metrics.Column.compactTable))
        let columns = Metrics.Column.map + Metrics.Column.image + Metrics.Column.players + Metrics.Column.ping + Metrics.Column.country
        XCTAssertLessThan(columns, Metrics.Column.compactTable / 2)
    }

    // MARK: §82.4 schedule, backoff, etiquette

    func testIntervalChoicesAndSchedule() {
        XCTAssertEqual(AutoRefreshSchedule.allowedMinutes, [1, 2, 5, 10, 15, 30, 60])
        XCTAssertEqual(AutoRefreshSchedule.defaultMinutes, 15)
        XCTAssertEqual(AutoRefreshSchedule.normalized(7), 15)
        XCTAssertEqual(AutoRefreshSchedule.normalized(nil), 15)
        XCTAssertEqual(AutoRefreshSchedule.interval(minutes: 5), 300)
        XCTAssertNil(AutoRefreshSchedule.delay(lastRefresh: t0, now: t0, enabled: false, seconds: 900))
        XCTAssertEqual(AutoRefreshSchedule.delay(lastRefresh: nil, now: t0, enabled: true, seconds: 900), 0)
        XCTAssertEqual(AutoRefreshSchedule.delay(lastRefresh: t0, now: t0.addingTimeInterval(300), enabled: true, seconds: 900), 600)
        XCTAssertEqual(AutoRefreshSchedule.delay(lastRefresh: t0, now: t0.addingTimeInterval(4000), enabled: true, seconds: 900), 0)
        XCTAssertEqual(AutoRefreshSchedule.delay(lastRefresh: t0.addingTimeInterval(60), now: t0, enabled: true, seconds: 900), 0)
    }

    func testBackoffGrowsAndIsCapped() {
        XCTAssertNil(AutoRefreshBackoff.delay(consecutiveFailures: 0))
        XCTAssertEqual((1...8).compactMap { AutoRefreshBackoff.delay(consecutiveFailures: $0) }, [30, 60, 120, 240, 480, 600, 600, 600])
    }

    func testThreeFailuresPauseAServerForFifteenMinutes() {
        var policy = AutoRefreshPolicy()
        let a = entry("a", players: 1), b = entry("b", players: 2)
        XCTAssertEqual(policy.selection(for: [a, b], now: t0), [a.id, b.id])
        for step in 0..<3 { policy.record(id: a.id, answered: false, now: t0.addingTimeInterval(Double(step))) }
        XCTAssertTrue(policy.isPaused(a.id, now: t0.addingTimeInterval(60)))
        XCTAssertEqual(policy.selection(for: [a, b], now: t0.addingTimeInterval(60)), [b.id])
        XCTAssertEqual(policy.selection(for: [a, b], now: t0.addingTimeInterval(14 * 60)), [b.id])
        XCTAssertEqual(policy.selection(for: [a, b], now: t0.addingTimeInterval(15 * 60 + 5)), [a.id, b.id])
        // An answer clears the count.
        policy.record(id: a.id, answered: false, now: t0)
        policy.record(id: a.id, answered: true, now: t0)
        policy.record(id: a.id, answered: false, now: t0)
        policy.record(id: a.id, answered: false, now: t0)
        XCTAssertFalse(policy.isPaused(a.id, now: t0))
    }

    func testAServerKnownOfflineIsSkippedForOneRound() {
        var policy = AutoRefreshPolicy()
        let live = entry("live", players: 1)
        let offline = entry("off", players: 0, status: .unreachable)
        XCTAssertEqual(policy.selection(for: [live, offline], now: t0), [live.id])                       // skipped once
        XCTAssertEqual(policy.selection(for: [live, offline], now: t0.addingTimeInterval(900)), [live.id, offline.id])
        XCTAssertEqual(policy.selection(for: [live, offline], now: t0.addingTimeInterval(1800)), [live.id])
    }

    // MARK: §82.5 concurrency and jitter

    func testAtMostFourChecksAtOnceWithJitterBeforeEach() async throws {
        let clock = TestClock()
        let servers = (1...12).map { ServerEntry(label: "S\($0)", host: "192.0.2.\($0)") }
        let requests = BanCheckRunner.requests(servers: servers, rawID: nil, name: "Player")
        XCTAssertEqual(requests.count, 12)
        final class Gauge: @unchecked Sendable {
            private let lock = NSLock()
            private var active = 0, peak = 0, calls = 0
            func enter() { lock.withLock { active += 1; peak = max(peak, active); calls += 1 } }
            func leave() { lock.withLock { active -= 1 } }
            var values: (peak: Int, calls: Int) { lock.withLock { (peak, calls) } }
        }
        let gauge = Gauge()
        let pacing = BanCheckPacing(limit: 4) {
            gauge.enter()
            try? await Task.sleep(nanoseconds: 3_000_000)
            gauge.leave()
        }
        let checker = BanChecker(transport: FakeServer.healthy(clock: clock), now: { clock.now })
        let results = await BanCheckRunner.run(requests, checker: checker, scheduler: BanCheckScheduler(), pacing: pacing)
        XCTAssertEqual(results.count, 12)
        XCTAssertEqual(gauge.values.calls, 12)                 // a jitter pause before every request
        XCTAssertLessThanOrEqual(gauge.values.peak, 4)
        XCTAssertEqual(BanCheckPacing.limit, 4)
        XCTAssertEqual(BanCheckPacing.maxJitter, 0.25)
    }

    // MARK: model

    @MainActor
    private func model(_ env: TestAppEnvironment, udp: FakeUDPTransport? = nil, tracker: FakeGameTracker? = nil,
                       servers: [String] = ["192.0.2.10"]) -> AppModel {
        let model = env.makeModel(udp: udp) { deps in
            deps.gameTrackerFetcher = tracker ?? FakeGameTracker()
        }
        model.gameTrackerEnabled = false          // adding a server must not ask GameTracker in these tests
        for host in servers { model.addServer(ServerDraft(label: host, host: host)) }
        return model
    }

    @MainActor
    func testManualRefreshIsLightAndUpdatesPlayersMapAndTime() async throws {
        let env = try TestAppEnvironment()
        let model = model(env)
        await model.refresh().value                     // the first one is the full one
        let name = model.config.name
        env.clock.advance(120)
        try env.temp.write("home/Library/Application Support/Xash3D FWGS/valve/config.cfg", "name \"Changed\"\nmodel \"gordon\"\n")
        let before = model.lastChecked
        await model.refreshLight().value
        XCTAssertEqual(model.config.name, name, "the light refresh does not read the config again")
        XCTAssertGreaterThan(try XCTUnwrap(model.lastChecked), try XCTUnwrap(before))
        let info = try XCTUnwrap(model.servers.first?.banCheck?.info)
        XCTAssertEqual(info.map, "crossfire")
        XCTAssertEqual(info.players, 5)
        XCTAssertEqual(info.maxPlayers, 32)
        env.clock.advance(60)
        await model.refresh().value                     // the full refresh still reads it
        XCTAssertEqual(model.config.name, "Changed")
    }

    @MainActor
    func testNoTimerAndNoRequestWhileAutoRefreshIsOff() async throws {
        let env = try TestAppEnvironment()
        let udp = FakeServer.healthy(clock: env.clock)
        let model = model(env, udp: udp)
        XCTAssertFalse(model.autoRefreshServers)
        XCTAssertEqual(model.refreshIntervalMinutes, 15)
        model.activateBackgroundTasks()
        XCTAssertFalse(model.isAutoRefreshTimerRunning)
        XCTAssertNil(model.runMenuBarTick())
        model.systemDidWake()
        await Task.yield()
        XCTAssertEqual(udp.sentCount, 0)
        XCTAssertFalse(model.isRefreshing)
    }

    @MainActor
    func testTimerFollowsTheSwitchAndTheIntervalAndMenuBarUsesTheSameInterval() async throws {
        let env = try TestAppEnvironment()
        let model = model(env)
        model.activateBackgroundTasks()
        model.autoRefreshServers = true
        XCTAssertTrue(model.isAutoRefreshTimerRunning)
        let starts = model.autoRefreshTimerStarts
        model.refreshIntervalMinutes = 5
        XCTAssertEqual(model.autoRefreshTimerStarts, starts + 1, "a new interval starts the timer again")
        XCTAssertEqual(model.autoRefreshSeconds, 300)
        model.refreshIntervalMinutes = 7                 // not a choice: falls back to the default
        XCTAssertEqual(model.refreshIntervalMinutes, 15)
        model.autoRefreshServers = false
        XCTAssertFalse(model.isAutoRefreshTimerRunning)
        model.menuBarEnabled = true                       // the menu bar mode keeps the same timer
        XCTAssertTrue(model.isAutoRefreshTimerRunning)
        model.menuBarEnabled = false
        XCTAssertFalse(model.isAutoRefreshTimerRunning)
    }

    @MainActor
    func testMenuBarTickUsesTheSettingsInterval() async throws {
        let env = try TestAppEnvironment()
        let model = model(env)                            // no background timer here: the tick is driven by hand
        model.refreshIntervalMinutes = 2
        model.menuBarEnabled = true
        XCTAssertEqual(model.runMenuBarTick(), 120)       // never refreshed → a round starts, the next is 2 minutes away
        await model.waitForRefresh()
        env.clock.advance(30)
        XCTAssertEqual(try XCTUnwrap(model.runMenuBarTick()), 90, accuracy: 1)
        XCTAssertFalse(model.isRefreshing)
        env.clock.advance(100)
        XCTAssertEqual(model.runMenuBarTick(), 120)       // 2 minutes passed: another round (no fixed 30 minutes)
        await model.waitForRefresh()
        model.menuBarEnabled = false
        XCTAssertNil(model.runMenuBarTick())
    }

    @MainActor
    func testWakeStartsExactlyOneRound() async throws {
        let env = try TestAppEnvironment()
        let udp = FakeServer.healthy(clock: env.clock)
        let model = model(env, udp: udp)
        await model.refresh().value
        model.autoRefreshServers = true
        model.refreshIntervalMinutes = 5
        env.clock.advance(3600)                          // the Mac slept for an hour
        model.systemDidWake()
        model.systemDidWake()
        model.systemDidWake()
        XCTAssertTrue(model.isRefreshing)
        await model.waitForRefresh()
        let count = udp.sentCount
        XCTAssertGreaterThan(count, 0)
        model.systemDidWake()                            // nothing is due now
        await Task.yield()
        XCTAssertFalse(model.isRefreshing)
        XCTAssertEqual(udp.sentCount, count)
    }

    @MainActor
    func testOfflineServerDoesNotBlockTheOthersAndRoundsBackOff() async throws {
        let env = try TestAppEnvironment()
        let silentHost = "192.0.2.77"
        let udp = FakeUDPTransport(clock: nil) { endpoint, packet in
            guard endpoint.address.text != silentHost else { return [] }
            return FakeServer.scripted()(endpoint, packet)
        }
        let model = model(env, udp: udp, servers: ["192.0.2.10", silentHost])
        await model.refresh().value
        let live = try XCTUnwrap(model.servers.first { $0.host == "192.0.2.10" })
        let offline = try XCTUnwrap(model.servers.first { $0.host == silentHost })
        XCTAssertEqual(live.banCheck?.info?.players, 5)                  // answered
        XCTAssertEqual(offline.banCheck?.status, .unreachable)           // silent, but the round finished
        XCTAssertEqual(model.autoRefreshFailures, 0)
        // Rounds in which nobody answers lengthen the wait: 30 s, 60 s, 120 s (never above the interval).
        let allSilent = FakeUDPTransport(clock: nil) { _, _ in [] }
        let quiet = self.model(env, udp: allSilent)
        await quiet.refresh().value
        quiet.autoRefreshServers = true
        quiet.refreshIntervalMinutes = 15
        var waits: [TimeInterval] = []
        // The silent server is known offline: a round skips it once, the next one asks (and fails): 30 s, 60 s, 120 s.
        for _ in 0..<6 {
            env.clock.advance(1000)
            _ = quiet.runMenuBarTick()
            await quiet.waitForRefresh()
            waits.append(quiet.autoRefreshSeconds)
        }
        XCTAssertEqual(waits, [900, 30, 30, 60, 60, 120])
    }

    @MainActor
    func testAutoRefreshNeverAsksGameTracker() async throws {
        let env = try TestAppEnvironment()
        let tracker = FakeGameTracker(page: GameTrackerPage(country: "tr", info: nil))
        let model = model(env, tracker: tracker)
        await model.refresh().value
        model.autoRefreshServers = true
        model.refreshIntervalMinutes = 1
        for _ in 0..<3 {
            env.clock.advance(120)
            _ = model.runMenuBarTick()
            await model.waitForRefresh()
        }
        await model.refreshLight().value
        XCTAssertEqual(tracker.requests, [])
    }

    @MainActor
    func testSettingsPersistInTheRecordAndTheCLIChangesThem() async throws {
        let env = try TestAppEnvironment()
        let model = model(env)
        await model.refresh().value
        model.save()
        model.autoRefreshServers = true
        model.refreshIntervalMinutes = 30
        let saved = try XCTUnwrap(SnapshotStore(fileURL: AppPaths(home: env.home).snapshotFile).load().snapshot)
        XCTAssertEqual(saved.autoRefreshServers, true)
        XCTAssertEqual(saved.refreshIntervalMinutes, 30)
        let reopened = env.makeModel()
        XCTAssertTrue(reopened.autoRefreshServers)
        XCTAssertEqual(reopened.refreshIntervalMinutes, 30)
        // `playeridentityctl servers auto-refresh off --minutes 5` writes the record; the open app takes it at its next round.
        var context = CLIContext(version: "2.29.0", build: "60", paths: AppPaths(home: env.home), environment: [:],
                                 fileSystem: LocalFileSystem(), resolver: FakeAddressResolver(),
                                 udpTransport: FakeServer.healthy(clock: env.clock), now: { env.clock.now })
        context.defaultsSuite = "ServerRefreshTests-unused"
        let result = await CLIRunner.run(arguments: ["servers", "auto-refresh", "off", "--minutes", "5", "--json"], context: context)
        XCTAssertEqual(result.exitCode, 0, result.stderr)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
        XCTAssertEqual(object["enabled"] as? Bool, false)
        XCTAssertEqual(object["minutes"] as? Int, 5)
        model.activateBackgroundTasks()
        XCTAssertNil(model.runMenuBarTick())              // the tick reads the record: off now
        XCTAssertFalse(model.autoRefreshServers)
        XCTAssertEqual(model.refreshIntervalMinutes, 5)
        XCTAssertFalse(model.isAutoRefreshTimerRunning)
    }

    // MARK: CLI

    func testCLIParsing() {
        XCTAssertEqual(CLIParser.parse(["servers", "refresh"]), .success(.serversRefresh(watchedOnly: false, json: false)))
        XCTAssertEqual(CLIParser.parse(["servers", "refresh", "--all", "--json"]), .success(.serversRefresh(watchedOnly: false, json: true)))
        XCTAssertEqual(CLIParser.parse(["servers", "refresh", "--watched"]), .success(.serversRefresh(watchedOnly: true, json: false)))
        XCTAssertEqual(CLIParser.parse(["servers", "auto-refresh", "on", "--minutes", "10"]),
                       .success(.serversAutoRefresh(enable: true, minutes: 10, json: false)))
        XCTAssertEqual(CLIParser.parse(["servers", "auto-refresh"]), .success(.serversAutoRefresh(enable: nil, minutes: nil, json: false)))
        for bad in [["servers", "refresh", "--all", "--watched"], ["servers", "refresh", "1"], ["servers", "auto-refresh", "maybe"],
                    ["servers", "auto-refresh", "on", "--minutes", "7"], ["servers", "list", "--watched"],
                    ["servers", "auto-refresh", "on", "off"], ["status", "--watched"]] {
            guard case .failure = CLIParser.parse(bad) else { return XCTFail("\(bad) must be refused") }
        }
    }

    func testCLIRefreshUpdatesTheSavedServers() async throws {
        let temp = try TempDirectory()
        let home = temp.url.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Documents"), withIntermediateDirectories: true)
        let clock = TestClock()
        var watched = ServerEntry(label: "W", host: "192.0.2.21")
        watched.watch = true
        let snapshot = Snapshot(savedAt: t0, gamedir: "valve", dataRoot: "/x", displayName: "Player", model: "gordon",
                                rawID: "0000000000000000", identitySource: "/x/.xash_id",
                                network: NetworkInfo(publicIP: "198.51.100.7", lanIPs: [], checkedAt: t0),
                                servers: [ServerEntry(label: "A", host: "192.0.2.20"), watched])
        try SnapshotStore(fileURL: AppPaths(home: home).snapshotFile).save(snapshot)
        let udp = FakeServer.healthy(clock: clock)
        var context = CLIContext(version: "2.29.0", build: "60", paths: AppPaths(home: home), environment: [:],
                                 fileSystem: LocalFileSystem(), resolver: FakeAddressResolver(),
                                 udpTransport: udp, now: { clock.now })
        context.defaultsSuite = "ServerRefreshTests-unused"
        let watchedOnly = await CLIRunner.run(arguments: ["servers", "refresh", "--watched", "--json"], context: context)
        XCTAssertEqual(watchedOnly.exitCode, 0, watchedOnly.stderr)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(watchedOnly.stdout.utf8)) as? [String: Any])
        XCTAssertEqual(object["total"] as? Int, 1)
        XCTAssertEqual(object["updated"] as? Int, 1)
        XCTAssertNotNil(object["durationSeconds"] as? Double)
        let all = await CLIRunner.run(arguments: ["servers", "refresh", "--all", "--json"], context: context)
        object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(all.stdout.utf8)) as? [String: Any])
        XCTAssertEqual(object["total"] as? Int, 2)
        XCTAssertEqual(object["updated"] as? Int, 2)
        let results = try XCTUnwrap(object["results"] as? [[String: Any]])
        XCTAssertEqual(results.first?["map"] as? String, "crossfire")
        XCTAssertEqual(results.first?["players"] as? Int, 5)
        let saved = try XCTUnwrap(SnapshotStore(fileURL: AppPaths(home: home).snapshotFile).load().snapshot)
        XCTAssertEqual(saved.servers.compactMap { $0.banCheck?.info?.map }, ["crossfire", "crossfire"])
        // `servers list --json` shows the renewed facts.
        let list = await CLIRunner.run(arguments: ["servers", "list", "--json"], context: context)
        let servers = try XCTUnwrap((try XCTUnwrap(JSONSerialization.jsonObject(with: Data(list.stdout.utf8)) as? [String: Any]))["servers"] as? [[String: Any]])
        XCTAssertEqual(servers.first?["map"] as? String, "crossfire")
        XCTAssertEqual(servers.first?["players"] as? Int, 5)
        XCTAssertEqual(servers.first?["maxPlayers"] as? Int, 32)
    }
}
