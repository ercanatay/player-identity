import Foundation

// MARK: - §94 Server owner mode: data

/// §94.3 / §94.4 settings of the owner monitoring. Sampling 30–300 s (60), outage after 2–10 failed checks (3).
struct OwnerSettings: Sendable, Equatable {
    static let intervalRange = 30...300
    static let thresholdRange = 2...10
    /// §94.4 an outage ends after this many successful checks in a row.
    static let recoverThreshold = 2
    static let highPingRange = 50...2000
    static let emptyHoursRange = 1...72
    static let maxServers = 10

    var interval = 60
    var failThreshold = 3
    /// §94.4 "5-minute p95 above the limit" (on by default, 200 ms) and "no players for N hours" (off by default).
    var highPingEnabled = true
    var highPingMs = 200
    var emptyEnabled = false
    var emptyHours = 6
    /// §94.5 "Owner alerts ignore quiet hours" (off by default: quiet hours hold the alerts back).
    var ignoreQuietHours = false
    /// §94.7 leave `host:port` out of the status page.
    var hideAddress = false

    var clamped: OwnerSettings {
        var copy = self
        copy.interval = Swift.min(Swift.max(interval, Self.intervalRange.lowerBound), Self.intervalRange.upperBound)
        copy.failThreshold = Swift.min(Swift.max(failThreshold, Self.thresholdRange.lowerBound), Self.thresholdRange.upperBound)
        copy.highPingMs = Swift.min(Swift.max(highPingMs, Self.highPingRange.lowerBound), Self.highPingRange.upperBound)
        copy.emptyHours = Swift.min(Swift.max(emptyHours, Self.emptyHoursRange.lowerBound), Self.emptyHoursRange.upperBound)
        return copy
    }

    /// Time without a sample after which the stretch counts as "no measurement" (asleep / app closed).
    var gapThreshold: TimeInterval { Swift.max(3 * TimeInterval(interval), 180) }
}

/// What one A2S_INFO query told.
struct OwnerProbe: Sendable, Equatable {
    var ok: Bool
    var ping: Int?
    var players: Int?
    var maxPlayers: Int?
    var map: String?

    static let silent = OwnerProbe(ok: false)

    init(ok: Bool, ping: Int? = nil, players: Int? = nil, maxPlayers: Int? = nil, map: String? = nil) {
        self.ok = ok
        self.ping = ping
        self.players = players
        self.maxPlayers = maxPlayers
        self.map = map
    }

    /// From a sample that the normal checks wrote (the watch / refresh queries).
    init(sample: MetricSample) {
        self.init(ok: sample.online, ping: sample.ping, players: sample.players, maxPlayers: sample.maxPlayers, map: sample.map)
    }
}

/// §94.3 one line of `owner-metrics.jsonl`: the 5-minute summary of the checks of a server.
struct OwnerSummary: Codable, Sendable, Equatable {
    static let bucketSeconds: TimeInterval = 300

    var ts: Date
    var serverID: UUID
    var samples: Int
    var okSamples: Int
    var pingMin: Int?
    var pingAvg: Double?
    var pingMax: Int?
    var playersAvg: Double?
    var playersMax: Int?
    var maps: [String: Int]
}

/// §94.4 one line of `owner-incidents.jsonl`.
struct OwnerIncident: Codable, Sendable, Equatable, Identifiable {
    var id: UUID
    var serverID: UUID
    var start: Date
    var end: Date?
    var durationSec: Int?
    var lastMap: String?
    var lastPlayers: Int?
    var confirmedLocalOnline: Bool

    var isOpen: Bool { end == nil }
}

/// §94.4 a stretch that is "no measurement": the Mac slept, the app was closed, or the user's own connection was down.
/// Not an outage and not counted in the uptime. One line of `owner-gaps.jsonl`.
struct OwnerGap: Codable, Sendable, Equatable, Identifiable {
    enum Reason: String, Codable, Sendable { case sleep, closed, local }

