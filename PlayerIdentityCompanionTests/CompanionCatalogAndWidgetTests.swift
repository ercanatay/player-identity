import XCTest
import PlayerIdentityShared

/// §95.6 / §96 the companion's own compact catalog: 26 languages, the same keys and format specifiers everywhere.
final class CompanionCatalogTests: XCTestCase {
    static let languages = ["tr", "en", "de", "fr", "es", "it", "pt", "nl", "sv", "pl", "cs", "ro", "hu", "el", "bg", "uk", "ru",
                            "ar", "fa", "hi", "zh-Hans", "ja", "ko", "id", "az", "vi"]
    private static let specifier = try! NSRegularExpression(pattern: #"%(?:\d+\$)?[-+ #0']*\d*(?:\.\d+)?(?:hh|h|ll|l|q|z|t|j|L)?([@dDiuUxXoOfFeEgGcCsSpaA%])"#)

    private func table(_ language: String) throws -> [String: String] {
        let url = try XCTUnwrap(CompanionTestBundle.language(language).url(forResource: "Localizable", withExtension: "strings"), language)
        return try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String], language)
    }

    private func specifiers(_ text: String) -> [String] {
        Self.specifier.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } }.filter { $0 != "%" }.sorted()
    }

    func testEveryLanguageHasEveryKeyWithTheSameSpecifiers() throws {
        let keys = Set(CompanionL10nKey.allCases.map(\.rawValue))
        XCTAssertLessThan(keys.count, 60, "a compact catalog, not the Mac's")
        let english = try table("en")
        XCTAssertEqual(Set(english.keys), keys)
        for language in Self.languages {
            let values = try table(language)
            XCTAssertEqual(Set(values.keys), keys, language)
            for (key, value) in values {
                XCTAssertFalse(value.trimmingCharacters(in: .whitespaces).isEmpty, "\(language): \(key)")
                XCTAssertEqual(specifiers(value), specifiers(english[key] ?? ""), "\(language): \(key)")
            }
        }
    }

    func testTurkishAndEnglishAreWrittenOut() throws {
        let tr = try table("tr")
        let en = try table("en")
        XCTAssertEqual(tr["stale.banner"], "Mac'ten son veri %@ — Mac kapalı veya uyuyor olabilir.")
        XCTAssertEqual(tr["servers.macAgo"], "Mac'te %@")
        XCTAssertEqual(tr["detail.pingPhone"], "Ping (telefondan ölçüldü)")
        XCTAssertEqual(tr["notify.note"], "Bildirimler anlık değildir; iOS arka plan yenilemesine bağlıdır. Anlık uyarı için Mac bildirimleri esastır.")
        XCTAssertEqual(en["notify.note"], "Notifications are not instant; they depend on iOS background refresh. For instant alerts rely on the Mac's notifications.")
        let differing = CompanionL10nKey.allCases.filter { tr[$0.rawValue] != en[$0.rawValue] }
        XCTAssertGreaterThan(differing.count, CompanionL10nKey.allCases.count - 3, "Turkish is a translation, not a copy")
        XCTAssertEqual(CompanionL10n.$bundle.withValue(CompanionTestBundle.language("tr")) { CompanionL10n.text(.tabServers) }, "Sunucular")
        XCTAssertEqual(CompanionL10n.$bundle.withValue(CompanionTestBundle.language("en")) { CompanionL10n.text(.tabServers) }, "Servers")
    }

    func testTheMacMinutesAgoText() {
        CompanionL10n.$bundle.withValue(CompanionTestBundle.language("tr")) {
            let text = CompanionL10n.format(.serversMacAgo, CompanionL10n.relative(Fixtures.t0, now: Fixtures.t0.addingTimeInterval(12 * 60)))
            XCTAssertTrue(text.hasPrefix("Mac'te 12 dk"), text)
            XCTAssertTrue(text.hasSuffix("önce"), text)
        }
    }
}

/// §95.5 the iOS widget reuses the Mac widget's layout (§69.2) with the snapshot's data.
final class CompanionWidgetContentTests: XCTestCase {
    func testContentFromTheSnapshot() {
        CompanionL10n.$bundle.withValue(CompanionTestBundle.language("en")) {
            let snapshot = Fixtures.snapshot(servers: [
                Fixtures.server(Fixtures.serverA, "Night", verdict: "cidOk"),
                Fixtures.server(Fixtures.serverB, "Mine", verdict: "cidBanned", players: nil),
                Fixtures.server(Fixtures.serverC, "Third", verdict: "unreachable", cid: nil),
                Fixtures.server(UUID(), "Fourth", verdict: nil),
            ])
            let content = StatusWidgetContent(companion: snapshot)
            XCTAssertEqual(content.level, .red)
            XCTAssertEqual(content.title, "Banned")
            XCTAssertEqual(content.badge, "CID 01234567\u{2026}cdef")
            XCTAssertTrue(content.footer.hasPrefix("Mac: "))
            XCTAssertEqual(content.rows.count, 3, "the medium widget shows the first three")
            XCTAssertEqual(content.rows.map(\.label), ["Night", "Mine", "Third"])
            XCTAssertEqual(content.rows.map(\.level), [.green, .red, .orange])
            XCTAssertEqual(content.rows.map(\.status), ["No block", "Banned", "Unreachable"])
            XCTAssertEqual(content.rows.map(\.trailing), ["5/16", "\u{2014}", "5/16"], "unknown players are a dash, never 0")
        }
    }

