import XCTest
@testable import PlayerIdentity

/// Fake image loader: a table of answers, a record of every request.
final class FakeImageLoader: GameTrackerImageLoading, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [URL: Data]
    private var requestsValue: [URL] = []

    init(_ answers: [URL: Data] = [:]) { self.answers = answers }

    var requests: [URL] { lock.withLock { requestsValue } }
    func set(_ url: URL, _ data: Data?) { lock.withLock { answers[url] = data } }

    func data(from url: URL) async -> Data? {
        lock.withLock { requestsValue.append(url); return answers[url] }
    }
}

/// §83: the details menu label, Return without a selection, the map image with the banner as its fallback.
final class DetailsAndImageTests: XCTestCase {
    private let mapURL = URL(string: "https://image.gametracker.com/images/maps/160x120/hl/combat2.jpg")!
    private let mapData = Data([1, 2, 3])
    private let bannerData = Data([9, 9])

    // MARK: §83.1 label

    func testDetailsMenuLabelIsNotTheNotesAndAppealString() throws {
        try L10n.$bundle.withValue(XCTUnwrap(L10n.languageBundle("tr"))) {
            XCTAssertEqual(L10n.text(.serverDetailsMenu), "Sunucu ayrıntıları")
            XCTAssertEqual(L10n.text(.serverDetails), "Notlar ve itiraz…")       // only the notes / appeal content
            XCTAssertEqual(L10n.format(.serverDetailsTitle, "A"), "A · Sunucu ayrıntıları")
        }
        try L10n.$bundle.withValue(XCTUnwrap(L10n.languageBundle("en"))) {
            XCTAssertEqual(L10n.text(.serverDetailsMenu), "Server details")
            XCTAssertEqual(L10n.text(.serverDetails), "Notes and Appeal…")
            XCTAssertNotEqual(L10n.text(.serverDetailsMenu), L10n.text(.serverDetails))
        }
    }

