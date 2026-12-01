import SwiftUI
import PlayerIdentityShared

/// §95.4 Waits: the Mac's active waits, read only (no start / end on the phone).
struct WaitsView: View {
    let model: CompanionModel
    @Binding var showSetup: Bool

    var body: some View {
        List {
            StatusHeaderSection(model: model)
            if let snapshot = model.snapshot {
                Section {
                    if snapshot.waits.isEmpty {
                        Text(CompanionL10n.text(.waitsEmpty)).foregroundStyle(.secondary)
                    }
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        ForEach(snapshot.waits, id: \.id) { wait in
                            WaitRow(wait: wait, now: context.date)
                        }
                    }
                } footer: {
                    Text(CompanionL10n.text(.waitsReadOnly))
                }
            }
        }
        .navigationTitle(CompanionL10n.text(.tabWaits))
        .refreshable { await model.reload() }
        .toolbar { FolderToolbarButton(showSetup: $showSetup) }
    }
}

struct WaitRow: View {
    let wait: StatusSnapshot.Wait
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(verbatim: wait.label).font(.headline).lineLimit(1)
                Spacer(minLength: 8)
                if let players = wait.players, let maxPlayers = wait.maxPlayers {
                    Text(verbatim: "\(players)/\(maxPlayers)")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(wait.slotOpen ? .green : .primary)
                }
            }
            Text(CompanionL10n.format(.waitsNeeds, String(wait.needSlots))).font(.caption)
            Text(macAgo(wait.startedAt, now: now)).font(.caption).foregroundStyle(.secondary)
            if let map = wait.map { Text(verbatim: map).font(.caption).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// §95.4 Owner: the owner servers' last state and their outages (the last ten the Mac sent).
struct OwnerView: View {
    let model: CompanionModel
    @Binding var showSetup: Bool

    var body: some View {
        List {
            StatusHeaderSection(model: model)
            if model.snapshot != nil {
                if model.ownerServers.isEmpty {
                    Text(CompanionL10n.text(.ownerEmpty)).foregroundStyle(.secondary)
                }
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    ForEach(model.ownerServers, id: \.id) { server in
                        Section {
                            ServerRow(server: server, now: context.date)
                            let incidents = model.incidents(for: server.id)
                            if incidents.isEmpty {
                                Text(CompanionL10n.text(.ownerNoOutages)).font(.caption).foregroundStyle(.secondary)
                            }
                            ForEach(incidents, id: \.id) { incident in IncidentRow(incident: incident) }
                        } header: {
                            Text(verbatim: server.label)
                        }
                    }
                }
            }
        }
        .navigationTitle(CompanionL10n.text(.tabOwner))
        .refreshable { await model.reload() }
        .toolbar { FolderToolbarButton(showSetup: $showSetup) }
    }
}

struct IncidentRow: View {
    let incident: StatusSnapshot.Incident

    var body: some View {
        HStack {
            Image(systemName: incident.end == nil ? "bolt.horizontal.circle.fill" : "checkmark.circle")
                .foregroundStyle(incident.end == nil ? .red : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(CompanionL10n.dateTime(incident.start)).font(.callout)
                if incident.end == nil {
                    Text(CompanionL10n.text(.ownerOngoing)).font(.caption).foregroundStyle(.red)
                } else if let duration = incident.durationSec {
                    Text(CompanionL10n.format(.ownerLasted, CompanionL10n.duration(seconds: duration))).font(.caption).foregroundStyle(.secondary)
                }
                if let map = incident.lastMap { Text(verbatim: map).font(.caption2).foregroundStyle(.secondary) }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
