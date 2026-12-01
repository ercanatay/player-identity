import Foundation

// MARK: - §89 free-slot wait

/// §89.2 "wait at most": 15 min / 30 min (default) / 1 h / 2 h. Counted on the wall clock.
enum SlotWaitTimeout: Int, CaseIterable, Codable, Sendable, Equatable {
    case minutes15 = 900
    case minutes30 = 1800
    case hour1 = 3600
    case hours2 = 7200

    static let `default` = SlotWaitTimeout.minutes30

    var title: String {
        switch self {
        case .minutes15: return L10n.text(.waitTimeout15m)
        case .minutes30: return L10n.text(.waitTimeout30m)
        case .hour1: return L10n.text(.waitTimeout1h)
        case .hours2: return L10n.text(.waitTimeout2h)
        }
    }

    /// CLI `--timeout 15m|30m|1h|2h`.
    var cliName: String {
        switch self {
        case .minutes15: return "15m"
        case .minutes30: return "30m"
        case .hour1: return "1h"
        case .hours2: return "2h"
        }
    }

    init?(cliName: String) {
        guard let match = Self.allCases.first(where: { $0.cliName == cliName.lowercased() }) else { return nil }
        self = match
    }
}

/// The three settings of the start sheet plus the query interval.
struct SlotWaitSettings: Codable, Sendable, Equatable {
    static let slotRange = 1...4
    static let intervalRange = 5...30
    static let defaultInterval = 10

    var slots = 1
    var timeout = SlotWaitTimeout.default
    var countBots = false
    var interval = SlotWaitSettings.defaultInterval

    init(slots: Int = 1, timeout: SlotWaitTimeout = .default, countBots: Bool = false, interval: Int = SlotWaitSettings.defaultInterval) {
        self.slots = Swift.min(Swift.max(slots, Self.slotRange.lowerBound), Self.slotRange.upperBound)
        self.timeout = timeout
        self.countBots = countBots
        self.interval = Swift.min(Swift.max(interval, Self.intervalRange.lowerBound), Self.intervalRange.upperBound)
    }
}

/// Why a wait ended (`waitEnded` history event).
enum SlotWaitEndReason: String, Codable, Sendable, Equatable {
    /// "Join" was pressed.
    case joined
    /// The user ended it.
    case ended
    case timeout
    case noResponse
    /// The app was cut off while the wait ran (found in `waits.json` at the next start).
    case interrupted
    case quit
    case serverRemoved

    var text: String {
        switch self {
        case .joined: return L10n.text(.waitReasonJoined)
        case .ended: return L10n.text(.waitReasonEnded)
        case .timeout: return L10n.text(.waitReasonTimeout)
        case .noResponse: return L10n.text(.waitReasonNoResponse)
        case .interrupted: return L10n.text(.waitReasonInterrupted)
        case .quit: return L10n.text(.waitReasonQuit)
        case .serverRemoved: return L10n.text(.waitReasonServerRemoved)
        }
    }
}

/// What one query saw.
enum SlotWaitObservation: Sendable, Equatable {
    case info(players: Int, maxPlayers: Int, bots: Int, map: String?)
    /// No usable answer.
    case silent

    init(info: ServerInfo?) {
        guard let info, let players = info.players, let maxPlayers = info.maxPlayers else { self = .silent; return }
        self = .info(players: players, maxPlayers: maxPlayers, bots: info.bots ?? 0, map: info.map)
    }
}

enum SlotWaitEvent: Sendable, Equatable {
    /// Free slots ≥ needed after the server was full: tell the user.
    case opened
    /// Notified more than 60 s ago, no reaction, and the server filled again: update the notification.
    case refilled
    /// Third silent query in a row: the row says "no answer"; the wait goes on.
    case silent
    case ended(SlotWaitEndReason)
}

/// One running wait: the state machine of §89.3 and §89.4. Pure: time and observations come in as arguments.
struct SlotWait: Identifiable, Codable, Sendable, Equatable {
    /// §89.3 three silent queries in a row show "no answer".
    static let silentThreshold = 3
    /// §89.3 five minutes without an answer end the wait.
    static let noResponseLimit: TimeInterval = 5 * 60
    /// §89.4 a notification nobody reacted to within 60 s is updated when the server fills again.
    static let reactionWindow: TimeInterval = 60
    /// §89.2 at most three waits at a time.
    static let maxConcurrent = 3

