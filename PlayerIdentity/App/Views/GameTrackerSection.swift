import SwiftUI

/// §81.5 detail panel: the GameTracker facts of the server (one cached request; "Refresh" asks again).
struct GameTrackerSection: View {
    @Bindable var model: AppModel
    let serverID: UUID
    @State private var copied = false
    @State private var image: GameTrackerImage?
    @State private var imageReload = 0

    private var entry: ServerEntry? { model.servers.first { $0.id == serverID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(L10n.text(.gtTitle)).font(.headline)
                Spacer()
                if model.gameTrackerLoading.contains(serverID) { ProgressView().controlSize(.small) }
                Button {
                    Task {
                        await model.forgetGameTrackerImage(for: serverID)
                        imageReload += 1
                    }
                    model.lookupGameTracker(for: serverID, force: true)
                } label: {
                    Label(L10n.text(.actionRefresh), systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(!model.gameTrackerEnabled || model.gameTrackerLoading.contains(serverID))
                .accessibilityIdentifier("gameTrackerRefresh")
            }
            if let info = entry?.gameTracker {
                facts(info)
            } else if model.gameTrackerLoading.contains(serverID) {
                skeleton
            } else {
                Text(L10n.text(model.gameTrackerEnabled ? .gtUnavailable : .gtOff))
                    .font(.caption)
                    .foregroundStyle(Palette.text2)
                    .accessibilityIdentifier("gameTrackerUnavailable")
            }
            Text(L10n.text(.gtPrivacy)).font(.caption).foregroundStyle(Palette.text3)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("gameTracker")
        // First opening: one best-effort lookup (7-day cache, switch honoured; the model decides).
        .task { model.lookupGameTracker(for: serverID, force: false) }
    }

    private var skeleton: some View {
        RoundedRectangle(cornerRadius: 4).fill(Palette.inset).frame(height: 48)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func facts(_ info: GameTrackerInfo) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                if let rank = info.rankText { row(L10n.text(.gtRank), rank) }
                if let scanned = info.lastScannedAt { row(L10n.text(.gtLastScanned), relative(scanned)) }
                if let players = info.playersText { row(L10n.text(.gtPlayers), players) }
                if let bots = info.bots { row(L10n.text(.gtBots), String(bots)) }
                if let average = info.monthlyAverage { row(L10n.text(.gtAverage), String(average)) }
                if let manager = info.serverManager {
                    HStack(spacing: 6) {
                        row(L10n.text(.gtManager), manager)
                        Button(copied ? L10n.text(.actionCopied) : L10n.text(.actionCopy)) {
                            if model.copyGameTrackerManager(for: serverID) {
                                copied = true
                                Task {
                                    try? await Task.sleep(for: .seconds(1.5))
                                    copied = false
                                }
                            }
                        }
                        .controlSize(.small)
                        .accessibilityIdentifier("gameTrackerCopyManager")
                    }
                }
                if let clan = info.clanName {
                    HStack(spacing: 6) {
                        row(L10n.text(.gtClan), clan)
                        if let url = info.clanURL { Link(url.absoluteString, destination: url).font(.caption) }
                    }
                }
                Link(L10n.text(.gtOpen), destination: info.pageURL)
                    .font(.caption)
                    .accessibilityIdentifier("gameTrackerOpen")
            }
            Spacer(minLength: 0)
            mapImage(info)
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.caption).foregroundStyle(Palette.text2)
            Text(verbatim: value).font(.callout).textSelection(.enabled)
        }
    }

    /// Localized relative time ("2 min ago").
    private func relative(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = L10n.textLocale
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: model.now)
    }

    /// 160×120 map image; without one (404 / `nomap`) the server banner; else the placeholder. Loaded only while the
    /// panel is open (lazy) and cached per server; a click opens the GameTracker page.
    private func mapImage(_ info: GameTrackerInfo) -> some View {
        Group {
            switch image {
            case .map(let data)?:
                picture(data).frame(width: 160, height: 120)
            case .banner(let data)?:
                picture(data).frame(width: 240)
            case nil:
                placeholder.frame(width: 160, height: 120)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { NSWorkspace.shared.open(info.pageURL) }
        .task(id: "\(info.mapImageURL?.absoluteString ?? "")|\(imageReload)") {
            image = await model.gameTrackerImage(for: serverID)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func picture(_ data: Data) -> some View {
        if let picture = NSImage(data: data) {
            Image(nsImage: picture).resizable().scaledToFit()
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: 6).fill(Palette.inset)
            .overlay(Image(systemName: "map").foregroundStyle(Palette.text3))
    }
}