    var id: UUID
    var serverID: UUID
    var start: Date
    var end: Date
    var reason: Reason
}

// MARK: - files

extension AppPaths {
    /// §94.3 `owner-metrics.jsonl` (5-minute summaries, 90 days).
    var ownerMetricsFile: URL {
        snapshotFile.deletingLastPathComponent().appendingPathComponent("owner-metrics.jsonl", isDirectory: false)
    }

    /// §94.4 `owner-incidents.jsonl`.
    var ownerIncidentsFile: URL {
        snapshotFile.deletingLastPathComponent().appendingPathComponent("owner-incidents.jsonl", isDirectory: false)
    }

    /// §94.4 `owner-gaps.jsonl` (the stretches without a measurement).
    var ownerGapsFile: URL {
        snapshotFile.deletingLastPathComponent().appendingPathComponent("owner-gaps.jsonl", isDirectory: false)
    }
}

/// One JSON object per line; unreadable lines are skipped; a rewrite is atomic.
struct OwnerJSONLStore<Item: Codable & Sendable>: Sendable {
    let fileURL: URL

    func load() -> [Item] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        return Self.decode(data)
    }

    static func decode(_ data: Data) -> [Item] {
        let decoder = HistoryCoding.makeDecoder()
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(Item.self, from: Data($0)) }
    }

    func append(_ items: [Item]) throws {
        guard !items.isEmpty else { return }
        let encoder = HistoryCoding.makeEncoder()
        var payload = Data()
        for item in items {
            payload.append(try encoder.encode(item))
            payload.append(UInt8(ascii: "\n"))
        }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            try payload.write(to: fileURL, options: .atomic)
            return
        }
        let handle = try FileHandle(forUpdating: fileURL)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        if size > 0 {
            try handle.seek(toOffset: size - 1)
            if try handle.read(upToCount: 1) != Data([UInt8(ascii: "\n")]) { payload.insert(UInt8(ascii: "\n"), at: 0) }
            try handle.seekToEnd()
        }
        try handle.write(contentsOf: payload)
    }

    func rewrite(_ items: [Item]) throws {
        let encoder = HistoryCoding.makeEncoder()
        var payload = Data()
        for item in items {
            payload.append(try encoder.encode(item))
            payload.append(UInt8(ascii: "\n"))
        }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try payload.write(to: fileURL, options: .atomic)
    }
}

/// §94.3 the three owner files together.
struct OwnerStore: Sendable {
    /// 90 days.
    static let maxAge: TimeInterval = 90 * 24 * 60 * 60

    let summaries: OwnerJSONLStore<OwnerSummary>
    let incidents: OwnerJSONLStore<OwnerIncident>
    let gaps: OwnerJSONLStore<OwnerGap>

    init(paths: AppPaths) {
        summaries = OwnerJSONLStore(fileURL: paths.ownerMetricsFile)
        incidents = OwnerJSONLStore(fileURL: paths.ownerIncidentsFile)
        gaps = OwnerJSONLStore(fileURL: paths.ownerGapsFile)
    }

    /// The files next to a `profile.json` (the CLI's `PLAYERIDENTITYCTL_SNAPSHOT`).
    init(directory: URL) {
        summaries = OwnerJSONLStore(fileURL: directory.appendingPathComponent("owner-metrics.jsonl", isDirectory: false))
        incidents = OwnerJSONLStore(fileURL: directory.appendingPathComponent("owner-incidents.jsonl", isDirectory: false))
        gaps = OwnerJSONLStore(fileURL: directory.appendingPathComponent("owner-gaps.jsonl", isDirectory: false))
    }

    /// Writes a new or changed incident (a closed one replaces its open line).
    func save(incident: OwnerIncident) throws {
        var all = incidents.load()
        if let index = all.firstIndex(where: { $0.id == incident.id }) {
            all[index] = incident
            try incidents.rewrite(all)
        } else {
            try incidents.append([incident])
        }
    }