    let id: UUID
    let serverID: UUID
    var label: String
    var host: String
    var port: Int
    var settings: SlotWaitSettings
    let startedAt: Date

    var players: Int?
    var maxPlayers: Int?
    var bots: Int?
    var map: String?
    var consecutiveSilent = 0
    /// When the "no answer" state began (the third silent query).
    var silentSince: Date?
    /// The next free-slot reading counts as a new opening (set again when the server is full again).
    var armed = true
    var notifiedAt: Date?
    var refillUpdateSent = false

    init(id: UUID = UUID(), serverID: UUID, label: String, host: String, port: Int, settings: SlotWaitSettings, startedAt: Date) {
        self.id = id
        self.serverID = serverID
        self.label = label
        self.host = host
        self.port = port
        self.settings = settings
        self.startedAt = startedAt
    }

    var deadline: Date { startedAt.addingTimeInterval(TimeInterval(settings.timeout.rawValue)) }

    func remaining(at now: Date) -> TimeInterval { Swift.max(0, deadline.timeIntervalSince(now)) }

    var isSilent: Bool { consecutiveSilent >= Self.silentThreshold }

    /// §89.3 `maxPlayers − players` (+ `bots` when "count bots" is on); never negative.
    static func freeSlots(players: Int, maxPlayers: Int, bots: Int, countBots: Bool) -> Int {
        Swift.max(0, maxPlayers - players + (countBots ? Swift.max(0, bots) : 0))
    }

    var freeSlots: Int? {
        guard let players, let maxPlayers else { return nil }
        return Self.freeSlots(players: players, maxPlayers: maxPlayers, bots: bots ?? 0, countBots: settings.countBots)
    }

    /// §89.3 the wall-clock limit; checked before every query and right after waking.
    func expiry(at now: Date) -> SlotWaitEndReason? { now >= deadline ? .timeout : nil }

    /// One query result. The deadline is checked first.
    mutating func observe(_ observation: SlotWaitObservation, at now: Date) -> [SlotWaitEvent] {
        if let reason = expiry(at: now) { return [.ended(reason)] }
        switch observation {
        case .silent:
            consecutiveSilent += 1
            var events: [SlotWaitEvent] = []
            if consecutiveSilent == Self.silentThreshold {
                silentSince = now
                events.append(.silent)
            }
            if isSilent, let since = silentSince, now.timeIntervalSince(since) >= Self.noResponseLimit {
                events.append(.ended(.noResponse))
            }
            return events
        case .info(let players, let maxPlayers, let bots, let map):
            consecutiveSilent = 0
            silentSince = nil
            self.players = players
            self.maxPlayers = maxPlayers
            self.bots = bots
            if let map, !map.isEmpty { self.map = map }
            let free = Self.freeSlots(players: players, maxPlayers: maxPlayers, bots: bots, countBots: settings.countBots)
            if free >= settings.slots {
                guard armed else { return [] }
                armed = false
                notifiedAt = now
                refillUpdateSent = false
                return [.opened]
            }
            armed = true                                          // full again: the next opening counts
            if let notified = notifiedAt, !refillUpdateSent, now.timeIntervalSince(notified) >= Self.reactionWindow {
                refillUpdateSent = true
                return [.refilled]
            }
            return []
        }
    }

    /// "Keep Waiting": the notification is answered; the next full → free transition notifies again.
    mutating func keepWaiting() {
        notifiedAt = nil
        refillUpdateSent = false
    }

    /// §89.3 the Mac slept: silence during the sleep does not count.
    mutating func resumeAfterSleep(at now: Date) {
        if isSilent { silentSince = now } else { consecutiveSilent = 0 }
    }
}

/// §89.2 the wait list rules.
enum SlotWaitRules {
    enum Refusal: Sendable, Equatable {
        /// A wait on this server exists (shown instead of opening a second one).
        case exists(UUID)
        case limit
    }

    static func refusal(existing: [SlotWait], serverID: UUID) -> Refusal? {
        if let current = existing.first(where: { $0.serverID == serverID }) { return .exists(current.id) }
        return existing.count >= SlotWait.maxConcurrent ? .limit : nil
    }

    /// §89.2 "Notify when a slot opens" is offered while the server is full.
    static func isFull(_ info: ServerInfo?) -> Bool {
        guard let players = info?.players, let maxPlayers = info?.maxPlayers, maxPlayers > 0 else { return false }
        return players >= maxPlayers
    }
}

