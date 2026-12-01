import Foundation

// MARK: - §95.3 status-snapshot.json (Mac → sync folder, read by the iPhone companion)

/// What the Mac tells the companion: the servers with their last decision, the active waits, the last owner outages and the
/// last quality result per server. By design there is **no** raw identity, no public or LAN address of the user, no
/// note and no file path in it; the CID is the full CID of the server entry (the only identity-like field).
///
/// Only the Mac writes this file; the companion only reads it (§95.3).
public struct StatusSnapshot: Codable, Sendable, Equatable {
    public static let fileName = "status-snapshot.json"
    public static let currentSchemaVersion = 1
    /// Written at most this often (seconds).
    public static let minInterval: TimeInterval = 30
    public static let ownerIncidentLimit = 10

    public struct Server: Codable, Sendable, Equatable {
        public var id: UUID
        public var label: String
        public var host: String
        public var port: Int
        /// ISO 8601 UTC; `nil` while never checked.
        public var lastCheck: Date?
        /// `BanStatus` raw value of the last decision; `nil` while never checked.
        public var verdict: String?
        /// Full CID of the server; `nil` when unknown or not used (GoldSrc 48).
        public var cid: String?
        public var players: Int?
        public var maxPlayers: Int?
        public var map: String?
        public var watched: Bool
        public var owner: Bool

        public init(id: UUID, label: String, host: String, port: Int, lastCheck: Date?, verdict: String?, cid: String?,
                    players: Int?, maxPlayers: Int?, map: String?, watched: Bool, owner: Bool) {
            self.id = id
            self.label = label
            self.host = host
            self.port = port
            self.lastCheck = lastCheck
            self.verdict = verdict
            self.cid = cid
            self.players = players
            self.maxPlayers = maxPlayers
            self.map = map
            self.watched = watched
            self.owner = owner
        }
    }

    public struct Wait: Codable, Sendable, Equatable {
        public var id: UUID
        public var serverID: UUID
        public var label: String
        public var host: String
        public var port: Int
        public var startedAt: Date
        public var needSlots: Int
        public var players: Int?
        public var maxPlayers: Int?
        public var map: String?

        public init(id: UUID, serverID: UUID, label: String, host: String, port: Int, startedAt: Date, needSlots: Int,
                    players: Int?, maxPlayers: Int?, map: String?) {
            self.id = id
            self.serverID = serverID
            self.label = label
            self.host = host
            self.port = port
            self.startedAt = startedAt
            self.needSlots = needSlots
            self.players = players
            self.maxPlayers = maxPlayers
            self.map = map
        }
    }

    public struct Incident: Codable, Sendable, Equatable {
        public var id: UUID
        public var serverID: UUID
        public var start: Date
        public var end: Date?
        public var durationSec: Int?
        public var lastMap: String?

        public init(id: UUID, serverID: UUID, start: Date, end: Date?, durationSec: Int?, lastMap: String?) {
            self.id = id
            self.serverID = serverID
            self.start = start
            self.end = end
            self.durationSec = durationSec
            self.lastMap = lastMap
        }
    }

    public struct Quality: Codable, Sendable, Equatable {
        public var ts: Date
        /// `QualityVerdict` raw value.
        public var verdict: String
        public var lossPct: Double
        public var jitterMs: Double?
        public var durationSec: Int

        public init(ts: Date, verdict: String, lossPct: Double, jitterMs: Double?, durationSec: Int) {
            self.ts = ts
            self.verdict = verdict
            self.lossPct = lossPct
            self.jitterMs = jitterMs
            self.durationSec = durationSec
        }
    }

    public var schemaVersion = StatusSnapshot.currentSchemaVersion
    /// ISO 8601 UTC: how fresh the data is (the companion shows a strip when it is over an hour old).
    public var writtenAt: Date
    public var appVersion: String
    public var servers: [Server]
    public var waits: [Wait]
    public var ownerIncidents: [Incident]
    /// Keyed by the server id (`UUID` string).
    public var quality: [String: Quality]

    public init(schemaVersion: Int = StatusSnapshot.currentSchemaVersion, writtenAt: Date, appVersion: String, servers: [Server],
                waits: [Wait], ownerIncidents: [Incident], quality: [String: Quality]) {
        self.schemaVersion = schemaVersion
        self.writtenAt = writtenAt
        self.appVersion = appVersion
        self.servers = servers
        self.waits = waits
        self.ownerIncidents = ownerIncidents
        self.quality = quality
    }

    /// Pretty, sorted keys, ISO 8601 dates without fractions (`2026-10-26T07:50:00Z`).
    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public func encoded() throws -> Data { try Self.encoder().encode(self) }

    public static func decode(_ data: Data) throws -> StatusSnapshot { try decoder().decode(StatusSnapshot.self, from: data) }

    /// The last quality result of a server, if the Mac has one.
    public func quality(for serverID: UUID) -> Quality? { quality[serverID.uuidString] }
}