    /// §94.3 drops what is older than 90 days; a file is rewritten only when something goes.
    @discardableResult
    func prune(now: Date) -> Int {
        let cutoff = now.addingTimeInterval(-Self.maxAge)
        var removed = 0
        let allSummaries = summaries.load()
        let keptSummaries = allSummaries.filter { $0.ts >= cutoff }
        if keptSummaries.count != allSummaries.count {
            try? summaries.rewrite(keptSummaries)
            removed += allSummaries.count - keptSummaries.count
        }
        let allIncidents = incidents.load()
        let keptIncidents = allIncidents.filter { ($0.end ?? $0.start) >= cutoff }
        if keptIncidents.count != allIncidents.count {
            try? incidents.rewrite(keptIncidents)
            removed += allIncidents.count - keptIncidents.count
        }
        let allGaps = gaps.load()
        let keptGaps = allGaps.filter { $0.end >= cutoff }
        if keptGaps.count != allGaps.count {
            try? gaps.rewrite(keptGaps)
            removed += allGaps.count - keptGaps.count
        }
        return removed
    }
}

// MARK: - §94.4 outage state machine

/// One server's outage detection. Pure logic: the caller gives the time, the query result and (only when an outage
/// would be announced) the answer of the "is my own internet up" check.
///
/// - 3 failed checks in a row (2–10) → the local internet is checked (§85.4 ipify): down → no outage, the stretch is a
///   gap "no measurement (your connection)"; up → the outage starts at the first failure.
/// - A gap longer than three intervals (Mac asleep, app closed) is "no measurement": no outage, out of the uptime; an
///   open outage ends at the last measurement (without the "back" alert).
/// - 2 successful checks in a row end an outage.
@MainActor
final class OwnerTracker {
    enum Event: Equatable {
        case incidentStarted(OwnerIncident)
        case incidentEnded(OwnerIncident, interrupted: Bool)
        case highPing(p95: Int)
        case emptyServer(hours: Int)
        case gap(OwnerGap)
        case summaries([OwnerSummary])
    }

    private struct Accumulator {
        var samples = 0
        var ok = 0
        var pingSum = 0
        var pingCount = 0
        var pingMin: Int?
        var pingMax: Int?
        var playersSum = 0
        var playersCount = 0
        var playersMax: Int?
        var maps: [String: Int] = [:]
    }

    /// Samples closer than this to the previous one are the same moment (a manual refresh next to a timer round).
    static let minSpacing: TimeInterval = 5

    let serverID: UUID
    private let makeID: () -> UUID
    private(set) var incident: OwnerIncident?
    /// The newest measurement (`nil` until the first one); a longer silence than the settings allow is a gap.
    var lastSampleAt: Date?
    /// Why the next gap happened (the app sets `.sleep` when the Mac went to sleep).
    var nextGapReason = OwnerGap.Reason.closed
    private(set) var lastOK: Bool?
    private(set) var lastProbe: OwnerProbe?

    private var consecutiveFails = 0
    private var consecutiveOK = 0
    private var firstOKOfRun: Date?
    private var pending: [(ts: Date, probe: OwnerProbe)] = []
    private var buckets: [Date: Accumulator] = [:]
    private var recentPings: [(ts: Date, ping: Int)] = []
    private var highPingActive = false
    private var emptySince: Date?
    private var emptyAlerted = false

    init(serverID: UUID, makeID: @escaping () -> UUID = { UUID() }) {
        self.serverID = serverID
        self.makeID = makeID
    }