// MARK: - Query

protocol SlotWaitQuerying: Sendable {
    func query(host: String, port: Int) async -> SlotWaitObservation
}

/// Real A2S_INFO queries are never made unless the live app injects them.
struct UnavailableSlotWaitQuery: SlotWaitQuerying {
    init() {}
    func query(host: String, port: Int) async -> SlotWaitObservation { .silent }
}

/// One A2S_INFO over a fresh UDP socket per query; a `0x41` challenge is answered once (a protocol step).
struct UDPSlotWaitQuery: SlotWaitQuerying {
    static let timeout: TimeInterval = 2

    let transport: any UDPTransport
    let resolver: any ServerAddressResolver

    init(transport: any UDPTransport = BSDUDPTransport(), resolver: any ServerAddressResolver = SystemAddressResolver()) {
        self.transport = transport
        self.resolver = resolver
    }

    func query(host: String, port: Int) async -> SlotWaitObservation {
        guard HostValidator.isValidPort(port),
              let address = await ServerAddressResolution.resolve(host: host, resolver: resolver),
              let session = try? transport.makeSession(to: UDPEndpoint(address: address, port: UInt16(port))) else { return .silent }
        defer { session.close() }
        do {
            try session.send(BanPackets.info())
            guard var reply = try await session.receive(timeout: Self.timeout) else { return .silent }
            if case .challenge(let challenge) = BanReplies.classifyInfo(reply) {
                try session.send(BanPackets.info(challenge: challenge))
                guard let next = try await session.receive(timeout: Self.timeout) else { return .silent }
                reply = next
            }
            return SlotWaitObservation(info: ServerInfoParser.parse(reply))
        } catch {
            return .silent
        }
    }
}

// MARK: - waits.json

/// §89.5 `waits.json`: the waits that run right now. A normal end or quit clears it, so what is found at the next
/// start was cut off. It is never used to start waits again.
struct SlotWaitStore: Sendable {
    let fileURL: URL

    func load() -> [SlotWait] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        return (try? HistoryCoding.makeDecoder().decode([SlotWait].self, from: data)) ?? []
    }

    func save(_ waits: [SlotWait]) throws {
        if waits.isEmpty {
            if FileManager.default.fileExists(atPath: fileURL.path) { try FileManager.default.removeItem(at: fileURL) }
            return
        }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try HistoryCoding.makeEncoder().encode(waits).write(to: fileURL, options: .atomic)
    }
}

// MARK: - Text

enum SlotWaitText {
    /// `12:34` or `1:02:03`.
    static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(Swift.max(0, seconds).rounded(.up))
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }

    /// `12/16` (players / max), `—` before the first answer.
    static func players(_ wait: SlotWait) -> String {
        guard let players = wait.players, let maxPlayers = wait.maxPlayers else { return "—" }
        return "\(players)/\(maxPlayers)"
    }

    /// The row of the menu bar and the details: server, players (or "no answer"), time left.
    static func line(_ wait: SlotWait, now: Date) -> String {
        let live = wait.isSilent ? L10n.text(.waitCardSilent) : players(wait)
        return "\(wait.label) — \(live) — \(L10n.format(.waitCardRemaining, clock(wait.remaining(at: now))))"
    }

    /// §89.4 "**X** — a slot opened (N/M) — map de_dust2"; the refilled update.
    static func notification(for wait: SlotWait, refilled: Bool) -> NotificationContent {
        let title = L10n.text(.waitNotifyTitle)
        let body: String
        if refilled {
            body = L10n.text(.waitNotifyRefilled)
        } else {
            let numbers = (String(wait.players ?? 0), String(wait.maxPlayers ?? 0))
            if let map = wait.map, !map.isEmpty {
                body = L10n.format(.waitNotifyBody, wait.label, numbers.0, numbers.1, map)
            } else {
                body = L10n.format(.waitNotifyBodyNoMap, wait.label, numbers.0, numbers.1)
            }
        }
        var content = NotificationContent(key: "slotWait|\(wait.id.uuidString)", title: title, body: body, category: .general)
        content.serverID = wait.serverID
        content.slotWaitID = wait.id
        content.timeSensitive = true
        content.identifier = "slotWait.\(wait.id.uuidString)"        // an update replaces the shown notification
        return content
    }
}
