import Foundation

// MARK: - §95.3 status-snapshot.json (Mac → sync folder, read by the iPhone companion)

/// What the Mac tells the companion: the servers with their last decision, the active waits, the last owner outages and the
/// last quality result per server. By design there is **no** raw identity, no public or LAN address of the user, no
/// note and no file path in it; the CID is the full CID of the server entry (the only identity-like field).
struct StatusSnapshot: Codable, Sendable, Equatable {
    static let fileName = "status-snapshot.json"
    static let currentSchemaVersion = 1
    /// Written at most this often (seconds).
    static let minInterval: TimeInterval = 30
    static let ownerIncidentLimit = 10

    struct Server: Codable, Sendable, Equatable {
        var id: UUID
        var label: String
        var host: String
        var port: Int
        /// ISO 8601 UTC; `nil` while never checked.
        var lastCheck: Date?
        /// `BanStatus` raw value of the last decision; `nil` while never checked.
        var verdict: String?
        /// Full CID of the server; `nil` when unknown or not used (GoldSrc 48).
        var cid: String?
        var players: Int?
        var maxPlayers: Int?
        var map: String?
        var watched: Bool
        var owner: Bool
    }

    struct Wait: Codable, Sendable, Equatable {
        var id: UUID
        var serverID: UUID
        var label: String
        var host: String
        var port: Int
        var startedAt: Date
        var needSlots: Int
        var players: Int?
        var maxPlayers: Int?
        var map: String?
    }

    struct Incident: Codable, Sendable, Equatable {
        var id: UUID
        var serverID: UUID
        var start: Date
        var end: Date?
        var durationSec: Int?
        var lastMap: String?
    }

    struct Quality: Codable, Sendable, Equatable {
        var ts: Date
        /// `QualityVerdict` raw value.
        var verdict: String
        var lossPct: Double
        var jitterMs: Double?
        var durationSec: Int
    }

    var schemaVersion = StatusSnapshot.currentSchemaVersion
    /// ISO 8601 UTC: how fresh the data is (the companion shows a strip when it is over an hour old).
    var writtenAt: Date
    var appVersion: String
    var servers: [Server]
    var waits: [Wait]
    var ownerIncidents: [Incident]
    /// Keyed by the server id (`UUID` string).
    var quality: [String: Quality]

    static func encoder() -> JSONEncoder { HistoryCoding.makeEncoder(pretty: true) }

    func encoded() throws -> Data { try Self.encoder().encode(self) }

    static func decode(_ data: Data) throws -> StatusSnapshot { try HistoryCoding.makeDecoder().decode(StatusSnapshot.self, from: data) }
}

/// Everything the builder is given (collected by the app; the builder reads nothing).
struct StatusSnapshotInput: Sendable {
    struct ServerState: Sendable {
        var entry: ServerEntry
        /// Current CID when the row computed one (else the saved CID is used).
        var currentCID: String?
        var cidNotApplicable: Bool
    }

    var now: Date
    var appVersion: String
    var servers: [ServerState]
    var waits: [SlotWait]
    var incidents: [OwnerIncident]
    var quality: [UUID: QualityRecord]
}

enum StatusSnapshotBuilder {
    static func make(_ input: StatusSnapshotInput) -> StatusSnapshot {
        let servers = input.servers.map { state -> StatusSnapshot.Server in
            let entry = state.entry
            let info = entry.banCheck?.info
            let cid = state.cidNotApplicable ? nil : [state.currentCID, entry.cid].compactMap { $0 }.first { !$0.isEmpty }
            return StatusSnapshot.Server(id: entry.id, label: entry.label, host: entry.host, port: entry.port,
                                         lastCheck: entry.banCheck?.checkedAt, verdict: entry.banCheck?.status.rawValue, cid: cid,
                                         players: info?.players, maxPlayers: info?.maxPlayers, map: info?.map,
                                         watched: entry.watch, owner: entry.owner)
        }
        let ownerIDs = Set(input.servers.filter { $0.entry.owner }.map(\.entry.id))
        let incidents = input.incidents.filter { ownerIDs.contains($0.serverID) }
            .sorted { $0.start > $1.start }.prefix(StatusSnapshot.ownerIncidentLimit)
            .map { StatusSnapshot.Incident(id: $0.id, serverID: $0.serverID, start: $0.start, end: $0.end, durationSec: $0.durationSec, lastMap: $0.lastMap) }
        var quality: [String: StatusSnapshot.Quality] = [:]
        for (id, record) in input.quality {
            quality[id.uuidString] = StatusSnapshot.Quality(ts: record.ts, verdict: record.verdict.rawValue, lossPct: record.layers.a2s.lossPct,
                                                            jitterMs: record.layers.a2s.jitter, durationSec: record.durationSec)
        }
        let waits = input.waits.map {
            StatusSnapshot.Wait(id: $0.id, serverID: $0.serverID, label: $0.label, host: $0.host, port: $0.port, startedAt: $0.startedAt,
                                needSlots: $0.settings.slots, players: $0.players, maxPlayers: $0.maxPlayers, map: $0.map)
        }
        return StatusSnapshot(writtenAt: input.now, appVersion: input.appVersion, servers: servers, waits: waits,
                              ownerIncidents: Array(incidents), quality: quality)
    }
}

/// Throttle (30 s) and the atomic write into the sync folder. Writes nothing without a usable folder: no file, no folder.
struct StatusSnapshotWriter: Sendable {
    enum Outcome: Sendable, Equatable {
        case written
        /// No sync folder, or it is missing / not accessible: nothing was created.
        case noFolder
        /// The last write was less than 30 s ago.
        case throttled
        case failed(String)
    }

    var access: any SyncFolderAccessing

    static func url(in folder: URL) -> URL { folder.appendingPathComponent(StatusSnapshot.fileName, isDirectory: false) }

    /// Whether a write is due: the last one is at least 30 s old (or there was none).
    static func isDue(last: Date?, now: Date) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= StatusSnapshot.minInterval
    }

    /// Writes `status-snapshot.json` (temporary file + rename). Only this one file is ever written.
    func write(_ snapshot: StatusSnapshot, to folder: URL?) -> Outcome {
        guard let folder, access.state(of: folder) == .ready else { return .noFolder }
        do {
            try access.writeAtomically(try snapshot.encoded(), to: Self.url(in: folder))
            return .written
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
