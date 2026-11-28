import XCTest
@testable import PlayerIdentity

/// A sleeper the test controls: `sleep` waits until `releaseAll()`; cancelling the waiting task ends it at once.
final class ManualSleeper: Sleeping, @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var requestedValue: [TimeInterval] = []

    var requested: [TimeInterval] { lock.withLock { requestedValue } }
    var waiting: Int { lock.withLock { waiters.count } }

    func sleep(seconds: TimeInterval) async throws {
        let id = UUID()
        lock.withLock { requestedValue.append(seconds) }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let cancelled = lock.withLock { () -> Bool in
                    if Task.isCancelled { return true }
                    waiters[id] = continuation
                    return false
                }
                if cancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let continuation = lock.withLock { waiters.removeValue(forKey: id) }
            continuation?.resume(throwing: CancellationError())
        }
    }

    func releaseAll() {
        let all = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
            let values = Array(waiters.values)
            waiters = [:]
            return values
        }
        all.forEach { $0.resume() }
    }
}

@MainActor
final class FakeHoverPresenter: HoverPreviewPresenting {
    var onCardMouseChange: ((Bool) -> Void)?
    private(set) var shown: [(kind: HoverPreviewKind, mouse: CGPoint)] = []
    private(set) var hidden: [Bool] = []
    func show(_ kind: HoverPreviewKind, mouse: CGPoint) { shown.append((kind, mouse)) }
    func hide(animated: Bool) { hidden.append(animated) }
}

/// §84 hover previews: delay, cancel, one panel, the switch, placement, images and their cache. No window, no network.
@MainActor
final class HoverPreviewTests: XCTestCase {
    private let a = UUID(), b = UUID()

    private func make(enabled: Bool = true) -> (HoverPreviewController, ManualSleeper, FakeHoverPresenter, EnabledBox) {
        let sleeper = ManualSleeper()
        let presenter = FakeHoverPresenter()
        let box = EnabledBox(enabled)
        let controller = HoverPreviewController(enabled: { box.value }, sleeper: sleeper, presenter: presenter,
                                                mouse: { CGPoint(x: 100, y: 500) })
        return (controller, sleeper, presenter, box)
    }

    final class EnabledBox: @unchecked Sendable {
        var value: Bool
        init(_ value: Bool) { self.value = value }
    }

    /// Lets the controller's tasks reach `sleep` (or finish).
    private func settle(_ sleeper: ManualSleeper, waiting: Int) async {
        for _ in 0..<200 where sleeper.waiting < waiting { await Task.yield() }
    }

    private func drain() async { for _ in 0..<30 { await Task.yield() } }

    // MARK: delay, cancel, single panel

    func testAPreviewOpensOnlyAfterOneSecondOfRest() async {
        let (controller, sleeper, presenter, _) = make()
        controller.hoverBegan(.map(serverID: a))
        await settle(sleeper, waiting: 1)
        XCTAssertEqual(sleeper.requested, [1.0])
        XCTAssertNil(controller.showing)
        XCTAssertTrue(presenter.shown.isEmpty)                       // nothing before the second is over
        sleeper.releaseAll()
        await drain()
        XCTAssertEqual(controller.showing, .map(serverID: a))
        XCTAssertEqual(presenter.shown.count, 1)
        XCTAssertEqual(presenter.shown.first?.mouse, CGPoint(x: 100, y: 500))
    }

    func testLeavingBeforeTheDelayCancels() async {
        let (controller, sleeper, presenter, _) = make()
        controller.hoverBegan(.serverCard(serverID: a))
        await settle(sleeper, waiting: 1)
        controller.hoverEnded(.serverCard(serverID: a))
        sleeper.releaseAll()
        await drain()
        XCTAssertNil(controller.showing)
        XCTAssertTrue(presenter.shown.isEmpty)
    }