    /// One check result. `localOnline` is asked only when an outage is about to be announced.
    func observe(_ probe: OwnerProbe, at now: Date, settings: OwnerSettings,
                 localOnline: () async -> Bool) async -> [Event] {
        var events: [Event] = []
        if let last = lastSampleAt {
            if now.timeIntervalSince(last) < Self.minSpacing { return [] }
            if now.timeIntervalSince(last) > settings.gapThreshold { events += closeGap(from: last, to: now) }
        }
        nextGapReason = .closed
        lastSampleAt = now
        lastProbe = probe
        lastOK = probe.ok

        if probe.ok {
            commitPending()
            commit(now, probe)
            consecutiveFails = 0
            consecutiveOK += 1
            if consecutiveOK == 1 { firstOKOfRun = now }
            if var open = incident, consecutiveOK >= OwnerSettings.recoverThreshold {
                let end = firstOKOfRun ?? now
                open.end = end
                open.durationSec = Swift.max(0, Int(end.timeIntervalSince(open.start).rounded()))
                incident = nil
                events.append(.incidentEnded(open, interrupted: false))
            }
            events += qualityEvents(probe, at: now, settings: settings)
        } else {
            consecutiveOK = 0
            firstOKOfRun = nil
            if incident != nil {
                commit(now, probe)                       // the outage is confirmed: more failures just count
            } else {
                pending.append((now, probe))
                consecutiveFails += 1
                if consecutiveFails >= settings.failThreshold {
                    if await localOnline() {
                        let first = pending.first?.ts ?? now
                        let opened = OwnerIncident(id: makeID(), serverID: serverID, start: first, end: nil, durationSec: nil,
                                                   lastMap: lastGoodMap, lastPlayers: lastGoodPlayers, confirmedLocalOnline: true)
                        incident = opened
                        commitPending()
                        events.append(.incidentStarted(opened))
                    } else {
                        // Our own connection is down: nobody can tell about the server; these checks never happened.
                        let start = pending.first?.ts ?? now
                        events.append(.gap(OwnerGap(id: makeID(), serverID: serverID, start: start, end: now, reason: .local)))
                        pending = []
                        consecutiveFails = 0
                    }
                }
            }
        }
        let finished = drain(now: now)
        if !finished.isEmpty { events.append(.summaries(finished)) }
        return events
    }

    /// The finished 5-minute buckets, or all of them (even a partial one) when the app quits or the Mac sleeps.
    func flush() -> [OwnerSummary] { drain(now: .distantFuture) }

    /// The incident that was open when the app went away: ended at the last measurement.
    func interruptOpenIncident(at end: Date) -> OwnerIncident? {
        guard var open = incident else { return nil }
        open.end = Swift.max(end, open.start)
        open.durationSec = Swift.max(0, Int((open.end ?? open.start).timeIntervalSince(open.start).rounded()))
        incident = nil
        return open
    }

    // MARK: details

    private var lastGoodMap: String?
    private var lastGoodPlayers: Int?

    private func closeGap(from last: Date, to now: Date) -> [Event] {
        var events: [Event] = []
        pending = []
        consecutiveFails = 0
        consecutiveOK = 0
        firstOKOfRun = nil
        recentPings = []
        emptySince = nil
        highPingActive = false
        if let open = interruptOpenIncident(at: last) { events.append(.incidentEnded(open, interrupted: true)) }
        events.append(.gap(OwnerGap(id: makeID(), serverID: serverID, start: last, end: now, reason: nextGapReason)))
        return events
    }

    private func qualityEvents(_ probe: OwnerProbe, at now: Date, settings: OwnerSettings) -> [Event] {
        var events: [Event] = []
        if let ping = probe.ping {
            recentPings.append((now, ping))
            recentPings.removeAll { now.timeIntervalSince($0.ts) > OwnerSummary.bucketSeconds }
            if settings.highPingEnabled, recentPings.count >= 3 {
                let p95 = Self.percentile95(recentPings.map(\.ping))
                if p95 > settings.highPingMs {
                    if !highPingActive { highPingActive = true; events.append(.highPing(p95: p95)) }
                } else {
                    highPingActive = false
                }
            } else if !settings.highPingEnabled {
                highPingActive = false
            }
        }
        if let players = probe.players {
            if players == 0 {
                if emptySince == nil { emptySince = now }
                if settings.emptyEnabled, !emptyAlerted, let since = emptySince,
                   now.timeIntervalSince(since) >= TimeInterval(settings.emptyHours) * 3600 {
                    emptyAlerted = true
                    events.append(.emptyServer(hours: settings.emptyHours))
                }
            } else {
                emptySince = nil
                emptyAlerted = false
            }
        }
        return events
    }

