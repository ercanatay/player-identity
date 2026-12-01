import SwiftUI
import UniformTypeIdentifiers

/// §94.6 the Owner Panel of a marked server: uptime (24 h / 7 d / 30 d / 90 d), outages, the busy-hours heat map, the peak,
/// the map share, the read-only RCON console, the monitoring settings and the exports (CSV, JSON, status page).
struct OwnerPanelSheet: View {
    @Bindable var model: AppModel
    let serverID: UUID
    let onClose: () -> Void
    @State private var data: AppModel.OwnerPanelData?
    @State private var loaded = false
    @State private var message: String?

    private var entry: ServerEntry? { model.servers.first { $0.id == serverID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(L10n.text(.ownerPanelTitle)) · \(entry?.label ?? "")").font(TypeScale.headline)
                Spacer()
                Button(L10n.text(.actionClose), action: onClose).keyboardShortcut(.cancelAction)
            }
            if !model.menuBarEnabled {
                Label(L10n.text(.ownerSetNeedsMenuBar), systemImage: StatusLevel.orange.symbolName)
                    .font(.callout).foregroundStyle(Palette.orangeText).accessibilityIdentifier("ownerNeedsMenuBar")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let data {
                        uptime(data)
                        incidents(data)
                        heatmap(data)
                        peakAndMaps(data)
                    } else if loaded {
                        Text(L10n.text(.ownerPanelNoData)).foregroundStyle(Palette.text2)
                    } else {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                    rcon
                    settings
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 8)
            }
            exports
            if let message { Text(message).font(.callout).foregroundStyle(Palette.text2).accessibilityIdentifier("ownerMessage") }
        }
        .padding(20)
        .frame(minWidth: 680, minHeight: 620)
        .task {
            data = await model.loadOwnerPanel(for: serverID)
            loaded = true
        }
    }

    // MARK: sections

    private func uptime(_ data: AppModel.OwnerPanelData) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.text(.ownerPanelUptime)).font(.headline)
            HStack(alignment: .top, spacing: 12) {
                ForEach(Array(OwnerAnalysis.windows.enumerated()), id: \.offset) { index, window in
                    let result = data.uptimes[index]
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.text(window.title)).font(.caption).foregroundStyle(Palette.text2)
                        Text(OwnerText.percent(result.percent)).font(.title2.bold())
                        Text(L10n.format(.ownerPanelCoverage, OwnerText.percent(result.coverage))).font(.caption2).foregroundStyle(Palette.text2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Palette.inset, in: RoundedRectangle(cornerRadius: Radius.inner))
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("ownerUptime\(index)")
                }
            }
        }
    }

    private func incidents(_ data: AppModel.OwnerPanelData) -> some View {
        let list = OwnerAnalysis.incidents(data.incidents, serverID: serverID, now: data.now, window: 90 * OwnerAnalysis.day)
        return VStack(alignment: .leading, spacing: 4) {
            Text(L10n.text(.ownerPanelIncidents)).font(.headline)
            if list.isEmpty {
                Text(L10n.text(.ownerPanelNoIncidents)).font(.callout).foregroundStyle(Palette.text2)
            }
            ForEach(list.prefix(20)) { incident in
                Text(L10n.format(.ownerPanelIncidentLine, OwnerText.utc(incident.start),
                                 incident.durationSec.map(OwnerText.duration) ?? L10n.text(.ownerPanelOngoing), incident.lastMap ?? "—"))
                    .font(.callout)
            }
            ForEach(data.gaps.sorted { $0.start > $1.start }.prefix(5)) { gap in
                Text("\(OwnerText.utc(gap.start)) → \(OwnerText.utc(gap.end)) · \(gapText(gap.reason))")
                    .font(.caption).foregroundStyle(Palette.text2)
            }
        }
    }

    private func gapText(_ reason: OwnerGap.Reason) -> String {
        switch reason {
        case .local: return L10n.text(.ownerPanelGapLocal)
        case .sleep: return L10n.text(.ownerPanelGapSleep)
        case .closed: return L10n.text(.ownerPanelGapClosed)
        }
    }

    private func heatmap(_ data: AppModel.OwnerPanelData) -> some View {
        let calendar = Calendar.current
        let symbols = calendar.shortWeekdaySymbols
        let names = (0..<7).map { symbols[($0 + 1) % 7] }             // Monday first
        let top = data.heatmap.flatMap { $0 }.compactMap { $0 }.max() ?? 0
        return VStack(alignment: .leading, spacing: 4) {
            Text(L10n.text(.ownerPanelHeatmap)).font(.headline)
            ForEach(0..<7, id: \.self) { row in
                HStack(spacing: 2) {
                    Text(names[row]).font(.caption2).frame(width: 34, alignment: .leading).foregroundStyle(Palette.text2)
                    ForEach(0..<24, id: \.self) { hour in
                        let value = data.heatmap[row][hour]
                        RoundedRectangle(cornerRadius: 2)
                            .fill(value.map { Palette.accent.opacity(0.15 + 0.85 * ($0 / Swift.max(top, 1))) } ?? Palette.inset)
                            .frame(height: 14)
                            .help(value.map { "\(names[row]) \(hour):00 · \(String(format: "%.1f", $0))" } ?? "")
                    }
                }
            }
            HStack(spacing: 2) {
                Spacer().frame(width: 34)
                ForEach(0..<24, id: \.self) { hour in
                    Text(hour % 6 == 0 ? String(hour) : "").font(.system(size: 8)).frame(maxWidth: .infinity)
                }
            }
        }
        .accessibilityIdentifier("ownerHeatmap")
    }

    private func peakAndMaps(_ data: AppModel.OwnerPanelData) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let peak = data.peak {
                Text(L10n.format(.ownerPanelPeak, String(peak.players), OwnerText.utc(peak.at))).font(.callout)
            }
            Text(L10n.text(.ownerPanelMaps)).font(.headline)
            ForEach(Array(data.maps.prefix(8).enumerated()), id: \.offset) { _, item in
                HStack {
                    Text(verbatim: item.map).font(.callout)
                    Spacer()
                    Text(OwnerText.percent(item.share)).font(.callout.monospacedDigit()).foregroundStyle(Palette.text2)
                }
            }
        }
    }

    @ViewBuilder
    private var rcon: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.text(.ownerPanelRcon)).font(.headline)
            if entry?.rconEnabled == true {
                RconConsoleSection(model: model, serverID: serverID)
            } else {
                Text(L10n.text(.ownerPanelRconHint)).font(.callout).foregroundStyle(Palette.text2)
            }
        }
    }

    private var settings: some View {
        DisclosureGroup(L10n.text(.ownerPanelSettings)) {
            VStack(alignment: .leading, spacing: 8) {
                Picker(L10n.text(.ownerSetInterval), selection: $model.ownerSettings.interval) {
                    ForEach([30, 60, 120, 180, 300], id: \.self) { Text(L10n.format(.ownerSetSeconds, String($0))).tag($0) }
                }
                .fixedSize().accessibilityIdentifier("ownerInterval")
                Stepper(value: $model.ownerSettings.failThreshold, in: OwnerSettings.thresholdRange) {
                    Text("\(L10n.text(.ownerSetThreshold)): \(model.ownerSettings.failThreshold)")
                }
                Toggle(L10n.text(.ownerSetHighPing), isOn: $model.ownerSettings.highPingEnabled)
                Stepper(value: $model.ownerSettings.highPingMs, in: OwnerSettings.highPingRange, step: 50) {
                    Text("\(L10n.text(.ownerSetHighPingMs)): \(model.ownerSettings.highPingMs)")
                }
                .disabled(!model.ownerSettings.highPingEnabled)
                Toggle(L10n.text(.ownerSetEmpty), isOn: $model.ownerSettings.emptyEnabled)
                Stepper(value: $model.ownerSettings.emptyHours, in: OwnerSettings.emptyHoursRange) {
                    Text("\(L10n.text(.ownerSetEmptyHours)): \(model.ownerSettings.emptyHours)")
                }
                .disabled(!model.ownerSettings.emptyEnabled)
                Toggle(L10n.text(.ownerSetIgnoreQuiet), isOn: $model.ownerSettings.ignoreQuietHours)
                Toggle(L10n.text(.ownerSetHideAddress), isOn: $model.ownerSettings.hideAddress)
            }
            .padding(.top, 6)
        }
    }

    private var exports: some View {
        HStack {
            Button(L10n.text(.ownerExportCsv)) { export(.csv) }.accessibilityIdentifier("ownerExportCSV")
            Button(L10n.text(.ownerExportJson)) { export(.json) }.accessibilityIdentifier("ownerExportJSON")
            Button(L10n.text(.ownerExportHtml)) { export(.html) }.accessibilityIdentifier("ownerExportHTML")
            Spacer()
        }
    }

    private func export(_ format: OwnerExportFormat) {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        let base = (entry?.label.isEmpty == false ? entry?.label : entry?.host) ?? "server"
        switch format {
        case .csv: panel.allowedContentTypes = [.commaSeparatedText]; panel.nameFieldStringValue = "\(base)-owner.csv"
        case .json: panel.allowedContentTypes = [.json]; panel.nameFieldStringValue = "\(base)-owner.json"
        case .html: panel.allowedContentTypes = [.html]; panel.nameFieldStringValue = "status.html"
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            if format == .html {
                switch await model.exportOwnerStatusPage(for: serverID, to: url) {
                case .success: message = L10n.text(.ownerExportDone)
                case .failure(let error): message = failureText(error)
                }
                return
            }
            guard let text = await model.ownerExport(for: serverID, format: format) else { return }
            do {
                try Data(text.utf8).write(to: url, options: .atomic)
                message = L10n.text(.ownerExportDone)
            } catch {
                message = L10n.format(.ownerExportFailed, error.localizedDescription)
            }
        }
    }

    private func failureText(_ error: OwnerExportError) -> String {
        switch error {
        case .unknownServer: return L10n.text(.discordUiNoServer)
        case .write(let reason): return L10n.format(.ownerExportFailed, reason)
        }
    }
}
