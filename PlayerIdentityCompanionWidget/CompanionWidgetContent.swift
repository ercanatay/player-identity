import Foundation
import PlayerIdentityShared

// §95.5 the iPhone widget: the Mac widget's layout (§69.2, `StatusWidgetLayout.swift`) fed from the snapshot copy the
// companion keeps in its App Group container. No network, no ban check: it shows the Mac's last decisions.

extension StatusWidgetContent {
    static let maxRows = 3

    /// Small: overall group of the Mac's decisions, the first server's short CID, "Mac: 14:05".
    /// Medium: the first three servers with the Mac's decision and the players the Mac saw.
    init(companion snapshot: StatusSnapshot) {
        let groups = snapshot.servers.map(\.verdictGroup)
        let overall: VerdictGroup
        if groups.contains(.banned) {
            overall = .banned
        } else if groups.contains(where: { $0 == .unreachable || $0 == .unknown }) {
            overall = .unknown
        } else if groups.contains(.clear) {
            overall = .clear
        } else {
            overall = .notChecked
        }
        let cid = snapshot.servers.lazy.compactMap(\.cid).first { !$0.isEmpty }
        let time = CompanionL10n.time(snapshot.writtenAt)
        self.init(level: StatusWidgetLevel(overall), title: overall.text, badge: cid.map { "CID \(companionShortCID($0))" },
                  footer: CompanionL10n.format(.widgetMacData, time), headerTime: time,
                  rows: snapshot.servers.prefix(Self.maxRows).map { server in
                      Row(label: server.label, level: StatusWidgetLevel(server.verdictGroup), status: server.verdictGroup.text,
                          trailing: server.playersText ?? "\u{2014}")
                  },
                  noRowsText: CompanionL10n.text(.serversEmpty))
    }
}

extension StatusWidgetLevel {
    init(_ group: VerdictGroup) {
        switch group {
        case .banned: self = .red
        case .clear: self = .green
        case .unreachable, .unknown: self = .orange
        case .notChecked: self = .unknown
        }
    }
}
