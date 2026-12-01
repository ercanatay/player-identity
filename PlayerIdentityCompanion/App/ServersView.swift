import SwiftUI
import UIKit
import PlayerIdentityShared

/// §95.4 Servers: label, the Mac's last decision and its time, players / map. Pull to refresh re-reads the file.
struct ServersView: View {
    let model: CompanionModel
    @Binding var showSetup: Bool

    var body: some View {
        List {
            StatusHeaderSection(model: model)
            if let snapshot = model.snapshot {
                if snapshot.servers.isEmpty {
                    Text(CompanionL10n.text(.serversEmpty)).foregroundStyle(.secondary)
                }
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    ForEach(snapshot.servers, id: \.id) { server in
                        NavigationLink(value: server.id) { ServerRow(server: server, now: context.date) }
                    }
                }
            }
        }
        .navigationTitle(CompanionL10n.text(.tabServers))
        .navigationDestination(for: UUID.self) { id in ServerDetailView(model: model, serverID: id) }
        .refreshable { await model.reload() }
        .toolbar { FolderToolbarButton(showSetup: $showSetup) }
    }
}

struct ServerRow: View {
    let server: StatusSnapshot.Server
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(verbatim: server.label).font(.headline).lineLimit(1)
                if server.owner {
                    Image(systemName: "crown").foregroundStyle(.secondary)
                        .accessibilityLabel(CompanionL10n.text(.serverOwner))
                }
                Spacer(minLength: 8)
                VerdictBadge(group: server.verdictGroup)
            }
            Text(macAgo(server.lastCheck, now: now)).font(.caption).foregroundStyle(.secondary)
            if let details = server.detailsLine {
                Text(verbatim: details).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// §95.4 Details: the Mac's decision, CID (copy), last quality result, the Mac's summary, and the live query
/// (phone → server A2S_INFO; ping labelled "measured from this phone").
struct ServerDetailView: View {
    let model: CompanionModel
    let serverID: UUID
    @State private var copied = false

    var body: some View {
        if let server = model.server(serverID) {
            List {
                StatusHeaderSection(model: model)
                Section(CompanionL10n.text(.detailLastDecision)) {
                    VerdictBadge(group: server.verdictGroup)
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        Text(macAgo(server.lastCheck, now: context.date)).foregroundStyle(.secondary)
                    }
                }
                if let cid = server.cid, !cid.isEmpty {
                    Section {
                        Text(verbatim: cid).font(.body.monospaced()).textSelection(.enabled)
                        Button {
                            UIPasteboard.general.string = cid
                            copied = true
                        } label: {
                            Label(CompanionL10n.text(copied ? .actionCopied : .actionCopy), systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                    } header: {
                        Text(verbatim: "CID")
                    }
                }
                Section(CompanionL10n.text(.detailFromMac)) {
                    LabeledContent(CompanionL10n.text(.detailPlayers), value: server.playersText ?? "\u{2014}")
                    LabeledContent(CompanionL10n.text(.detailMap), value: server.map ?? "\u{2014}")
                    Text(verbatim: "\(server.host):\(server.port)").font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                if let quality = model.snapshot?.quality(for: serverID) {
                    Section(CompanionL10n.text(.detailQuality)) {
                        LabeledContent(CompanionL10n.text(.detailQuality), value: QualityText.verdict(quality.verdict))
                        LabeledContent(CompanionL10n.text(.detailLoss), value: QualityText.loss(quality.lossPct))
                        LabeledContent { Text(QualityText.jitter(quality.jitterMs)) } label: { Text(verbatim: "Jitter") }
                        Text(CompanionL10n.dateTime(quality.ts)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                LiveQuerySection(model: model, serverID: serverID)
            }
            .navigationTitle(server.label)
            .navigationBarTitleDisplayMode(.inline)
            .refreshable { await model.reload() }
        } else {
            Text(CompanionL10n.text(.serversEmpty)).foregroundStyle(.secondary)
        }
    }
}

/// The phone's only network use: A2S_INFO to this server, when the button is pressed (§95.6).
struct LiveQuerySection: View {
    let model: CompanionModel
    let serverID: UUID

    var body: some View {
        let state = model.liveQueries[serverID]
        Section {
            Button {
                Task { await model.liveQuery(serverID) }
            } label: {
                HStack {
                    Label(CompanionL10n.text(.detailLiveQuery), systemImage: "dot.radiowaves.left.and.right")
                    if state == .running { Spacer(); ProgressView() }
                }
            }
            .disabled(state == .running)
            switch state {
            case .done(let info)?:
                LabeledContent(CompanionL10n.text(.detailPlayers), value: playersText(info) ?? "\u{2014}")
                LabeledContent(CompanionL10n.text(.detailMap), value: info.map ?? "\u{2014}")
                LabeledContent(CompanionL10n.text(.detailPingPhone), value: info.pingMillis.map { "\($0) ms" } ?? "\u{2014}")
            case .failed?:
                Text(CompanionL10n.text(.detailLiveFailed)).foregroundStyle(.orange)
            case .running?, nil:
                EmptyView()
            }
        } footer: {
            Text(CompanionL10n.text(.detailNoBanCheck))
        }
    }

    private func playersText(_ info: LiveServerInfo) -> String? {
        guard let players = info.players, let maxPlayers = info.maxPlayers else { return nil }
        return "\(players)/\(maxPlayers)"
    }
}