    func testOverallGroups() {
        func level(_ verdicts: [String?]) -> StatusWidgetLevel {
            StatusWidgetContent(companion: Fixtures.snapshot(servers: verdicts.map { Fixtures.server(UUID(), "S", verdict: $0) })).level
        }
        XCTAssertEqual(level(["cidOk", "cidNotApplicable"]), .green)
        XCTAssertEqual(level(["cidOk", "goldSrcUnverified"]), .orange)
        XCTAssertEqual(level(["cidOk", nil]), .green)
        XCTAssertEqual(level([nil]), .unknown)
        XCTAssertEqual(level([]), .unknown)
        XCTAssertEqual(level(["unreachable", "goldSrcBanned"]), .red)
        XCTAssertTrue(StatusWidgetContent(companion: Fixtures.snapshot(servers: [])).rows.isEmpty)
    }

    func testTheLayoutLevelsMatchTheMacWidgetSymbols() {
        XCTAssertEqual(StatusWidgetLevel.allCases.map(\.symbolName),
                       ["checkmark.circle.fill", "exclamationmark.triangle.fill", "xmark.octagon.fill", "questionmark.circle"])
    }
}

/// §95.3 / §95.4 the model on fakes: setup, problems, last good data, owner and wait lists.
@MainActor
final class CompanionModelTests: XCTestCase {
    func testSetupFlowAndProblems() async throws {
        let harness = CompanionHarness()
        let model = harness.model
        await model.reload()
        XCTAssertEqual(model.load, .needsFolder)
        XCTAssertFalse(model.hasFolder)
        XCTAssertNil(model.problemKey)

        await model.chooseFolder(Fixtures.syncFolder)
        XCTAssertTrue(model.hasFolder)
        XCTAssertEqual(model.load, .noSnapshot)
        XCTAssertEqual(model.problemKey, .setupNoFile)

        try harness.macWrites(Fixtures.snapshot())
        await model.reload()
        XCTAssertEqual(model.load, .loaded(Fixtures.snapshot()))
        XCTAssertNil(model.problemKey)
        XCTAssertEqual(harness.reloads.value, 1, "the widget is reloaded after new data")
        await model.reload()
        XCTAssertEqual(harness.reloads.value, 1, "the same data does not reload it again")

        // a later failure keeps the last good data on screen, with the problem above it
        harness.files.place(Data("x".utf8), at: harness.snapshotURL)
        await model.reload()
        XCTAssertEqual(model.problemKey, .setupUnreadable)
        XCTAssertEqual(model.snapshot, Fixtures.snapshot())
        harness.folders.resolveFails = true
        await model.reload()
        XCTAssertEqual(model.load, .folderUnavailable)
        XCTAssertEqual(model.problemKey, .setupFolderGone)
    }

    func testTheWidgetCopyIsShownOnTheNextStart() async throws {
        let harness = CompanionHarness()
        try harness.macWrites(Fixtures.snapshot())
        await harness.model.chooseFolder(Fixtures.syncFolder)
        XCTAssertNotNil(harness.files.stored(at: Fixtures.cacheURL))
        let cache = CompanionWidgetCache(fileURL: Fixtures.cacheURL, files: harness.files)
        XCTAssertEqual(cache.load(), Fixtures.snapshot(), "the widget reads the same snapshot")
        let restarted = CompanionModel(deps: CompanionDependencies(files: harness.files, folders: harness.folders, preferences: harness.preferences,
                                                                   query: ServerQuery(transport: harness.transport), widgetCacheURL: Fixtures.cacheURL,
                                                                   reloadWidgets: {}, now: { Fixtures.t0 }))
        XCTAssertEqual(restarted.snapshot, Fixtures.snapshot(), "data is on screen before the folder is read")
    }

    func testOwnerAndIncidentLists() async throws {
        let harness = CompanionHarness()
        let old = StatusSnapshot.Incident(id: UUID(), serverID: Fixtures.serverB, start: Fixtures.t0.addingTimeInterval(-7200),
                                          end: Fixtures.t0.addingTimeInterval(-6000), durationSec: 1200, lastMap: "x")
        let open = StatusSnapshot.Incident(id: UUID(), serverID: Fixtures.serverB, start: Fixtures.t0.addingTimeInterval(-300),
                                           end: nil, durationSec: nil, lastMap: nil)
        try harness.macWrites(Fixtures.snapshot(incidents: [old, open]))
        await harness.model.chooseFolder(Fixtures.syncFolder)
        XCTAssertEqual(harness.model.ownerServers.map(\.label), ["Mine"])
        XCTAssertEqual(harness.model.incidents(for: Fixtures.serverB), [open, old], "newest first")
        XCTAssertEqual(harness.model.incidents(for: Fixtures.serverA), [])
    }

    func testAFailedLiveQueryIsShownAndCanBeRepeatedByTheUser() async throws {
        let harness = CompanionHarness()
        try harness.macWrites(Fixtures.snapshot())
        await harness.model.chooseFolder(Fixtures.syncFolder)
        await harness.model.liveQuery(Fixtures.serverA)
        XCTAssertEqual(harness.model.liveQueries[Fixtures.serverA], .failed(.timedOut))
        XCTAssertEqual(harness.transport.packets.count, 1)
        await harness.model.liveQuery(Fixtures.serverA)
        XCTAssertEqual(harness.transport.packets.count, 2, "only another press sends again")
    }
}
