import XCTest
@testable import PlayerIdentity

/// Mutable fake server (map, players) behind the UDP responder.
final class RuleServerState: @unchecked Sendable {
    private let lock = NSLock()
    private var map = "de_dust2"
    private var players: UInt8 = 9
    private var offline = false

    func set(map: String = "de_dust2", players: UInt8 = 9, offline: Bool = false) {
        lock.withLock { self.map = map; self.players = players; self.offline = offline }
    }

    func read() -> (map: String, players: UInt8, offline: Bool) { lock.withLock { (map, players, offline) } }
}

/// §90 map rules: patterns, rule limits, the evaluator (baseline, once per map session, conditions), no rule on an
/// unwatched server, the notification, the model's watch loop, sync merging and the CLI. No network, no real time.
@MainActor
final class MapRuleTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_793_000_000)
    private let server = UUID()

    private func rule(_ maps: [String] = ["de_dust2"], scope: MapRule.Scope? = nil, minPlayers: Int? = nil, minFree: Int? = nil,
                      enabled: Bool = true) -> MapRule {
        MapRule(scope: scope ?? .server(server), maps: maps, minPlayers: minPlayers, minFreeSlots: minFree, enabled: enabled)
    }

    private func observation(_ map: String, _ players: Int? = 14, _ max: Int? = 20) -> MapRuleObservation {
        MapRuleObservation(map: map, players: players, maxPlayers: max)
    }

    private func snapshot(map: String?, seen: [MapRule] = [], fired: [MapRule] = []) -> WatchSnapshot {
        WatchSnapshot(status: .ipOk, online: true, map: map, offlineSince: nil, observedAt: t0,
                      ruleSeen: seen.map(\.id), ruleFired: fired.map(\.id))
    }

    // MARK: patterns (§90.2)

    func testPatternsAreExactOrEndInAStarAndIgnoreCase() {
        XCTAssertTrue(MapPattern.matches("de_dust2", map: "de_dust2"))
        XCTAssertTrue(MapPattern.matches("DE_Dust2", map: "de_dust2"))
        XCTAssertTrue(MapPattern.matches("de_dust2", map: "DE_DUST2"))
        XCTAssertFalse(MapPattern.matches("de_dust2", map: "de_dust2_long"))                    // exact means exact
        XCTAssertTrue(MapPattern.matches("de_*", map: "de_inferno"))
        XCTAssertTrue(MapPattern.matches("DE_*", map: "de_inferno"))
        XCTAssertTrue(MapPattern.matches("cs_*", map: "cs_office"))
        XCTAssertFalse(MapPattern.matches("cs_*", map: "de_inferno"))
        XCTAssertTrue(MapPattern.matches("de_*", map: "de_"))                                  // the prefix alone
        XCTAssertFalse(MapPattern.matches("de_*", map: "xde_inferno"))
        XCTAssertTrue(MapPattern.matches("*", map: "anything"))
        XCTAssertTrue(MapPattern.isValid("de_dust2"))
        XCTAssertTrue(MapPattern.isValid("de_*"))
        XCTAssertTrue(MapPattern.isValid("crossfire-2.1"))
        for bad in ["", "de_*x", "*de", "d*e", "de**", "de dust", "de_dust2;", "ünï", String(repeating: "a", count: 65)] {
            XCTAssertFalse(MapPattern.isValid(bad), bad)
        }
        XCTAssertEqual(MapPattern.parse("de_dust2, DE_DUST2\n cs_* ;;\n\n  cs_*"), ["de_dust2", "cs_*"])
    }

    // MARK: limits (§90.2)

    func testRuleLimitsAndNumbers() {
        XCTAssertNil(rule(["a"]).problem)
        XCTAssertEqual(rule([]).problem, .noMaps)
        XCTAssertNil(rule((1...20).map { "m\($0)" }).problem)                                  // 20 patterns
        XCTAssertEqual(rule((1...21).map { "m\($0)" }).problem, .tooManyPatterns)
        XCTAssertEqual(rule(["bad name"]).problem, .invalidPattern("bad name"))
        XCTAssertNil(rule(["a"], minPlayers: 0, minFree: 0).problem)
        XCTAssertNil(rule(["a"], minPlayers: 64, minFree: 4).problem)
        XCTAssertEqual(rule(["a"], minPlayers: 65).problem, .numbers)
        XCTAssertEqual(rule(["a"], minPlayers: -1).problem, .numbers)
        XCTAssertEqual(rule(["a"], minFree: 5).problem, .numbers)
        XCTAssertEqual(MapRule.maxRules, 50)
        L10n.$bundle.withValue(L10n.languageBundle("en")) {
            XCTAssertEqual(rule(["a", "de_*"], minPlayers: 4, minFree: 2).summary, "a, de_* · ≥ 4 players · ≥ 2 free slots")
        }
    }

    func testStoreRoundTripDropsInvalidRulesAndCapsAtFifty() throws {
        let temp = try TempDirectory()
        let store = MapRuleStore(fileURL: temp.url.appendingPathComponent("map-rules.json"))
        XCTAssertEqual(store.load(), [])
        let all = rule(["de_*"], scope: .allWatched, minPlayers: 6)
        let one = rule(["cs_office"], enabled: false)
        try store.save([all, one])
        XCTAssertEqual(store.load(), [all, one])
        let many = (0..<60).map { rule(["m\($0)"]) }
        try store.save(many + [rule(["bad name"])])
        XCTAssertEqual(store.load().count, 50)
        XCTAssertEqual(AppPaths(home: temp.url).mapRulesFile.lastPathComponent, "map-rules.json")
        try Data("not json".utf8).write(to: store.fileURL)
        XCTAssertEqual(store.load(), [])
    }

    // MARK: evaluation (§90.3, criterion 1)

    func testFirstObservationIsABaselineAndFiresNothing() {
        let r = rule()
        let outcome = MapRuleEvaluator.evaluate(rules: [r], serverID: server, watched: true, previous: nil, observation: observation("de_dust2"))
        XCTAssertEqual(outcome?.matches, [])
        XCTAssertEqual(outcome?.fired, [r.id])                                                 // already so: remembered, not told
        XCTAssertEqual(outcome?.seen, [r.id])
        // a baseline that has no map yet (the server was offline) counts the same
        let late = MapRuleEvaluator.evaluate(rules: [r], serverID: server, watched: true, previous: snapshot(map: nil), observation: observation("de_dust2"))
        XCTAssertEqual(late?.matches, [])
    }

    func testAMapChangeFiresOncePerMapSession() {
        let r = rule()
        var state = snapshot(map: "cs_office", seen: [r], fired: [])
        let change = MapRuleEvaluator.evaluate(rules: [r], serverID: server, watched: true, previous: state, observation: observation("de_dust2", 14, 20))
        XCTAssertEqual(change?.matches.map(\.rule.id), [r.id])
        XCTAssertEqual(change?.matches.first?.players, 14)
        XCTAssertEqual(change?.matches.first?.maxPlayers, 20)
        // the same map session: later checks never repeat it
        state = snapshot(map: "de_dust2", seen: [r], fired: [r])
        for players in [15, 8, 19, 20] {
            let again = MapRuleEvaluator.evaluate(rules: [r], serverID: server, watched: true, previous: state, observation: observation("de_dust2", players, 20))
            XCTAssertEqual(again?.matches, [], "\(players)")
        }
        // away and back: a new session fires again
        let away = MapRuleEvaluator.evaluate(rules: [r], serverID: server, watched: true, previous: state, observation: observation("cs_office"))
        XCTAssertEqual(away?.matches, [])
        XCTAssertEqual(away?.fired, [])
        let back = MapRuleEvaluator.evaluate(rules: [r], serverID: server, watched: true, previous: snapshot(map: "cs_office", seen: [r], fired: []),
                                             observation: observation("DE_DUST2"))
        XCTAssertEqual(back?.matches.count, 1)
    }

    func testWildcardAndSeveralRulesFireTogether() {
        let wild = rule(["cs_*"]), exact = rule(["cs_office"]), other = rule(["de_*"])
        let outcome = MapRuleEvaluator.evaluate(rules: [wild, exact, other], serverID: server, watched: true,
                                                previous: snapshot(map: "de_dust2", seen: [wild, exact, other], fired: [other]),
                                                observation: observation("cs_office"))
        XCTAssertEqual(Set(outcome?.matches.map(\.rule.id) ?? []), [wild.id, exact.id])
    }

    func testConditionsAreCombinedAndFireWhenTheyAreFirstMetInTheSession() {
        let r = rule(["de_dust2"], minPlayers: 12, minFree: 2)
        // the map changes but there are too few players: nothing yet
        var state = snapshot(map: "cs_office", seen: [r], fired: [])
        let few = MapRuleEvaluator.evaluate(rules: [r], serverID: server, watched: true, previous: state, observation: observation("de_dust2", 5, 20))
        XCTAssertEqual(few?.matches, [])
        XCTAssertEqual(few?.fired, [])
        // later, in the same session, the players come: fires once
        state = snapshot(map: "de_dust2", seen: [r], fired: [])
        let enough = MapRuleEvaluator.evaluate(rules: [r], serverID: server, watched: true, previous: state, observation: observation("de_dust2", 13, 20))
        XCTAssertEqual(enough?.matches.count, 1)
        // players enough but the server is full: free slots decide
        let full = MapRuleEvaluator.evaluate(rules: [r], serverID: server, watched: true, previous: state, observation: observation("de_dust2", 19, 20))
        XCTAssertEqual(full?.matches, [])                                                      // 1 free < 2
        let exactly = MapRuleEvaluator.evaluate(rules: [r], serverID: server, watched: true, previous: state, observation: observation("de_dust2", 18, 20))
        XCTAssertEqual(exactly?.matches.count, 1)                                              // 12 ≤ 18 and 2 free
        // a count that cannot be checked holds the rule back
        let blind = MapRuleEvaluator.evaluate(rules: [r], serverID: server, watched: true, previous: state, observation: observation("de_dust2", nil, nil))
        XCTAssertEqual(blind?.matches, [])
        // only free slots
        let slots = rule(["de_dust2"], minFree: 4)
        let one = MapRuleEvaluator.evaluate(rules: [slots], serverID: server, watched: true, previous: snapshot(map: "cs_office", seen: [slots]),
                                            observation: observation("de_dust2", 17, 20))
        XCTAssertEqual(one?.matches, [])
        XCTAssertEqual(MapRuleEvaluator.evaluate(rules: [slots], serverID: server, watched: true, previous: snapshot(map: "cs_office", seen: [slots]),
                                                 observation: observation("de_dust2", 16, 20))?.matches.count, 1)
    }

    func testARuleCreatedInsideASessionIsABaselineNotAMatch() {
        let r = rule()
        // the server is already on de_dust2; the rule is new (not in `seen`): silent
        let created = MapRuleEvaluator.evaluate(rules: [r], serverID: server, watched: true, previous: snapshot(map: "de_dust2", seen: []),
                                                observation: observation("de_dust2"))
        XCTAssertEqual(created?.matches, [])
        XCTAssertEqual(created?.fired, [r.id])
        // a new rule whose conditions are not met yet fires when they are, later in the session
        let late = rule(["de_dust2"], minPlayers: 16)
        let first = MapRuleEvaluator.evaluate(rules: [late], serverID: server, watched: true, previous: snapshot(map: "de_dust2"),
                                              observation: observation("de_dust2", 5, 20))
        XCTAssertEqual(first?.matches, [])
        XCTAssertEqual(first?.seen, [late.id])
        XCTAssertEqual(first?.fired, [])
        let second = MapRuleEvaluator.evaluate(rules: [late], serverID: server, watched: true,
                                               previous: snapshot(map: "de_dust2", seen: [late], fired: []), observation: observation("de_dust2", 17, 20))
        XCTAssertEqual(second?.matches.count, 1)
        // a rule that was turned off and on again is a baseline again
        let off = MapRuleEvaluator.evaluate(rules: [rule(enabled: false)], serverID: server, watched: true,
                                            previous: snapshot(map: "de_dust2", seen: [r], fired: [r]), observation: observation("de_dust2"))
        XCTAssertEqual(off?.seen, [])
    }

    func testScopeEnabledAndWatchedDecideWhoRuns() {
        let mine = rule(["de_dust2"]), others = rule(["de_dust2"], scope: .server(UUID())), everyone = rule(["de_dust2"], scope: .allWatched)
        let off = rule(["de_dust2"], enabled: false)
        let outcome = MapRuleEvaluator.evaluate(rules: [mine, others, everyone, off], serverID: server, watched: true,
                                                previous: snapshot(map: "cs_office", seen: [mine, everyone]), observation: observation("de_dust2"))
        XCTAssertEqual(Set(outcome?.matches.map(\.rule.id) ?? []), [mine.id, everyone.id])
        // an unwatched server: nothing runs, nothing is remembered (criterion 2)
        XCTAssertNil(MapRuleEvaluator.evaluate(rules: [mine, everyone], serverID: server, watched: false,
                                               previous: snapshot(map: "cs_office"), observation: observation("de_dust2")))
        // no map in the answer: nothing to judge
        XCTAssertNil(MapRuleEvaluator.evaluate(rules: [mine], serverID: server, watched: true, previous: snapshot(map: "cs_office"), observation: nil))
    }

    func testAlreadyOnLineForTheEditor() {
        let r = rule(["de_*"])
        let info = ServerInfo(map: "de_dust2", players: 12, maxPlayers: 20)
        let now = MapRuleEvaluator.alreadyOn(r, info: info)
        XCTAssertEqual(now, MapRuleObservation(map: "de_dust2", players: 12, maxPlayers: 20))
        L10n.$bundle.withValue(L10n.languageBundle("tr")) { XCTAssertEqual(MapRuleText.alreadyOnLine(now!), "Şu anda zaten de_dust2'de (12/20).") }
        XCTAssertNil(MapRuleEvaluator.alreadyOn(rule(["cs_*"]), info: info))
        XCTAssertNil(MapRuleEvaluator.alreadyOn(r, info: nil))
        XCTAssertNil(MapRuleEvaluator.alreadyOn(rule(["de_*"], minPlayers: 14), info: info))
    }

    // MARK: notification (§90.4)

    func testNotificationTextActionsAndPolicy() {
        let match = MapRuleMatch(rule: rule(), map: "de_dust2", players: 14, maxPlayers: 20)
        L10n.$bundle.withValue(L10n.languageBundle("en")) {
            let content = MapRuleText.notification(for: match, serverID: server, label: "Night", checkedAt: t0)
            XCTAssertEqual(content.body, "Night → de_dust2 (14/20)")
            XCTAssertEqual(content.category, .mapRule)
            XCTAssertEqual(content.serverID, server)
            XCTAssertFalse(content.serverFull)
            XCTAssertEqual(NotificationActions.categoryIdentifier(content), NotificationActions.mapRuleCategory)
            XCTAssertEqual(NotificationActions.userInfo(content)[NotificationActions.mapRuleKey], "1")
            let fullMatch = MapRuleMatch(rule: rule(), map: "de_dust2", players: 20, maxPlayers: 20)
            let fullContent = MapRuleText.notification(for: fullMatch, serverID: server, label: "Night", checkedAt: t0)
            XCTAssertTrue(fullContent.serverFull)
            XCTAssertEqual(NotificationActions.categoryIdentifier(fullContent), NotificationActions.mapRuleFullCategory)
        }
        let info: [AnyHashable: Any] = [NotificationActions.serverKey: server.uuidString, NotificationActions.mapRuleKey: "1"]
        XCTAssertEqual(NotificationActions.route(actionIdentifier: NotificationActions.mapRuleJoinAction, userInfo: info), .mapRule(.join, serverID: server))
        XCTAssertEqual(NotificationActions.route(actionIdentifier: NotificationActions.mapRuleWaitAction, userInfo: info), .mapRule(.notifyWhenFree, serverID: server))
        XCTAssertEqual(NotificationActions.route(actionIdentifier: "com.apple.UNNotificationDefaultActionIdentifier", userInfo: info), .openServer(server))
        // quiet hours and the server's mode (§56) apply; the "map changes" switch does not (a rule is a wish)
        var policy = NotificationPolicy()
        policy.mapChanges = false
        XCTAssertTrue(policy.allows(.mapRule, at: t0))
        XCTAssertFalse(policy.applying(ServerNotificationSettings(mode: .off)).allows(.mapRule, at: t0))
        XCTAssertFalse(policy.applying(ServerNotificationSettings(mode: .bansOnly)).allows(.mapRule, at: t0))
        XCTAssertTrue(policy.applying(ServerNotificationSettings(mode: .all)).allows(.mapRule, at: t0))
        let hour = Calendar.current.component(.hour, from: t0)
        policy.quiet = QuietHours(enabled: true, start: QuietHours.text(minutes: ((hour + 23) % 24) * 60), end: QuietHours.text(minutes: ((hour + 1) % 24) * 60))
        XCTAssertFalse(policy.allows(.mapRule, at: t0))
        XCTAssertTrue(policy.applying(ServerNotificationSettings(quietHoursOverride: .off)).allows(.mapRule, at: t0))
    }

    // MARK: the model's watch loop (criterion 1 and 2, end to end)

    private func transport(_ state: RuleServerState, clock: TestClock) -> FakeUDPTransport {
        FakeUDPTransport(clock: clock) { endpoint, packet in
            let now = state.read()
            if now.offline { return [] }
            let info = FakeReply(bytes: A2SFixture.xash(map: now.map, players: now.players, max: 20))
            let challenge = FakeReply(bytes: FakeServer.oob(0x41, FakeServer.challengeBytes))
            return FakeServer.scripted(info: info, challenge: challenge)(endpoint, packet)
        }
    }

    /// `nil` on success, the error otherwise (`Result<Void, _>` is not Equatable).
    private func err(_ result: Result<Void, MapRuleError>) -> MapRuleError? {
        if case .failure(let error) = result { return error }
        return nil
    }

    private func mapRuleEntries(_ env: TestAppEnvironment) -> [HistoryEntry] { env.historyStore.load().filter { $0.kind == .mapRuleMatched } }

    func testAWatchedServerNotifiesOnceAndAnUnwatchedOneStaysSilent() async throws {
        let env = try TestAppEnvironment()
        let state = RuleServerState()
        let notifier = FakeNotifier(status: .authorized)
        let model = env.makeModel(udp: transport(state, clock: env.clock), notifier: notifier)
        model.gameTrackerEnabled = false
        model.addServer(ServerDraft(label: "Watched", host: "192.0.2.10"))
        model.addServer(ServerDraft(label: "Other", host: "192.0.2.20"))
        let watched = model.servers[0].id, other = model.servers[1].id
        model.setWatch(true, for: watched)
        XCTAssertNil(err(model.addMapRule(rule(["cs_*"], scope: .server(watched)))))
        XCTAssertNil(err(model.addMapRule(rule(["cs_*"], scope: .server(other)))))            // not watched
        XCTAssertNil(err(model.addMapRule(rule(["cs_*"], scope: .allWatched))))

        await model.refresh().value                                                                        // baseline: nothing
        await model.waitForHistory()
        XCTAssertEqual(notifier.posts.count, 0)
        state.set(map: "cs_office", players: 14)
        env.clock.advance(60)
        await model.refresh().value
        await model.waitForHistory()
        let posts = notifier.posts.filter { $0.mapRuleMatch }
        XCTAssertEqual(posts.count, 2, "the server's rule and the all-watched rule; the unwatched server's rule does not run")
        XCTAssertTrue(posts.allSatisfy { $0.serverID == watched })
        XCTAssertTrue(posts.allSatisfy { $0.body.contains("Watched → cs_office (14/20)") })
        XCTAssertEqual(mapRuleEntries(env).count, 2)
        XCTAssertTrue(mapRuleEntries(env).allSatisfy { $0.serverID == watched && $0.new == "cs_office" })
        // more checks in the same map session: no second notification
        for players: UInt8 in [15, 10, 3] {
            state.set(map: "cs_office", players: players)
            env.clock.advance(60)
            await model.refresh().value
        }
        await model.waitForHistory()
        XCTAssertEqual(notifier.posts.filter { $0.mapRuleMatch }.count, 2)
        // a new map session fires again, an other map does not
        state.set(map: "de_dust2")
        env.clock.advance(60)
        await model.refresh().value
        state.set(map: "cs_italy", players: 11)
        env.clock.advance(60)
        await model.refresh().value
        await model.waitForHistory()
        XCTAssertEqual(notifier.posts.filter { $0.mapRuleMatch }.count, 4)
        XCTAssertFalse(mapRuleEntries(env).contains { $0.serverID == other })                              // nothing ever for the unwatched one
    }

    func testTheUnwatchedServerIsOfferedWatchingAndTurningItOnStartsTheRule() async throws {
        let env = try TestAppEnvironment()
        let state = RuleServerState()
        let notifier = FakeNotifier(status: .authorized)
        let model = env.makeModel(udp: transport(state, clock: env.clock), notifier: notifier)
        model.gameTrackerEnabled = false
        model.addServer(ServerDraft(label: "Server", host: "192.0.2.10"))
        let id = model.servers[0].id
        let r = rule(["cs_*"], scope: .server(id))
        model.addMapRule(r)
        XCTAssertTrue(model.mapRuleIsInactive(r))                                                          // the UI says "not watched"
        XCTAssertFalse(model.isWatched(id))
        await model.refresh().value
        state.set(map: "cs_office")
        env.clock.advance(60)
        await model.refresh().value
        await model.waitForHistory()
        XCTAssertEqual(notifier.posts.count, 0)                                                            // silent
        model.setWatch(true, for: id)                                                                      // the offer accepted
        XCTAssertFalse(model.mapRuleIsInactive(r))
        env.clock.advance(60)
        await model.refresh().value                                                                        // already on cs_office: baseline
        XCTAssertEqual(notifier.posts.count, 0)
        state.set(map: "de_dust2")
        env.clock.advance(60)
        await model.refresh().value
        state.set(map: "cs_italy")
        env.clock.advance(60)
        await model.refresh().value
        await model.waitForHistory()
        XCTAssertEqual(notifier.posts.filter { $0.mapRuleMatch }.count, 1)
    }

    func testTheModelKeepsFiftyRulesAndRejectsBadOnes() throws {
        let env = try TestAppEnvironment()
        let model = env.makeModel()
        for index in 0..<50 { XCTAssertNil(err(model.addMapRule(rule(["m\(index)"], scope: .allWatched)))) }
        XCTAssertEqual(err(model.addMapRule(rule(["one-too-many"], scope: .allWatched))), .tooManyRules)
        XCTAssertEqual(model.mapRules.count, 50)
        model.removeMapRule(id: model.mapRules[0].id)
        XCTAssertEqual(err(model.addMapRule(rule(["bad name"], scope: .allWatched))), .invalid(.invalidPattern("bad name")))
        XCTAssertEqual(err(model.addMapRule(rule([], scope: .allWatched))), .invalid(.noMaps))
        XCTAssertNil(err(model.addMapRule(rule(["fine"], scope: .allWatched))))
        XCTAssertEqual(MapRuleStore(fileURL: AppPaths(home: env.home).mapRulesFile).load().count, 50)
        var edited = model.mapRules[0]
        edited.minPlayers = 99
        XCTAssertEqual(err(model.updateMapRule(edited)), .invalid(.numbers))
        edited.minPlayers = 10
        XCTAssertNil(err(model.updateMapRule(edited)))
        XCTAssertEqual(model.mapRules[0].minPlayers, 10)
        XCTAssertEqual(err(model.updateMapRule(rule(["x"]))), .notFound)
    }

    func testTheFileIsTheSourceOfTruthAndDeletingAServerDropsItsRules() throws {
        let env = try TestAppEnvironment()
        let model = env.makeModel()
        model.addServer(ServerDraft(label: "A", host: "192.0.2.10"))
        let id = model.servers[0].id
        model.addMapRule(rule(["x"], scope: .server(id)))
        model.addMapRule(rule(["y"], scope: .allWatched))
        // an edit from outside (the CLI) is picked up
        try MapRuleStore(fileURL: AppPaths(home: env.home).mapRulesFile).save([rule(["z"], scope: .allWatched)])
        model.reloadMapRules()
        XCTAssertEqual(model.mapRules.map(\.maps), [["z"]])
        model.addMapRule(rule(["x"], scope: .server(id)))
        model.deleteServer(id: id)
        XCTAssertEqual(model.mapRules.map(\.maps), [["z"]])
    }

    func testSuggestionsComeFromTheMetricsMapNames() async throws {
        let env = try TestAppEnvironment()
        let model = env.makeModel()
        model.addServer(ServerDraft(label: "A", host: "192.0.2.10"))
        let id = model.servers[0].id
        try MetricsStore(fileURL: AppPaths(home: env.home).metricsFile).append([
            MetricSample(ts: t0, serverID: id, host: "x", online: true, ping: 1, players: 1, maxPlayers: 2, map: "de_dust2"),
            MetricSample(ts: t0.addingTimeInterval(60), serverID: id, host: "x", online: true, ping: 1, players: 1, maxPlayers: 2, map: "cs_office"),
            MetricSample(ts: t0.addingTimeInterval(120), serverID: id, host: "x", online: true, ping: 1, players: 1, maxPlayers: 2, map: "DE_DUST2"),
            MetricSample(ts: t0.addingTimeInterval(180), serverID: UUID(), host: "y", online: true, ping: 1, players: 1, maxPlayers: 2, map: "other"),
        ])
        let names = await model.mapSuggestions(for: .server(id))
        XCTAssertEqual(names, ["DE_DUST2", "cs_office"])                                                   // newest first, no repeats, only this server
    }

    // MARK: sync (§90.6, criterion 3)

    private func local(_ rules: [MapRule]) -> SyncLocalData { SyncLocalData.make(profiles: [], servers: [], settings: nil, mapRules: rules) }

    func testTheNewestChangeOfARuleWinsAcrossDevices() {
        let shared = rule(["de_dust2"], scope: .allWatched)
        var edited = shared
        edited.maps = ["de_inferno"]
        let early = t0, late = t0.addingTimeInterval(100)
        // device A (older edit), device B (newer edit)
        var a = SyncFile(deviceID: "a", updatedAt: early)
        a.mapRules = [SyncRecord(id: shared.id, updatedAt: early, deletedAt: nil, value: shared)]
        var b = SyncFile(deviceID: "b", updatedAt: late)
        b.mapRules = [SyncRecord(id: shared.id, updatedAt: late, deletedAt: nil, value: edited)]
        let merged = FolderSyncMerge.merge(local: a, remote: b)
        XCTAssertEqual(merged.file.mapRules.first?.value?.maps, ["de_inferno"])                           // B is newer
        XCTAssertEqual(FolderSyncMerge.merge(local: b, remote: a).file.mapRules.first?.value?.maps, ["de_inferno"])
        XCTAssertEqual(merged.conflicts, 0)
        // a rule on one side only is kept, a deletion (newer) removes it everywhere
        var c = SyncFile(deviceID: "c", updatedAt: late)
        c.mapRules = [SyncRecord(id: shared.id, updatedAt: late, deletedAt: late, value: nil)]
        XCTAssertEqual(FolderSyncMerge.merge(local: a, remote: c).file.live.mapRules, [:])
        let only = rule(["x"])
        var d = SyncFile(deviceID: "d", updatedAt: late)
        d.mapRules = [SyncRecord(id: only.id, updatedAt: late, deletedAt: nil, value: only)]
        XCTAssertEqual(Set(FolderSyncMerge.merge(local: a, remote: d).file.live.mapRules.keys), [shared.id, only.id])
    }

    func testEngineSyncsRulesThroughTheFolderAndStampsChanges() throws {
        let temp = try TempDirectory()
        let folder = temp.url.appendingPathComponent("sync", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let engine = FolderSyncEngine()
        let r = rule(["de_*"], scope: .allWatched, minPlayers: 4)
        // Mac A pushes a rule
        let first = try engine.run(folder: folder, local: local([r]), ledger: nil, deviceID: "A", now: t0, allowDeletions: true).get()
        XCTAssertTrue(first.wroteRemote)
        XCTAssertEqual(first.merged.live.mapRules[r.id], r)
        // Mac B (no rules) receives it
        let second = try engine.run(folder: folder, local: local([]), ledger: nil, deviceID: "B", now: t0.addingTimeInterval(10), allowDeletions: false).get()
        XCTAssertEqual(second.merged.live.mapRules[r.id], r)
        // Mac B edits it later, Mac A takes the newer edit
        var edited = r
        edited.maps = ["cs_*"]
        let ledgerB = FolderSyncMerge.ledger(merged: second.merged, applied: local([r]))
        let third = try engine.run(folder: folder, local: local([edited]), ledger: ledgerB, deviceID: "B", now: t0.addingTimeInterval(20), allowDeletions: true).get()
        XCTAssertEqual(third.merged.live.mapRules[r.id]?.maps, ["cs_*"])
        let ledgerA = FolderSyncMerge.ledger(merged: first.merged, applied: local([r]))
        let fourth = try engine.run(folder: folder, local: local([r]), ledger: ledgerA, deviceID: "A", now: t0.addingTimeInterval(30), allowDeletions: true).get()
        XCTAssertEqual(fourth.merged.live.mapRules[r.id]?.maps, ["cs_*"])                                   // A did not change it: B's newer edit wins
    }

    func testApplyingMergedRulesKeepsLocalEditsAndTheLimit() {
        let keep = rule(["a"], scope: .allWatched), changed = rule(["b"], scope: .allWatched), gone = rule(["c"], scope: .allWatched)
        let base = local([keep, changed, gone])
        var newer = changed
        newer.maps = ["b2"]
        let incoming = rule(["d"], scope: .allWatched)
        let merged = local([keep, newer, incoming])                                                        // `gone` deleted elsewhere, `incoming` new
        let applied = FolderSyncApply.mapRules(current: [keep, changed, gone], base: base, merged: merged)
        XCTAssertEqual(Set(applied?.map(\.maps) ?? []), [["a"], ["b2"], ["d"]])
        // a rule edited here since the last sync stays
        var edited = changed
        edited.maps = ["mine"]
        let stay = FolderSyncApply.mapRules(current: [keep, edited, gone], base: base, merged: merged)
        XCTAssertTrue(stay?.contains { $0.maps == ["mine"] } ?? false)
        XCTAssertNil(FolderSyncApply.mapRules(current: [keep, changed, gone], base: base, merged: base))   // nothing to do
        // at most 50 rules after applying, and invalid rules are left out
        let crowd = (0..<49).map { rule(["m\($0)"], scope: .allWatched) }
        let more = local(crowd + [rule(["x1"], scope: .allWatched), rule(["x2"], scope: .allWatched), rule(["bad name"], scope: .allWatched)])
        XCTAssertEqual(FolderSyncApply.mapRules(current: crowd, base: local(crowd), merged: more)?.count, 50)
        XCTAssertEqual(more.mapRules.count, 51)                                                            // `make` already drops the invalid one
    }

    func testSyncFilesWithoutRulesStayCompatible() throws {
        let file = SyncFile(deviceID: "a", updatedAt: t0)
        let data = try SyncCoding.encode(file)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("mapRules"))                        // an old reader sees the old shape
        guard case .file(let back) = SyncCoding.decode(data) else { return XCTFail() }
        XCTAssertEqual(back.mapRules, [])
        var withRule = file
        let r = rule(["x"])
        withRule.mapRules = [SyncRecord(id: r.id, updatedAt: t0, deletedAt: nil, value: r)]
        guard case .file(let round) = SyncCoding.decode(try SyncCoding.encode(withRule)) else { return XCTFail() }
        XCTAssertEqual(round.mapRules.first?.value, r)
        XCTAssertFalse(file.sameRecords(as: withRule))
    }

    func testTheModelSyncsRulesThroughAFolder() async throws {
        let env = try TestAppEnvironment()
        let folder = env.temp.url.appendingPathComponent("shared", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // another Mac left a rule in the folder
        let remote = rule(["de_inferno"], scope: .allWatched)
        var file = SyncFile(deviceID: "other", updatedAt: t0)
        file.mapRules = [SyncRecord(id: remote.id, updatedAt: t0, deletedAt: nil, value: remote)]
        try SyncCoding.encode(file).write(to: FolderSyncEngine.fileURL(in: folder))
        let model = env.makeModel()
        model.addServer(ServerDraft(label: "A", host: "192.0.2.10"))
        model.save()
        let mine = rule(["cs_*"], scope: .allWatched)
        model.addMapRule(mine)
        model.setSyncFolder(folder)
        await model.syncNow().value
        XCTAssertNil(model.syncError.map { "\($0)" })
        XCTAssertEqual(Set(model.mapRules.map(\.id)), [mine.id, remote.id])                                  // the remote rule arrived, mine stayed
        XCTAssertEqual(Set(MapRuleStore(fileURL: AppPaths(home: env.home).mapRulesFile).load().map(\.id)), [mine.id, remote.id])
        let pushed = SyncCoding.decode(try Data(contentsOf: FolderSyncEngine.fileURL(in: folder)))
        guard case .file(let written) = pushed else { return XCTFail() }
        XCTAssertEqual(Set(written.live.mapRules.keys), [mine.id, remote.id])                               // and mine went out
    }

    // MARK: CLI (§90.6)

    private func cli(_ temp: TempDirectory, snapshot: Snapshot? = nil) throws -> CLIContext {
        let paths = AppPaths(home: temp.url)
        if let snapshot { try SnapshotStore(fileURL: paths.snapshotFile).save(snapshot) }
        let clock = TestClock()
        var context = CLIContext(version: "2.32.0", build: "64", paths: paths, environment: [:], fileSystem: LocalFileSystem(),
                                 resolver: FakeAddressResolver(), udpTransport: FakeServer.healthy(clock: clock), now: { clock.now })
        context.defaultsSuite = "MapRuleTests-unused"
        return context
    }

    func testCLIParsing() {
        XCTAssertEqual(CLIParser.parse(["maprules", "list", "--json"]), .success(.mapRules(.list, json: true)))
        XCTAssertEqual(CLIParser.parse(["maprules", "remove", "abcd1234"]), .success(.mapRules(.remove(id: "abcd1234"), json: false)))
        XCTAssertEqual(CLIParser.parse(["maprules", "add", "--server", "192.0.2.10:27016", "--maps", "de_*,cs_office", "--min-players", "4", "--min-free-slots", "2"]),
                       .success(.mapRules(.add(server: CLIHostPortValue(host: "192.0.2.10", port: 27016), maps: ["de_*", "cs_office"],
                                               minPlayers: 4, minFreeSlots: 2), json: false)))
        XCTAssertEqual(CLIParser.parse(["maprules", "add", "--all-watched", "--maps", "de_dust2"]),
                       .success(.mapRules(.add(server: nil, maps: ["de_dust2"], minPlayers: nil, minFreeSlots: nil), json: false)))
        for bad in [["maprules"], ["maprules", "frob"], ["maprules", "list", "extra"], ["maprules", "remove"],
                    ["maprules", "add", "--maps", "a"], ["maprules", "add", "--all-watched"],
                    ["maprules", "add", "--all-watched", "--server", "192.0.2.10", "--maps", "a"],
                    ["maprules", "add", "--all-watched", "--maps", "bad name"], ["maprules", "add", "--all-watched", "--maps", "a", "--min-players", "65"],
                    ["maprules", "add", "--all-watched", "--maps", "a", "--min-free-slots", "5"], ["maprules", "list", "--maps", "a"],
                    ["status", "--all-watched"]] {
            guard case .failure = CLIParser.parse(bad) else { return XCTFail("\(bad) must be refused") }
        }
    }

    func testCLIListAddRemove() async throws {
        let temp = try TempDirectory()
        let id = UUID()
        let snapshot = Snapshot(savedAt: t0, gamedir: "valve", dataRoot: AppPaths(home: temp.url).defaultDataRoot.path, displayName: "N", model: "gordon",
                                rawID: "0", identitySource: "x", network: NetworkInfo(publicIP: "203.0.113.7", lanIPs: [], checkedAt: t0),
                                servers: [ServerEntry(id: id, label: "A", host: "192.0.2.10", watch: false)])
        let context = try cli(temp, snapshot: snapshot)
        let empty = await CLIRunner.run(arguments: ["maprules", "list"], context: context)
        XCTAssertEqual(empty.exitCode, 0)
        XCTAssertTrue(empty.stdout.contains("No map rules"))
        let added = await CLIRunner.run(arguments: ["maprules", "add", "--server", "192.0.2.10", "--maps", "de_*", "--min-players", "6", "--json"], context: context)
        XCTAssertEqual(added.exitCode, 0, added.stderr)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(added.stdout.utf8)) as? [String: Any])
        XCTAssertEqual(object["warning"] as? String, "notWatched")                                         // the CLI says rules need watching
        XCTAssertEqual(object["minPlayers"] as? Int, 6)
        let ruleID = try XCTUnwrap(object["id"] as? String)
        let all = await CLIRunner.run(arguments: ["maprules", "add", "--all-watched", "--maps", "cs_office"], context: context)
        XCTAssertEqual(all.exitCode, 0)
        XCTAssertFalse(all.stdout.contains("not watched"))
        XCTAssertEqual(MapRuleStore(fileURL: AppPaths(home: temp.url).mapRulesFile).load().count, 2)
        let list = await CLIRunner.run(arguments: ["maprules", "list", "--json"], context: context)
        let listed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(list.stdout.utf8)) as? [String: Any])
        XCTAssertEqual((listed["rules"] as? [Any])?.count, 2)
        let unknown = await CLIRunner.run(arguments: ["maprules", "add", "--server", "198.51.100.9", "--maps", "a"], context: context)
        XCTAssertEqual(unknown.exitCode, 2)
        let removed = await CLIRunner.run(arguments: ["maprules", "remove", String(ruleID.prefix(8))], context: context)
        XCTAssertEqual(removed.exitCode, 0, removed.stderr)
        XCTAssertEqual(MapRuleStore(fileURL: AppPaths(home: temp.url).mapRulesFile).load().count, 1)
        let missing = await CLIRunner.run(arguments: ["maprules", "remove", "ffffffff"], context: context)
        XCTAssertEqual(missing.exitCode, 2)
    }
}
