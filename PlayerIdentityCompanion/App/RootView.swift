import SwiftUI
import PlayerIdentityShared

/// Tabs: Servers · Waits · Owner (§95.4). The setup sheet opens on the first start and from the Folder button.
struct RootView: View {
    let model: CompanionModel
    @State private var showSetup = false

    var body: some View {
        TabView {
            NavigationStack { ServersView(model: model, showSetup: $showSetup) }
                .tabItem { Label(CompanionL10n.text(.tabServers), systemImage: "server.rack") }
            NavigationStack { WaitsView(model: model, showSetup: $showSetup) }
                .tabItem { Label(CompanionL10n.text(.tabWaits), systemImage: "hourglass") }
            NavigationStack { OwnerView(model: model, showSetup: $showSetup) }
                .tabItem { Label(CompanionL10n.text(.tabOwner), systemImage: "crown") }
        }
        .sheet(isPresented: $showSetup) { SetupView(model: model) }
        .task {
            await model.reload()
            if !model.hasFolder { showSetup = true }
        }
    }
}

/// The freshness strip (§95.4, re-evaluated every minute) and a folder / file problem, above every list.
struct StatusHeaderSection: View {
    let model: CompanionModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            if let banner = model.staleBanner(now: context.date) {
                Section {
                    Label(banner, systemImage: "moon.zzz")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
            }
        }
        if let problem = model.problemKey {
            Section {
                Label(CompanionL10n.text(problem), systemImage: "folder.badge.questionmark")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        }
    }
}

/// The Mac's decision: icon + text, coloured by group.
struct VerdictBadge: View {
    let group: VerdictGroup

    var body: some View {
        Label(group.text, systemImage: group.symbolName)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .accessibilityElement(children: .combine)
    }

    private var color: Color {
        switch group {
        case .banned: return .red
        case .clear: return .green
        case .unreachable, .unknown: return .orange
        case .notChecked: return .secondary
        }
    }
}

/// Toolbar button that opens the setup / folder sheet.
struct FolderToolbarButton: View {
    @Binding var showSetup: Bool

    var body: some View {
        Button { showSetup = true } label: {
            Label(CompanionL10n.text(.actionFolder), systemImage: "folder")
        }
    }
}
