import XCTest
@testable import PlayerIdentity

/// Fake GameTracker lookup: records every request, answers from a script. No real network anywhere.
final class FakeGameTracker: GameTrackerFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var requestsValue: [String] = []
    var page: GameTrackerPage?

    init(page: GameTrackerPage? = nil) { self.page = page }

    var requests: [String] { lock.withLock { requestsValue } }

    func fetch(host: String, port: Int) async -> GameTrackerPage? {
        lock.withLock { requestsValue.append("\(host):\(port)") }
        return page
    }
}

/// HTTP client answering with a fixed page (or an error); counts concurrent calls.
final class FakeGameTrackerHTTP: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var urlsValue: [URL] = []
    private var active = 0
    private(set) var maxActive = 0
    var body = Data()
    var status = 200
    var error: Error?
    var delay: UInt64 = 0

    var urls: [URL] { lock.withLock { urlsValue } }

    func get(_ url: URL, timeout: TimeInterval) async throws -> (data: Data, statusCode: Int) {
        lock.withLock {
            urlsValue.append(url)
            active += 1
            maxActive = max(maxActive, active)
        }
        defer { lock.withLock { active -= 1 } }
        if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
        if let error { throw error }
        return (body, status)
    }
}

/// §80 (country) and §81 (GameTracker facts): parsing, requests, cache, switch, CLI, list/detail pieces.
final class GameTrackerTests: XCTestCase {
    private let now: Date = Date(timeIntervalSince1970: 1_800_000_000)
    private let pageURL = URL(string: "https://www.gametracker.com/server_info/192.0.2.10:27015/")!

    /// A server page in the structure of the real one (labels, spans, links); names and addresses are neutral.
    private func html(flag: String? = "tr", rank: String? = "12th (<span>97th Percentile</span>)",
                      scanned: String? = "1 minute 45 seconds", players: String? = "9</span> / <span id=\"HTML_max_players\">32",
                      manager: String? = "example_manager", clan: Bool = false, map: String? = "hl/combat2") -> String {
        var page = "<html><head><title>Example Server [hl] Half Life 1</title></head><body>"
        if let flag { page += "<img style=\"vertical-align:middle;\" src=\"/images/flags/\(flag).gif\" alt=\"\" title=\"X\"/>" }
        if let scanned {
            page += "<div class=\"item_float_right item_text_12 \" id=\"last_scanned\">\n\t\t\t\tLast scanned \(scanned) ago\n\t\t\t</div>"
        }
        if let manager {
            page += """
            <span class="item_color_title">
                Server Manager:
            </span>
            <a href="/example_manager/">
                \(manager)
            </a> (<a href="/server_info/192.0.2.10:27015/manage/">claim server</a>)
            """
        }
        if clan {
            page += """
            <span class="item_color_title">Clan:</span>
            <a href="/clan/Example/">
                Example &amp; Friends
            </a>
            &nbsp;
            <span class="item_color_title">Tag:</span>
            <br/>
            <span class="item_color_title">URL:</span>
            <a href="/clan/Example/" target="_blank">
                https://www.gametracker.com/clan/Example/
            </a>
            """
        } else {
            page += "No clan info is available. Are you the game server owner?<br/>"
        }
        if let rank {
            page += "<span class=\"item_color_title\">Game Server Rank:</span>\n\t\t\t\(rank)\n<br/>"
        }
        if let map {
            page += "<img src=\"//image.gametracker.com/images/maps/160x120/\(map).jpg\" alt=\"\" class=\"item_160x120\"/>"
        }
        if let players {
            page += "<span class=\"item_color_title\">Current Players:</span>\n<span id=\"HTML_num_players\">\(players)</span>\n<br/>"
            page += "<div class=\"item_display_none\"><span class=\"item_color_title\">Current Bots:</span>\n<span id=\"HTML_num_bots\">0</span></div>"
            page += "<span class=\"item_color_title\">Average (past month):</span>\n<span id=\"HTML_avg_players\">7</span>"
        }
        return page + "</body></html>"
    }