    func testOnlyOnePanelAtATime() async {
        let (controller, sleeper, presenter, _) = make()
        controller.hoverBegan(.map(serverID: a))
        await settle(sleeper, waiting: 1)
        sleeper.releaseAll()
        await drain()
        // A new preview replaces the open one; there is never a second panel.
        controller.hoverBegan(.serverCard(serverID: b))
        await settle(sleeper, waiting: 1)
        sleeper.releaseAll()
        await drain()
        XCTAssertEqual(controller.showing, .serverCard(serverID: b))
        XCTAssertEqual(presenter.shown.map(\.kind), [.map(serverID: a), .serverCard(serverID: b)])
        // Resting on the same cell again does not open it again.
        controller.hoverBegan(.serverCard(serverID: b))
        await drain()
        XCTAssertEqual(presenter.shown.count, 2)
    }

    func testAMapPreviewClosesAtOnceWithTheFade() async {
        let (controller, sleeper, presenter, _) = make()
        controller.hoverBegan(.map(serverID: a))
        await settle(sleeper, waiting: 1)
        sleeper.releaseAll()
        await drain()
        controller.hoverEnded(.map(serverID: a))
        XCTAssertNil(controller.showing)
        XCTAssertEqual(presenter.hidden, [true])                     // animated (the 150 ms fade)
        XCTAssertEqual(HoverPreviewMetrics.fade, 0.15)
    }

    func testTheCardStaysWhileThePointerIsInsideAndClosesWhenItLeaves() async {
        let (controller, sleeper, presenter, _) = make()
        controller.hoverBegan(.serverCard(serverID: a))
        await settle(sleeper, waiting: 1)
        sleeper.releaseAll()
        await drain()
        // The pointer leaves the name and enters the card before the grace is over: the card stays.
        controller.hoverEnded(.serverCard(serverID: a))
        await settle(sleeper, waiting: 1)
        presenter.onCardMouseChange?(true)
        sleeper.releaseAll()
        await drain()
        XCTAssertEqual(controller.showing, .serverCard(serverID: a))
        XCTAssertTrue(presenter.hidden.isEmpty)
        // Leaving the card closes it.
        presenter.onCardMouseChange?(false)
        await settle(sleeper, waiting: 1)
        sleeper.releaseAll()
        await drain()
        XCTAssertNil(controller.showing)
        XCTAssertEqual(presenter.hidden, [true])
        // Leaving the name without entering the card closes it after the grace.
        controller.hoverBegan(.serverCard(serverID: b))
        await settle(sleeper, waiting: 1)
        sleeper.releaseAll()
        await drain()
        controller.hoverEnded(.serverCard(serverID: b))
        await settle(sleeper, waiting: 1)
        sleeper.releaseAll()
        await drain()
        XCTAssertNil(controller.showing)
    }

    func testEscapeMenuSheetWindowAndInactiveAppCloseEverything() async {
        let (controller, sleeper, presenter, _) = make()
        controller.hoverBegan(.map(serverID: a))
        await settle(sleeper, waiting: 1)
        sleeper.releaseAll()
        await drain()
        controller.closeAll()                                        // what Escape / a menu / a sheet / … ask for
        XCTAssertNil(controller.showing)
        XCTAssertEqual(presenter.hidden, [false])                    // at once, no fade
        // A pending preview is cancelled too.
        controller.hoverBegan(.serverCard(serverID: b))
        await settle(sleeper, waiting: 1)
        controller.closeAll()
        sleeper.releaseAll()
        await drain()
        XCTAssertEqual(presenter.shown.count, 1)
        XCTAssertNil(controller.showing)
    }

    func testNothingOpensWhileTheSwitchIsOff() async {
        let (controller, sleeper, presenter, box) = make(enabled: false)
        controller.hoverBegan(.map(serverID: a))
        controller.hoverBegan(.serverCard(serverID: a))
        await drain()
        XCTAssertEqual(sleeper.requested, [])                        // not even a timer
        XCTAssertTrue(presenter.shown.isEmpty)
        // Switched off while the delay runs: it does not open.
        box.value = true
        controller.hoverBegan(.map(serverID: a))
        await settle(sleeper, waiting: 1)
        box.value = false
        sleeper.releaseAll()
        await drain()
        XCTAssertTrue(presenter.shown.isEmpty)
    }

    // MARK: placement (§84.3, §84.6)