    static func percentile95(_ values: [Int]) -> Int {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let index = Swift.min(sorted.count - 1, Swift.max(0, Int((0.95 * Double(sorted.count)).rounded(.up)) - 1))
        return sorted[index]
    }

    private func commitPending() {
        for item in pending { commit(item.ts, item.probe) }
        pending = []
    }

    private func commit(_ ts: Date, _ probe: OwnerProbe) {
        let bucket = Date(timeIntervalSince1970: (ts.timeIntervalSince1970 / OwnerSummary.bucketSeconds).rounded(.down) * OwnerSummary.bucketSeconds)
        var acc = buckets[bucket] ?? Accumulator()
        acc.samples += 1
        if probe.ok {
            acc.ok += 1
            if let ping = probe.ping {
                acc.pingSum += ping
                acc.pingCount += 1
                acc.pingMin = acc.pingMin.map { Swift.min($0, ping) } ?? ping
                acc.pingMax = acc.pingMax.map { Swift.max($0, ping) } ?? ping
            }
            if let players = probe.players {
                acc.playersSum += players
                acc.playersCount += 1
                acc.playersMax = acc.playersMax.map { Swift.max($0, players) } ?? players
                lastGoodPlayers = players
            }
            if let map = probe.map, !map.isEmpty {
                acc.maps[map, default: 0] += 1
                lastGoodMap = map
            }
        }
        buckets[bucket] = acc
    }

    /// Buckets whose five minutes are over and that no waiting (unconfirmed) check can still land in.
    private func drain(now: Date) -> [OwnerSummary] {
        let horizon = Swift.min(now, pending.first?.ts ?? now)
        let ready = buckets.keys.filter { $0.addingTimeInterval(OwnerSummary.bucketSeconds) <= horizon }.sorted()
        var out: [OwnerSummary] = []
        for key in ready {
            guard let acc = buckets.removeValue(forKey: key), acc.samples > 0 else { continue }
            out.append(OwnerSummary(ts: key, serverID: serverID, samples: acc.samples, okSamples: acc.ok,
                                    pingMin: acc.pingMin, pingAvg: acc.pingCount > 0 ? Double(acc.pingSum) / Double(acc.pingCount) : nil,
                                    pingMax: acc.pingMax,
                                    playersAvg: acc.playersCount > 0 ? Double(acc.playersSum) / Double(acc.playersCount) : nil,
                                    playersMax: acc.playersMax, maps: acc.maps))
        }
        return out
    }
}

// MARK: - §94.3 query

protocol OwnerQuerying: Sendable {
    func query(host: String, port: Int) async -> OwnerProbe
}

/// Real queries are only made when the live app injects them.
struct UnavailableOwnerQuery: OwnerQuerying {
    init() {}
    func query(host: String, port: Int) async -> OwnerProbe { .silent }
}

/// One A2S_INFO over a fresh UDP socket; a `0x41` challenge is answered once. The ping is the round trip of the answered request.
struct UDPOwnerQuery: OwnerQuerying {
    static let timeout: TimeInterval = 2

    let transport: any UDPTransport
    let resolver: any ServerAddressResolver
    let now: @Sendable () -> Date

    init(transport: any UDPTransport = BSDUDPTransport(), resolver: any ServerAddressResolver = SystemAddressResolver(),
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.transport = transport
        self.resolver = resolver
        self.now = now
    }

