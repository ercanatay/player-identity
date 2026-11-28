import AppKit
import SwiftUI

/// §84.3 the big map preview: the 160×120 image at 2× (320×240, smooth) and the map name below.
struct MapPreviewContent: View {
    @Bindable var model: AppModel
    let serverID: UUID
    @State private var data: Data?

    private var entry: ServerEntry? { model.servers.first { $0.id == serverID } }

    var body: some View {
        VStack(spacing: 6) {
            Group {
                if let data, let image = NSImage(data: data) {
                    Image(nsImage: image).interpolation(.high).resizable().scaledToFit()
                } else {
                    Rectangle().fill(Palette.inset).overlay(Image(systemName: "map").font(.system(size: 40)).foregroundStyle(Palette.text3))
                }
            }
            .frame(width: HoverPreviewMetrics.mapPreview.width, height: HoverPreviewMetrics.mapPreview.height)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            Text(verbatim: entry?.banCheck?.info?.map ?? "—")
                .font(TypeScale.mono)
                .lineLimit(1)
        }
        .padding(8)
        .hoverPanelChrome()
        .task { data = await model.mapImageData(forServer: serverID) }
    }
}

/// §84.4 the GameTracker card of a server: rank, last scan, players, bots, monthly average, Server Manager (Copy),
/// clan, country, "Open on GameTracker"; without data a note and "Refresh".
struct GameTrackerCardContent: View {
    @Bindable var model: AppModel
    let serverID: UUID
    @State private var copied = false

    private var entry: ServerEntry? { model.servers.first { $0.id == serverID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: entry?.label ?? "").font(TypeScale.label).lineLimit(1)
            if let info = entry?.gameTracker {
                facts(info)
            } else {
                HStack(spacing: 8) {
                    Text(L10n.text(.hoverNoInfo)).font(.callout).foregroundStyle(Palette.text2)
                    if model.gameTrackerLoading.contains(serverID) {
                        ProgressView().controlSize(.small)
                    } else if model.gameTrackerEnabled {
                        Button(L10n.text(.actionRefresh)) { model.lookupGameTracker(for: serverID, force: true) }
                            .controlSize(.small)
                    }
                }
            }
        }
        .frame(width: 300, alignment: .leading)
        .padding(10)
        .hoverPanelChrome()
    }

    @ViewBuilder
    private func facts(_ info: GameTrackerInfo) -> some View {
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
            }
        }
        if let clan = info.clanName { row(L10n.text(.gtClan), clan) }
        if let country = entry?.country { row(L10n.text(.serversColumnCountry), ServerCountryDisplay.text(country)) }
        Button(L10n.text(.hoverOpenOnGameTracker)) { NSWorkspace.shared.open(info.pageURL) }
            .buttonStyle(.link)
            .font(.caption)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.caption).foregroundStyle(Palette.text2)
            Text(verbatim: value).font(.callout).lineLimit(1)
        }
    }

    private func relative(_ date: Date) -> String {
        TimeText.relative(date, now: model.now)
    }
}

/// The 34×24 map thumbnail of a row (§84.2): loaded lazily, cached per image; a generic map symbol while loading and
/// when there is no image (the server banner is not used here).
struct MapThumbnail: View {
    @Bindable var model: AppModel
    let entry: ServerEntry
    @State private var data: Data?

    var body: some View {
        Group {
            if let data, let image = NSImage(data: data) {
                Image(nsImage: image).interpolation(.medium).resizable().scaledToFill()
            } else {
                Image(systemName: "map").font(.system(size: 11)).foregroundStyle(Palette.text3)
            }
        }
        .frame(width: HoverPreviewMetrics.thumbnail.width, height: HoverPreviewMetrics.thumbnail.height)
        .background(Palette.inset)
        .clipShape(RoundedRectangle(cornerRadius: HoverPreviewMetrics.thumbnailCornerRadius))
        .overlay(RoundedRectangle(cornerRadius: HoverPreviewMetrics.thumbnailCornerRadius).strokeBorder(Palette.border, lineWidth: 0.5))
        .accessibilityHidden(true)
        .task(id: model.mapImageURL(for: entry)) { data = await model.mapImageData(forServer: entry.id) }
    }
}

extension View {
    /// Border, background and rounded corners of a hover panel (the system shadow comes from the panel).
    func hoverPanelChrome() -> some View {
        background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .windowBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.borderStrong, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .fixedSize()
    }
}