    func testPanelSitsRightAndBelowThePointerWithAnEightPointOffset() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: 336, height: 280)
        let mouse = CGPoint(x: 500, y: 600)
        let frame = HoverPreviewGeometry.frame(size: size, mouse: mouse, screen: screen)
        XCTAssertEqual(frame.minX, 508)                              // 8 pt to the right
        XCTAssertEqual(frame.maxY, 592)                              // 8 pt below
        XCTAssertFalse(frame.contains(mouse))
        XCTAssertEqual(HoverPreviewMetrics.cursorOffset, 8)
    }

    func testPanelStaysOnScreenAndNeverUnderThePointer() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: 336, height: 280)
        // Near the right edge: opens to the left.
        let right = HoverPreviewGeometry.frame(size: size, mouse: CGPoint(x: 1400, y: 600), screen: screen)
        XCTAssertEqual(right.maxX, 1392)
        // Near the bottom: opens above.
        let bottom = HoverPreviewGeometry.frame(size: size, mouse: CGPoint(x: 500, y: 100), screen: screen)
        XCTAssertEqual(bottom.minY, 108)
        // Every point of a grid: inside the screen and not under the pointer.
        for x in stride(from: 0, through: 1440, by: 120) {
            for y in stride(from: 0, through: 900, by: 100) {
                let mouse = CGPoint(x: x, y: y)
                let frame = HoverPreviewGeometry.frame(size: size, mouse: mouse, screen: screen)
                XCTAssertTrue(screen.contains(frame), "\(mouse) → \(frame)")
                XCTAssertFalse(frame.contains(mouse), "\(mouse) → \(frame)")
            }
        }
        // A second screen with a negative origin.
        let left = CGRect(x: -1920, y: 100, width: 1920, height: 1080)
        let onLeft = HoverPreviewGeometry.frame(size: size, mouse: CGPoint(x: -10, y: 150), screen: left)
        XCTAssertTrue(left.contains(onLeft))
        XCTAssertFalse(onLeft.contains(CGPoint(x: -10, y: 150)))
    }

    func testMetricsOfTheCellAndThePreview() {
        XCTAssertEqual(HoverPreviewMetrics.delay, 1.0)
        XCTAssertEqual(HoverPreviewMetrics.thumbnail, CGSize(width: 34, height: 24))
        XCTAssertEqual(HoverPreviewMetrics.thumbnailCornerRadius, 4)
        XCTAssertEqual(HoverPreviewMetrics.mapPreview, CGSize(width: 320, height: 240))        // 2× the 160×120 source
    }

    // MARK: model: the switch, images and their cache

    private func entryWithMap(_ map: String, host: String, gtMap: String = "combat2") -> ServerEntry {
        var entry = ServerEntry(label: host, host: host)
        entry.banCheck = BanCheck(status: .ipOk, checkedAt: Date(), detail: "", info: ServerInfo(map: map))
        entry.gameTracker = GameTrackerInfo(pageURL: URL(string: "https://www.gametracker.com/server_info/\(host):27015/")!,
                                            mapImageURL: URL(string: "https://image.gametracker.com/images/maps/160x120/hl/\(gtMap).jpg"))
        return entry
    }

    func testGameFolderAndLiveMapImageURL() throws {
        let entry = entryWithMap("de_dust2", host: "192.0.2.10", gtMap: "combat2")
        XCTAssertEqual(entry.gameTracker?.gameFolder, "hl")
        let env = try TestAppEnvironment()
        let model = env.makeModel()
        // The live A2S map with the game folder of the stored image (not the map GameTracker described).
        XCTAssertEqual(model.mapImageURL(for: entry)?.absoluteString,
                       "https://image.gametracker.com/images/maps/160x120/hl/de_dust2.jpg")
        var withoutLive = entry
        withoutLive.banCheck = nil
        XCTAssertEqual(model.mapImageURL(for: withoutLive)?.lastPathComponent, "combat2.jpg")
        var unknown = entry
        unknown.gameTracker = nil
        XCTAssertNil(model.mapImageURL(for: unknown))                // GameTracker never described it: placeholder
        XCTAssertNil(GameTrackerInfo(pageURL: entry.gameTracker!.pageURL).gameFolder)
    }

    func testMapImagesAreCachedPerImageAndTheBannerIsNeverUsed() async throws {
        let env = try TestAppEnvironment()
        let mapURL = URL(string: "https://image.gametracker.com/images/maps/160x120/hl/de_dust2.jpg")!
        let loader = FakeImageLoader([mapURL: Data([7])])
        let entries = [entryWithMap("de_dust2", host: "192.0.2.10"), entryWithMap("de_dust2", host: "192.0.2.11"),
                       entryWithMap("cs_office", host: "192.0.2.12")]
        let snapshot = Snapshot(savedAt: Date(), gamedir: "valve", dataRoot: "/x", displayName: "Player", model: "gordon",
                                rawID: "0000000000000000", identitySource: "/x/.xash_id",
                                network: NetworkInfo(publicIP: "198.51.100.7", lanIPs: [], checkedAt: nil), servers: entries)
        try SnapshotStore(fileURL: AppPaths(home: env.home).snapshotFile).save(snapshot)
        let model = env.makeModel { $0.gameTrackerImageLoader = loader }
        model.gameTrackerEnabled = false
        let ids = model.servers.map(\.id)
        XCTAssertEqual(ids.count, 3)
        let off = await model.mapImageData(forServer: ids[0])
        XCTAssertNil(off)                                            // switched off: nothing is downloaded
        XCTAssertEqual(loader.requests, [])
        model.gameTrackerEnabled = true
        let first = await model.mapImageData(forServer: ids[0])
        let second = await model.mapImageData(forServer: ids[1])     // the same map: no second download
        XCTAssertEqual(first, Data([7]))
        XCTAssertEqual(second, Data([7]))
        XCTAssertEqual(loader.requests, [mapURL])
        let missing = await model.mapImageData(forServer: ids[2])    // 404: placeholder, and no banner request
        XCTAssertNil(missing)
        _ = await model.mapImageData(forServer: ids[2])              // the failure is remembered too
        XCTAssertEqual(loader.requests.count, 2)
        XCTAssertFalse(loader.requests.contains { $0.host == "cache.gametracker.com" })
    }

    func testTheModelOwnsTheSwitchAndTheController() async throws {
        let env = try TestAppEnvironment()
        let sleeper = ManualSleeper()
        let presenter = FakeHoverPresenter()
        let model = env.makeModel { deps in
            deps.sleeper = sleeper
            deps.hoverPresenterFactory = { presenter }
            deps.hoverMouse = { CGPoint(x: 10, y: 400) }
        }
        XCTAssertTrue(model.hoverPreviewsEnabled)                    // on by default
        let id = UUID()
        model.hoverPreviews.hoverBegan(.map(serverID: id))
        await settle(sleeper, waiting: 1)
        sleeper.releaseAll()
        await drain()
        XCTAssertEqual(model.hoverPreviews.showing, .map(serverID: id))
        model.hoverPreviewsEnabled = false                           // switching it off closes an open panel
        XCTAssertNil(model.hoverPreviews.showing)
        XCTAssertEqual(presenter.hidden, [false])
        model.hoverPreviews.hoverBegan(.serverCard(serverID: id))
        await drain()
        XCTAssertEqual(presenter.shown.count, 1)                     // nothing new while off
        XCTAssertFalse(env.makeModel().hoverPreviewsEnabled)         // persisted
    }

    // MARK: accessibility (§84.5)

    func testPanelContentIsHiddenFromVoiceOverAndTheInfoHasAKeyboardPath() throws {
        let resources = try XCTUnwrap(Bundle(for: HoverPreviewTests.self).resourceURL)
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: resources.appendingPathComponent("App"),
                                                                      includingPropertiesForKeys: nil))
        let files = enumerator.compactMap { $0 as? URL }
        let panel = try String(contentsOf: try XCTUnwrap(files.first { $0.lastPathComponent == "HoverPanel.swift" }), encoding: .utf8)
        XCTAssertTrue(panel.contains(".accessibilityHidden(true)"))
        XCTAssertTrue(panel.contains(".nonactivatingPanel"))
        XCTAssertTrue(panel.contains("canBecomeKey: Bool { false }"))
        // The same information stays reachable with Return → details (§83.2).
        XCTAssertEqual(MainWindowKeyboard.action(for: .returnKey), .openSelected)
    }

    // MARK: §84.8 the Image column

    func testColumnOrderPutsTheImageRightOfTheMap() {
        XCTAssertEqual(ServerListColumn.allCases, [.server, .country, .cid, .map, .image, .players, .ping, .ban])
        XCTAssertEqual(ServerListColumn.visible(showsInfo: true), ServerListColumn.allCases)
        // The header and the rows both walk `visible`, so the order is the same in both.
        let columns = ServerListColumn.visible(showsInfo: true)
        XCTAssertEqual(columns.firstIndex(of: .image), columns.firstIndex(of: .map)! + 1)
        XCTAssertEqual(Metrics.Column.image, 40)
        XCTAssertGreaterThan(Metrics.Column.image, HoverPreviewMetrics.thumbnail.width)
    }

    func testTheImageColumnIsNotSortable() {
        XCTAssertNil(ServerListColumn.image.sortKey)
        XCTAssertEqual(ServerListColumn.map.sortKey, .map)
        XCTAssertEqual(ServerListColumn.country.sortKey, .country)
        XCTAssertEqual(ServerListColumn.players.sortKey, .players)
        XCTAssertEqual(ServerListColumn.ping.sortKey, .ping)
        // Sorting by map keeps working and is not touched by the image column.
        let sorted = ServerListSorting.sorted([ServerEntry(label: "x", host: "192.0.2.1")], by: ServerSort(key: .map, ascending: true))
        XCTAssertEqual(sorted.count, 1)
        XCTAssertEqual(ServerSortKey.allCases.count, 4)                    // no `image` sort key exists
    }

    func testNarrowWindowsHideTheImageColumnWithTheMap() {
        XCTAssertEqual(ServerListColumn.visible(showsInfo: false), [.server, .cid, .ban])
        XCTAssertFalse(ServerListColumn.visible(showsInfo: false).contains(.image))
        XCTAssertFalse(ServerListColumn.visible(showsInfo: false).contains(.map))
        XCTAssertFalse(ServersCard.showsInfoColumns(tableWidth: Metrics.Column.compactTable - 1))
        XCTAssertTrue(ServersCard.showsInfoColumns(tableWidth: Metrics.Column.compactTable))
        // The threshold follows the widths: the folded columns fit well inside it.
        let folded = ServerListColumn.allCases.filter(\.foldsInNarrowWindow)
        XCTAssertEqual(Set(folded), [.country, .map, .image, .players, .ping])
        XCTAssertGreaterThanOrEqual(Metrics.Column.compactTable, 912)
    }

    func testHoverTriggersAreTheMapNameTheImageAndTheServerName() {
        let id = UUID()
        // The map name and the thumbnail both open the big map preview, but only while a map is known.
        XCTAssertEqual(ServerListColumn.map.hoverKind(serverID: id, hasMap: true), .map(serverID: id))
        XCTAssertEqual(ServerListColumn.image.hoverKind(serverID: id, hasMap: true), .map(serverID: id))
        XCTAssertNil(ServerListColumn.map.hoverKind(serverID: id, hasMap: false))
        XCTAssertNil(ServerListColumn.image.hoverKind(serverID: id, hasMap: false))
        // Only the server name opens the GameTracker card; no other cell opens anything.
        XCTAssertEqual(ServerListColumn.server.hoverKind(serverID: id, hasMap: true), .serverCard(serverID: id))
        for column in [ServerListColumn.country, .cid, .players, .ping, .ban] {
            XCTAssertNil(column.hoverKind(serverID: id, hasMap: true), "\(column)")
        }
    }

    func testImageColumnHeaderLabel() throws {
        try L10n.$bundle.withValue(XCTUnwrap(L10n.languageBundle("en"))) { XCTAssertEqual(L10n.text(.serversColumnMapImage), "Map image") }
        try L10n.$bundle.withValue(XCTUnwrap(L10n.languageBundle("tr"))) { XCTAssertEqual(L10n.text(.serversColumnMapImage), "Harita resmi") }
    }
}
