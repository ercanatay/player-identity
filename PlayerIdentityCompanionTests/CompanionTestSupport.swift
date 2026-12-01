import Foundation
import XCTest
import PlayerIdentityShared

/// In-memory file system that records every call. The sync folder and the companion's own containers live in it side by
/// side, so a test can prove that no write ever targets the sync folder (§95.7-1).
final class RecordingFileSystem: CompanionFileSystem, @unchecked Sendable {
    private let lock = NSLock()
    private var contents: [String: Data] = [:]
    private var readLog: [URL] = []
    private var writeLog: [URL] = []
    private var failingReads: Set<String> = []

    var reads: [URL] { lock.withLock { readLog } }
    var writes: [URL] { lock.withLock { writeLog } }

    func writes(under folder: URL) -> [URL] {
        writes.filter { $0.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/") || $0.standardizedFileURL == folder.standardizedFileURL }
    }

    /// Test setup only (the Mac's side); not recorded as a write of the companion.
    func place(_ data: Data?, at url: URL) {
        lock.withLock { contents[url.standardizedFileURL.path] = data }
    }

    func failReads(at url: URL) {
        lock.withLock { _ = failingReads.insert(url.standardizedFileURL.path) }
    }

    func stored(at url: URL) -> Data? { lock.withLock { contents[url.standardizedFileURL.path] } }

    func read(_ url: URL) throws -> Data? {
        try lock.withLock {
            readLog.append(url)
            if failingReads.contains(url.standardizedFileURL.path) { throw CocoaError(.fileReadNoPermission) }
            return contents[url.standardizedFileURL.path]
        }
    }

    func write(_ data: Data, to url: URL) throws {
        lock.withLock {
            writeLog.append(url)
            contents[url.standardizedFileURL.path] = data
        }
    }
}

/// Bookmarks are the folder path; access calls are counted.
final class FakeFolderAccess: FolderAccess, @unchecked Sendable {
    private let lock = NSLock()
    private var started = 0
    private var stopped = 0
    private var staleFlag = false
    private var resolveFailure = false

    var isStale: Bool {
        get { lock.withLock { staleFlag } }
        set { lock.withLock { staleFlag = newValue } }
    }
    var resolveFails: Bool {
        get { lock.withLock { resolveFailure } }
        set { lock.withLock { resolveFailure = newValue } }
    }
    var startCount: Int { lock.withLock { started } }
    var stopCount: Int { lock.withLock { stopped } }

    func bookmark(for folder: URL) throws -> Data { Data(("bookmark:" + folder.path).utf8) }

    func resolve(_ bookmark: Data) throws -> (url: URL, isStale: Bool) {
        let text = String(decoding: bookmark, as: UTF8.self)
        guard !resolveFails, text.hasPrefix("bookmark:") else { throw CocoaError(.fileNoSuchFile) }
        return (URL(fileURLWithPath: String(text.dropFirst("bookmark:".count)), isDirectory: true), isStale)
    }

    func startAccessing(_ folder: URL) -> Bool {
        lock.withLock { started += 1 }
        return true
    }

    func stopAccessing(_ folder: URL) { lock.withLock { stopped += 1 } }
}

final class MemoryPreferences: CompanionPreferences, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    func data(forKey key: String) -> Data? { lock.withLock { values[key] } }
    func set(_ data: Data?, forKey key: String) { lock.withLock { values[key] = data } }
}

final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) { current = start }

    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

/// UDP without a network: records every session and packet; `responder` decides the replies to each packet.
final class FakeDatagramTransport: DatagramTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var openLog: [String] = []
    private var packetLog: [[UInt8]] = []
    let clock: MutableClock
    /// Seconds a reply takes (the clock moves by it).
    let latency: TimeInterval
    let responder: @Sendable ([UInt8]) -> [[UInt8]]

    init(clock: MutableClock, latency: TimeInterval = 0.042, responder: @escaping @Sendable ([UInt8]) -> [[UInt8]] = { _ in [] }) {
        self.clock = clock
        self.latency = latency
        self.responder = responder
    }

    var opened: [String] { lock.withLock { openLog } }
    var packets: [[UInt8]] { lock.withLock { packetLog } }

    func open(host: String, port: UInt16) throws -> any DatagramSession {
        lock.withLock { openLog.append("\(host):\(port)") }
        return Session(transport: self)
    }

    fileprivate func record(_ packet: [UInt8]) { lock.withLock { packetLog.append(packet) } }

    final class Session: DatagramSession, @unchecked Sendable {
        private let lock = NSLock()
        private let transport: FakeDatagramTransport
        private var inbox: [[UInt8]] = []

        init(transport: FakeDatagramTransport) { self.transport = transport }

        func send(_ packet: [UInt8]) throws {
            transport.record(packet)
            let replies = transport.responder(packet)
            lock.withLock { inbox.append(contentsOf: replies) }
        }

        func receive(timeout: TimeInterval) async throws -> [UInt8]? {
            let next: [UInt8]? = lock.withLock { inbox.isEmpty ? nil : inbox.removeFirst() }
            if let next {
                transport.clock.advance(transport.latency)
                return next
            }
            transport.clock.advance(timeout)
            return nil
        }

        func close() {}
    }
}