    /// Both menus (the right-click menu and the ⋯ menu share `menuItems`) and the Fix popover list use the right key
    /// and never the notes / appeal one. The test bundle carries a copy of the sources.
    func testMenusUseTheDetailsLabelKey() throws {
        let resources = try XCTUnwrap(Bundle(for: DetailsAndImageTests.self).resourceURL)
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: resources.appendingPathComponent("App"),
                                                                      includingPropertiesForKeys: nil))
        let file = try XCTUnwrap(enumerator.compactMap { $0 as? URL }.first { $0.lastPathComponent == "ServerListViews.swift" })
        let source = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(source.contains("L10n.text(.serverDetails)"), "the notes/appeal string must not label the details item")
        XCTAssertEqual(source.components(separatedBy: "L10n.text(.serverDetailsMenu)").count - 1, 2,
                       "the Fix list item and the row menu item")
    }

    // MARK: §83.3 URLs and the image fallback

    func testBannerURLForIPv4IPv6AndEncodedHosts() {
        XCTAssertEqual(GameTrackerInfo.bannerURL(host: "192.0.2.10", port: 27015)?.absoluteString,
                       "https://cache.gametracker.com/server_info/192.0.2.10:27015/banner_560x95.png")
        XCTAssertEqual(GameTrackerInfo.bannerURL(host: "2001:db8::1", port: 27016)?.absoluteString.removingPercentEncoding,
                       "https://cache.gametracker.com/server_info/[2001:db8::1]:27016/banner_560x95.png")
        XCTAssertEqual(GameTrackerInfo.bannerURL(host: "ex ample.invalid", port: 27015)?.absoluteString,
                       "https://cache.gametracker.com/server_info/ex%20ample.invalid:27015/banner_560x95.png")
        XCTAssertNil(GameTrackerInfo.bannerURL(host: "", port: 27015))
        XCTAssertNil(GameTrackerInfo.bannerURL(host: "192.0.2.10", port: 70000))
        // The page URL and the banner share the address part.
        XCTAssertEqual(GameTrackerFetcher.addressComponent(host: "192.0.2.10", port: 27015), "192.0.2.10:27015")
    }

    func testMapImageIsUsedWhenItLoads() async {
        let loader = FakeImageLoader([mapURL: mapData])
        let resolver = GameTrackerImageResolver(loader: loader)
        let image = await resolver.image(host: "192.0.2.10", port: 27015, mapURL: mapURL)
        XCTAssertEqual(image, .map(mapData))
        XCTAssertEqual(loader.requests, [mapURL])                        // the banner is not downloaded
    }

    func testMissingMapImageFallsBackToTheBannerThenToThePlaceholder() async throws {
        let banner = try XCTUnwrap(GameTrackerInfo.bannerURL(host: "192.0.2.10", port: 27015))
        let loader = FakeImageLoader([banner: bannerData])               // the map answers 404 (not in the table)
        let resolver = GameTrackerImageResolver(loader: loader)
        let viaBanner = await resolver.image(host: "192.0.2.10", port: 27015, mapURL: mapURL)
        XCTAssertEqual(viaBanner, .banner(bannerData))
        XCTAssertEqual(loader.requests, [mapURL, banner])
        // `nomap` (no map URL at all) goes straight to the banner.
        let nomap = await GameTrackerImageResolver(loader: FakeImageLoader([banner: bannerData]))
            .image(host: "192.0.2.10", port: 27015, mapURL: nil)
        XCTAssertEqual(nomap, .banner(bannerData))
        // Neither loads: the placeholder.
        let neither = await GameTrackerImageResolver(loader: FakeImageLoader())
            .image(host: "192.0.2.10", port: 27015, mapURL: mapURL)
        XCTAssertNil(neither)
        let unavailable = await GameTrackerImageResolver().image(host: "192.0.2.10", port: 27015, mapURL: nil)
        XCTAssertNil(unavailable)
    }

    func testTheSameServerIsNotDownloadedTwiceUntilForgotten() async throws {
        let banner = try XCTUnwrap(GameTrackerInfo.bannerURL(host: "192.0.2.10", port: 27015))
        let loader = FakeImageLoader([banner: bannerData])
        let resolver = GameTrackerImageResolver(loader: loader)
        for _ in 0..<3 { _ = await resolver.image(host: "192.0.2.10", port: 27015, mapURL: mapURL) }
        XCTAssertEqual(loader.requests.count, 2)                         // map (404) + banner, once
        _ = await resolver.image(host: "192.0.2.11", port: 27015, mapURL: mapURL)
        XCTAssertEqual(loader.requests.count, 4)                         // another server downloads on its own
        await resolver.forget(host: "192.0.2.10", port: 27015)           // "Refresh"
        loader.set(mapURL, mapData)
        let fresh = await resolver.image(host: "192.0.2.10", port: 27015, mapURL: mapURL)
        XCTAssertEqual(fresh, .map(mapData))
    }

    @MainActor
    func testModelResolvesTheImageOnlyWhileGameTrackerIsOn() async throws {
        let env = try TestAppEnvironment()
        let banner = try XCTUnwrap(GameTrackerInfo.bannerURL(host: "192.0.2.10", port: 27015))
        let loader = FakeImageLoader([banner: bannerData])
        let model = env.makeModel { $0.gameTrackerImageLoader = loader }
        model.gameTrackerEnabled = false
        model.addServer(ServerDraft(label: "A", host: "192.0.2.10"))
        let id = try XCTUnwrap(model.servers.first?.id)
        let off = await model.gameTrackerImage(for: id)
        XCTAssertNil(off)
        XCTAssertEqual(loader.requests, [])                              // switched off: no request
        model.gameTrackerEnabled = true
        let on = await model.gameTrackerImage(for: id)
        XCTAssertEqual(on, .banner(bannerData))
        let unknown = await model.gameTrackerImage(for: UUID())
        XCTAssertNil(unknown)
    }
}
