import XCTest
@testable import PlayerIdentity
import PlayerIdentityShared

/// Records every write of the sync folder access (and can make them fail).
final class RecordingSyncAccess: SyncFolderAccessing, @unchecked Sendable {
    private let lock = NSLock()
    private let inner = LocalSyncFolderAccess()
    private var written: [URL] = []
    private var failing = false
    var writes: [URL] { lock.withLock { written } }
    var failsWrites: Bool {
        get { lock.withLock { failing } }
        set { lock.withLock { failing = newValue } }
    }

    func state(of folder: URL) -> SyncFolderState { inner.state(of: folder) }
    func read(_ url: URL) throws -> Data? { try inner.read(url) }
    func move(_ source: URL, to destination: URL) throws { try inner.move(source, to: destination) }
    func writeAtomically(_ data: Data, to url: URL) throws {
        if lock.withLock({ failing }) { throw CocoaError(.fileWriteNoPermission) }
        lock.withLock { written.append(url) }
        try inner.writeAtomically(data, to: url)
    }
}

/// §95.3 / §95.7 (1–3, Mac side): `status-snapshot.json` for the iPhone companion.
@MainActor
final class StatusSnapshotTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_793_001_000)

    private func snapshotFile(_ folder: URL) -> URL { StatusSnapshotWriter.url(in: folder) }

    private func make(access: RecordingSyncAccess = RecordingSyncAccess(), withFolder: Bool = true,
                      configure: (inout AppDependencies) -> Void = { _ in }) throws -> (TestAppEnvironment, AppModel, URL, RecordingSyncAccess) {
        let env = try TestAppEnvironment()
        let model = env.makeModel { deps in
            deps.syncFolderAccess = access
            configure(&deps)
        }
        model.gameTrackerEnabled = false
        model.addServer(ServerDraft(label: "Night", host: "192.0.2.30"))
        model.save()
        let folder = env.temp.url.appendingPathComponent("shared", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if withFolder { model.setSyncFolder(folder) }
        return (env, model, folder, access)
    }

    // MARK: schema (§95.7-2)

    func testSchemaRoundTripAndWrittenAtFormat() throws {
        let id = UUID()
        let snapshot = StatusSnapshot(
            writtenAt: t0, appVersion: "2.35.0",
            servers: [.init(id: id, label: "Night", host: "192.0.2.30", port: 27015, lastCheck: t0, verdict: "cidBanned", cid: "0123456789abcdef0123456789abcdef",
                            players: 5, maxPlayers: 16, map: "de_dust", watched: true, owner: false)],
            waits: [.init(id: UUID(), serverID: id, label: "Night", host: "192.0.2.30", port: 27015, startedAt: t0, needSlots: 2, players: 16, maxPlayers: 16, map: "x")],
            ownerIncidents: [.init(id: UUID(), serverID: id, start: t0, end: t0.addingTimeInterval(60), durationSec: 60, lastMap: "x")],
            quality: [id.uuidString: .init(ts: t0, verdict: "good", lossPct: 0, jitterMs: 4, durationSec: 30)])
        let data = try snapshot.encoded()
        XCTAssertEqual(try StatusSnapshot.decode(data), snapshot)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["schemaVersion", "writtenAt", "appVersion", "servers", "waits", "ownerIncidents", "quality"])
        XCTAssertEqual(object["schemaVersion"] as? Int, 1)
        let written = try XCTUnwrap(object["writtenAt"] as? String)
        XCTAssertNotNil(written.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$"#, options: .regularExpression), written)
        XCTAssertEqual(written, "2026-10-26T07:50:00Z")
        let server = try XCTUnwrap((object["servers"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(server.keys), ["id", "label", "host", "port", "lastCheck", "verdict", "cid", "players", "maxPlayers", "map", "watched", "owner"])
        // optional fields are simply absent
        let bare = StatusSnapshot(writtenAt: t0, appVersion: "x", servers: [.init(id: id, label: "L", host: "h", port: 1, lastCheck: nil, verdict: nil, cid: nil,
                                                                                    players: nil, maxPlayers: nil, map: nil, watched: false, owner: false)],
                                  waits: [], ownerIncidents: [], quality: [:])
        let bareServer = try XCTUnwrap(((try JSONSerialization.jsonObject(with: bare.encoded()) as? [String: Any])?["servers"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(bareServer.keys), ["id", "label", "host", "port", "watched", "owner"])
    }

    func testBuilderKeepsTheLastTenOwnerOutagesAndTheNewestQuality() throws {
        let mine = ServerEntry(label: "Mine", host: "192.0.2.40", cid: "aa", watch: true, owner: true)
        let other = ServerEntry(label: "Other", host: "192.0.2.41", cid: "bb", note: "private note")
        let gold = ServerEntry(label: "Gold", host: "192.0.2.42", cid: "legacy")
        var incidents: [OwnerIncident] = []
        for index in 0..<14 {
            incidents.append(OwnerIncident(id: UUID(), serverID: mine.id, start: t0.addingTimeInterval(TimeInterval(index * 100)), end: nil, durationSec: nil,
                                           lastMap: nil, lastPlayers: nil, confirmedLocalOnline: true))
        }
        incidents.append(OwnerIncident(id: UUID(), serverID: other.id, start: t0, end: nil, durationSec: nil, lastMap: nil, lastPlayers: nil, confirmedLocalOnline: true))
        let layer = LayerStats(sent: 30, recv: 30, late: 0, lossPct: 1.5, min: 30, avg: 41, median: 40, p95: 50, max: 70, jitter: 4, spikes: 0)
        let record = QualityRecord(ts: t0, serverID: mine.id, host: mine.host, port: 27015, durationSec: 30, iface: "wifi",
                                   layers: QualityLayers(gateway: nil, icmp: nil, a2s: layer), verdict: .fair, hint: nil)
        let wait = SlotWait(id: UUID(), serverID: other.id, label: "Other", host: other.host, port: 27015, settings: SlotWaitSettings(slots: 2), startedAt: t0)
        let snapshot = StatusSnapshotBuilder.make(StatusSnapshotInput(
            now: t0, appVersion: "2.35.0",
            servers: [.init(entry: mine, currentCID: "cc", cidNotApplicable: false), .init(entry: other, currentCID: nil, cidNotApplicable: false),
                      .init(entry: gold, currentCID: "dd", cidNotApplicable: true)],
            waits: [wait], incidents: incidents, quality: [mine.id: record]))
        XCTAssertEqual(snapshot.ownerIncidents.count, 10)
        XCTAssertTrue(snapshot.ownerIncidents.allSatisfy { $0.serverID == mine.id }, "only owner servers")
        XCTAssertEqual(snapshot.ownerIncidents.first?.start, t0.addingTimeInterval(1300), "newest first")
        XCTAssertEqual(snapshot.servers.map(\.cid), ["cc", "bb", nil], "the row's CID first, then the saved one; none for GoldSrc 48")
        XCTAssertEqual(snapshot.servers.map(\.owner), [true, false, false])
        XCTAssertEqual(snapshot.servers[0].watched, true)
        XCTAssertEqual(snapshot.quality[mine.id.uuidString]?.verdict, "fair")
        XCTAssertEqual(snapshot.quality[mine.id.uuidString]?.lossPct, 1.5)
        XCTAssertEqual(snapshot.waits.first?.needSlots, 2)
        let text = String(decoding: try snapshot.encoded(), as: UTF8.self)
        XCTAssertFalse(text.contains("private note"))
    }

    // MARK: nothing private (§95.7-2)

    func testTheFileHoldsNoRawIdentityAddressNoteOrPath() async throws {
        let (env, model, folder, _) = try make()
        let id = model.servers[0].id
        // a note with secrets and a saved appeal: neither may travel
        model.setNote("secret-note-xyz 203.0.113.7 /Users/someone/file", for: id)
        await model.refresh().value
        await model.waitForStatusSnapshot()
        let url = snapshotFile(folder)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        let text = try String(contentsOf: url, encoding: .utf8)
        let lowered = text.lowercased()
        for secret in ["10331c2dce4c91db",                      // the raw identity of the test environment
                       "203.0.113.7",                           // the user's public IP
                       "192.0.2.10",                            // the user's LAN IP
                       "secret-note-xyz", "/users/", NSUserName().lowercased(), env.home.path.lowercased(), env.temp.url.path.lowercased(),
                       "rawid", "publicip", "lanip", "\"note\"", "appeal", "xash_id", "profile.json"] {
            XCTAssertFalse(lowered.contains(secret), secret)
        }
        let snapshot = try StatusSnapshot.decode(Data(text.utf8))
        XCTAssertEqual(snapshot.servers.first?.host, "192.0.2.30", "the server's address is the server's, not the user's")
        XCTAssertEqual(snapshot.appVersion, model.appVersion)
        XCTAssertEqual(snapshot.servers.count, 1)
    }

    // MARK: write rules (§95 Mac side)

    func testNothingIsWrittenWithoutASyncFolder() async throws {
        let access = RecordingSyncAccess()
        let (env, model, folder, _) = try make(access: access, withFolder: false)
        XCTAssertNil(model.syncFolder)
        let due1 = await model.writeStatusSnapshotIfDue().value
        XCTAssertEqual(due1, .noFolder)
        await model.refresh().value
        XCTAssertTrue(access.writes.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshotFile(folder).path))
        XCTAssertFalse(Self.files(named: StatusSnapshot.fileName, under: env.temp.url), "not even somewhere else")
        // a folder that vanished is not re-created
        let gone = env.temp.url.appendingPathComponent("gone", isDirectory: true)
        let writer = StatusSnapshotWriter(access: access)
        let snapshot = StatusSnapshotBuilder.make(StatusSnapshotInput(now: t0, appVersion: "x", servers: [], waits: [], incidents: [], quality: [:]))
        XCTAssertEqual(writer.write(snapshot, to: gone), .noFolder)
        XCTAssertEqual(writer.write(snapshot, to: nil), .noFolder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: gone.path))
    }

    nonisolated private static func files(named name: String, under root: URL) -> Bool {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return false }
        while let item = enumerator.nextObject() as? URL {
            if item.lastPathComponent == name { return true }
        }
        return false
    }

    func testAtMostOneWriteInThirtySeconds() async throws {
        let access = RecordingSyncAccess()
        let (env, model, folder, _) = try make(access: access)
        await model.waitForStatusSnapshot()
        let url = snapshotFile(folder)
        let statusWrites = { access.writes.filter { $0.lastPathComponent == StatusSnapshot.fileName }.count }
        XCTAssertEqual(statusWrites(), 1, "choosing the folder writes once")
        let first = try String(contentsOf: url, encoding: .utf8)
        let started = env.clock.now
        env.clock.advance(10)
        await model.refresh().value                                   // a check round, 10 s later
        await model.waitForStatusSnapshot()
        XCTAssertEqual(env.clock.now.timeIntervalSince(started), 10, accuracy: 1, "the refresh itself must not move the clock")
        XCTAssertEqual(model.lastStatusSnapshotOutcome, .throttled)
        XCTAssertEqual(statusWrites(), 1)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), first, "the file did not change")
        env.clock.advance(19)                                         // 29 s in total
        let due2 = await model.writeStatusSnapshotIfDue().value
        XCTAssertEqual(due2, .throttled)
        env.clock.advance(2)                                          // 31 s
        let due3 = await model.writeStatusSnapshotIfDue().value
        XCTAssertEqual(due3, .written)
        XCTAssertEqual(statusWrites(), 2)
        XCTAssertNotEqual(try String(contentsOf: url, encoding: .utf8), first, "writtenAt moved")
        XCTAssertEqual(StatusSnapshot.minInterval, 30)
        XCTAssertTrue(StatusSnapshotWriter.isDue(last: nil, now: t0))
        XCTAssertFalse(StatusSnapshotWriter.isDue(last: t0, now: t0.addingTimeInterval(29.9)))
        XCTAssertTrue(StatusSnapshotWriter.isDue(last: t0, now: t0.addingTimeInterval(30)))
    }

    func testChecksWaitsAndOwnerOutagesTriggerTheWriter() async throws {
        let access = RecordingSyncAccess()
        let (env, model, folder, _) = try make(access: access)
        let id = model.servers[0].id
        let decode = { try StatusSnapshot.decode(Data(contentsOf: self.snapshotFile(folder))) }
        env.clock.advance(40)
        await model.refresh().value
        await model.waitForStatusSnapshot()
        let afterRefresh = try decode()
        XCTAssertEqual(afterRefresh.writtenAt, env.clock.now, "a check round wrote it")
        XCTAssertNotNil(afterRefresh.servers.first?.verdict)
        XCTAssertNotNil(afterRefresh.servers.first?.lastCheck)
        env.clock.advance(40)
        if case .started = model.startSlotWait(for: id) {} else { return XCTFail("the wait must start") }
        await model.waitForStatusSnapshot()
        let afterWait = try decode()
        XCTAssertEqual(afterWait.waits.count, 1, "a wait change wrote it")
        XCTAssertEqual(afterWait.waits.first?.serverID, id)
        env.clock.advance(40)
        model.cancelSlotWait(for: id)
        await model.waitForStatusSnapshot()
        XCTAssertEqual(try decode().waits.count, 0)
        model.endAllSlotWaitsForQuit()
    }

    func testTheWriteIsAtomicAndTheOnlyFileItAdds() throws {
        let temp = try TempDirectory()
        let folder = temp.url.appendingPathComponent("shared", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let access = RecordingSyncAccess()
        let snapshot = StatusSnapshotBuilder.make(StatusSnapshotInput(now: t0, appVersion: "x", servers: [], waits: [], incidents: [], quality: [:]))
        XCTAssertEqual(StatusSnapshotWriter(access: access).write(snapshot, to: folder), .written)
        XCTAssertEqual(StatusSnapshotWriter(access: access).write(snapshot, to: folder), .written)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [StatusSnapshot.fileName], "no temporary file is left, nothing else is created")
        XCTAssertEqual(access.writes, [StatusSnapshotWriter.url(in: folder), StatusSnapshotWriter.url(in: folder)])
        // atomic = `writeAtomically` (temporary file + rename); the folder holds no leftover temporary file
        let tmp = folder.appendingPathComponent(".\(StatusSnapshot.fileName).tmp")
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmp.path))
    }

    func testAWriteErrorIsLoggedOnceAndNeverSpams() async throws {
        let access = RecordingSyncAccess()
        let (env, model, _, _) = try make(access: access)
        await model.waitForStatusSnapshot()
        access.failsWrites = true
        for _ in 0..<4 {
            env.clock.advance(31)
            if case .failed = await model.writeStatusSnapshotIfDue().value {} else { XCTFail("must fail") }
        }
        let entries = model.errorLog.entries.filter { $0.message.contains("statusSnapshot") }
        XCTAssertEqual(entries.count, 1, "one log line while it keeps failing")
        XCTAssertEqual(entries.first?.area, .sync)
        // a failed write is not retried inside 30 s either
        let due4 = await model.writeStatusSnapshotIfDue().value
        XCTAssertEqual(due4, .throttled)
        access.failsWrites = false
        env.clock.advance(31)
        let due5 = await model.writeStatusSnapshotIfDue().value
        XCTAssertEqual(due5, .written)
        access.failsWrites = true
        env.clock.advance(31)
        _ = await model.writeStatusSnapshotIfDue().value
        XCTAssertEqual(model.errorLog.entries.filter { $0.message.contains("statusSnapshot") }.count, 2, "logged again after a success")
    }

    /// Live evidence (skipped unless `PI_LIVE_STATUS_DIR` is set): a model in a temporary home with a temporary sync folder.
    func testLiveWriterEvidence() async throws {
        guard let path = ProcessInfo.processInfo.environment["PI_LIVE_STATUS_DIR"], !path.isEmpty else { throw XCTSkip("PI_LIVE_STATUS_DIR is not set") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        let sync = dir.appendingPathComponent("sync", isDirectory: true)
        try FileManager.default.createDirectory(at: sync, withIntermediateDirectories: true)
        let env = try TestAppEnvironment()
        let model = env.makeModel()
        model.gameTrackerEnabled = false
        model.addServer(ServerDraft(label: "Night Server", host: "192.0.2.30"))
        model.addServer(ServerDraft(label: "Second", host: "192.0.2.31"))
        model.save()
        model.setNote("private note 203.0.113.7", for: model.servers[0].id)
        var log: [String] = []
        model.setSyncFolder(sync)
        await model.waitForStatusSnapshot()
        log.append("choose folder -> \(String(describing: model.lastStatusSnapshotOutcome!))")
        env.clock.advance(31)
        await model.refresh().value
        await model.waitForStatusSnapshot()
        log.append("refresh +31s -> \(String(describing: model.lastStatusSnapshotOutcome!))")
        for second in [5, 10, 20] {
            env.clock.advance(Double(second))
            let outcome = await model.writeStatusSnapshotIfDue().value
            log.append("trigger +\(second)s -> \(outcome)")
        }
        env.clock.advance(10)
        let last = await model.writeStatusSnapshotIfDue().value
        log.append("trigger +45s since the write -> \(last)")
        try log.joined(separator: "\n").write(to: dir.appendingPathComponent("throttle.txt"), atomically: true, encoding: .utf8)
    }

    func testRemovingTheSyncFolderStopsWriting() async throws {
        let access = RecordingSyncAccess()
        let (env, model, folder, _) = try make(access: access)
        await model.waitForStatusSnapshot()
        let before = access.writes.filter { $0.lastPathComponent == StatusSnapshot.fileName }.count
        model.removeSyncFolder()
        env.clock.advance(60)
        await model.refresh().value
        await model.waitForStatusSnapshot()
        XCTAssertEqual(access.writes.filter { $0.lastPathComponent == StatusSnapshot.fileName }.count, before)
        XCTAssertTrue(FileManager.default.fileExists(atPath: snapshotFile(folder).path), "the old file stays as it is")
    }
}