    private func page(_ country: String? = "tr", rank: Int? = 12) -> GameTrackerPage {
        GameTrackerPage(country: country, info: GameTrackerInfo(pageURL: pageURL, rank: rank, percentile: 97, players: 9,
                                                                maxPlayers: 32, serverManager: "example_manager"))
    }

    // MARK: Parser (§80.8.1, §81.7.1, §81.7.2)

    func testCountryCodesAreExtracted() {
        for code in ["tr", "de", "us"] {
            XCTAssertEqual(GameTrackerParser.country(html: html(flag: code)), code)
            XCTAssertEqual(GameTrackerParser.parse(html: html(flag: code), pageURL: pageURL, now: now)?.country, code)
        }
        XCTAssertEqual(GameTrackerParser.country(html: html(flag: "TR")), "tr")      // lower case
        XCTAssertNil(GameTrackerParser.country(html: html(flag: nil)))
    }

    func testAllFactsAreParsed() throws {
        let result = try XCTUnwrap(GameTrackerParser.parse(html: html(clan: true), pageURL: pageURL, now: now))
        let info = try XCTUnwrap(result.info)
        XCTAssertEqual(result.country, "tr")
        XCTAssertEqual(info.rank, 12)
        XCTAssertEqual(info.percentile, 97)
        XCTAssertEqual(info.rankBadge, "#12")
        XCTAssertEqual(info.rankText, "#12 · %97")
        XCTAssertEqual(info.lastScannedText, "1 minute 45 seconds ago")
        XCTAssertEqual(info.lastScannedAt, now.addingTimeInterval(-105))
        XCTAssertEqual(info.players, 9)
        XCTAssertEqual(info.maxPlayers, 32)
        XCTAssertEqual(info.playersText, "9/32")
        XCTAssertEqual(info.bots, 0)
        XCTAssertEqual(info.monthlyAverage, 7)
        XCTAssertEqual(info.serverManager, "example_manager")          // the "claim server" link is ignored
        XCTAssertEqual(info.clanName, "Example & Friends")
        XCTAssertEqual(info.clanURL, URL(string: "https://www.gametracker.com/clan/Example/"))
        XCTAssertEqual(info.mapImageURL, URL(string: "https://image.gametracker.com/images/maps/160x120/hl/combat2.jpg"))
        XCTAssertEqual(info.pageURL, pageURL)
    }

    func testMissingFieldsAreNilAndNeverCrash() throws {
        let bare = try XCTUnwrap(GameTrackerParser.parse(html: html(flag: "de", rank: nil, scanned: nil, players: nil,
                                                                    manager: nil, map: nil), pageURL: pageURL, now: now))
        XCTAssertEqual(bare.country, "de")
        XCTAssertNil(bare.info)                                         // nothing but the flag
        let noClan = try XCTUnwrap(GameTrackerParser.parse(html: html(), pageURL: pageURL, now: now)?.info)
        XCTAssertNil(noClan.clanName)
        XCTAssertNil(noClan.clanURL)
        let noRank = try XCTUnwrap(GameTrackerParser.parse(html: html(rank: "N/A"), pageURL: pageURL, now: now)?.info)
        XCTAssertNil(noRank.rank)
        XCTAssertNil(noRank.rankBadge)
        XCTAssertNil(GameTrackerParser.parse(html: "<html>nothing here</html>", pageURL: pageURL, now: now))
        // Truncated and hostile input never traps.
        let full = html(clan: true)
        for length in stride(from: 0, to: full.count, by: 37) {
            _ = GameTrackerParser.parse(html: String(full.prefix(length)), pageURL: pageURL, now: now)
        }
        _ = GameTrackerParser.parse(html: "Clan: URL: Last scanned ago Current Players: / Server Manager:", pageURL: pageURL, now: now)
        _ = GameTrackerParser.parse(html: "", pageURL: pageURL, now: now)
    }

