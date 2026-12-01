import Foundation

/// Server row (§5).
struct ServerEntry: Codable, Sendable, Equatable, Identifiable {
    static let defaultPort = 27015

    var id: UUID
    var label: String
    var host: String
    var port: Int
    /// Saved CID; empty when a new server is added.
    var cid: String
    var lastCheckedAt: Date?
    /// §13.4: optional; absent in old records (schema 1 backward compatible).
    var banCheck: BanCheck?
    /// §31: group name (`nil` = no group), favorite, user order. Absent in old records.
    var group: String?
    var favorite: Bool
    var order: Int
    /// §32: free-text note (at most 2000 characters) and appeal tracking. Absent in old records.
    var note: String
    var appeal: Appeal?
    /// §40: ban list URL template (`https`, with `{cid}`/`{ip}`/`{host}`/`{port}`); absent in old records.
    var banListURL: String?
    /// §42: notify about changes of this server (absent in old records → `false`).
    var watch: Bool
    /// §56: per-server notification override; `nil` (absent in old records) = inherit the general settings.
    var notifications: ServerNotificationSettings?
    /// §68.2 ban record JSON endpoint (the token is in the Keychain, never here); absent in old records.
    var banRecord: BanRecordConfig?
    /// §72.1 read-only RCON console: off by default; the password lives in the Keychain only, never here. Written
    /// only when they differ from the defaults (older records and files stay unchanged).
    var rconEnabled: Bool
    var rconPort: Int
    /// §80 ISO 3166-1 alpha-2, lower case (`tr`); `nil` = unknown (never guessed) and the date of the last successful lookup.
    var country: String?
    var countryCheckedAt: Date?
    /// §81 GameTracker facts of the server page and the date of the last successful lookup.
    var gameTracker: GameTrackerInfo?
    var gameTrackerCheckedAt: Date?
    /// §94 "My server": monitored for uptime and outages (at most 10); absent in old records → `false`.
    var owner: Bool

    init(id: UUID = UUID(), label: String, host: String, port: Int = ServerEntry.defaultPort,
         cid: String = "", lastCheckedAt: Date? = nil, banCheck: BanCheck? = nil,
         group: String? = nil, favorite: Bool = false, order: Int = 0, note: String = "", appeal: Appeal? = nil,
         banListURL: String? = nil, watch: Bool = false, notifications: ServerNotificationSettings? = nil,
         banRecord: BanRecordConfig? = nil, rconEnabled: Bool = false, rconPort: Int = ServerEntry.defaultPort,
         country: String? = nil, countryCheckedAt: Date? = nil,
         gameTracker: GameTrackerInfo? = nil, gameTrackerCheckedAt: Date? = nil, owner: Bool = false) {
        self.id = id
        self.label = label
        self.host = host
        self.port = port
        self.cid = cid
        self.lastCheckedAt = lastCheckedAt
        self.banCheck = banCheck
        self.group = group
        self.favorite = favorite
        self.order = order
        self.note = note
        self.appeal = appeal
        self.banListURL = banListURL
        self.watch = watch
        self.notifications = notifications
        self.banRecord = banRecord
        self.rconEnabled = rconEnabled
        self.rconPort = rconPort
        self.country = country
        self.countryCheckedAt = countryCheckedAt
        self.gameTracker = gameTracker
        self.gameTrackerCheckedAt = gameTrackerCheckedAt
        self.owner = owner
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, host, port, cid, lastCheckedAt, banCheck, group, favorite, order, note, appeal, banListURL, watch
        case notifications, banRecord, rconEnabled, rconPort, country, countryCheckedAt, gameTracker, gameTrackerCheckedAt, owner
    }

