import AppKit
import SwiftUI
import XCTest
@testable import PlayerIdentity

/// Renders the v1.8 screens offscreen with fake data (no network) and writes PNG files.
/// Runs only when `PI_UI_EVIDENCE_DIR` is set (`TEST_RUNNER_PI_UI_EVIDENCE_DIR=… xcodebuild test`).
@MainActor
final class UIEvidenceTests: XCTestCase {
    private var directory: URL!
    private var language: String { Bundle.main.preferredLocalizations.first ?? "x" }

    override func setUp() async throws {
        guard let path = ProcessInfo.processInfo.environment["PI_UI_EVIDENCE_DIR"], !path.isEmpty else {
            throw XCTSkip("UI evidence is generated only on request")
        }
        directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// §33 share card with the real app icon (labels as part 2 would pass them).
    func testRenderShareCard() throws {
        var rect = CGRect(x: 0, y: 0, width: 256, height: 256)
        let icon = NSApplication.shared.applicationIconImage.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        let content = ShareCardContent(serverName: "Demo RPG | An intentionally very long demo server name 2026",
                                       hostPort: "play.example.com:27015", cid: "d9de0eb4419608a8423241430581e91c",
                                       playerName: "TestPlayer", dateText: "09.11.2026 13:45",
                                       labels: ShareCardLabels(title: "Cybokron Player Identity", server: "Server", cid: "CID",
                                                               player: "Player", date: "Date"),
                                       icon: icon)
        let png = try XCTUnwrap(ShareCardRenderer.png(content))
        try png.write(to: directory.appendingPathComponent("share-card.png"))
    }

    /// §33.1 AC-33.1.K: one card per DURUM / BAN TİPİ case in every app language (GoldSrc 48 and Source49, long
    /// names, the language's longest status/type texts); each PNG is checked and listed in `manifest.json`.
    func testRenderShareCardBanStates() throws {
        var rect = CGRect(x: 0, y: 0, width: 256, height: 256)
        let icon = NSApplication.shared.applicationIconImage.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        // AC-33.1.K: evidence/share-card/<language>/<case>.png + manifest.json
        let folder = directory.appendingPathComponent("share-card", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var results: [ShareCardEvidence.Result] = []
        for language in AppLanguage.allCases {
            let bundle = try XCTUnwrap(L10n.languageBundle(language.rawValue), language.rawValue)
            try L10n.$bundle.withValue(bundle) {
                for item in ShareCardEvidence.cases {
                    let content = ShareCardEvidence.content(item, icon: icon)
                    var (png, result) = try ShareCardEvidence.verify(content, case: item, language: language.rawValue,
                                                                     decodeQR: true)
                    let file = "\(language.rawValue)/\(item.name).png"
                    try FileManager.default.createDirectory(at: folder.appendingPathComponent(language.rawValue),
                                                            withIntermediateDirectories: true)
                    try png.write(to: folder.appendingPathComponent(file))
                    result.file = file
                    XCTAssertEqual(result.problems, [], file)
                    results.append(result)
                }
            }
        }
        XCTAssertEqual(results.count, AppLanguage.allCases.count * ShareCardEvidence.cases.count)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(results).write(to: folder.appendingPathComponent("manifest.json"))
    }

    /// §43 userconfig override warning (before/after removal) and the multi-source model list (fake fixtures).
    func testRenderOverrideAndModelCatalog() async throws {
        let env = try TestAppEnvironment()
        let data = env.valveDir.deletingLastPathComponent()
        for path in ["valve/models/player/gordon", "valve/models/player/barney", "valve_downloads/models/player/keyturk1",
                     "valve_downloads/models/player/keyturk2", "valve_downloads/models/player/tbo"] {
            try FileManager.default.createDirectory(at: data.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        try Data("sensitivity 3\nname \"Ezen Ad\"\n".utf8).write(to: env.valveDir.appendingPathComponent("userconfig.cfg"))
        let model = env.makeModel()
        await model.refresh().value
        XCTAssertTrue(model.hasConfigOverride)
        try render(ContentView(model: model), size: CGSize(width: 900, height: 1100), name: "v24-override-warning")

        await model.removeOverride()?.value
        XCTAssertFalse(model.hasConfigOverride)
        try render(ContentView(model: model), size: CGSize(width: 900, height: 1100), name: "v24-override-removed")

        let list = VStack(alignment: .leading, spacing: 6) {
            Text(L10n.text(.profileModel)).font(.headline)
            ForEach(model.modelOptions, id: \.value) { option in
                HStack {
                    Text(option.label)
                    Spacer()
                    Text(option.sourceTooltip ?? "").foregroundStyle(.secondary)
                }
            }
            Text(L10n.text(.profileModelServerNote)).font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        try render(list, size: CGSize(width: 640, height: 260), name: "v24-model-list")
        XCTAssertEqual(model.modelOptions.map(\.value), ["barney", "gordon", "keyturk1", "keyturk2", "tbo"])
    }

    func testRenderScreens() async throws {
        let env = try TestAppEnvironment()
        let clock = env.clock
        let udp = FakeUDPTransport(clock: clock, responder: FakeServer.scripted(
            info: FakeReply(bytes: A2SFixture.xash(), delay: 0.042)))
        let resolver = FakeAddressResolver(["play.example.test": .success([TestAddresses.v4("198.51.100.23")]),
                                            "down.example.test": .failure(.network)])
        let api = HTTPScript(defaultBody: #"{"tag_name":"v1.1.0","html_url":"https://github.com/ercanatay/player-identity/releases/tag/v1.1.0"}"#)
        let model = env.makeModel(udp: udp, resolver: resolver, updates: api, appVersion: "1.0")
        model.addServer(ServerDraft(label: "Demo RPG", host: "play.example.test"))
        model.addServer(ServerDraft(label: "Missing", host: "nx.example.test"))
        model.addServer(ServerDraft(label: "Offline DNS", host: "down.example.test"))
        await model.waitForResolutions()
        await model.refresh().value
        await model.checkForUpdates()?.value
        XCTAssertNotNil(model.availableUpdate)
        XCTAssertNotNil(model.servers.first?.banCheck?.info)

        try render(ContentView(model: model), size: CGSize(width: 900, height: 1100), name: "main")

        let ids = model.servers.map(\.id)
        let t0 = clock.now
        let entries = [
            HistoryEntry(ts: t0, kind: .refresh, new: "orange"),
            HistoryEntry(ts: t0.addingTimeInterval(60), kind: .banAppeared, serverID: ids[0], host: "play.example.test",
                         old: nil, new: "ipBanned"),
            HistoryEntry(ts: t0.addingTimeInterval(120), kind: .ipChanged, old: "203.0.113.7", new: "198.51.100.1"),
            HistoryEntry(ts: t0.addingTimeInterval(180), kind: .fixAttempt, serverID: ids[0], host: "play.example.test",
                         old: "203.0.113.7", new: "198.51.100.1", note: "resolved"),
            HistoryEntry(ts: t0.addingTimeInterval(240), kind: .banLifted, serverID: ids[0], host: "play.example.test",
                         old: "ipBanned", new: "cidOk"),
            HistoryEntry(ts: t0.addingTimeInterval(300), kind: .apply, new: "model=gina", note: "config.cfg"),
            HistoryEntry(ts: t0.addingTimeInterval(360), kind: .appUpdateAvailable, new: "1.1.0"),
        ]
        try render(HistoryView(model: model, fixedEntries: entries), size: CGSize(width: 900, height: 420), name: "history")
        try render(HistoryView(model: model, fixedEntries: entries, initialServerID: ids[0]),
                   size: CGSize(width: 900, height: 420), name: "history-filter-server")
        try render(HistoryView(model: model, fixedEntries: entries, initialKind: .identityChanged),
                   size: CGSize(width: 900, height: 420), name: "history-filter-empty")
        try render(HistoryView(model: model, fixedEntries: []), size: CGSize(width: 900, height: 420), name: "history-empty")

        let preview = AppModel.ApplyPreview(diffs: [
            ConfigFileDiff(file: .config, lines: [ConfigDiffLine(kind: .removed, number: 42, text: "model \"gordon\""),
                                                  ConfigDiffLine(kind: .added, number: 42, text: "model \"gina\""),
                                                  ConfigDiffLine(kind: .added, number: 87, text: "name \"Yeni Ad\"")]),
            ConfigFileDiff(file: .userconfig, lines: [ConfigDiffLine(kind: .removed, number: 3, text: "name \"Eski\""),
                                                      ConfigDiffLine(kind: .added, number: 3, text: "name \"Yeni Ad\"")]),
        ])
        try render(ApplyPreviewSheet(preview: preview, onWrite: {}, onCancel: {}), size: CGSize(width: 560, height: 420),
                   name: "diff")
        try render(SettingsView(model: model), size: CGSize(width: 320, height: 120), name: "settings")
    }

    func testRenderUpdateScreens() async throws {
        let env = try TestAppEnvironment()
        let paths = AppPaths(home: env.home)
        // A data backup with the supported schema, then a record this version cannot read → restore banner.
        try env.temp.write("home/Library/Application Support/tr.ercanatay.playeridentity/profile.json", #"{"schemaVersion":1}"#)
        try DataBackupStore(paths: paths, defaultsDomain: env.suiteName)
            .create(from: "1.1.0", to: "2.0.0", now: env.clock.now, defaults: env.defaults)
        try env.temp.write("home/Library/Application Support/tr.ercanatay.playeridentity/profile.json", #"{"schemaVersion":2}"#)

        let (json, files) = UpdateControllerTests.feed(["1.2.0", "1.1.0", "1.0.0"])
        let installed = try env.temp.makeDirectory("Applications").appendingPathComponent("PlayerIdentity.app")
        try UpdateFixture.makeApp(at: installed, bundleID: UpdateInstaller.bundleID, version: "1.1.0", marker: "old")
        let clock = env.clock
        var deps = AppDependencies(
            paths: paths, fileSystem: LocalFileSystem(), localIPProvider: FixedLocalIPProvider(addresses: []),
            publicIPClient: PublicIPClient(http: ScriptedHTTPClient(script: HTTPScript(defaultBody: nil))),
            snapshotStore: SnapshotStore(fileURL: paths.snapshotFile), defaults: env.defaults, now: { clock.now },
            udpTransport: FakeServer.healthy(clock: clock), gameProcessDetector: FakeGameDetector(),
            commandRunner: FakeCommandRunner(), sleeper: FakeSleeper(clock: clock), resolver: FakeAddressResolver())
        deps.updateHTTP = ScriptedHTTPClient(script: HTTPScript(defaultBody: json))
        deps.appVersion = "1.1.0"
        deps.installedApp = installed
        deps.updateDownloader = GatedDownloader(files: files)
        deps.relauncher = FakeRelauncher()
        deps.defaultsDomain = env.suiteName
        let model = AppModel(dependencies: deps)
        await model.checkForUpdates()?.value
        XCTAssertNotNil(model.updates.restoreOffer)
        XCTAssertEqual(model.availableUpdate?.version, "1.2.0")

        try render(ContentView(model: model), size: CGSize(width: 900, height: 1000), name: "update-banner")

        let newer = try XCTUnwrap(model.updates.history.first)
        let older = try XCTUnwrap(model.updates.history.last)
        try render(InstallConfirmSheet(updates: model.updates,
                                       request: UpdateController.InstallRequest(release: newer, change: .upgrade)),
                   size: CGSize(width: 520, height: 400), name: "update-confirm")
        let rich = AppRelease(version: newer.version, versionString: newer.versionString, tag: newer.tag,
                              pageURL: newer.pageURL, notes: Self.sampleNotes, publishedAt: newer.publishedAt,
                              zip: newer.zip, sums: newer.sums)
        try render(InstallConfirmSheet(updates: model.updates,
                                       request: UpdateController.InstallRequest(release: rich, change: .upgrade)),
                   size: CGSize(width: 520, height: 520), name: "update-confirm-notes")
        model.updates.request(older)
        let downgrade = try XCTUnwrap(model.updates.pendingInstall)
        try render(InstallConfirmSheet(updates: model.updates, request: downgrade),
                   size: CGSize(width: 520, height: 480), name: "downgrade-confirm")
        model.updates.cancelRequest()

        try render(UpdateSettingsView(updates: model.updates), size: CGSize(width: 600, height: 600), name: "settings-updates")

        // Install of 1.2.0 held at 42 % of the download → progress + cancel in Settings and in the banner.
        model.updates.request(newer, origin: .banner)
        let install = model.updates.confirmInstall()
        for _ in 0..<50 where model.updates.status != .downloading(0.42) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(model.updates.status, .downloading(0.42))
        try render(UpdateSettingsView(updates: model.updates), size: CGSize(width: 600, height: 600),
                   name: "settings-updates-progress")
        try render(UpdateBanner(updates: model.updates, update: try XCTUnwrap(model.availableUpdate)),
                   size: CGSize(width: 1000, height: 50), name: "update-banner-progress")
        model.updates.cancelInstall()
        await install?.value
        XCTAssertEqual(model.updates.status, .cancelled)
        XCTAssertEqual(UpdateFixture.marker(of: installed), "old")
    }

    /// v3.7 §59 ban list template picker and §60 menu bar quick CID (copied + clipboard failure).
    func testRenderBanTemplatesAndQuickCID() async throws {
        let env = try TestAppEnvironment()
        let pasteboard = RecordingPasteboard()
        let clock = env.clock
        let model = env.makeModel { deps in
            deps.pasteboard = pasteboard
            deps.sleeper = HoldingConfirmationSleeper(clock: clock)
        }
        model.addServer(ServerDraft(label: "Demo RPG", host: "198.51.100.10"))
        model.addServer(ServerDraft(label: "Deathmatch EU", host: "51.68.190.92"))
        model.addServer(ServerDraft(label: "Zombie TR", host: "51.68.190.93"))
        await model.refresh().value
        let ids = model.servers.map(\.id)
        let sourceBans = try XCTUnwrap(BanListPreset.preset(id: "sourcebans")).template
        XCTAssertNil(model.setBanListURL(sourceBans, for: ids[0]))
        try renderLocalized(size: CGSize(width: 620, height: 1250), name: "v37-banlist-template") {
            ServerDetailSheet(model: model, serverID: ids[0], onClose: {}, metrics: [], maxContentHeight: 1400)
        }
        try renderLocalized(size: CGSize(width: 620, height: 1250), name: "v37-banlist-invalid") {
            ServerDetailSheet(model: model, serverID: ids[1], onClose: {}, metrics: [], maxContentHeight: 1400,
                              banListDraft: "https://bans.example.com/search?q={cid} x")
        }

        model.menuBarEnabled = true
        model.selectedServerID = ids[1]
        XCTAssertTrue(model.menuBarCopy(.cid(ids[1])))
        try renderLocalized(size: CGSize(width: 420, height: 440), name: "v37-menubar-copied") {
            MenuBarEvidenceView(model: model)
        }
        pasteboard.fails = true
        XCTAssertFalse(model.menuBarCopy(.rawID))
        try renderLocalized(size: CGSize(width: 420, height: 440), name: "v37-menubar-copy-failed") {
            MenuBarEvidenceView(model: model)
        }
    }

    /// v3.7 §61 profiles: toolbar picker, Settings > Data profile list (normal and game running), add sheet.
    func testRenderProfiles() async throws {
        let env = try TestAppEnvironment()
        let game = FakeGameDetector(running: false)
        let model = env.makeModel(game: game)
        model.addServer(ServerDraft(label: "Demo RPG", host: "198.51.100.10"))
        await model.refresh().value
        model.save()
        XCTAssertNil(model.addProfile(name: "Turnuva", dataRoot: URL(fileURLWithPath: "/Users/demo/Games/Xash3D/Turnuva"),
                                      gamedir: "cstrike"))
        XCTAssertNil(model.addProfile(name: "LAN", dataRoot: URL(fileURLWithPath: "/Users/demo/Games/Xash3D/LAN"),
                                      gamedir: "cstrike"))
        XCTAssertNil(model.makeDefaultProfile(model.profiles[0].id))

        try renderLocalized(size: CGSize(width: 900, height: 52), name: "v37-profiles-toolbar") {
            HStack(spacing: 12) {
                ToolbarStatusView(model: model)
                Spacer()
                ProfilePickerMenu(model: model)
                ToolbarActionButtons(model: model)
            }
            .padding(.horizontal, 16)
            .background(Palette.window)
        }
        try renderLocalized(size: CGSize(width: 600, height: 340), name: "v37-profiles-settings") {
            SettingsPage {
                SettingsSection(title: L10n.text(.dataSectionTitle)) { ProfilesSettingsRows(model: model) }
            }
        }

        game.isRunning = true
        XCTAssertEqual(model.activateProfile(model.profiles[1].id), .gameRunning)
        try renderLocalized(size: CGSize(width: 600, height: 380), name: "v37-profiles-game-running") {
            SettingsPage {
                SettingsSection(title: L10n.text(.dataSectionTitle)) { ProfilesSettingsRows(model: model) }
            }
        }
        try renderLocalized(size: CGSize(width: 440, height: 240), name: "v37-profiles-add") {
            ProfileEditorSheet(model: model, mode: .add, onClose: {})
        }
    }

    /// v2.0 screens (§29–§33): groups + favorites + filter, notes/appeal, share card, menu bar, Settings > General.
    func testRenderV2Screens() async throws {
        let env = try TestAppEnvironment()
        let clock = env.clock
        let udp = FakeUDPTransport(clock: clock) { endpoint, packet in
            if endpoint.address == TestAddresses.v4("192.0.2.30") {
                return FakeServer.scripted(challenge: FakeReply(bytes: FakeServer.oob(0x6C, Array("You are banned".utf8))))(endpoint, packet)
            }
            return FakeServer.scripted(info: FakeReply(bytes: A2SFixture.xash(), delay: 0.031))(endpoint, packet)
        }
        let item = FakeLoginItem()
        item.registersAs = .requiresApproval
        let model = env.makeModel(udp: udp) { deps in
            deps.gameAppLocator = GameAppLocator(fileSystem: FakeDirectories(directories: ["/Applications/Xash3D-FWGS.app"]),
                                                 homeDirectory: URL(fileURLWithPath: "/Users/test"))
            deps.gameLaunchRunner = FakeGameLaunchRunner()
            deps.loginItem = item
        }
        model.addServer(ServerDraft(label: "Demo RPG", host: "192.0.2.10", group: "Europe", favorite: true))
        model.addServer(ServerDraft(label: "Deathmatch EU", host: "192.0.2.20", group: "Europe"))
        model.addServer(ServerDraft(label: "Zombie TR", host: "192.0.2.30", group: "Turkey"))
        model.addServer(ServerDraft(label: "LAN", host: "192.0.2.40"))
        model.addServer(ServerDraft(label: "Surf EU", host: "192.0.2.50", group: "Europe"))
        await model.refresh().value
        let ids = model.servers.map(\.id)
        model.setNote("Admin: discord.gg/example · ban 2026-11-01", for: ids[1])
        model.saveAppeal(Appeal(sentAt: clock.now.addingTimeInterval(-5 * 86_400), channel: .discord, status: .sent,
                                followUpAt: clock.now.addingTimeInterval(-86_400),
                                summary: "IP ban; new IP after router restart, CID unchanged."), for: ids[2])
        model.menuBarEnabled = true
        model.setLaunchAtLogin(true)

        try render(ContentView(model: model), size: CGSize(width: 1000, height: 1250), name: "v2-main")
        model.serverFilter.onlyBanned = true
        try render(ContentView(model: model), size: CGSize(width: 1000, height: 1000), name: "v2-filter-banned")
        model.serverFilter = ServerListFilter(onlyFavorites: true)
        try render(ContentView(model: model), size: CGSize(width: 1000, height: 1000), name: "v2-filter-favorites")
        model.serverFilter = ServerListFilter()

        var draft = ServerDraft(entry: model.servers[3])
        draft.group = "Asia"
        try render(ServerFormSheet(title: L10n.text(.serverEditTitle), confirmTitle: L10n.text(.actionOK),
                                   groups: model.serverGroups, draft: draft, onConfirm: { _ in }, onCancel: {}),
                   size: CGSize(width: 400, height: 330), name: "v2-server-form")
        try render(ServerDetailSheet(model: model, serverID: ids[2], onClose: {}),
                   size: CGSize(width: 560, height: 520), name: "v2-details")
        try render(ServerDetailSheet(model: model, serverID: ids[2], onClose: {},
                                     editingAppeal: AppealDraft(try XCTUnwrap(model.servers[2].appeal), now: clock.now)),
                   size: CGSize(width: 560, height: 680), name: "v2-appeal-form")
        let sharePreview = ShareCardPreview()
        await sharePreview.load { await model.shareCardContentWithHistory(for: ids[0], icon: nil) }
        try render(ShareCardSheet(model: model, serverID: ids[0], onClose: {}, preview: sharePreview),
                   size: CGSize(width: 640, height: 470), name: "v2-share-card")
        try render(MenuBarEvidenceView(model: model), size: CGSize(width: 420, height: 420), name: "v2-menubar")
        try render(GeneralSettingsView(model: model), size: CGSize(width: 600, height: 300), name: "v2-settings-general")
        item.fails = true
        model.setLaunchAtLogin(false)
        try render(GeneralSettingsView(model: model), size: CGSize(width: 600, height: 300), name: "v2-settings-general-error")

        let t0 = clock.now
        let entries = [
            HistoryEntry(ts: t0, kind: .appeal, serverID: ids[2], host: "192.0.2.30", old: nil, new: "sent", note: "discord"),
            HistoryEntry(ts: t0.addingTimeInterval(60), kind: .appeal, serverID: ids[2], host: "192.0.2.30",
                         old: "sent", new: "answered", note: "discord"),
            HistoryEntry(ts: t0.addingTimeInterval(120), kind: .appeal, serverID: ids[2], host: "192.0.2.30",
                         old: "answered", new: "accepted", note: "email"),
        ]
        try render(HistoryView(model: model, fixedEntries: entries, initialKind: .appeal),
                   size: CGSize(width: 900, height: 420), name: "v2-history-appeal")
    }

    /// v2.2 screens (§36–§41): interfaces/VPN, ban matrix + CSV, appeal timeline + postpone, ban list field,
    /// ping/player charts, diagnostics in Settings.
    func testRenderV22Screens() async throws {
        let env = try TestAppEnvironment()
        let clock = env.clock
        let udp = FakeUDPTransport(clock: clock) { endpoint, packet in
            switch endpoint.address {
            case TestAddresses.v4("192.0.2.30"):
                return FakeServer.scripted(challenge: FakeReply(bytes: FakeServer.oob(0x6C, Array("You are banned".utf8))))(endpoint, packet)
            case TestAddresses.v4("192.0.2.40"):
                return FakeServer.scripted(connect: FakeReply(bytes: FakeServer.oobText("errormsg\nKicked by plugin\n")))(endpoint, packet)
            default:
                return FakeServer.scripted(info: FakeReply(bytes: A2SFixture.xash(), delay: 0.031))(endpoint, packet)
            }
        }
        let records: [InterfaceRecord] = [
            InterfaceFixture.link("en0"), InterfaceFixture.v4("en0", "192.0.2.11"), InterfaceFixture.v6("en0", "2001:db8::10"),
            InterfaceFixture.link("en1", up: false), InterfaceFixture.v4("en1", "192.0.2.10", up: false),
            InterfaceFixture.link("utun4"), InterfaceFixture.v4("utun4", "10.8.0.2"),
            InterfaceFixture.link("bridge100"), InterfaceFixture.v4("bridge100", "192.0.2.64"),
        ]
        let model = env.makeModel(udp: udp) { deps in
            deps.interfaceReporter = InterfaceReporter(lister: FakeInterfaceLister(records), egress: FakeEgressRoute("utun4"))
        }
        model.addServer(ServerDraft(label: "Demo RPG", host: "192.0.2.10"))
        model.addServer(ServerDraft(label: "Zombie TR", host: "192.0.2.30"))
        model.addServer(ServerDraft(label: "Plugin EU", host: "192.0.2.40"))
        model.addServer(ServerDraft(label: "Surf, Classic", host: "192.0.2.50"))
        await model.refresh().value
        let ids = model.servers.map(\.id)
        XCTAssertEqual(model.interfaceReport?.isVPNActive, true)

        // Appeal with a timeline and a passed follow-up date; a ban list template.
        let sent = clock.now.addingTimeInterval(-6 * 86_400)
        model.saveAppeal(Appeal(sentAt: sent, channel: .discord, followUpAt: clock.now.addingTimeInterval(-86_400),
                                summary: "IP ban; CID unchanged."), for: ids[1])
        clock.advance(60)
        model.saveAppeal(try XCTUnwrap(model.servers[1].appeal?.moved(to: .answered)), for: ids[1])
        model.setBanListURL("https://panel.example.com/bans?q={cid}&ip={ip}", for: ids[1])

        try render(ContentView(model: model), size: CGSize(width: 1000, height: 1400), name: "v22-main")

        let history = [HistoryEntry(ts: clock.now, kind: .fixAttempt, serverID: ids[1], host: "192.0.2.30",
                                    old: "198.51.100.7", new: "198.51.23.9", note: "rangeBanned")]
        let rows = BanMatrix.rows(servers: model.servers, rangeBans: BanMatrix.rangeBans(from: history))
        try render(BanMatrixView(model: model, fixedRows: rows), size: CGSize(width: 900, height: 330), name: "v22-ban-matrix")
        try render(BanMatrixView(model: model, fixedRows: []), size: CGSize(width: 900, height: 200), name: "v22-ban-matrix-empty")
        try Data(CSV.encode(BanMatrixText.table(rows)).utf8)
            .write(to: directory.appendingPathComponent("v22-ban-matrix-\(language).csv"))

        // 24 h of samples every 30 minutes: ping wave, players, two offline checks.
        let samples: [MetricSample] = (0..<48).map { index in
            let ts = clock.now.addingTimeInterval(-Double(47 - index) * 1800)
            let offline = index == 20 || index == 21
            return MetricSample(ts: ts, serverID: ids[1], host: "192.0.2.30", online: !offline,
                                ping: offline ? nil : 35 + (index * 7) % 40, players: offline ? nil : 4 + (index * 5) % 22,
                                maxPlayers: 32, map: "zm_dust")
        }
        try render(ServerDetailSheet(model: model, serverID: ids[1], onClose: {}, metrics: samples, maxContentHeight: 1400),
                   size: CGSize(width: 620, height: 1250), name: "v22-details")
        try render(MetricsSection(samples: [], serverID: ids[0], now: clock.now).padding(20),
                   size: CGSize(width: 620, height: 130), name: "v22-metrics-empty")
        model.setBanListURL("", for: ids[2])
        try render(ServerDetailSheet(model: model, serverID: ids[2], onClose: {}, metrics: [], maxContentHeight: 1400),
                   size: CGSize(width: 620, height: 760), name: "v22-details-empty")
        try render(ServerDetailSheet(model: model, serverID: ids[2], onClose: {}, metrics: [], maxContentHeight: 1400,
                                     banListDraft: "http://panel.example.com/bans?q={steamid}"),
                   size: CGSize(width: 620, height: 760), name: "v22-banlist-invalid")
        try render(GeneralSettingsView(model: model), size: CGSize(width: 600, height: 480), name: "v22-settings-general")

        let zip = await model.diagnosticsArchive(appInfo: DiagnosticsAppInfo(version: "2.2.0", build: "22", osVersion: "Version 26.1",
                                                                            architecture: "arm64", language: language))
        try zip.write(to: directory.appendingPathComponent("v22-diagnostics-\(language).zip"))
    }

    private static let sampleNotes = """
    ## PlayerIdentity 2.2.1

    **Signing:** Developer ID, notarized.
    - Fixed `profile.json` migration
    - See [release page](https://github.com/ercanatay/player-identity)

    ### SHA-256
    ```
    shasum -a 256 PlayerIdentity-2.2.1-macos.zip
    ```
    """

    /// §42 watched servers: 🔔 switch + badge, "Watched only" filter + background note, detail section.
    func testRenderWatchScreens() async throws {
        let env = try TestAppEnvironment()
        let model = env.makeModel(udp: FakeUDPTransport(clock: env.clock, responder: FakeServer.scripted(
            info: FakeReply(bytes: A2SFixture.xash(), delay: 0.031))))
        model.addServer(ServerDraft(label: "Demo RPG", host: "192.0.2.10", favorite: true))
        model.addServer(ServerDraft(label: "Zombie TR", host: "192.0.2.30"))
        model.addServer(ServerDraft(label: "Surf EU", host: "192.0.2.50"))
        await model.refresh().value
        let ids = model.servers.map(\.id)
        model.setWatch(true, for: ids[0])
        model.setWatch(true, for: ids[1])

        try render(ContentView(model: model), size: CGSize(width: 1000, height: 1300), name: "watch-main")
        model.serverFilter = ServerListFilter(onlyWatched: true)
        try render(ContentView(model: model), size: CGSize(width: 1000, height: 1150), name: "watch-filter")
        model.serverFilter = ServerListFilter()
        try render(ServerDetailSheet(model: model, serverID: ids[1], onClose: {}, metrics: [], maxContentHeight: 1400),
                   size: CGSize(width: 620, height: 900), name: "watch-details")
        model.menuBarEnabled = true
        try render(ServerDetailSheet(model: model, serverID: ids[2], onClose: {}, metrics: [], maxContentHeight: 1400),
                   size: CGSize(width: 620, height: 860), name: "watch-details-off-menubar-on")
    }

    /// §44–§45: notification settings and a preview found in a downloads folder (fake fixture).
    func testRenderV25Screens() async throws {
        let env = try TestAppEnvironment()
        let data = env.valveDir.deletingLastPathComponent()
        let folder = data.appendingPathComponent("valve_downloads/models/player/keyturk1", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try BMPFixture.paletted(width: 164, height: 200).write(to: folder.appendingPathComponent("KEYTURK1.BMP"))
        try Data("name \"N\"\nmodel \"keyturk1\"\n".utf8).write(to: env.valveDir.appendingPathComponent("config.cfg"))
        let model = env.makeModel()
        await model.refresh().value
        await model.loadPreviews()?.value
        XCTAssertNotNil(model.preview(for: "keyturk1")?.image)
        model.quietHoursEnabled = true
        try render(GeneralSettingsView(model: model).padding(20), size: CGSize(width: 600, height: 560), name: "v25-settings-notifications")
        try render(ContentView(model: model), size: CGSize(width: 900, height: 1100), name: "v25-downloaded-preview")
    }

    /// §46 settings export / import: Data section, export sheet, import preview (merge / replace) and result.
    func testRenderV26Screens() async throws {
        L10n.setting = .tr
        defer { L10n.setting = .system }
        let env = try TestAppEnvironment()
        let model = env.makeModel()
        model.addServer(ServerDraft(label: "Demo RPG", host: "play.example.com", portText: "27015", group: "RPG", favorite: true))
        model.addServer(ServerDraft(label: "Yerel", host: "local.example.com", portText: "27016"))
        await model.refresh().value
        try render(GeneralSettingsView(model: model), size: CGSize(width: 600, height: 640), name: "v26-settings-data")
        try render(SettingsExportSheet(model: model) {}, size: CGSize(width: 460, height: 360), name: "v26-export-sheet")
        let rows = [ArchivedServer(label: "Demo RPG (yeni ad)", host: "play.example.com", port: 27015, group: "RPG"),
                    ArchivedServer(label: "Yeni sunucu", host: "new.example.com", port: 27015)]
        var settings = model.currentArchivedSettings()
        settings.dataRoot = "/Users/ornek/Library/Application Support"
        let parsed = ParsedSettingsArchive(archive: SettingsArchive(appVersion: "2.11.0", exportedAt: Date(), scope: .settingsAndServers,
                                                                    settings: settings, servers: rows),
                                           invalidSettings: 0, invalidServers: 1)
        let candidate = DataSettingsRow.ImportCandidate(fileName: "playeridentity-settings-20261110-101500.json", parsed: parsed)
        try render(SettingsImportSheet(model: model, candidate: candidate) {}, size: CGSize(width: 480, height: 470), name: "v26-import-preview")
        let result = SettingsImportSummary(added: 1, updated: 1, skipped: 1, settingsApplied: 12,
                                           backupFile: URL(fileURLWithPath: "/tmp/profile.json.appbak-20261110-101530"))
        try render(SettingsImportSheet(model: model, candidate: candidate, initialSummary: result) {},
                   size: CGSize(width: 480, height: 300), name: "v26-import-result")
    }

    /// Renders the same view once per language as `<name>-en.png` and `<name>-tr.png`.
    private func renderLocalized<V: View>(size: CGSize, name: String, @ViewBuilder _ view: () -> V) throws {
        defer { L10n.setting = .system }
        for language in [AppLanguageSetting.en, .tr] {
            L10n.setting = language
            try render(view(), size: size, name: name, language: language.rawValue)
        }
    }

    private func render<V: View>(_ view: V, size: CGSize, name: String, language override: String? = nil) throws {
        let hosting = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        hosting.frame = CGRect(origin: .zero, size: size)
        hosting.appearance = NSAppearance(named: .aqua) // deterministic light render (dark host paints white text on white)
        let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        for _ in 0..<20 {
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try png.write(to: directory.appendingPathComponent("\(name)-\(override ?? language).png"))
    }
}

/// Serves the checksum file immediately and holds the zip download at 42 % until cancelled.
private struct GatedDownloader: UpdateDownloading {
    let files: [URL: Data]

    func download(_ url: URL, to destination: URL, expectedSize: Int,
                  progress: @escaping @Sendable (Double) async -> Void) async throws {
        if url.lastPathComponent.hasSuffix(".zip") {
            await progress(0.42)
            try await Task.sleep(for: .seconds(60))
        }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (files[url] ?? Data()).write(to: destination)
    }
}

/// Fake sleeper that keeps the §60 "Copied" confirmation on screen while the evidence is rendered.
private struct HoldingConfirmationSleeper: Sleeping {
    let clock: TestClock

    func sleep(seconds: TimeInterval) async throws {
        if seconds == MenuBarCopyFeedback.confirmationDuration { try await Task.sleep(for: .seconds(30)) }
        try await FakeSleeper(clock: clock).sleep(seconds: seconds)
    }
}
