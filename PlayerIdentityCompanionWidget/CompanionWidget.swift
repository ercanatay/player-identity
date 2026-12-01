import SwiftUI
import WidgetKit
import PlayerIdentityShared

// §95.5 iOS widget (small + medium). Reads the snapshot copy in the companion's App Group container, read only;
// no network. Tapping it opens the companion.

@main
struct CompanionWidgetBundle: WidgetBundle {
    var body: some Widget {
        CompanionStatusWidget()
    }
}

struct CompanionStatusWidget: Widget {
    static let kind = "tr.ercanatay.playeridentity.companion.status"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: CompanionSnapshotProvider()) { entry in
            StatusWidgetLayoutView(content: entry.snapshot.map(StatusWidgetContent.init(companion:)),
                                   emptyText: CompanionL10n.text(.widgetOpenApp))
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName(CompanionL10n.text(.widgetName))
        .description(CompanionL10n.text(.widgetDescription))
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct CompanionSnapshotEntry: TimelineEntry {
    let date: Date
    /// `nil` = no copy yet: "Open the app and choose the folder".
    let snapshot: StatusSnapshot?
}

struct CompanionSnapshotProvider: TimelineProvider {
    /// Same 15-minute rhythm as the Mac widget (§69.2); the app also reloads it after each new snapshot.
    static let refreshInterval: TimeInterval = 15 * 60

    private func current() -> StatusSnapshot? {
        CompanionWidgetCache(fileURL: CompanionWidgetCache.defaultURL(), files: LocalCompanionFileSystem()).load()
    }

    func placeholder(in context: Context) -> CompanionSnapshotEntry {
        CompanionSnapshotEntry(date: Date(), snapshot: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (CompanionSnapshotEntry) -> Void) {
        completion(CompanionSnapshotEntry(date: Date(), snapshot: current()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CompanionSnapshotEntry>) -> Void) {
        let now = Date()
        completion(Timeline(entries: [CompanionSnapshotEntry(date: now, snapshot: current())],
                            policy: .after(now.addingTimeInterval(Self.refreshInterval))))
    }
}
