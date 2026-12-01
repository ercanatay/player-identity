import Foundation
import PlayerIdentityShared

// MARK: - §95.5 What changed since the last background read
//
// Local notifications for three changes only: a ban decision (banned ↔ no block), an owner outage starting / ending,
// and a wait whose slot opened. The phone never decides anything itself: every event is read off the Mac's snapshot.

enum CompanionEvent: Sendable, Equatable {
    case banDecisionChanged(serverID: UUID, label: String, group: VerdictGroup)
    case outageStarted(incidentID: UUID, serverID: UUID, label: String)
    case outageEnded(incidentID: UUID, serverID: UUID, label: String, durationSec: Int?)
    case slotOpened(waitID: UUID, label: String, players: Int, maxPlayers: Int)
}

/// The baseline the next read is compared with (kept in the companion's preferences).
struct CompanionWatchState: Codable, Sendable, Equatable {
    var writtenAt: Date
    /// Servers present in the last snapshot.
    var knownServers: Set<UUID>
    /// The last *definite* decision per server (banned / no block); an uncertain reading keeps the previous one.
    var decisions: [UUID: VerdictGroup]
    /// Outages seen open / seen at all.
    var openIncidents: Set<UUID>
    var seenIncidents: Set<UUID>
    /// Waits whose slot was open at the last read (the next notice needs a full → free change).
    var openWaits: Set<UUID>
}

enum ChangeDetector {
    /// Events between `previous` and `snapshot`, and the new baseline. No baseline yet → no events (first read).
    static func diff(previous: CompanionWatchState?, snapshot: StatusSnapshot) -> (events: [CompanionEvent], state: CompanionWatchState) {
        let labels = Dictionary(snapshot.servers.map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })
        var decisions = previous?.decisions ?? [:]
        var events: [CompanionEvent] = []

        for server in snapshot.servers {
            let group = server.verdictGroup
            guard group.isDefinite else { continue }
            let old = decisions[server.id]
            decisions[server.id] = group
            guard let previous, previous.knownServers.contains(server.id), old != group else { continue }
            // A first definite decision is news only when it is a ban; "no block" after "not checked" is not.
            if old != nil || group == .banned {
                events.append(.banDecisionChanged(serverID: server.id, label: server.label, group: group))
            }
        }
        let present = Set(snapshot.servers.map(\.id))
        decisions = decisions.filter { present.contains($0.key) }

        var open = Set<UUID>()
        var seen = previous?.seenIncidents ?? []
        for incident in snapshot.ownerIncidents.sorted(by: { $0.start < $1.start }) {
            let label = labels[incident.serverID] ?? ""
            let isOpen = incident.end == nil
            if isOpen { open.insert(incident.id) }
            if let previous {
                let wasOpen = previous.openIncidents.contains(incident.id)
                let wasSeen = previous.seenIncidents.contains(incident.id)
                if isOpen, !wasSeen {
                    events.append(.outageStarted(incidentID: incident.id, serverID: incident.serverID, label: label))
                } else if !isOpen, wasOpen || !wasSeen {
                    events.append(.outageEnded(incidentID: incident.id, serverID: incident.serverID, label: label, durationSec: incident.durationSec))
                }
            }
            seen.insert(incident.id)
        }
        // Only the last ten outages travel: forget the ones that dropped out.
        seen = seen.intersection(Set(snapshot.ownerIncidents.map(\.id)))

        var openWaits = Set<UUID>()
        for wait in snapshot.waits where wait.slotOpen {
            openWaits.insert(wait.id)
            if let previous, !previous.openWaits.contains(wait.id), let players = wait.players, let maxPlayers = wait.maxPlayers {
                events.append(.slotOpened(waitID: wait.id, label: wait.label, players: players, maxPlayers: maxPlayers))
            }
        }

        if let previous, previous.writtenAt == snapshot.writtenAt { events = [] }   // the same file again: nothing new
        let state = CompanionWatchState(writtenAt: snapshot.writtenAt, knownServers: present, decisions: decisions,
                                        openIncidents: open, seenIncidents: seen, openWaits: openWaits)
        return (events, state)
    }
}

/// A local notification (title + body); the identifier keeps one notice per change.
struct CompanionNotification: Sendable, Equatable {
    var identifier: String
    var title: String
    var body: String

    init(identifier: String, title: String, body: String) {
        self.identifier = identifier
        self.title = title
        self.body = body
    }

    init(_ event: CompanionEvent) {
        switch event {
        case let .banDecisionChanged(serverID, label, group):
            self.init(identifier: "pi.ban.\(serverID.uuidString).\(group.rawValue)", title: label,
                      body: CompanionL10n.format(.notifyBanChanged, label, group.text))
        case let .outageStarted(incidentID, _, label):
            self.init(identifier: "pi.outage.\(incidentID.uuidString).start", title: label,
                      body: CompanionL10n.format(.notifyOutageStarted, label))
        case let .outageEnded(incidentID, _, label, durationSec):
            let lasted = durationSec.map { CompanionL10n.duration(seconds: $0) } ?? "\u{2014}"
            self.init(identifier: "pi.outage.\(incidentID.uuidString).end", title: label,
                      body: CompanionL10n.format(.notifyOutageEnded, label, lasted))
        case let .slotOpened(waitID, label, players, maxPlayers):
            self.init(identifier: "pi.wait.\(waitID.uuidString).\(players)", title: label,
                      body: CompanionL10n.format(.notifySlotFree, label, String(players), String(maxPlayers)))
        }
    }
}