    func testNomapAndGeneratedMapImage() throws {
        let nomap = try XCTUnwrap(GameTrackerParser.parse(html: html(map: "nomap"), pageURL: pageURL, now: now)?.info)
        XCTAssertNil(nomap.mapImageURL)                                // placeholder
        XCTAssertEqual(GameTrackerInfo.mapImageURL(map: "combat2"),
                       URL(string: "https://image.gametracker.com/images/maps/160x120/combat2.jpg"))
        XCTAssertEqual(GameTrackerInfo.mapImageURL(map: "Combat2", game: "hl"),
                       URL(string: "https://image.gametracker.com/images/maps/160x120/hl/combat2.jpg"))
        XCTAssertNil(GameTrackerInfo.mapImageURL(map: "nomap"))
        XCTAssertNil(GameTrackerInfo.mapImageURL(map: nil))
        XCTAssertNil(GameTrackerInfo.mapImageURL(map: "../evil"))
    }

    func testAgeParsing() {
        XCTAssertEqual(GameTrackerParser.ageSeconds("25 seconds ago"), 25)
        XCTAssertEqual(GameTrackerParser.ageSeconds("2 minutes 9 seconds ago"), 129)
        XCTAssertEqual(GameTrackerParser.ageSeconds("1 hour 2 minutes ago"), 3720)
        XCTAssertNil(GameTrackerParser.ageSeconds("a while ago"))
    }

    // MARK: Request (§80.3)

    func testRequestUrlHostAndPort() {
        XCTAssertEqual(GameTrackerFetcher.url(host: "192.0.2.10", port: 27015)?.absoluteString,
                       "https://www.gametracker.com/server_info/192.0.2.10:27015/")
        // IPv6 in square brackets (a URL path keeps them percent-encoded on the wire).
        XCTAssertEqual(GameTrackerFetcher.url(host: "2001:db8::1", port: 27016)?.absoluteString.removingPercentEncoding,
                       "https://www.gametracker.com/server_info/[2001:db8::1]:27016/")
        XCTAssertEqual(GameTrackerFetcher.url(host: "ex ample.invalid", port: 27015)?.absoluteString,
                       "https://www.gametracker.com/server_info/ex%20ample.invalid:27015/")
        XCTAssertNil(GameTrackerFetcher.url(host: "", port: 27015))
        XCTAssertNil(GameTrackerFetcher.url(host: "192.0.2.10", port: 0))
    }

    func testFetcherReadsThePageAndNetworkErrorsAreNil() async {
        let http = FakeGameTrackerHTTP()
        http.body = Data(html(clan: true).utf8)
        let stamp = now
        let fetcher = GameTrackerFetcher(http: http, now: { stamp })
        let result = await fetcher.fetch(host: "192.0.2.10", port: 27015)
        XCTAssertEqual(result?.country, "tr")
        XCTAssertEqual(result?.info?.rank, 12)
        XCTAssertEqual(http.urls.map(\.absoluteString), ["https://www.gametracker.com/server_info/192.0.2.10:27015/"])
        http.status = 503                                               // overloaded
        let overloaded = await fetcher.fetch(host: "192.0.2.10", port: 27015)
        XCTAssertNil(overloaded)
        http.status = 200
        http.error = URLError(.timedOut)                                // timeout / no network
        let timedOut = await fetcher.fetch(host: "192.0.2.10", port: 27015)
        XCTAssertNil(timedOut)
        http.error = nil
        http.body = Data("<html></html>".utf8)                          // a page without anything
        let empty = await fetcher.fetch(host: "192.0.2.10", port: 27015)
        XCTAssertNil(empty)
    }