    func query(host: String, port: Int) async -> OwnerProbe {
        guard HostValidator.isValidPort(port),
              let address = await ServerAddressResolution.resolve(host: host, resolver: resolver),
              let session = try? transport.makeSession(to: UDPEndpoint(address: address, port: UInt16(port))) else { return .silent }
        defer { session.close() }
        do {
            var sentAt = now()
            try session.send(BanPackets.info())
            guard var reply = try await session.receive(timeout: Self.timeout) else { return .silent }
            var receivedAt = now()
            if case .challenge(let challenge) = BanReplies.classifyInfo(reply) {
                sentAt = now()
                try session.send(BanPackets.info(challenge: challenge))
                guard let next = try await session.receive(timeout: Self.timeout) else { return .silent }
                reply = next
                receivedAt = now()
            }
            guard let info = ServerInfoParser.parse(reply) else { return .silent }
            let ping = Swift.max(0, Int((receivedAt.timeIntervalSince(sentAt) * 1000).rounded()))
            return OwnerProbe(ok: true, ping: ping, players: info.players, maxPlayers: info.maxPlayers, map: info.map)
        } catch {
            return .silent
        }
    }
}

// MARK: - monitor

/// §94.3 owns one tracker per marked server, runs the 60 s checks (never twice for the same server: a check of the normal
/// monitoring from the last 60 s is used), keeps the owner files and tells what to notify. Never loops by itself: the app
/// calls `tick()` on its timer (and only while the menu bar mode is on).
@MainActor
final class OwnerMonitor {
    struct Target: Equatable {
        var id: UUID
        var label: String
        var host: String
        var port: Int
    }

    struct Alert: Equatable {
        enum Kind: Equatable {
            case down(failedChecks: Int)
            case up(durationSec: Int)
            case highPing(p95: Int, limit: Int)
            case empty(hours: Int)
        }
        var kind: Kind
        var serverID: UUID
        var label: String
        var at: Date
        var incidentID: UUID?
    }

    struct TickResult: Equatable {
        var alerts: [Alert] = []
        /// Raw samples of the queries this tick made itself (`metrics.jsonl`); never of a reused check.
        var samples: [MetricSample] = []
    }

    /// §94.3 "a check from the last 60 seconds is used instead of asking again".
    static let reuseWindow: TimeInterval = 60

    var settings = OwnerSettings()
    private let store: OwnerStore
    private let query: any OwnerQuerying
    private let localOnline: @Sendable () async -> Bool
    private let now: @Sendable () -> Date
    private let makeID: () -> UUID
    private(set) var targets: [UUID: Target] = [:]
    private(set) var trackers: [UUID: OwnerTracker] = [:]
    private var lastObserved: [UUID: Date] = [:]
    /// Number of queries the monitor itself sent (tests read it to prove there is no double query).
    private(set) var queriesSent = 0

    init(store: OwnerStore, query: any OwnerQuerying, localOnline: @escaping @Sendable () async -> Bool,
         now: @escaping @Sendable () -> Date, makeID: @escaping () -> UUID = { UUID() }) {
        self.store = store
        self.query = query
        self.localOnline = localOnline
        self.now = now
        self.makeID = makeID
    }

    var isMonitoring: Bool { !targets.isEmpty }

    /// Replaces the set of monitored servers. A server that leaves has its buckets written and its open outage ended; a
    /// server that joins starts a tracker whose "last measurement" is what the files remember (a silence since then is a gap).
    func setTargets(_ list: [Target]) {
        let wanted = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for id in trackers.keys where wanted[id] == nil {
            finish(id)
        }
        for target in list where trackers[target.id] == nil {
            let tracker = OwnerTracker(serverID: target.id, makeID: makeID)
            let remembered = lastActivity(of: target.id)
            tracker.lastSampleAt = remembered
            if let open = store.incidents.load().first(where: { $0.serverID == target.id && $0.isOpen }) {
                var closed = open
                let end = Swift.max(remembered ?? open.start, open.start)
                closed.end = end
                closed.durationSec = Swift.max(0, Int(end.timeIntervalSince(open.start).rounded()))
                try? store.save(incident: closed)
            }
            trackers[target.id] = tracker
        }
        targets = wanted
    }

