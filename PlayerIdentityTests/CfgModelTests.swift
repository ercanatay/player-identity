import XCTest
@testable import PlayerIdentity

/// §91 in the app model, the full backup, the folder sync and the CLI: no game, no network; temporary folders only.
@MainActor
final class CfgModelTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_793_000_000)

    private func bytes(_ text: String) -> [UInt8] { Array(text.utf8) }

    private func make(config: String = "// mine\r\nsensitivity 3\r\nrate 25000\r\nbind \"w\" \"+forward\"\r\nrcon_password \"hunter2\"\r\n",
                      running: Bool = false) async throws -> (TestAppEnvironment, AppModel, FakeGameDetector, URL) {
        let env = try TestAppEnvironment()
        let valve = env.valveDir
        try Data(bytes(config)).write(to: valve.appendingPathComponent("config.cfg"))
        let detector = FakeGameDetector(running: running)
        let model = env.makeModel(game: detector)
        model.gameTrackerEnabled = false
        await model.refresh().value
        XCTAssertEqual(model.selectedGamedir, "valve")
        return (env, model, detector, valve)
    }

    private func read(_ valve: URL, _ name: String = "config.cfg") throws -> String {
        String(decoding: try Data(contentsOf: valve.appendingPathComponent(name)), as: UTF8.self)
    }

    // MARK: snapshots, restore, game lock

    func testManualSnapshotRestoreAndTheHistory() async throws {
        let (env, model, _, valve) = try await make()
        let original = try read(valve)
        let created = try model.createCfgSnapshot().get()
        XCTAssertEqual(created.reason, .manual)
        XCTAssertEqual(model.cfgSnapshots.map(\.id), [created.id])
        // the game changes the file
        try Data(bytes("// mine\r\nsensitivity 9\r\nrate 25000\r\nbind \"w\" \"+back\"\r\nfps_max 60\r\n")).write(to: valve.appendingPathComponent("config.cfg"))
        // restore only sensitivity and the bind, through the preview's own ids
        let plan = try XCTUnwrap(model.cfgRestorePlan(snapshot: created.id))
        XCTAssertFalse(plan.changes.isEmpty)
        let diff = CfgDiff.semantic(old: model.cfgCurrentFiles(), new: try XCTUnwrap(model.cfgSnapshotFiles(created.id)))
        let chosen = Set(diff.filter { ["sensitivity", "w"].contains($0.key) }.map(\.id))
        let result = try model.restoreCfg(snapshot: created.id, keys: chosen).get()
        XCTAssertEqual(result.count, 2)
        XCTAssertNotNil(result.snapshotID)                                                                    // a preRestore snapshot came first
        XCTAssertEqual(model.cfgSnapshots.first?.reason, .preRestore)
        XCTAssertEqual(try read(valve), "// mine\r\nsensitivity 3\r\nrate 25000\r\nbind \"w\" \"+forward\"\r\nfps_max 60\r\n")   // fps_max stays
        XCTAssertEqual(try Data(contentsOf: valve.appendingPathComponent("config.cfg.appbak")).count > 0, true)
        await model.waitForHistory()
        let entry = try XCTUnwrap(env.historyStore.load().last { $0.kind == .cfgRestored })
        XCTAssertEqual(entry.new, "2")
        // everything back, byte for byte
        let all = try model.restoreCfg(snapshot: created.id).get()
        XCTAssertEqual(all.count, 2)                                                                          // fps_max (added since) and rcon_password (gone) differ
        XCTAssertEqual(try read(valve), original)
    }

    func testEveryWriteIsRefusedWhileTheGameRunsAndNothingChanges() async throws {
        let (env, model, detector, valve) = try await make()
        defer { _ = env }
        let created = try model.createCfgSnapshot().get()
        try Data(bytes("sensitivity 9\n")).write(to: valve.appendingPathComponent("config.cfg"))
        let before = try read(valve)
        let snapshotsBefore = model.cfgSnapshots.count
        let set = try model.addCfgSet(name: "S", entries: [CfgSetEntry(kind: .cvar, key: "sensitivity", value: "1")]).get()
        detector.isRunning = true
        model.refreshCfgState()
        XCTAssertTrue(model.cfgGameRunning)                                                                   // the yellow strip
        XCTAssertEqual(failureOf(model.restoreCfg(snapshot: created.id)), .gameRunning)
        XCTAssertEqual(failureOf(model.restoreCfg(snapshot: created.id, keys: ["config|cvar sensitivity"])), .gameRunning)
        XCTAssertEqual(failureOf(model.applyCfgSet(set)), .gameRunning)
        XCTAssertEqual(try read(valve), before)
        XCTAssertEqual(model.cfgSnapshots.count, snapshotsBefore)                                             // not even a snapshot
        XCTAssertFalse(FileManager.default.fileExists(atPath: valve.appendingPathComponent("config.cfg.appbak").path))
        // a manual backup only reads the game files: allowed while the game runs
        XCTAssertNoThrow(try model.createCfgSnapshot().get())
        detector.isRunning = false
        model.refreshCfgState()
        XCTAssertFalse(model.cfgGameRunning)
        XCTAssertNoThrow(try model.applyCfgSet(set).get())
        XCTAssertEqual(try read(valve), "sensitivity \"1\"\n")
    }

    private func failureOf<T>(_ result: Result<T, CfgWriteError>) -> CfgWriteError? {
        if case .failure(let error) = result { return error }
        return nil
    }

    func testChangeDetectedOnLaunchAndRefreshOncePerDay() async throws {
        let (env, model, _, valve) = try await make()
        XCTAssertEqual(model.detectCfgChanges()?.reason, .changeDetected)
        XCTAssertNil(model.detectCfgChanges())
        try Data(bytes("rate 1\n")).write(to: valve.appendingPathComponent("config.cfg"))
        XCTAssertNil(model.detectCfgChanges(), "one a day")
        env.clock.advance(24 * 3600 + 5)
        XCTAssertNotNil(model.detectCfgChanges())
        // the automatic call is off in tests (they call it themselves)
        XCTAssertFalse(AppDependencies.uiTesting().detectsCfgChanges)
    }

    // MARK: sets and profiles

    func testSetsCreateApplyAndLinkToAProfileWithoutApplyingByThemselves() async throws {
        let (env, model, _, valve) = try await make(config: "sensitivity 3\nbind w +forward\n")
        let created = model.addCfgSet(name: "Tournament", entries: [
            CfgSetEntry(kind: .cvar, key: "sensitivity", value: "2"), CfgSetEntry(kind: .cvar, key: "developer", value: "1"),
            CfgSetEntry(kind: .bind, key: "e", value: "+use")])
        let set = try created.get()
        XCTAssertEqual(CfgSetStore(fileURL: AppPaths(home: env.home).cfgSetsFile).load().count, 1)
        // rejected: a forbidden entry, an empty set
        if case .success = model.addCfgSet(name: "Bad", entries: [CfgSetEntry(kind: .bind, key: "F1", value: "say hi; quit")]) { XCTFail("forbidden") }
        if case .success = model.addCfgSet(name: "Empty", entries: []) { XCTFail("empty") }
        let plan = try model.cfgSetPlan(set).get()
        XCTAssertEqual(Set(plan.changedFiles), [.config, .userconfig])                                        // sensitivity/bind → config.cfg, developer → userconfig.cfg
        XCTAssertEqual(try read(valve), "sensitivity 3\nbind w +forward\n")                                   // the preview wrote nothing
        let outcome = try model.applyCfgSet(set).get()
        XCTAssertEqual(Set(outcome.changedFiles), [.config, .userconfig])
        XCTAssertEqual(try read(valve), "sensitivity \"2\"\nbind w +forward\nbind \"e\" \"+use\"\n")
        XCTAssertEqual(try read(valve, "userconfig.cfg"), "developer \"1\"\n")
        XCTAssertEqual(outcome.snapshot?.reason, .preWrite)
        // link to a profile: switching to it asks, and applies nothing
        XCTAssertNil(model.addProfile(name: "Second", dataRoot: nil, gamedir: "gearbox"))
        let other = try XCTUnwrap(model.profileList.profiles.first { $0.name == "Second" }?.id)
        model.linkCfgSet(set.id, toProfile: other)
        model.linkCfgSet(set.id, toProfile: model.profileList.activeID)
        XCTAssertEqual(model.cfgSets.first?.linkedProfileIDs.count, 2)
        model.linkCfgSet(nil, toProfile: model.profileList.activeID)
        XCTAssertEqual(model.cfgSets.first?.linkedProfileIDs, [other])
        let before = try read(valve)
        XCTAssertNil(model.activateProfile(other))
        XCTAssertEqual(model.pendingProfileCfgSet, set.id)                                                    // asked …
        XCTAssertEqual(try read(valve), before)                                                               // … nothing applied
        XCTAssertEqual(model.activeProfileCfgSet?.id, set.id)
        model.deleteCfgSet(id: set.id)
        XCTAssertTrue(model.cfgSets.isEmpty)
    }

    // MARK: sync, full backup

    func testConfigSetsSyncThroughAFolderButSnapshotsDoNot() async throws {
        let env = try TestAppEnvironment()
        let folder = env.temp.url.appendingPathComponent("shared", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let remote = CfgSet(name: "From the other Mac", entries: [CfgSetEntry(kind: .cvar, key: "rate", value: "20000")])
        var file = SyncFile(deviceID: "other", updatedAt: t0)
        file.cfgSets = [SyncRecord(id: remote.id, updatedAt: t0, deletedAt: nil, value: remote)]
        try SyncCoding.encode(file).write(to: FolderSyncEngine.fileURL(in: folder))
        let model = env.makeModel()
        model.addServer(ServerDraft(label: "A", host: "192.0.2.10"))
        model.save()
        let mine = try model.addCfgSet(name: "Mine", entries: [CfgSetEntry(kind: .cvar, key: "fps_max", value: "99")]).get()
        model.setSyncFolder(folder)
        await model.syncNow().value
        XCTAssertEqual(Set(model.cfgSets.map(\.id)), [mine.id, remote.id])
        guard case .file(let written) = SyncCoding.decode(try Data(contentsOf: FolderSyncEngine.fileURL(in: folder))) else { return XCTFail() }
        XCTAssertEqual(Set(written.live.cfgSets.keys), [mine.id, remote.id])
        XCTAssertNil(try? String(contentsOf: FolderSyncEngine.fileURL(in: folder)).range(of: "cfg-snapshots"))   // snapshots never go into the sync file
        // older files without sets decode, files without sets stay in the old shape
        XCTAssertFalse(String(decoding: try SyncCoding.encode(SyncFile(deviceID: "a", updatedAt: t0)), as: UTF8.self).contains("cfgSets"))
        // two Macs edit the same set: the newer wins
        var edited = remote
        edited.name = "Renamed"
        var a = SyncFile(deviceID: "a", updatedAt: t0); a.cfgSets = [SyncRecord(id: remote.id, updatedAt: t0, deletedAt: nil, value: remote)]
        var b = SyncFile(deviceID: "b", updatedAt: t0.addingTimeInterval(60)); b.cfgSets = [SyncRecord(id: remote.id, updatedAt: t0.addingTimeInterval(60), deletedAt: nil, value: edited)]
        XCTAssertEqual(FolderSyncMerge.merge(local: a, remote: b).file.live.cfgSets[remote.id]?.name, "Renamed")
    }

    func testFullBackupCarriesSetsAndSnapshotsAndRestoresThem() async throws {
        let temp = try TempDirectory()
        let paths = AppPaths(home: temp.url)
        let snapshot = Snapshot(savedAt: t0, gamedir: "valve", dataRoot: paths.defaultDataRoot.path, displayName: "N", model: "gordon", rawID: "0",
                                identitySource: "x", network: NetworkInfo(publicIP: "203.0.113.7", lanIPs: [], checkedAt: t0), servers: [])
        try SnapshotStore(fileURL: paths.snapshotFile).save(snapshot)
        let set = CfgSet(name: "Set", entries: [CfgSetEntry(kind: .cvar, key: "rate", value: "25000")])
        try CfgSetStore(fileURL: paths.cfgSetsFile).save([set])
        let stamp = t0
        let snaps = CfgSnapshotStore(root: paths.cfgSnapshotsDirectory, profile: "P1", gamedir: "valve", now: { stamp })
        let info = try snaps.create(reason: .manual, files: [.config: bytes("rate 1\r\nrcon_password \"hunter2\"\r\n"), .autoexec: bytes("echo hi\n")])
        let store = FullBackupStore(paths: paths, appVersion: "2.33.0")
        let archive = try store.archive(kind: .manual, now: t0)
        XCTAssertTrue(archive.manifest.files.map(\.name).contains("cfg-sets.json"))
        XCTAssertTrue(archive.manifest.files.map(\.name).contains("cfg-snapshots.json"))
        guard case .success(let parsed) = FullBackupParser.parse(archive.data) else { return XCTFail("parse") }
        // restore into another home: the folder and the file come back
        let other = try TempDirectory()
        let otherPaths = AppPaths(home: other.url)
        try FullBackupStore(paths: otherPaths, appVersion: "2.33.0").restore(parsed)
        XCTAssertEqual(CfgSetStore(fileURL: otherPaths.cfgSetsFile).load(), [set])
        let copy = CfgSnapshotStore(root: otherPaths.cfgSnapshotsDirectory, profile: "P1", gamedir: "valve")
        XCTAssertEqual(copy.list().map(\.id), [info.id])
        XCTAssertEqual(try copy.read(info.id)[.config], bytes("rate 1\r\nrcon_password \"hunter2\"\r\n"))
        XCTAssertEqual(try copy.read(info.id)[.autoexec], bytes("echo hi\n"))
        // a restore over existing snapshots replaces the folder as it replaces files
        _ = try snaps.create(reason: .preWrite, files: [.config: bytes("newer\n")])
        try FullBackupStore(paths: paths, appVersion: "2.33.0").restore(parsed)
        XCTAssertEqual(snaps.list().map(\.id), [info.id])
        // a damaged bundle entry is refused
        XCTAssertFalse(CfgSnapshotStore.isValidBundle(Data("{}".utf8)))
    }

    // MARK: CLI (§91.8)

    private func cli(running: Bool = false, config: String = "// c\nsensitivity 3\nrate 25000\nbind w +forward\nrcon_password \"hunter2\"\n") throws -> (CLIContext, URL, TempDirectory) {
        let temp = try TempDirectory()
        let paths = AppPaths(home: temp.url)
        let valve = paths.defaultDataRoot.appendingPathComponent("valve", isDirectory: true)
        try FileManager.default.createDirectory(at: valve, withIntermediateDirectories: true)
        try Data(bytes(config)).write(to: valve.appendingPathComponent("config.cfg"))
        let snapshot = Snapshot(savedAt: t0, gamedir: "valve", dataRoot: paths.defaultDataRoot.path, displayName: "N", model: "gordon", rawID: "0",
                                identitySource: "x", network: NetworkInfo(publicIP: "203.0.113.7", lanIPs: [], checkedAt: t0), servers: [])
        try SnapshotStore(fileURL: paths.snapshotFile).save(snapshot)
        let clock = TestClock(t0)
        var context = CLIContext(version: "2.33.0", build: "65", paths: paths, environment: [:], fileSystem: LocalFileSystem(),
                                 resolver: FakeAddressResolver(), udpTransport: FakeServer.healthy(clock: clock), now: { clock.now })
        context.gameProcessDetector = FakeGameDetector(running: running)
        context.defaultsSuite = "CfgModelTests-unused"
        return (context, valve, temp)
    }

    func testCLIParsing() {
        XCTAssertEqual(CLIParser.parse(["cfg", "snapshot", "--json"]), .success(.cfg(.snapshot, json: true)))
        XCTAssertEqual(CLIParser.parse(["cfg", "list"]), .success(.cfg(.list, json: false)))
        XCTAssertEqual(CLIParser.parse(["cfg", "diff", "a"]), .success(.cfg(.diff(a: "a", b: nil), json: false)))
        XCTAssertEqual(CLIParser.parse(["cfg", "diff", "a", "current"]), .success(.cfg(.diff(a: "a", b: "current"), json: false)))
        XCTAssertEqual(CLIParser.parse(["cfg", "restore", "id1", "--keys", "sensitivity,w", "--yes"]),
                       .success(.cfg(.restore(id: "id1", keys: ["sensitivity", "w"], yes: true), json: false)))
        XCTAssertEqual(CLIParser.parse(["cfg", "restore", "id1"]), .success(.cfg(.restore(id: "id1", keys: nil, yes: false), json: false)))
        XCTAssertEqual(CLIParser.parse(["cfg", "sets", "list"]), .success(.cfg(.setsList, json: false)))
        XCTAssertEqual(CLIParser.parse(["cfg", "sets", "apply", "Tournament", "--yes"]), .success(.cfg(.setsApply(name: "Tournament", yes: true), json: false)))
        for bad in [["cfg"], ["cfg", "frob"], ["cfg", "list", "--yes"], ["cfg", "snapshot", "x"], ["cfg", "diff"], ["cfg", "diff", "a", "b", "c"], ["cfg", "restore"],
                    ["cfg", "restore", "id", "--keys", ","], ["cfg", "sets"], ["cfg", "sets", "apply"], ["cfg", "sets", "list", "--yes"], ["cfg", "list", "--keys", "a"],
                    ["status", "--keys", "a"]] {
            guard case .failure = CLIParser.parse(bad) else { return XCTFail("\(bad) must be refused") }
        }
    }

    func testCLISnapshotListDiffRestoreAndMasking() async throws {
        let (context, valve, temp) = try cli()
        let home = temp.url
        let first = await CLIRunner.run(arguments: ["cfg", "snapshot", "--json"], context: context)
        XCTAssertEqual(first.exitCode, 0, first.stderr)
        let snapshotID = try XCTUnwrap(((JSONSerialization.jsonObject(with: Data(first.stdout.utf8)) as? [String: Any])?["snapshot"] as? [String: Any])?["id"] as? String)
        let list = await CLIRunner.run(arguments: ["cfg", "list"], context: context)
        XCTAssertTrue(list.stdout.contains(snapshotID))
        try Data(bytes("// c\nsensitivity 9\nrate 25000\nrcon_password \"changed\"\nfps_max 60\n")).write(to: valve.appendingPathComponent("config.cfg"))
        let diff = await CLIRunner.run(arguments: ["cfg", "diff", snapshotID], context: context)
        XCTAssertEqual(diff.exitCode, 0)
        XCTAssertTrue(diff.stdout.contains("sensitivity: 3 → 9"))
        XCTAssertTrue(diff.stdout.contains("bind w"))
        XCTAssertTrue(diff.stdout.contains("rcon_password: •••• → ••••"))
        XCTAssertFalse(diff.stdout.contains("hunter2") || diff.stdout.contains("changed\""))
        let json = await CLIRunner.run(arguments: ["cfg", "diff", snapshotID, "current", "--json"], context: context)
        XCTAssertFalse(json.stdout.contains("hunter2"))
        // restore without --yes: a preview only
        let preview = await CLIRunner.run(arguments: ["cfg", "restore", snapshotID, "--keys", "sensitivity"], context: context)
        XCTAssertEqual(preview.exitCode, 0)
        XCTAssertTrue(preview.stdout.contains("Preview only"))
        XCTAssertEqual(String(decoding: try Data(contentsOf: valve.appendingPathComponent("config.cfg")), as: UTF8.self).contains("sensitivity 9"), true)
        // with --yes: only that key; a backup and the history entry
        let done = await CLIRunner.run(arguments: ["cfg", "restore", snapshotID, "--keys", "sensitivity", "--yes", "--json"], context: context)
        XCTAssertEqual(done.exitCode, 0, done.stderr)
        XCTAssertEqual(String(decoding: try Data(contentsOf: valve.appendingPathComponent("config.cfg")), as: UTF8.self),
                       "// c\nsensitivity 3\nrate 25000\nrcon_password \"changed\"\nfps_max 60\n")
        XCTAssertTrue(FileManager.default.fileExists(atPath: valve.appendingPathComponent("config.cfg.appbak").path))
        XCTAssertTrue(HistoryStore(fileURL: AppPaths(home: home).historyFile).load().contains { $0.kind == .cfgRestored })
        let unknown = await CLIRunner.run(arguments: ["cfg", "restore", snapshotID, "--keys", "nosuchkey", "--yes"], context: context)
        XCTAssertEqual(unknown.exitCode, 2)
        let missing = await CLIRunner.run(arguments: ["cfg", "restore", "20000101-000000", "--yes"], context: context)
        XCTAssertEqual(missing.exitCode, 2)
    }

    func testCLIExitsFiveWhileTheGameRunsAndSetsApplyOnlyWithYes() async throws {
        let (running, valveRunning, tempRunning) = try cli(running: true)
        defer { _ = tempRunning }
        let setStore = CfgSetStore(fileURL: running.snapshotURL.deletingLastPathComponent().appendingPathComponent("cfg-sets.json"))
        try setStore.save([CfgSet(name: "Tournament", entries: [CfgSetEntry(kind: .cvar, key: "sensitivity", value: "1"), CfgSetEntry(kind: .cvar, key: "developer", value: "1")])])
        let snapshotRunning = await CLIRunner.run(arguments: ["cfg", "snapshot"], context: running)
        XCTAssertEqual(snapshotRunning.exitCode, 0)                                                            // reading is fine
        let id = try XCTUnwrap(snapshotRunning.stdout.split(separator: " ").last.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) })
        let before = try Data(contentsOf: valveRunning.appendingPathComponent("config.cfg"))
        for arguments in [["cfg", "restore", id, "--yes"], ["cfg", "sets", "apply", "Tournament", "--yes"]] {
            let refused = await CLIRunner.run(arguments: arguments, context: running)
            XCTAssertEqual(refused.exitCode, 5, "\(arguments)")
        }
        XCTAssertEqual(try Data(contentsOf: valveRunning.appendingPathComponent("config.cfg")), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: valveRunning.path), ["config.cfg"])
        // not running: the preview first, then --yes
        let (free, valve, tempFree) = try cli()
        defer { _ = tempFree }
        try CfgSetStore(fileURL: free.snapshotURL.deletingLastPathComponent().appendingPathComponent("cfg-sets.json"))
            .save([CfgSet(name: "Tournament", entries: [CfgSetEntry(kind: .cvar, key: "sensitivity", value: "1"), CfgSetEntry(kind: .cvar, key: "developer", value: "1")])])
        let list = await CLIRunner.run(arguments: ["cfg", "sets", "list"], context: free)
        XCTAssertTrue(list.stdout.contains("Tournament"))
        let preview = await CLIRunner.run(arguments: ["cfg", "sets", "apply", "tournament"], context: free)
        XCTAssertEqual(preview.exitCode, 0)
        XCTAssertTrue(preview.stdout.contains("Preview only"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: valve.path), ["config.cfg"])
        let applied = await CLIRunner.run(arguments: ["cfg", "sets", "apply", "Tournament", "--yes"], context: free)
        XCTAssertEqual(applied.exitCode, 0, applied.stderr)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: valve.path)), ["config.cfg", "config.cfg.appbak", "userconfig.cfg"])
        XCTAssertTrue(String(decoding: try Data(contentsOf: valve.appendingPathComponent("userconfig.cfg")), as: UTF8.self).contains("developer \"1\""))
        let none = await CLIRunner.run(arguments: ["cfg", "sets", "apply", "Nope", "--yes"], context: free)
        XCTAssertEqual(none.exitCode, 2)
    }
}