    /// Fields added after schema 1 are optional when decoding (old records stay readable).
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        label = try container.decode(String.self, forKey: .label)
        host = try container.decode(String.self, forKey: .host)
        port = try container.decode(Int.self, forKey: .port)
        cid = try container.decode(String.self, forKey: .cid)
        lastCheckedAt = try container.decodeIfPresent(Date.self, forKey: .lastCheckedAt)
        banCheck = try container.decodeIfPresent(BanCheck.self, forKey: .banCheck)
        group = try container.decodeIfPresent(String.self, forKey: .group)
        favorite = try container.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
        order = try container.decodeIfPresent(Int.self, forKey: .order) ?? 0
        note = try container.decodeIfPresent(String.self, forKey: .note) ?? ""
        appeal = try container.decodeIfPresent(Appeal.self, forKey: .appeal)
        banListURL = try container.decodeIfPresent(String.self, forKey: .banListURL)
        watch = try container.decodeIfPresent(Bool.self, forKey: .watch) ?? false
        // A broken override never makes the record unreadable: it falls back to inherit.
        notifications = try? container.decodeIfPresent(ServerNotificationSettings.self, forKey: .notifications)
        banRecord = try? container.decodeIfPresent(BanRecordConfig.self, forKey: .banRecord)
        rconEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .rconEnabled)) ?? false
        let port = (try? container.decodeIfPresent(Int.self, forKey: .rconPort)) ?? nil
        rconPort = port.flatMap { HostValidator.isValidPort($0) ? $0 : nil } ?? ServerEntry.defaultPort
        // A damaged value reads as unknown, never as a made-up country.
        let code = (try? container.decodeIfPresent(String.self, forKey: .country)) ?? nil
        country = code.flatMap { ServerCountryDisplay.text($0) == "—" ? nil : $0 }
        countryCheckedAt = (try? container.decodeIfPresent(Date.self, forKey: .countryCheckedAt)) ?? nil
        // A damaged block reads as no information, never as a broken record.
        gameTracker = (try? container.decodeIfPresent(GameTrackerInfo.self, forKey: .gameTracker)) ?? nil
        gameTrackerCheckedAt = (try? container.decodeIfPresent(Date.self, forKey: .gameTrackerCheckedAt)) ?? nil
        owner = (try? container.decodeIfPresent(Bool.self, forKey: .owner)) ?? false
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(label, forKey: .label)
        try container.encode(host, forKey: .host)
        try container.encode(port, forKey: .port)
        try container.encode(cid, forKey: .cid)
        try container.encodeIfPresent(lastCheckedAt, forKey: .lastCheckedAt)
        try container.encodeIfPresent(banCheck, forKey: .banCheck)
        try container.encodeIfPresent(group, forKey: .group)
        try container.encode(favorite, forKey: .favorite)
        try container.encode(order, forKey: .order)
        try container.encode(note, forKey: .note)
        try container.encodeIfPresent(appeal, forKey: .appeal)
        try container.encodeIfPresent(banListURL, forKey: .banListURL)
        try container.encode(watch, forKey: .watch)
        try container.encodeIfPresent(notifications, forKey: .notifications)
        try container.encodeIfPresent(banRecord, forKey: .banRecord)
        if rconEnabled { try container.encode(rconEnabled, forKey: .rconEnabled) }
        if rconPort != ServerEntry.defaultPort { try container.encode(rconPort, forKey: .rconPort) }
        try container.encodeIfPresent(country, forKey: .country)
        try container.encodeIfPresent(countryCheckedAt, forKey: .countryCheckedAt)
        try container.encodeIfPresent(gameTracker, forKey: .gameTracker)
        try container.encodeIfPresent(gameTrackerCheckedAt, forKey: .gameTrackerCheckedAt)
        if owner { try container.encode(owner, forKey: .owner) }
    }
}

struct NetworkInfo: Codable, Sendable, Equatable {
    var publicIP: String
    var lanIPs: [String]
    var checkedAt: Date?
}

/// `profile.json` schema (§5).
struct Snapshot: Codable, Sendable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int = Snapshot.currentSchemaVersion
    var savedAt: Date
    var gamedir: String
    var dataRoot: String
    var displayName: String
    var model: String
    var rawID: String
    var identitySource: String
    var network: NetworkInfo
    var servers: [ServerEntry]
    /// §61 profiles and the active one; absent in older records (migrated into `Default` on load).
    var profiles: [Profile]? = nil
    var activeProfileID: UUID? = nil
    /// §69.1 planned ban expiry notifications; absent in older records (= none).
    var banExpiryWatch: [BanExpiryWatch]? = nil
    /// §82.6 automatic refresh of the server list (absent = off) and its interval in minutes (absent = 15).
    var autoRefreshServers: Bool? = nil
    var refreshIntervalMinutes: Int? = nil
}

