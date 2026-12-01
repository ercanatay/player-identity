import AppKit
import Charts
import SwiftUI
import UniformTypeIdentifiers

/// §88 "Compare Servers" window (⌘⌥C opens it from the list): history or live, the table, the recommendation line and
/// the three pictures; PNG and CSV export. No address is shown anywhere (names pass through `CompareNaming`).
struct ServerCompareWindow: View {
    static let id = "compare"

    @Bindable var model: AppModel
    @State private var result: ComparisonResult?
    @State private var message: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct LoadKey: Equatable {
        var mode: CompareMode
        var range: CompareRange
        var ids: [UUID]
        var live: [Date?]
        var running: Bool
    }

    private var key: LoadKey {
        LoadKey(mode: model.compareMode, range: model.compareRange, ids: model.compareIDs,
                live: model.compareIDs.map { model.compareLiveRecords[$0]?.ts }, running: model.isLiveComparing)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            controls
            if let message {
                Text(message).font(.caption).foregroundStyle(Palette.orangeText).accessibilityIdentifier("compareMessage")
            }
            if model.compareIDs.count < 2 {
                Text(L10n.text(.compareHintSelect)).foregroundStyle(Palette.text2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let result {
                ScrollView { CompareContent(result: result, model: model, reduceMotion: reduceMotion) }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(16)
        .frame(minWidth: 760, minHeight: 560)
        .background(Palette.window)
        .task(id: key) { result = await model.loadComparison() }
        .accessibilityIdentifier("compareWindow")
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Picker(L10n.text(.compareMode), selection: $model.compareMode) {
                ForEach(CompareMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .accessibilityLabel(L10n.text(.compareMode))
            .accessibilityIdentifier("compareMode")
            if model.compareMode == .history {
                Picker(L10n.text(.compareRangeWeek), selection: $model.compareRange) {
                    ForEach(CompareRange.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .accessibilityLabel(L10n.text(.compareRangeWeek))
                .accessibilityIdentifier("compareRange")
            } else if let left = model.compareLiveSecondsLeft {
                ProgressView().controlSize(.small)
                Text(L10n.format(.compareLiveRunning, String(left))).font(.caption)
            }
            Spacer()
            if model.isLiveComparing {
                Button(L10n.text(.compareLiveCancel)) { model.cancelLiveComparison() }.accessibilityIdentifier("compareLiveCancel")
            } else {
                Button(L10n.text(.compareLiveStart)) { model.startLiveComparison() }
                    .disabled(model.compareIDs.count < 2)
                    .accessibilityIdentifier("compareLiveStart")
            }
            Button(L10n.text(.compareExportPng)) { export(png: true) }.disabled(result == nil).accessibilityIdentifier("compareExportPNG")
            Button(L10n.text(.compareExportCsv)) { export(png: false) }.disabled(result == nil).accessibilityIdentifier("compareExportCSV")
        }
    }

    private func export(png: Bool) {
        guard let result else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [png ? .png : .commaSeparatedText]
        panel.nameFieldStringValue = png ? "server-comparison.png" : "server-comparison.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if png {
                guard let data = CompareImage.png(result: result, model: model) else { throw CocoaError(.fileWriteUnknown) }
                try data.write(to: url, options: .atomic)
            } else {
                try Data(ComparisonExport.csv(result).utf8).write(to: url, options: .atomic)
            }
            message = nil
        } catch {
            message = L10n.format(.compareExportFailed, error.localizedDescription)
        }
    }
}

/// The window content that is also drawn into the PNG.
struct CompareContent: View {
    let result: ComparisonResult
    let model: AppModel?
    var reduceMotion = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            table
            recommendation
            if result.mode == .live {
                Text(L10n.text(.compareLiveNote)).font(.caption).foregroundStyle(Palette.text2)
            }
            pingChart
            lossChart
            heatmap
            Text(L10n.text(.comparePrivacy)).font(.caption2).foregroundStyle(Palette.text3)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.format(.compareA11ySummary, String(result.columns.count),
                                        ComparisonExport.recommendationText(result.recommendation).replacingOccurrences(of: "**", with: "")))
    }

    // MARK: table

    private struct Row: Identifiable {
        var id: String
        var title: String
        var value: (CompareColumn) -> String
    }

    private var rows: [Row] {
        func ms(_ value: Double?) -> String { value.map { "\(QualityRecord.format($0)) ms" } ?? "—" }
        var list = [
            Row(id: "median", title: L10n.text(.compareRowMedian)) { ms($0.medianPing) },
            Row(id: "p95", title: L10n.text(.compareRowP95)) { ms($0.p95Ping) },
            Row(id: "online", title: L10n.text(.compareRowOnline)) { $0.onlineRatio.map { "\(QualityRecord.format($0 * 100))%" } ?? "—" },
        ]
        if result.mode == .history {
            list.append(Row(id: "players", title: L10n.text(.compareRowPlayers)) { $0.averagePlayers.map { String(format: "%.1f", $0) } ?? "—" })
            list.append(Row(id: "busiest", title: L10n.text(.compareRowBusiest)) { $0.busiestHour.map { String(format: "%02d:00", $0) } ?? "—" })
        }
        list.append(Row(id: "loss", title: L10n.text(.compareRowLoss)) { $0.lossPct.map { "\(QualityRecord.format($0))%" } ?? "—" })
        if result.mode == .live {
            list.append(Row(id: "jitter", title: L10n.text(.compareRowJitter)) { ms($0.jitter) })
        }
        list.append(Row(id: "quality", title: L10n.text(.compareRowQuality)) { column in
            guard let verdict = column.verdict else { return "—" }
            return column.verdictDate.map { "\(verdict.title) · \($0.formatted(date: .abbreviated, time: .omitted))" } ?? verdict.title
        })
        list.append(Row(id: "score", title: L10n.text(.compareRowScore)) { $0.score.map { QualityRecord.format($0) } ?? "—" })
        return list
    }

    private var table: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            GridRow {
                Text(L10n.text(.compareRowServer)).font(.caption).foregroundStyle(Palette.text2)
                ForEach(result.columns) { column in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(column.name).font(TypeScale.headline).lineLimit(1)
                        if let exclusion = column.exclusion, exclusion != .insufficient {
                            Text(exclusion.note).font(.caption2).foregroundStyle(Palette.orangeText)
                        }
                        if let model, let text = model.qualityMessageText(for: column.id), result.mode == .live, column.insufficient {
                            Text(text).font(.caption2).foregroundStyle(Palette.orangeText)
                        }
                    }
                }
            }
            Divider().gridCellUnsizedAxes(.horizontal)
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                GridRow {
                    Text(row.title).font(.callout).foregroundStyle(Palette.text2)
                    ForEach(result.columns) { column in
                        if column.insufficient, index == 0 {
                            Text(result.mode == .live && column.sampleCount == 0 ? L10n.text(.compareLiveNoResult) : L10n.text(.compareInsufficient))
                                .font(.callout).foregroundStyle(Palette.text3)
                        } else {
                            Text(verbatim: row.value(column)).font(.callout.monospacedDigit())
                                .foregroundStyle(column.insufficient ? Palette.text3 : Palette.text)
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("compareTable")
    }

    private var recommendation: some View {
        let text = ComparisonExport.recommendationText(result.recommendation)
        return Group {
            if let attributed = try? AttributedString(markdown: text) { Text(attributed) } else { Text(text) }
        }
        .font(.callout)
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.accentTint, in: RoundedRectangle(cornerRadius: Radius.inner))
        .accessibilityIdentifier("compareRecommendation")
    }

    // MARK: charts

    private func chartBox<Content: View>(_ title: String, hasData: Bool, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(Palette.text2)
            if hasData {
                content()
            } else {
                Text(L10n.text(.compareChartNoData)).font(.caption).foregroundStyle(Palette.text3)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            }
        }
    }

    private var pingChart: some View {
        let hours = result.mode == .history
        let scale = hours ? 3600.0 : 1.0
        let offset = hours ? result.range.seconds / 3600 : 0
        return chartBox(L10n.text(.compareChartPing), hasData: result.columns.contains { !$0.pingSeries.isEmpty }) {
            Chart {
                ForEach(result.columns) { column in
                    ForEach(Array(column.pingSeries.enumerated()), id: \.offset) { _, point in
                        LineMark(x: .value("t", point.time / scale - offset), y: .value("ms", point.ping))
                            .foregroundStyle(by: .value("Server", column.name))
                            .interpolationMethod(.linear)
                    }
                }
            }
            .chartXScale(domain: (hours ? -offset : 0)...(hours ? 0 : max(1, Double(result.columns.map { $0.pingSeries.count }.max() ?? 1))))
            .chartXAxisLabel(L10n.text(hours ? .compareAxisHours : .compareAxisSeconds))
            .frame(height: 150)
            .transaction { if reduceMotion { $0.animation = nil } }
        }
        .accessibilityIdentifier("comparePingChart")
    }

    private var lossChart: some View {
        let measured = result.columns.filter { $0.lossPct != nil }
        return chartBox(L10n.text(.compareChartLoss), hasData: !measured.isEmpty) {
            Chart(measured) { column in
                BarMark(x: .value("Server", column.name), y: .value("%", column.lossPct ?? 0))
                    .foregroundStyle(by: .value("Server", column.name))
            }
            .frame(height: 110)
            .transaction { if reduceMotion { $0.animation = nil } }
        }
        .accessibilityIdentifier("compareLossChart")
    }

    /// §88.4 hour (0–23) × server, average players of the last 7 days; a row with fewer than 50 samples is gray.
    private var heatmap: some View {
        let maxValue = result.heat.flatMap { $0.hours.compactMap { $0 } }.max() ?? 0
        return chartBox(L10n.text(.compareChartHeat), hasData: result.heat.contains { $0.hours.contains { $0 != nil } }) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Color.clear.frame(width: 120, height: 1)
                    HStack(spacing: 2) {
                        ForEach(0..<24, id: \.self) { hour in
                            Text(hour % 6 == 0 ? String(hour) : "").font(.system(size: 9)).foregroundStyle(Palette.text3)
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
                ForEach(result.heat) { row in
                    HStack(spacing: 8) {
                        Text(row.name).font(.caption).lineLimit(1).frame(width: 120, alignment: .leading)
                        HStack(spacing: 2) {
                            ForEach(0..<24, id: \.self) { hour in
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(cellColor(row.hours[hour], isGray: row.isGray, maxValue: maxValue))
                                    .frame(height: 22)
                            }
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(row.name)
                    .accessibilityValue(row.isGray ? L10n.text(.compareHeatGray) : heatSummary(row))
                }
                ForEach(result.heat.filter(\.isGray)) { row in
                    Text("\(row.name): \(L10n.text(.compareHeatGray))").font(.caption2).foregroundStyle(Palette.text3)
                }
            }
        }
        .accessibilityIdentifier("compareHeatmap")
    }

    private func cellColor(_ value: Double?, isGray: Bool, maxValue: Double) -> Color {
        guard let value else { return Palette.inset }
        if isGray { return Palette.text3.opacity(0.28) }
        return Palette.accent.opacity(0.15 + 0.85 * (maxValue > 0 ? value / maxValue : 0))
    }

    private func heatSummary(_ row: CompareHeatRow) -> String {
        guard let best = row.hours.enumerated().compactMap({ index, value in value.map { (index, $0) } }).max(by: { $0.1 < $1.1 }) else { return "—" }
        return String(format: "%02d:00 · %.1f", best.0, best.1)
    }
}

/// §88.6 the PNG: the window content on a fixed-width light page; the same names as the window (no address).
enum CompareImage {
    @MainActor
    static func png(result: ComparisonResult, model: AppModel?, width: CGFloat = 980) -> Data? {
        let content = CompareContent(result: result, model: model, reduceMotion: true)
            .padding(20)
            .frame(width: width, alignment: .topLeading)
            .background(Palette.window)
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }
}

/// §88.2 "Compare" with ⌘⌥C: enabled for 2–4 selected rows, disabled with the hint "Select 2–4 servers" otherwise.
struct CompareServersMenuItem: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(L10n.text(.compareMenu)) {
            if model.beginComparison() { openWindow(id: ServerCompareWindow.id) }
        }
        .keyboardShortcut("c", modifiers: [.command, .option])
        .disabled(!model.canCompare)
        .help(L10n.text(.compareHintSelect))
    }
}

/// Toolbar button of the main window.
struct CompareToolbarButton: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            if model.beginComparison() { openWindow(id: ServerCompareWindow.id) }
        } label: {
            Label(L10n.text(.compareMenu), systemImage: "chart.bar.xaxis")
        }
        .labelStyle(.iconOnly)
        .disabled(!model.canCompare)
        .help(model.canCompare ? "\(L10n.text(.compareMenu)) (⌥⌘C)"
              : "\(L10n.text(.compareHintSelect)) — \(L10n.text(.compareCmdClickHint))")
        .accessibilityLabel(L10n.text(.compareMenu))
        .accessibilityIdentifier("toolbarCompare")
    }
}
