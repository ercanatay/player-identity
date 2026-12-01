import AppKit
import Charts
import SwiftUI

/// §86.6 server details → "Connection quality": duration, start / cancel (⌘T), progress, live chart, the result card
/// (badge, three layers, sentence, interface, date; Copy; report and route test are prepared), the last five tests.
struct QualityTestSection: View {
    @Bindable var model: AppModel
    let serverID: UUID
    @State private var duration = QualityTestRequest.defaultDuration
    @State private var selected: QualityRecord?
    @State private var copied = false
    @State private var showsReport = false
    @State private var showsRoute = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow

    private var entry: ServerEntry? { model.servers.first { $0.id == serverID } }
    private var run: AppModel.QualityRun? { model.qualityRuns[serverID] }
    private var latest: QualityTestResult? { model.qualityResults[serverID] }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(L10n.text(.qualityTitle)).font(.headline)
                Spacer()
                Picker(L10n.text(.qualityDuration), selection: $duration) {
                    ForEach(QualityTestRequest.durations, id: \.self) { seconds in
                        Text(L10n.format(.qualitySeconds, String(seconds))).tag(seconds)
                    }
                }
                .pickerStyle(.menu)
                .fixedSize()
                .disabled(run != nil)
                .accessibilityIdentifier("qualityDuration")
                // ⌘T starts the test or cancels a running one.
                Button(run == nil ? L10n.text(.qualityStart) : L10n.text(.qualityCancel)) {
                    model.toggleQualityTest(for: serverID, duration: duration)
                }
                .keyboardShortcut("t", modifiers: .command)
                .controlSize(.small)
                .accessibilityIdentifier("qualityStart")
                Button(L10n.text(.qualityRoute)) { showsRoute = true }
                    .controlSize(.small)
                    .accessibilityIdentifier("routeOpen")
            }
            if let run {
                ProgressView(value: run.fraction) {
                    Text(L10n.format(.qualityRunning, String(Int(run.elapsed.rounded())), String(run.durationSeconds)))
                        .font(.caption)
                }
                .accessibilityIdentifier("qualityProgress")
                chart(run.a2sSeries.map { $0 }, summary: nil)
            } else if let shown = selected ?? latest?.record {
                result(shown)
            } else {
                Text(L10n.text(.qualityIntro)).font(.caption).foregroundStyle(Palette.text2)
            }
            if let message = model.qualityMessages[serverID] {
                Text(message.text)
                    .font(.caption)
                    .foregroundStyle(Palette.orangeText)
                    .accessibilityIdentifier("qualityMessage")
            }
            recent
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("qualityTest")
        .onAppear { model.loadQualityRecords(for: serverID) }
        .sheet(isPresented: $showsReport) {
            DiscordReportSheet(model: model, serverID: serverID, source: .quality) { showsReport = false }
        }
        .sheet(isPresented: $showsRoute) {
            RouteTestSheet(model: model, serverID: serverID) { showsRoute = false }
        }
    }

    // MARK: result card

    @ViewBuilder
    private func result(_ record: QualityRecord) -> some View {
        let isLatest = latest?.record == record
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(record.verdict.title)
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(color(record.verdict).opacity(0.18)))
                    .foregroundStyle(color(record.verdict))
                    .accessibilityIdentifier("qualityBadge")
                Text("\(record.interfaceKind.title) · \(record.ts.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(Palette.text2)
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                GridRow {
                    Text("")
                    header(L10n.text(.qualityColLoss)); header(L10n.text(.qualityColMedian))
                    header(L10n.text(.qualityColP95)); header(L10n.text(.qualityColJitter))
                }
                row(.gateway, record)
                row(.icmp, record)
                row(.a2s, record)
            }
            if let hint = record.hint {
                Text(hint.text(wifi: record.interfaceKind == .wifi)).font(.callout).fixedSize(horizontal: false, vertical: true)
            } else if record.verdict == .unmeasurable {
                Text(L10n.text(.qualityServerSilent)).font(.callout)
            }
            if isLatest, let latest { chart(latest.a2sSeries.map { $0 }, summary: latest.record.layers.a2s) }
            HStack(spacing: 8) {
                Button(copied ? L10n.text(.actionCopied) : L10n.text(.actionCopy)) {
                    if model.copyQualityResult(record, for: serverID) {
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copied = false
                        }
                    }
                }
                .controlSize(.small)
                .accessibilityIdentifier("qualityCopy")
                Button(L10n.text(.qualityReport)) { showsReport = true }.controlSize(.small).accessibilityIdentifier("qualityReport")
                Button(L10n.text(.qualityRoute)) { showsRoute = true }.controlSize(.small)
            }
            // §92.6 a Fair / Poor result points to the config health check.
            if record.verdict == .fair || record.verdict == .poor {
                Button(L10n.text(.cfghealthQualityLink)) {
                    model.requestedCfgTab = .health
                    openWindow(id: CfgManagerWindow.id)
                }
                .buttonStyle(.link)
                .controlSize(.small)
                .accessibilityIdentifier("qualityHealthLink")
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Palette.inset))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("qualityResult")
    }

    private func header(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(Palette.text2)
    }

    @ViewBuilder
    private func row(_ layer: QualityLayer, _ record: QualityRecord) -> some View {
        let stats: LayerStats? = layer == .gateway ? record.layers.gateway : layer == .icmp ? record.layers.icmp : record.layers.a2s
        GridRow {
            Text(QualityReportText.layerTitle(layer)).font(.callout)
            if let stats, !stats.noReply {
                Text("\(QualityRecord.format(stats.lossPct))%").monospacedDigit()
                Text(stats.median.map { "\(QualityRecord.format($0)) ms" } ?? "—").monospacedDigit()
                Text(stats.p95.map { "\(QualityRecord.format($0)) ms" } ?? "—").monospacedDigit()
                Text(stats.jitter.map { "\(QualityRecord.format($0)) ms" } ?? "—").monospacedDigit()
            } else {
                Text(QualityReportText.layerLine(record, layer, latest?.gatewayState))
                    .font(.caption)
                    .foregroundStyle(Palette.text2)
                    .gridCellColumns(4)
            }
        }
    }

    private func color(_ verdict: QualityVerdict) -> Color {
        switch verdict {
        case .good: return Palette.greenText
        case .fair: return Palette.orangeText
        case .poor: return Palette.redText
        case .unmeasurable: return Palette.text2
        }
    }

    // MARK: chart

    /// A2S round-trip points; a lost attempt is a red vertical line (§86.6). The VoiceOver label is the summary.
    private func chart(_ series: [QualityProbeResult?], summary: LayerStats?) -> some View {
        let finished = series.compactMap { $0 }
        let lossless = QualityMath.stats(finished)
        return Chart {
            ForEach(Array(series.enumerated()), id: \.offset) { index, result in
                let time = Double(index) * QualityTestRunner.interval
                switch result {
                case .reply(let rtt)?:
                    PointMark(x: .value("t", time), y: .value("ms", rtt)).symbolSize(14).foregroundStyle(Palette.accentText)
                case .lost?, .late?:
                    RuleMark(x: .value("t", time)).foregroundStyle(Palette.red.opacity(0.55))
                case nil:
                    RuleMark(x: .value("t", -1)).opacity(0)
                }
            }
        }
        .chartYAxisLabel(L10n.text(.qualityChartRTT))
        .frame(height: 90)
        .transaction { if reduceMotion { $0.animation = nil } }
        .accessibilityLabel(QualityReportText.chartSummary(finished, summary ?? lossless))
        .accessibilityIdentifier("qualityChart")
    }

    // MARK: recent tests

    @ViewBuilder
    private var recent: some View {
        let records = model.qualityRecords[serverID] ?? []
        if !records.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.text(.qualityRecent)).font(.caption).foregroundStyle(Palette.text2)
                ForEach(Array(records.enumerated()), id: \.offset) { _, record in
                    Button {
                        selected = record
                    } label: {
                        HStack {
                            Text(record.ts.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(Palette.text2)
                            Text(record.summary)
                            Spacer()
                        }
                        .font(.caption)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("qualityRecent")
                }
            }
        }
    }
}
