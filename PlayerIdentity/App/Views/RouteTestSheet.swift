import AppKit
import Charts
import SwiftUI

/// §87.5 the route test page (a sheet): rounds, start / cancel, the diagnosis sentence, the stops table with the status
/// colours, the median delay per stop, and Copy (masked unless "Show full addresses" is on for that copy).
struct RouteTestSheet: View {
    @Bindable var model: AppModel
    let serverID: UUID
    let onClose: () -> Void
    @State private var rounds = RouteTestRequest.defaultRounds
    @State private var showFull = false
    @State private var copied = false

    private var entry: ServerEntry? { model.servers.first { $0.id == serverID } }
    private var run: (round: Int, total: Int)? { model.routeRuns[serverID] }

    /// This session's result, else the stored one of the server.
    private var result: RouteTestResult? {
        if let session = model.routeResults[serverID] { return session }
        guard let stored = model.storedRoute(for: serverID) else { return nil }
        return RouteTestResult(record: stored, completedRounds: stored.rounds, timeLimited: false,
                               analysis: RouteAnalyzer.analyze(stored.hops, target: stored.target))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(L10n.text(.qualityRoute)) · \(entry?.label ?? "")").font(TypeScale.headline)
                Spacer()
                Button(L10n.text(.actionClose), action: onClose).keyboardShortcut(.cancelAction)
            }
            Text(L10n.text(.routeIntro)).font(.caption).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
            controls
            if let message = model.routeMessages[serverID] {
                Text(message.text).font(.caption).foregroundStyle(Palette.orangeText).accessibilityIdentifier("routeMessage")
            }
            if let result {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        summary(result)
                        table(result)
                        chart(result)
                    }
                }
            } else {
                Spacer()
            }
        }
        .padding(20)
        .frame(minWidth: 640, minHeight: 460)
        .accessibilityIdentifier("routeTestSheet")
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Picker(L10n.text(.routeRounds), selection: $rounds) {
                ForEach(RouteTestRequest.roundChoices, id: \.self) { Text(String($0)).tag($0) }
            }
            .pickerStyle(.menu)
            .fixedSize()
            .disabled(run != nil)
            .accessibilityIdentifier("routeRounds")
            if let run {
                ProgressView().controlSize(.small)
                Text(L10n.format(.routeRunning, String(max(1, run.round)), String(run.total))).font(.caption)
                Button(L10n.text(.routeCancel)) { model.cancelRouteTest(for: serverID) }.accessibilityIdentifier("routeCancel")
            } else {
                Button(L10n.text(.routeStart)) { model.startRouteTest(for: serverID, rounds: rounds) }
                    .accessibilityIdentifier("routeStart")
            }
            Spacer()
            if let result {
                Toggle(L10n.text(.routeShowFull), isOn: $showFull).toggleStyle(.checkbox).font(.caption)
                    .accessibilityIdentifier("routeShowFull")
                Button(copied ? L10n.text(.actionCopied) : L10n.text(.actionCopy)) {
                    if model.copyRouteResult(result, for: serverID, showFullAddresses: showFull) {
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copied = false
                        }
                    }
                }
                .accessibilityIdentifier("routeCopy")
            }
        }
    }

    @ViewBuilder
    private func summary(_ result: RouteTestResult) -> some View {
        Text(result.analysis.diagnosis)
            .font(.callout.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("routeDiagnosis")
        if result.analysis.destinationSilent {
            Text(L10n.text(.routeDestinationSilent)).font(.caption).foregroundStyle(Palette.text2)
                .fixedSize(horizontal: false, vertical: true)
        }
        if result.timeLimited {
            Text(L10n.text(.routeTimeLimit)).font(.caption).foregroundStyle(Palette.orangeText)
                .accessibilityIdentifier("routeTimeLimit")
        }
    }

    private func table(_ result: RouteTestResult) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
            GridRow {
                head(L10n.text(.routeColHop)); head(L10n.text(.routeColAddress)); head(L10n.text(.routeColLoss))
                head(L10n.text(.routeColMin)); head(L10n.text(.routeColMedian)); head(L10n.text(.routeColMax)); head(L10n.text(.routeColClass))
            }
            ForEach(result.record.hops, id: \.n) { hop in
                let state = result.analysis.states[hop.n] ?? .normal
                GridRow {
                    Text(String(hop.n)).monospacedDigit().foregroundStyle(color(state))
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: RouteReportText.address(hop, maskAddresses: false)).font(TypeScale.mono).lineLimit(1)
                            .foregroundStyle(color(state))
                        if state == .rateLimited || state == .unverified {
                            Text(L10n.text(state == .unverified ? .routeNoteUnverified : .routeNoteRateLimit)).font(.caption2).foregroundStyle(Palette.text3)
                        }
                    }
                    Text("\(QualityRecord.format(hop.lossPct))%").monospacedDigit()
                    ms(hop.min); ms(hop.median); ms(hop.max)
                    Text(hop.cls.title).font(.caption).foregroundStyle(Palette.text2)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.format(.routeA11y, String(result.record.hops.count),
                                        L10n.text(result.analysis.destinationReached ? .routeA11yReached : .routeA11yNotReached))
                            + ". " + result.analysis.diagnosis)
        .accessibilityIdentifier("routeTable")
    }

    private func head(_ text: String) -> some View { Text(text).font(.caption).foregroundStyle(Palette.text2) }

    private func ms(_ value: Double?) -> some View {
        Text(value.map { QualityRecord.format($0) } ?? "—").monospacedDigit()
    }

    private func color(_ state: RouteHopState) -> Color {
        switch state {
        case .normal: return Palette.text
        case .rateLimited, .unverified: return Palette.text3
        case .loss: return Palette.redText
        case .jump: return Palette.orangeText
        }
    }

    private func chart(_ result: RouteTestResult) -> some View {
        Chart {
            ForEach(result.record.hops.filter { $0.median != nil }, id: \.n) { hop in
                LineMark(x: .value("#", hop.n), y: .value("ms", hop.median ?? 0)).foregroundStyle(Palette.accentText)
                PointMark(x: .value("#", hop.n), y: .value("ms", hop.median ?? 0)).foregroundStyle(Palette.accentText)
            }
        }
        .chartYAxisLabel(L10n.text(.routeChartTitle))
        .frame(height: 140)
        .accessibilityHidden(true)       // the table label carries the summary
    }
}