enum Fixtures {
    static let t0 = Date(timeIntervalSince1970: 1_793_001_000)   // 2026-10-26T07:50:00Z
    static let syncFolder = URL(fileURLWithPath: "/fake/iCloud Drive/PlayerIdentity", isDirectory: true)
    static let cacheURL = URL(fileURLWithPath: "/fake/AppGroup/widget-status.json")
    static let serverA = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
    static let serverB = UUID(uuidString: "22222222-2222-4222-8222-222222222222")!
    static let serverC = UUID(uuidString: "33333333-3333-4333-8333-333333333333")!

    static func server(_ id: UUID, _ label: String, verdict: String?, owner: Bool = false, players: Int? = 5, maxPlayers: Int? = 16,
                       cid: String? = "0123456789abcdef0123456789abcdef", map: String? = "de_dust2") -> StatusSnapshot.Server {
        .init(id: id, label: label, host: "192.0.2.30", port: 27015, lastCheck: t0.addingTimeInterval(-720), verdict: verdict, cid: cid,
              players: players, maxPlayers: maxPlayers, map: map, watched: true, owner: owner)
    }

    static func snapshot(writtenAt: Date = t0, servers: [StatusSnapshot.Server]? = nil, waits: [StatusSnapshot.Wait] = [],
                         incidents: [StatusSnapshot.Incident] = [], quality: [String: StatusSnapshot.Quality] = [:]) -> StatusSnapshot {
        StatusSnapshot(writtenAt: writtenAt, appVersion: "3.0.0",
                       servers: servers ?? [server(serverA, "Night", verdict: "cidOk"), server(serverB, "Mine", verdict: "cidBanned", owner: true)],
                       waits: waits, ownerIncidents: incidents, quality: quality)
    }
}

/// A model on fakes, with the folder already chosen (unless `choose` is false).
@MainActor
struct CompanionHarness {
    let files = RecordingFileSystem()
    let folders = FakeFolderAccess()
    let preferences = MemoryPreferences()
    let clock = MutableClock(Fixtures.t0)
    let transport: FakeDatagramTransport
    let model: CompanionModel
    let reloads = Counter()

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func increment() { lock.withLock { count += 1 } }
    }

    init(cacheURL: URL? = Fixtures.cacheURL, responder: @escaping @Sendable ([UInt8]) -> [[UInt8]] = { _ in [] }) {
        transport = FakeDatagramTransport(clock: clock, responder: responder)
        let clock = clock
        let reloads = reloads
        let deps = CompanionDependencies(files: files, folders: folders, preferences: preferences,
                                         query: ServerQuery(transport: transport, now: { clock.now }),
                                         widgetCacheURL: cacheURL, reloadWidgets: { reloads.increment() }, now: { clock.now })
        model = CompanionModel(deps: deps)
    }

    var snapshotURL: URL { SnapshotReader.snapshotURL(in: Fixtures.syncFolder) }

    /// The Mac writes the snapshot (test setup, not the companion).
    func macWrites(_ snapshot: StatusSnapshot) throws {
        files.place(try snapshot.encoded(), at: snapshotURL)
    }
}

enum CompanionTestBundle {
    static var bundle: Bundle { Bundle(for: BundleToken.self) }

    /// The `<lang>.lproj` of the companion catalog copied into the test bundle.
    static func language(_ code: String) -> Bundle {
        guard let path = bundle.path(forResource: code, ofType: "lproj"), let lproj = Bundle(path: path) else {
            fatalError("missing \(code).lproj in the test bundle")
        }
        return lproj
    }

    /// A folder copied into the test bundle for the source scans.
    static func folder(_ name: String) -> URL {
        bundle.resourceURL!.appendingPathComponent(name, isDirectory: true)   // the folder's own name (folder reference)
    }

    private final class BundleToken {}
}