extension Snapshot {
    /// The §61 fields are read tolerantly: a broken profile list never makes the record unreadable (it migrates
    /// from `dataRoot`/`gamedir` again).
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        savedAt = try container.decode(Date.self, forKey: .savedAt)
        gamedir = try container.decode(String.self, forKey: .gamedir)
        dataRoot = try container.decode(String.self, forKey: .dataRoot)
        displayName = try container.decode(String.self, forKey: .displayName)
        model = try container.decode(String.self, forKey: .model)
        rawID = try container.decode(String.self, forKey: .rawID)
        identitySource = try container.decode(String.self, forKey: .identitySource)
        network = try container.decode(NetworkInfo.self, forKey: .network)
        servers = try container.decode([ServerEntry].self, forKey: .servers)
        let decoded = (try? container.decodeIfPresent([Profile].self, forKey: .profiles)) ?? nil
        profiles = decoded?.isEmpty == true ? nil : decoded
        activeProfileID = (try? container.decodeIfPresent(UUID.self, forKey: .activeProfileID)) ?? nil
        // A broken list never makes the record unreadable: the watches are planned again by the next lookup.
        let watches = (try? container.decodeIfPresent([BanExpiryWatch].self, forKey: .banExpiryWatch)) ?? nil
        banExpiryWatch = watches?.isEmpty == true ? nil : watches
        autoRefreshServers = (try? container.decodeIfPresent(Bool.self, forKey: .autoRefreshServers)) ?? nil
        refreshIntervalMinutes = (try? container.decodeIfPresent(Int.self, forKey: .refreshIntervalMinutes)) ?? nil
    }
}

enum SnapshotLoadResult: Sendable, Equatable {
    /// No file (first run).
    case missing
    /// File exists but is unreadable / JSON is corrupt.
    case corrupt
    /// `schemaVersion` is not supported.
    case unsupportedSchema(Int)
    case loaded(Snapshot)

    var snapshot: Snapshot? {
        if case .loaded(let snapshot) = self { return snapshot }
        return nil
    }
}

/// Snapshot reading / atomic writing (§5). Writes only its own file.
struct SnapshotStore: Sendable {
    let fileURL: URL

    init(fileURL: URL = AppPaths().snapshotFile) {
        self.fileURL = fileURL
    }

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Never throws; a corrupt/missing file is returned as a state.
    func load() -> SnapshotLoadResult {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return .missing }
        guard let data = try? Data(contentsOf: fileURL) else { return .corrupt }
        return Self.decode(data)
    }

    static func decode(_ data: Data) -> SnapshotLoadResult {
        struct Header: Decodable { let schemaVersion: Int }
        let decoder = makeDecoder()
        guard let header = try? decoder.decode(Header.self, from: data) else { return .corrupt }
        guard header.schemaVersion == Snapshot.currentSchemaVersion else {
            return .unsupportedSchema(header.schemaVersion)
        }
        guard let snapshot = try? decoder.decode(Snapshot.self, from: data) else { return .corrupt }
        return .loaded(snapshot)
    }

    /// Atomic write via a temporary file + `replaceItemAt`.
    func save(_ snapshot: Snapshot) throws {
        let fileManager = FileManager.default
        let directory = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        let data = try Self.makeEncoder().encode(snapshot)
        let temporary = directory.appendingPathComponent(".\(fileURL.lastPathComponent).\(UUID().uuidString).tmp",
                                                         isDirectory: false)
        try data.write(to: temporary)
        do {
            if fileManager.fileExists(atPath: fileURL.path) {
                _ = try fileManager.replaceItemAt(fileURL, withItemAt: temporary)
            } else {
                try fileManager.moveItem(at: temporary, to: fileURL)
            }
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
    }
}
