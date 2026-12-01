import SwiftUI
import WidgetKit

// §69.2 widget: small (overall status, short CID, last check) and medium (first three servers: label, ban, ping).
// Reads `widget-snapshot.json` written by the app, read-only; no network, no player IP.

@main
struct PlayerIdentityWidgetBundle: WidgetBundle {
    var body: some Widget {
        PlayerIdentityStatusWidget()
    }
}

struct PlayerIdentityStatusWidget: Widget {
    static let kind = "tr.ercanatay.playeridentity.status"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: SnapshotProvider()) { entry in
            SnapshotWidgetView(entry: entry)
        }
        .configurationDisplayName(WidgetText.text(.widgetDisplayName))
        .description(WidgetText.text(.widgetDescription))
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

// MARK: - Data

struct SnapshotEntry: TimelineEntry {
    let date: Date
    /// `nil` = no usable `widget-snapshot.json` yet: "Open the app".
    let snapshot: WidgetSnapshot?
}

struct SnapshotProvider: TimelineProvider {
    /// The real home folder: the extension runs in the sandbox, whose `NSHomeDirectory()` is its container. Reading
    /// the app's data folder is allowed by a read-only home-relative exception (no App Group).
    static var snapshotURL: URL {
        let home = getpwuid(getuid())?.pointee.pw_dir.map { String(cString: $0) } ?? NSHomeDirectory()
        return WidgetSnapshotStore.fileURL(home: URL(fileURLWithPath: home, isDirectory: true))
    }

    static func plan(now: Date = Date()) -> WidgetTimeline.Plan {
        WidgetTimeline.plan(WidgetSnapshotStore.load(from: snapshotURL), now: now)
    }

    func placeholder(in context: Context) -> SnapshotEntry {
        SnapshotEntry(date: Date(), snapshot: WidgetSnapshot(updatedAt: Date(), status: .green, cidShort: "9f3a1c7e\u{2026}d7b8",
                                                             servers: []))
    }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        let plan = Self.plan()
        completion(SnapshotEntry(date: plan.date, snapshot: plan.snapshot))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let plan = Self.plan()
        completion(Timeline(entries: [SnapshotEntry(date: plan.date, snapshot: plan.snapshot)], policy: .after(plan.reloadAt)))
    }
}

/// Texts from the extension's own copy of the app's `Localizable.strings` (system language).
enum WidgetText {
    static func text(_ key: L10nKey) -> String {
        Bundle.main.localizedString(forKey: key.rawValue, value: nil, table: nil)
    }

    static func format(_ key: L10nKey, _ arguments: String...) -> String {
        String(format: text(key), arguments: arguments.map { $0 as NSString })
    }

    static func time(_ date: Date) -> String {
        DateFormatter.localizedString(from: date, dateStyle: .none, timeStyle: .short)
    }
}

// MARK: - Views (the layout is shared with the iPhone companion widget: `StatusWidgetLayout.swift`)

struct SnapshotWidgetView: View {
    let entry: SnapshotEntry

    var body: some View {
        StatusWidgetLayoutView(content: entry.snapshot.map(StatusWidgetContent.init(snapshot:)), emptyText: WidgetText.text(.widgetOpenApp))
            .containerBackground(.fill.tertiary, for: .widget)
            .widgetURL(WidgetTimeline.deepLink)
    }
}

extension StatusWidgetContent {
    /// The Mac's texts: overall status, short CID, "Last check: 14:05"; rows with the ban text and the ping.
    init(snapshot: WidgetSnapshot) {
        let time = WidgetText.time(snapshot.updatedAt)
        self.init(level: StatusWidgetLevel(snapshot.status), title: WidgetText.text(snapshot.status.textKey),
                  badge: snapshot.cidShort.map { "CID \($0)" }, footer: WidgetText.format(.topbarLastCheck, time), headerTime: time,
                  rows: snapshot.servers.map { server in
                      Row(label: server.label, level: StatusWidgetLevel(server.banLevel), status: WidgetText.text(server.banTextKey),
                          trailing: server.ping.map { WidgetText.format(.serverInfoPing, String($0)) } ?? "\u{2014}")
                  },
                  noRowsText: WidgetText.text(.widgetNoServers))
    }
}

extension StatusWidgetLevel {
    init(_ status: WidgetStatus) {
        switch status {
        case .green: self = .green
        case .orange: self = .orange
        case .red: self = .red
        case .unknown: self = .unknown
        }
    }
}