    func testAtMostOneRequestAtATime() async {
        let http = FakeGameTrackerHTTP()
        http.body = Data(html().utf8)
        http.delay = 30_000_000
        let stamp = now
        let fetcher = GameTrackerFetcher(http: http, now: { stamp }, gate: GameTrackerGate())
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<4 { group.addTask { _ = await fetcher.fetch(host: "192.0.2.\(10 + index)", port: 27015) } }
        }
        XCTAssertEqual(http.urls.count, 4)
        XCTAssertEqual(http.maxActive, 1)
    }

    // MARK: Cache (§80.8.4, §81.7.3)

    func testSevenDayCache() {
        var entry = ServerEntry(label: "A", host: "192.0.2.10")
        XCTAssertTrue(ServerCountryPolicy.shouldQuery(entry, now: now, force: false))        // never read
        entry.gameTrackerCheckedAt = now.addingTimeInterval(-6 * 86400)
        XCTAssertFalse(ServerCountryPolicy.shouldQuery(entry, now: now, force: false))       // fresh
        XCTAssertTrue(ServerCountryPolicy.shouldQuery(entry, now: now, force: true))         // explicit refresh
        entry.gameTrackerCheckedAt = now.addingTimeInterval(-7 * 86400)
        XCTAssertTrue(ServerCountryPolicy.shouldQuery(entry, now: now, force: false))        // 7 days
        entry.gameTrackerCheckedAt = nil
        entry.countryCheckedAt = now.addingTimeInterval(-86400)
        XCTAssertFalse(ServerCountryPolicy.shouldQuery(entry, now: now, force: false))
    }

    // MARK: Stored record

    func testRecordRoundTripAndOldRecords() throws {
        var entry = ServerEntry(label: "A", host: "192.0.2.10")
        entry.country = "tr"
        entry.countryCheckedAt = now
        entry.gameTracker = page().info
        entry.gameTrackerCheckedAt = now
        let data = try HistoryCoding.makeEncoder().encode(entry)
        let decoded = try HistoryCoding.makeDecoder().decode(ServerEntry.self, from: data)
        XCTAssertEqual(decoded.country, "tr")
        XCTAssertEqual(decoded.gameTracker, entry.gameTracker)
        XCTAssertEqual(decoded.gameTrackerCheckedAt, now)
        // An entry without the fields (older record) reads as unknown, never as a made-up value.
        let plain = try HistoryCoding.makeEncoder().encode(ServerEntry(label: "B", host: "192.0.2.11"))
        let old = try HistoryCoding.makeDecoder().decode(ServerEntry.self, from: plain)
        XCTAssertNil(old.country)
        XCTAssertNil(old.gameTracker)
        // A damaged country value is unknown too.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["country"] = "xyz!"
        object["gameTracker"] = ["rank": "bad"]
        let damaged = try HistoryCoding.makeDecoder().decode(ServerEntry.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(damaged.country)
        XCTAssertNil(damaged.gameTracker)
    }

    // MARK: Display (§80.6)

    func testFlagTextAndSorting() {
        XCTAssertEqual(ServerCountryDisplay.text("tr"), "🇹🇷 TR")
        XCTAssertEqual(ServerCountryDisplay.text("de"), "🇩🇪 DE")
        XCTAssertEqual(ServerCountryDisplay.text(nil), "—")
        XCTAssertEqual(ServerCountryDisplay.text("t"), "—")
        let a = ServerEntry(label: "A", host: "192.0.2.1", country: "us")
        let b = ServerEntry(label: "B", host: "192.0.2.2")
        let c = ServerEntry(label: "C", host: "192.0.2.3", country: "de")
        let d = ServerEntry(label: "D", host: "192.0.2.4", country: "tr")
        XCTAssertEqual(ServerCountryDisplay.sorted([a, b, c, d], ascending: true).map(\.label), ["C", "D", "A", "B"])
        XCTAssertEqual(ServerCountryDisplay.sorted([a, b, c, d], ascending: false).map(\.label), ["A", "D", "C", "B"])
        XCTAssertEqual(ServersCard.nextCountrySort(nil), true)
        XCTAssertEqual(ServersCard.nextCountrySort(true), false)
        XCTAssertNil(ServersCard.nextCountrySort(false))
    }

    func testColumnTitleAndUnknownTexts() throws {
        try L10n.$bundle.withValue(XCTUnwrap(L10n.languageBundle("tr"))) {
            XCTAssertEqual(L10n.text(.serversColumnCountry), "Ülke")
            XCTAssertEqual(L10n.text(.serversCountryUnknown), "Bilinmiyor")
            XCTAssertEqual(L10n.text(.serversCountryRefresh), "Ülkeyi yenile")
        }
        try L10n.$bundle.withValue(XCTUnwrap(L10n.languageBundle("en"))) {
            XCTAssertEqual(L10n.text(.serversColumnCountry), "Country")
            XCTAssertEqual(L10n.text(.serversCountryUnknown), "Unknown")
            XCTAssertEqual(L10n.text(.gtOpen), "Open GameTracker page")
        }
    }

    // MARK: Model (§80.4, §80.5, §81.3, §81.4)

    @MainActor
    private func model(_ env: TestAppEnvironment, fetcher: FakeGameTracker, pasteboard: RecordingPasteboard? = nil,
                       defaults: ((UserDefaults) -> Void)? = nil) -> AppModel {
        defaults?(env.defaults)
        return env.makeModel { deps in
            deps.gameTrackerFetcher = fetcher
            if let pasteboard { deps.pasteboard = pasteboard }
        }
    }

    @MainActor
    func testAddingAServerLooksItUpOnceInTheBackground() async throws {
        let env = try TestAppEnvironment()
        let fetcher = FakeGameTracker(page: page())
        let model = model(env, fetcher: fetcher)
        model.addServer(ServerDraft(label: "A", host: "192.0.2.10"))
        let id = try XCTUnwrap(model.servers.first?.id)
        for _ in 0..<50 where model.servers.first?.country == nil { await Task.yield() }
        XCTAssertEqual(fetcher.requests, ["192.0.2.10:27015"])
        XCTAssertEqual(model.servers.first?.country, "tr")
        XCTAssertEqual(model.servers.first?.gameTracker?.rank, 12)
        XCTAssertNotNil(model.servers.first?.countryCheckedAt)
        XCTAssertNotNil(model.servers.first?.gameTrackerCheckedAt)
        XCTAssertFalse(model.gameTrackerFailed.contains(id))
    }

    @MainActor
    func testFailedLookupStillAddsTheServerAndKeepsTheOldValues() async throws {
        let env = try TestAppEnvironment()
        let fetcher = FakeGameTracker(page: nil)                      // network error → nil
        let model = model(env, fetcher: fetcher)
        model.addServer(ServerDraft(label: "A", host: "192.0.2.10"))
        let id = try XCTUnwrap(model.servers.first?.id)
        for _ in 0..<50 where !model.gameTrackerFailed.contains(id) { await Task.yield() }
        XCTAssertEqual(model.servers.count, 1)
        XCTAssertNil(model.servers.first?.country)
        XCTAssertNil(model.servers.first?.countryCheckedAt)
        XCTAssertTrue(model.gameTrackerFailed.contains(id))
        // A later failure does not erase a stored value; the automatic flow does not retry at once.
        fetcher.page = page()
        await model.lookupGameTracker(for: id, force: true)?.value
        XCTAssertEqual(model.servers.first?.country, "tr")
        fetcher.page = nil
        await model.lookupGameTracker(for: id, force: true)?.value
        XCTAssertEqual(model.servers.first?.country, "tr")
        XCTAssertEqual(model.servers.first?.gameTracker?.rank, 12)
    }

    @MainActor
    func testCacheRefreshAndTheSwitch() async throws {
        let env = try TestAppEnvironment()
        let fetcher = FakeGameTracker(page: page())
        let model = model(env, fetcher: fetcher)
        model.addServer(ServerDraft(label: "A", host: "192.0.2.10"))
        let id = try XCTUnwrap(model.servers.first?.id)
        for _ in 0..<50 where model.servers.first?.country == nil { await Task.yield() }
        XCTAssertEqual(fetcher.requests.count, 1)
        XCTAssertNil(model.lookupGameTracker(for: id, force: false))   // fresh: no request
        XCTAssertEqual(fetcher.requests.count, 1)
        await model.lookupGameTracker(for: id, force: true)?.value      // "Refresh" always asks
        XCTAssertEqual(fetcher.requests.count, 2)
        env.clock.advance(8 * 86400)                                    // the cache expired
        await model.lookupGameTracker(for: id, force: false)?.value
        XCTAssertEqual(fetcher.requests.count, 3)
        // Off: no request at all (not even a refresh); stored values stay.
        model.gameTrackerEnabled = false
        XCTAssertNil(model.lookupGameTracker(for: id, force: true))
        XCTAssertNil(model.lookupGameTracker(for: id, force: false))
        model.addServer(ServerDraft(label: "B", host: "192.0.2.11"))
        await Task.yield()
        XCTAssertEqual(fetcher.requests.count, 3)
        XCTAssertEqual(model.servers.first?.country, "tr")
    }

    @MainActor
    func testTheOldCountrySwitchMigrates() throws {
        let env = try TestAppEnvironment()
        env.defaults.set(false, forKey: GameTrackerSettings.legacyKey)
        let migrated = env.makeModel()
        XCTAssertFalse(migrated.gameTrackerEnabled)
        XCTAssertEqual(env.defaults.object(forKey: GameTrackerSettings.key) as? Bool, false)
        XCTAssertNil(env.defaults.object(forKey: GameTrackerSettings.legacyKey))
        // The new key wins; absence means on.
        env.defaults.set(true, forKey: GameTrackerSettings.key)
        XCTAssertTrue(env.makeModel().gameTrackerEnabled)
        env.defaults.removeObject(forKey: GameTrackerSettings.key)
        XCTAssertTrue(env.makeModel().gameTrackerEnabled)
        migrated.gameTrackerEnabled = true
        XCTAssertEqual(env.defaults.object(forKey: GameTrackerSettings.key) as? Bool, true)
    }

    @MainActor
    func testRankBadgeOnlyWithARankAndCopyManager() async throws {
        let env = try TestAppEnvironment()
        let board = RecordingPasteboard()
        let fetcher = FakeGameTracker(page: page(rank: nil))
        let model = model(env, fetcher: fetcher, pasteboard: board)
        model.addServer(ServerDraft(label: "A", host: "192.0.2.10"))
        let id = try XCTUnwrap(model.servers.first?.id)
        for _ in 0..<50 where model.servers.first?.gameTracker == nil { await Task.yield() }
        XCTAssertNil(model.servers.first?.gameTracker?.rankBadge)       // no rank → no badge
        fetcher.page = page(rank: 12)
        await model.lookupGameTracker(for: id, force: true)?.value
        XCTAssertEqual(model.servers.first?.gameTracker?.rankBadge, "#12")
        XCTAssertTrue(model.copyGameTrackerManager(for: id))
        XCTAssertEqual(board.written, ["example_manager"])
        board.fails = true
        XCTAssertFalse(model.copyGameTrackerManager(for: id))
        XCTAssertFalse(model.copyGameTrackerManager(for: UUID()))
    }

    // MARK: CLI (§80.7, §81.6)

    private func cli(_ fetcher: FakeGameTracker, home: URL, suite: String) -> CLIContext {
        let clock = TestClock()
        var context = CLIContext(version: "2.28.0", build: "59", paths: AppPaths(home: home), environment: [:],
                                 fileSystem: LocalFileSystem(), resolver: FakeAddressResolver(),
                                 udpTransport: FakeServer.healthy(clock: clock), now: { clock.now })
        context.gameTrackerFetcher = fetcher
        context.defaultsSuite = suite
        return context
    }

    private func writeRecord(_ servers: [ServerEntry], home: URL) throws {
        let snapshot = Snapshot(savedAt: now, gamedir: "valve", dataRoot: "/x", displayName: "Player", model: "gordon",
                                rawID: "0000000000000000", identitySource: "/x/.xash_id",
                                network: NetworkInfo(publicIP: "198.51.100.7", lanIPs: [], checkedAt: now), servers: servers)
        try SnapshotStore(fileURL: AppPaths(home: home).snapshotFile).save(snapshot)
    }

    private func json(_ result: CLIResult) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any], result.stdout + result.stderr)
    }

    func testCLIParsesTheNewCommands() {
        XCTAssertEqual(CLIParser.parse(["servers", "add", "192.0.2.1", "--no-country"]),
                       .success(.serversAdd(entry: "192.0.2.1", label: nil, group: nil, watch: false, json: false, noCountry: true)))
        XCTAssertEqual(CLIParser.parse(["servers", "refresh-country", "2", "--json"]),
                       .success(.serversRefreshCountry(target: "2", all: false, json: true)))
        XCTAssertEqual(CLIParser.parse(["servers", "refresh-country", "--all"]),
                       .success(.serversRefreshCountry(target: nil, all: true, json: false)))
        XCTAssertEqual(CLIParser.parse(["servers", "gt", "192.0.2.1:27015", "--refresh", "--json"]),
                       .success(.serversGameTracker(target: "192.0.2.1:27015", refresh: true, json: true)))
        for bad in [["servers", "refresh-country"], ["servers", "refresh-country", "1", "--all"], ["servers", "gt"],
                    ["servers", "list", "--no-country"], ["servers", "add", "a", "--refresh"], ["servers", "gt", "1", "--all"],
                    ["status", "--refresh"]] {
            guard case .failure = CLIParser.parse(bad) else { return XCTFail("\(bad) must be refused") }
        }
    }

    func testCLIAddNoCountryMakesNoRequestAndAddStoresWhatWasRead() async throws {
        let temp = try TempDirectory()
        let home = temp.url.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Documents"), withIntermediateDirectories: true)
        try writeRecord([], home: home)
        let fetcher = FakeGameTracker(page: page())
        let suite = "GameTrackerTests-\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let quiet = await CLIRunner.run(arguments: ["servers", "add", "192.0.2.10", "--no-country", "--json"],
                                        context: cli(fetcher, home: home, suite: suite))
        XCTAssertEqual(quiet.exitCode, 0, quiet.stderr)
        XCTAssertEqual(fetcher.requests, [])
        let added = await CLIRunner.run(arguments: ["servers", "add", "192.0.2.11", "--json"],
                                        context: cli(fetcher, home: home, suite: suite))
        XCTAssertEqual(added.exitCode, 0, added.stderr)
        XCTAssertEqual(fetcher.requests, ["192.0.2.11:27015"])
        let server = try XCTUnwrap(try json(added)["server"] as? [String: Any])
        XCTAssertEqual(server["country"] as? String, "tr")
        let gt = try XCTUnwrap(server["gameTracker"] as? [String: Any])
        XCTAssertEqual(gt["rank"] as? Int, 12)
        XCTAssertEqual(gt["serverManager"] as? String, "example_manager")
        // A failed lookup: the add still completes and the country stays null.
        fetcher.page = nil
        let failed = await CLIRunner.run(arguments: ["servers", "add", "192.0.2.12", "--json"],
                                         context: cli(fetcher, home: home, suite: suite))
        XCTAssertEqual(failed.exitCode, 0, failed.stderr)
        XCTAssertTrue(try XCTUnwrap(try json(failed)["server"] as? [String: Any])["country"] is NSNull)
        // The saved list shows both fields.
        let list = await CLIRunner.run(arguments: ["servers", "list", "--json"], context: cli(fetcher, home: home, suite: suite))
        let servers = try XCTUnwrap(try json(list)["servers"] as? [[String: Any]])
        XCTAssertEqual(servers.count, 3)
        XCTAssertEqual(servers[1]["country"] as? String, "tr")
        XCTAssertNotNil(servers[1]["countryCheckedAt"] as? String)
        XCTAssertNotNil(servers[1]["gameTracker"] as? [String: Any])
        XCTAssertTrue(servers[0]["gameTracker"] is NSNull)
    }

    func testCLIRefreshCountryAndGtAndTheSwitch() async throws {
        let temp = try TempDirectory()
        let home = temp.url.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Documents"), withIntermediateDirectories: true)
        var fresh = ServerEntry(label: "A", host: "192.0.2.10", country: "de", countryCheckedAt: now)
        fresh.gameTracker = page(rank: 3).info
        fresh.gameTrackerCheckedAt = now
        try writeRecord([fresh, ServerEntry(label: "B", host: "192.0.2.11")], home: home)
        let fetcher = FakeGameTracker(page: page("us", rank: 5))
        let suite = "GameTrackerTests-\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let context = cli(fetcher, home: home, suite: suite)
        // `gt` without --refresh serves the fresh record (no request); --refresh always asks.
        let cached = await CLIRunner.run(arguments: ["servers", "gt", "1", "--json"], context: context)
        XCTAssertEqual(cached.exitCode, 0, cached.stderr)
        XCTAssertEqual(fetcher.requests, [])
        XCTAssertEqual(try json(cached)["queried"] as? Bool, false)
        let refreshed = await CLIRunner.run(arguments: ["servers", "gt", "192.0.2.10", "--refresh", "--json"], context: context)
        XCTAssertEqual(fetcher.requests, ["192.0.2.10:27015"])
        let object = try json(refreshed)
        XCTAssertEqual(object["country"] as? String, "us")
        XCTAssertEqual((object["gameTracker"] as? [String: Any])?["rank"] as? Int, 5)
        // `refresh-country` always queries, one server or all.
        let one = await CLIRunner.run(arguments: ["servers", "refresh-country", "192.0.2.11", "--json"], context: context)
        XCTAssertEqual(one.exitCode, 0, one.stderr)
        XCTAssertEqual((try json(one)["server"] as? [String: Any])?["country"] as? String, "us")
        let all = await CLIRunner.run(arguments: ["servers", "refresh-country", "--all", "--json"], context: context)
        XCTAssertEqual(all.exitCode, 0, all.stderr)
        XCTAssertEqual(fetcher.requests.count, 4)                       // 1 + 1 + 2
        // A lookup that fails keeps the stored value and says so.
        fetcher.page = nil
        let failed = await CLIRunner.run(arguments: ["servers", "refresh-country", "1", "--json"], context: context)
        XCTAssertEqual(failed.exitCode, CLIExit.network)
        // Switched off in the app: no request at all.
        UserDefaults(suiteName: suite)?.set(false, forKey: GameTrackerSettings.key)
        let before = fetcher.requests.count
        let off = await CLIRunner.run(arguments: ["servers", "refresh-country", "1", "--json"], context: context)
        XCTAssertEqual(off.exitCode, CLIExit.usage)
        let offAdd = await CLIRunner.run(arguments: ["servers", "add", "192.0.2.50", "--json"], context: context)
        XCTAssertEqual(offAdd.exitCode, 0, offAdd.stderr)
        let offGt = await CLIRunner.run(arguments: ["servers", "gt", "2", "--refresh", "--json"], context: context)
        XCTAssertEqual(offGt.exitCode, 0, offGt.stderr)                  // the stored facts are still shown
        XCTAssertEqual(fetcher.requests.count, before)
    }
}