    /// §94.3 a check the normal monitoring made (refresh, watch): it counts as this tick's check.
    @discardableResult
    func observeExternal(serverID: UUID, probe: OwnerProbe) async -> [Alert] {
        guard let target = targets[serverID], trackers[serverID] != nil else { return [] }
        return await observe(target, probe: probe)
    }

    /// One round: every server whose last check is older than 60 s is asked (A2S_INFO), the others reuse theirs.
    func tick() async -> TickResult {
        var result = TickResult()
        for target in targets.values.sorted(by: { $0.label < $1.label }) {
            if let last = lastObserved[target.id], now().timeIntervalSince(last) < Self.reuseWindow { continue }
            queriesSent += 1
            let probe = await query.query(host: target.host, port: target.port)
            let at = now()
            result.samples.append(MetricSample(ts: at, serverID: target.id, host: target.host, online: probe.ok, ping: probe.ping,
                                               players: probe.players, maxPlayers: probe.maxPlayers, map: probe.map))
            result.alerts += await observe(target, probe: probe)
        }
        return result
    }

    private func observe(_ target: Target, probe: OwnerProbe) async -> [Alert] {
        guard let tracker = trackers[target.id] else { return [] }
        let at = now()
        lastObserved[target.id] = at
        let events = await tracker.observe(probe, at: at, settings: settings, localOnline: localOnline)
        return handle(events, target: target, at: at)
    }

    private func handle(_ events: [OwnerTracker.Event], target: Target, at: Date) -> [Alert] {
        var alerts: [Alert] = []
        for event in events {
            switch event {
            case .incidentStarted(let incident):
                try? store.save(incident: incident)
                alerts.append(Alert(kind: .down(failedChecks: settings.failThreshold), serverID: target.id, label: target.label, at: at, incidentID: incident.id))
            case .incidentEnded(let incident, let interrupted):
                try? store.save(incident: incident)
                if !interrupted {
                    alerts.append(Alert(kind: .up(durationSec: incident.durationSec ?? 0), serverID: target.id, label: target.label, at: at, incidentID: incident.id))
                }
            case .highPing(let p95):
                alerts.append(Alert(kind: .highPing(p95: p95, limit: settings.highPingMs), serverID: target.id, label: target.label, at: at, incidentID: nil))
            case .emptyServer(let hours):
                alerts.append(Alert(kind: .empty(hours: hours), serverID: target.id, label: target.label, at: at, incidentID: nil))
            case .gap(let gap):
                try? store.gaps.append([gap])
            case .summaries(let list):
                try? store.summaries.append(list)
            }
        }
        return alerts
    }

    /// The Mac goes to sleep: partial buckets are written and the next silence counts as "asleep".
    func noteSleep() {
        writeBuckets()
        for tracker in trackers.values { tracker.nextGapReason = .sleep }
    }

    /// The app quits or monitoring stops: buckets are written; an open outage stays open in the file (ended at the next start).
    func writeBuckets() {
        for tracker in trackers.values {
            let list = tracker.flush()
            try? store.summaries.append(list)
        }
    }

    func prune() { store.prune(now: now()) }

    private func finish(_ id: UUID) {
        guard let tracker = trackers.removeValue(forKey: id) else { return }
        try? store.summaries.append(tracker.flush())
        if let ended = tracker.interruptOpenIncident(at: tracker.lastSampleAt ?? now()) { try? store.save(incident: ended) }
        lastObserved[id] = nil
    }

    /// End of the newest 5-minute summary of the server (the file's idea of "the last measurement"), never in the future.
    private func lastActivity(of id: UUID) -> Date? {
        guard let newest = store.summaries.load().filter({ $0.serverID == id }).map(\.ts).max() else { return nil }
        return Swift.min(newest.addingTimeInterval(OwnerSummary.bucketSeconds), now())
    }
}
