import SwiftUI
import WidgetKit

// §69.2 widget layout: small (overall status, a short badge, a footer) and medium (header + up to three server rows).
// Shared by the Mac widget (`PlayerIdentityWidget`) and the iPhone companion widget (§95.5). It only lays out texts
// it is given: each widget localizes them from its own catalog and maps its own data into `StatusWidgetContent`.

/// The colour / symbol group of the status icon (same groups as the Mac's `WidgetStatus`).
enum StatusWidgetLevel: String, Sendable, Equatable, CaseIterable {
    case green
    case orange
    case red
    /// Not checked yet / no data.
    case unknown

    var symbolName: String {
        switch self {
        case .green: return "checkmark.circle.fill"
        case .orange: return "exclamationmark.triangle.fill"
        case .red: return "xmark.octagon.fill"
        case .unknown: return "questionmark.circle"
        }
    }

    var color: Color {
        switch self {
        case .green: return .green
        case .orange: return .orange
        case .red: return .red
        case .unknown: return .secondary
        }
    }
}

/// Everything the layout shows, already localized.
struct StatusWidgetContent: Sendable, Equatable {
    struct Row: Sendable, Equatable {
        var label: String
        var level: StatusWidgetLevel
        var status: String
        /// Right-most value (ping on the Mac, players on the phone); "—" when unknown.
        var trailing: String
    }

    var level: StatusWidgetLevel
    var title: String
    /// Monospaced line of the small widget (e.g. `CID 9f3a1c7e…d7b8`); `nil` hides it.
    var badge: String?
    /// Last line of the small widget (e.g. "Last check: 14:05").
    var footer: String
    /// Time at the top right of the medium widget.
    var headerTime: String
    var rows: [Row]
    /// Shown by the medium widget when there are no rows.
    var noRowsText: String
}

/// Small / medium / empty state by widget family. The caller adds `containerBackground` and the tap URL.
struct StatusWidgetLayoutView: View {
    @Environment(\.widgetFamily) private var family
    /// `nil` = no usable data: `emptyText` with an icon.
    let content: StatusWidgetContent?
    let emptyText: String

    var body: some View {
        if let content {
            if family == .systemMedium { StatusWidgetMediumView(content: content) } else { StatusWidgetSmallView(content: content) }
        } else {
            StatusWidgetEmptyView(text: emptyText)
        }
    }
}

struct StatusWidgetEmptyView: View {
    let text: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "person.text.rectangle")
                .font(.title2)
                .foregroundStyle(.secondary)
            Text(verbatim: text)
                .font(.callout.weight(.medium))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct StatusWidgetSmallView: View {
    let content: StatusWidgetContent

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: content.level.symbolName)
                .font(.title)
                .foregroundStyle(content.level.color)
            Text(verbatim: content.title)
                .font(.headline)
                .lineLimit(2)
            Spacer(minLength: 0)
            if let badge = content.badge {
                Text(verbatim: badge)
                    .font(.caption.monospaced())
                    .lineLimit(1)
            }
            Text(verbatim: content.footer)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct StatusWidgetMediumView: View {
    let content: StatusWidgetContent

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: content.level.symbolName)
                    .foregroundStyle(content.level.color)
                Text(verbatim: content.title)
                    .font(.headline)
                Spacer(minLength: 4)
                Text(verbatim: content.headerTime)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if content.rows.isEmpty {
                Text(verbatim: content.noRowsText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(content.rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 6) {
                    Image(systemName: row.level.symbolName)
                        .foregroundStyle(row.level.color)
                    Text(verbatim: row.label)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(verbatim: row.status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(verbatim: row.trailing)
                        .font(.caption.monospacedDigit())
                        .frame(minWidth: 44, alignment: .trailing)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
