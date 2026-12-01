import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The two pages of the config window.
enum CfgManagerTab: Hashable { case backups, health }

/// §91.7 "Config files": backups on the left, the difference on the right; Back Up · Compare · Restore · Sets. While the
/// game runs a yellow strip says so and every button that writes is off.
struct CfgManagerWindow: View {
    static let id = "cfgManager"

    enum Source: Hashable {
        case current
        case snapshot(String)
    }

    enum Tab: Hashable { case semantic, raw }
    @State private var page = CfgManagerTab.backups

    @Bindable var model: AppModel
    @State private var selection: Source = .current
    @State private var compareWith: Source?
    @State private var tab = Tab.semantic
    @State private var showsRestore = false
    @State private var showsSets = false
    @State private var message: String?

    private var title: String { L10n.text(.cfgTitle) }

    private func files(_ source: Source) -> [CfgFile: [UInt8]] {
        switch source {
        case .current: return model.cfgCurrentFiles()
        case .snapshot(let id): return model.cfgSnapshotFiles(id) ?? [:]
        }
    }

    /// What is shown: `selection` (older) → `compareWith`, or → the current files.
    private var comparison: (old: [CfgFile: [UInt8]], new: [CfgFile: [UInt8]]) {
        (files(selection), files(compareWith ?? .current))
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.cfgGameRunning {
                Text(L10n.text(.cfgGameRunning))
                    .font(.callout)
                    .frame(maxWidth: .infinity)
                    .padding(8)
                    .background(Palette.orangeTint)
                    .foregroundStyle(Palette.orangeText)
                    .accessibilityIdentifier("cfgGameRunning")
            }
            Picker("", selection: $page) {
                Text(L10n.text(.cfghealthTabBackups)).tag(CfgManagerTab.backups)
                Text(L10n.text(.cfghealthTabHealth)).tag(CfgManagerTab.health)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize().padding(.vertical, 6)
            .accessibilityIdentifier("cfgPage")
            if page == .health {
                CfgHealthView(model: model)
            } else {
                HSplitView {
                    sidebar.frame(minWidth: 220, idealWidth: 250, maxWidth: 320)
                    detail.frame(minWidth: 460)
                }
            }
        }
        .frame(minWidth: 760, minHeight: 480)
        .toolbar {
            ToolbarItemGroup {
                Button { backUp() } label: { Label(L10n.text(.cfgToolbarBackup), systemImage: "externaldrive.badge.plus") }
                    .help(L10n.text(.cfgToolbarBackup)).accessibilityIdentifier("cfgBackup")
                Menu {
                    Button(L10n.text(.cfgCurrent)) { compareWith = .current }
                    ForEach(model.cfgSnapshots) { info in Button(label(info)) { compareWith = .snapshot(info.id) } }
                    if compareWith != nil { Divider(); Button(L10n.text(.actionCancel)) { compareWith = nil } }
                } label: { Label(L10n.text(.cfgToolbarCompare), systemImage: "arrow.left.arrow.right") }
                    .accessibilityIdentifier("cfgCompare")
                Button { showsRestore = true } label: { Label(L10n.text(.cfgToolbarRestore), systemImage: "arrow.counterclockwise") }
                    .disabled(model.cfgGameRunning || selection == .current)
                    .help(L10n.text(.cfgToolbarRestore)).accessibilityIdentifier("cfgRestore")
                Button { showsSets = true } label: { Label(L10n.text(.cfgToolbarSets), systemImage: "square.stack.3d.up") }
                    .help(L10n.text(.cfgToolbarSets)).accessibilityIdentifier("cfgSets")
            }
        }
        .task {
            model.refreshCfgState()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                model.refreshCfgState()                                                    // the strip follows the game
            }
        }
        .onChange(of: model.requestedCfgTab, initial: true) { _, tab in
            guard let tab else { return }
            page = tab
            model.requestedCfgTab = nil
        }
        .onChange(of: model.cfgSetToApply, initial: true) { _, id in if id != nil { showsSets = true } }
        .sheet(isPresented: $showsRestore) {
            if case .snapshot(let id) = selection {
                CfgRestoreSheet(model: model, snapshotID: id) { showsRestore = false }
            }
        }
        .sheet(isPresented: $showsSets) { CfgSetsSheet(model: model) { showsSets = false } }
        .accessibilityIdentifier("cfgManager")
    }

    private func label(_ info: CfgSnapshotInfo) -> String {
        "\(info.createdAt.formatted(date: .abbreviated, time: .standard)) · \(info.reason.title)"
    }

    private func backUp() {
        switch model.createCfgSnapshot() {
        case .success(let info): message = L10n.format(.cfgSnapshotCreated, info.createdAt.formatted(date: .abbreviated, time: .standard))
        case .failure(let error): message = error.text
        }
    }

    // MARK: sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            List(selection: $selection) {
                Label(L10n.text(.cfgCurrent), systemImage: "doc.text").tag(Source.current)
                Section(L10n.text(.cfgToolbarBackup)) {
                    if model.cfgSnapshots.isEmpty { Text(L10n.text(.cfgSnapshotNone)).font(.caption).foregroundStyle(Palette.text3) }
                    ForEach(model.cfgSnapshots) { info in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(info.createdAt.formatted(date: .abbreviated, time: .standard)).font(.callout)
                            Text("\(info.reason.title) · \(L10n.format(.cfgSnapshotFiles, String(info.manifest.files.count)))")
                                .font(.caption).foregroundStyle(Palette.text2)
                        }
                        .tag(Source.snapshot(info.id))
                        .contextMenu { Button(L10n.text(.actionDelete), role: .destructive) { model.deleteCfgSnapshot(info.id) } }
                    }
                }
            }
            if let message {
                Text(message).font(.caption).foregroundStyle(Palette.text2).padding(8).accessibilityIdentifier("cfgMessage")
            }
        }
    }

    // MARK: detail

    private var detail: some View {
        let pair = comparison
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(headline).font(TypeScale.headline)
                Spacer()
                Picker("", selection: $tab) {
                    Text(L10n.text(.cfgTabSemantic)).tag(Tab.semantic)
                    Text(L10n.text(.cfgTabRaw)).tag(Tab.raw)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .accessibilityIdentifier("cfgTab")
            }
            if selection == .current && compareWith == nil {
                Text(L10n.text(.cfgCompareHint)).foregroundStyle(Palette.text2)
                Spacer()
            } else {
                CfgDiffView(old: pair.old, new: pair.new, raw: tab == .raw)
            }
        }
        .padding(12)
    }

    private var headline: String {
        func name(_ source: Source) -> String {
            switch source {
            case .current: return L10n.text(.cfgCurrent)
            case .snapshot(let id): return model.cfgSnapshots.first { $0.id == id }.map(label) ?? id
            }
        }
        return "\(name(selection)) → \(name(compareWith ?? .current))"
    }
}

/// The difference between two states of the three files: by settings (grouped, with changed / added / removed) or the
/// raw line diff. Secrets are hidden by the diff itself.
struct CfgDiffView: View {
    let old: [CfgFile: [UInt8]]
    let new: [CfgFile: [UInt8]]
    let raw: Bool

    var body: some View {
        let changes = CfgDiff.semantic(old: old, new: new)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if raw {
                    ForEach(CfgFile.allCases, id: \.self) { file in
                        let lines = CfgDiff.raw(old: old[file] ?? [], new: new[file] ?? [])
                        if !lines.isEmpty {
                            Text(file.fileName).font(.caption.weight(.semibold)).foregroundStyle(Palette.text2)
                            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                                Text(verbatim: "\(prefix(line)) \(line.text)")
                                    .font(TypeScale.monoSmall)
                                    .foregroundStyle(color(line))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    if CfgFile.allCases.allSatisfy({ CfgDiff.raw(old: old[$0] ?? [], new: new[$0] ?? []).isEmpty }) { none }
                } else if changes.isEmpty {
                    none
                } else {
                    ForEach(CfgGroup.allCases, id: \.self) { group in
                        let items = changes.filter { $0.group == group }
                        if !items.isEmpty {
                            Text(group.title).font(.callout.weight(.semibold))
                            ForEach(items) { change in CfgChangeRow(change: change) }
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("cfgDiff")
    }

    private var none: some View { Text(L10n.text(.cfgNoDifference)).foregroundStyle(Palette.text2) }

    private func prefix(_ line: CfgRawLine) -> String { line.kind == .added ? "+" : line.kind == .removed ? "−" : " " }

    private func color(_ line: CfgRawLine) -> Color {
        line.kind == .added ? Palette.greenText : line.kind == .removed ? Palette.redText : Palette.text2
    }
}

struct CfgChangeRow: View {
    let change: CfgEntryChange

    var body: some View {
        HStack(spacing: 8) {
            Text(change.kind.title).font(.caption2.weight(.semibold)).foregroundStyle(tint).frame(width: 64, alignment: .leading)
            Text(verbatim: "\(change.entryKind == .bind || change.entryKind == .unbind ? "bind " : "")\(change.key)")
                .font(TypeScale.monoSmall)
            Spacer()
            Text(verbatim: "\(change.shownOld ?? "—") → \(change.shownNew ?? "—")").font(TypeScale.monoSmall).foregroundStyle(Palette.text2)
            Text(change.file.fileName).font(.caption2).foregroundStyle(Palette.text3)
        }
        .accessibilityElement(children: .combine)
    }

    private var tint: Color {
        switch change.kind {
        case .added: return Palette.greenText
        case .removed: return Palette.redText
        case .changed: return Palette.orangeText
        }
    }
}

/// §91.5 restore: everything, or the chosen settings; the preview, then Write; the result card.
struct CfgRestoreSheet: View {
    @Bindable var model: AppModel
    let snapshotID: String
    let onClose: () -> Void
    @State private var chosen: Set<String> = []
    @State private var selective = false
    @State private var result: String?
    @State private var error: String?

    private var changes: [CfgEntryChange] {
        CfgDiff.semantic(old: model.cfgCurrentFiles(), new: model.cfgSnapshotFiles(snapshotID) ?? [:])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.text(.cfgRestoreTitle)).font(TypeScale.headline)
                Spacer()
                Button(L10n.text(.actionClose), action: onClose).keyboardShortcut(.cancelAction)
            }
            if model.cfgGameRunning { Text(L10n.text(.cfgGameRunning)).font(.callout).foregroundStyle(Palette.orangeText) }
            if let result {
                Text(result).font(.callout.weight(.semibold)).accessibilityIdentifier("cfgRestoreResult")
            } else {
                Text(L10n.text(.cfgRestorePreview)).font(.caption).foregroundStyle(Palette.text2)
                Picker("", selection: $selective) {
                    Text(L10n.text(.cfgRestoreAll)).tag(false)
                    Text(L10n.text(.cfgRestoreSelected)).tag(true)
                }
                .pickerStyle(.segmented).labelsHidden()
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        if changes.isEmpty { Text(L10n.text(.cfgNoDifference)).foregroundStyle(Palette.text2) }
                        ForEach(changes) { change in
                            HStack {
                                if selective {
                                    Toggle("", isOn: Binding(get: { chosen.contains(change.id) },
                                                             set: { if $0 { chosen.insert(change.id) } else { chosen.remove(change.id) } }))
                                        .labelsHidden().accessibilityLabel(change.key)
                                }
                                CfgChangeRow(change: change)
                            }
                        }
                    }
                }
                .frame(minHeight: 160)
                if let error { Text(error).font(.caption).foregroundStyle(Palette.orangeText) }
                HStack {
                    Spacer()
                    Button(L10n.text(.cfgWriteConfirm)) { restore() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.cfgGameRunning || changes.isEmpty || (selective && chosen.isEmpty))
                        .accessibilityIdentifier("cfgRestoreConfirm")
                }
            }
        }
        .padding(20)
        .frame(minWidth: 560, minHeight: 360)
    }

    private func restore() {
        switch model.restoreCfg(snapshot: snapshotID, keys: selective ? chosen : nil) {
        case .success(let outcome):
            result = L10n.format(.cfgRestoreResult, String(outcome.count))
                + (outcome.snapshotID.map { "\n" + L10n.format(.cfgRestoreBackupTaken, $0) } ?? "")
        case .failure(let failure):
            error = failure.text
        }
    }
}

/// §91.6 sets: create (from the current files or a backup), apply with a preview, link to the profile, export, import.
struct CfgSetsSheet: View {
    @Bindable var model: AppModel
    let onClose: () -> Void
    @State private var creating: CfgSetDraft?
    @State private var applying: CfgSet?
    @State private var importing: (CfgSetShare.Preview)?
    @State private var message: String?
    @State private var renaming: CfgSet?
    @State private var renameText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.text(.cfgSetsTitle)).font(TypeScale.headline)
                Spacer()
                Button(L10n.text(.cfgSetsImport)) { importFile() }.controlSize(.small)
                Button(L10n.text(.cfgSetsNew)) { creating = CfgSetDraft() }.controlSize(.small).accessibilityIdentifier("cfgSetNew")
                Button(L10n.text(.actionClose), action: onClose).keyboardShortcut(.cancelAction)
            }
            if model.cfgGameRunning { Text(L10n.text(.cfgGameRunning)).font(.callout).foregroundStyle(Palette.orangeText) }
            if let message { Text(message).font(.caption).foregroundStyle(Palette.text2).accessibilityIdentifier("cfgSetsMessage") }
            if model.cfgSets.isEmpty { Text(L10n.text(.cfgSetsEmpty)).foregroundStyle(Palette.text2) }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(model.cfgSets) { set in row(set) }
                }
            }
        }
        .padding(20)
        .frame(minWidth: 620, minHeight: 360)
        .onAppear {
            model.reloadCfgSets()
            if let id = model.cfgSetToApply {                                          // the profile asked: preview, never write
                applying = model.cfgSets.first { $0.id == id }
                model.cfgSetToApply = nil
            }
        }
        .sheet(item: $creating) { draft in CfgSetCreateSheet(model: model, draft: draft) { creating = nil } }
        .sheet(item: $applying) { set in CfgSetApplySheet(model: model, set: set) { applying = nil } }
        .sheet(isPresented: Binding(get: { importing != nil }, set: { if !$0 { importing = nil } })) {
            if let preview = importing { CfgSetImportSheet(model: model, preview: preview) { importing = nil } }
        }
        .alert(L10n.text(.cfgSetsName), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(L10n.text(.cfgSetsName), text: $renameText)
            Button(L10n.text(.actionOK)) { if let renaming { model.renameCfgSet(id: renaming.id, to: renameText) } }
            Button(L10n.text(.actionCancel), role: .cancel) {}
        }
    }

    private func row(_ set: CfgSet) -> some View {
        let profile = model.profileList.active
        let linked = set.linkedProfileIDs.contains(profile.id)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(set.name).font(.callout.weight(.semibold))
                Text(L10n.format(.cfgSetsEntries, String(set.entries.count))).font(.caption).foregroundStyle(Palette.text2)
                Spacer()
                Button(L10n.text(.cfgSetsApply)) { applying = set }.controlSize(.small)
                    .disabled(model.cfgGameRunning).accessibilityIdentifier("cfgSetApply")
                Button(L10n.text(.cfgSetsExport)) { export(set) }.controlSize(.small)
                Button(L10n.text(.actionEdit)) { renameText = set.name; renaming = set }.controlSize(.small)
                Button(L10n.text(.actionDelete), role: .destructive) { model.deleteCfgSet(id: set.id) }.controlSize(.small)
            }
            Toggle(L10n.format(.cfgSetsLinkedTo, profile.name), isOn: Binding(
                get: { linked }, set: { model.linkCfgSet($0 ? set.id : nil, toProfile: profile.id) }))
                .toggleStyle(.checkbox).font(.caption)
                .accessibilityIdentifier("cfgSetLink")
        }
        .padding(8)
        .background(Palette.inset, in: RoundedRectangle(cornerRadius: Radius.inner))
    }

    private func export(_ set: CfgSet) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(set.name).\(CfgSetShare.fileExtension)"
        panel.allowedContentTypes = [UTType(filenameExtension: CfgSetShare.fileExtension) ?? .json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try CfgSetShare.export(set).write(to: url, options: .atomic) } catch { message = error.localizedDescription }
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: CfgSetShare.fileExtension) ?? .json, .json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url) else { message = L10n.text(.cfgErrorNotASet); return }
        switch CfgSetShare.preview(data) {
        case .success(let preview): importing = preview
        case .failure(let error): message = error.text
        }
    }
}

struct CfgSetDraft: Identifiable, Equatable {
    var id = UUID()
}

/// New set: a name and the settings picked from the current files or from a backup.
struct CfgSetCreateSheet: View {
    @Bindable var model: AppModel
    let draft: CfgSetDraft
    let onClose: () -> Void
    @State private var name = ""
    @State private var source = ""                       // "" = current files, else a snapshot id
    @State private var picked: Set<String> = []
    @State private var message: String?

    private var files: [CfgFile: [UInt8]] { source.isEmpty ? model.cfgCurrentFiles() : (model.cfgSnapshotFiles(source) ?? [:]) }
    private var built: CfgSetBuilder.Built { CfgSetBuilder.entries(from: files) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.text(.cfgSetsNew)).font(TypeScale.headline)
                Spacer()
                Button(L10n.text(.actionCancel), action: onClose).keyboardShortcut(.cancelAction)
            }
            TextField(L10n.text(.cfgSetsName), text: $name).accessibilityIdentifier("cfgSetName")
            Picker("", selection: $source) {
                Text(L10n.text(.cfgSetsFromCurrent)).tag("")
                ForEach(model.cfgSnapshots) { info in
                    Text("\(L10n.text(.cfgSetsFromSnapshot)): \(info.createdAt.formatted(date: .abbreviated, time: .standard))").tag(info.id)
                }
            }
            .labelsHidden()
            Text(L10n.text(.cfgSetsPickKeys)).font(.caption).foregroundStyle(Palette.text2)
            List(built.entries, id: \.id) { entry in
                Toggle(isOn: Binding(get: { picked.contains(entry.id) }, set: { if $0 { picked.insert(entry.id) } else { picked.remove(entry.id) } })) {
                    HStack {
                        Text(verbatim: "\(entry.kind == .bind ? "bind " : "")\(entry.key)").font(TypeScale.monoSmall)
                        Spacer()
                        Text(verbatim: entry.value).font(TypeScale.monoSmall).foregroundStyle(Palette.text2).lineLimit(1)
                    }
                }
            }
            .frame(minHeight: 200)
            if let message { Text(message).font(.caption).foregroundStyle(Palette.orangeText) }
            HStack {
                Spacer()
                Button(L10n.text(.cfgSetsSave)) { save() }.keyboardShortcut(.defaultAction).disabled(picked.isEmpty)
                    .accessibilityIdentifier("cfgSetSave")
            }
        }
        .padding(20)
        .frame(minWidth: 520, minHeight: 440)
        .onChange(of: source) { picked = [] }
    }

    private func save() {
        switch model.addCfgSet(name: name, entries: built.entries.filter { picked.contains($0.id) }) {
        case .success: onClose()
        case .failure(let error): message = error.text
        }
    }
}

/// Apply a set: the preview of what changes (and in which file), then Write.
struct CfgSetApplySheet: View {
    @Bindable var model: AppModel
    let set: CfgSet
    let onClose: () -> Void
    @State private var result: String?
    @State private var error: String?

    var body: some View {
        let plan = model.cfgSetPlan(set)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(L10n.text(.cfgSetsApply)) \(set.name)").font(TypeScale.headline)
                Spacer()
                Button(L10n.text(.actionClose), action: onClose).keyboardShortcut(.cancelAction)
            }
            if model.cfgGameRunning { Text(L10n.text(.cfgGameRunning)).font(.callout).foregroundStyle(Palette.orangeText) }
            if let result {
                Text(result).font(.callout.weight(.semibold)).accessibilityIdentifier("cfgSetApplied")
            } else if case .success(let value) = plan {
                Text(L10n.text(.cfgRestorePreview)).font(.caption).foregroundStyle(Palette.text2)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        if value.changes.isEmpty { Text(L10n.text(.cfgNoDifference)).foregroundStyle(Palette.text2) }
                        ForEach(value.changes) { change in CfgChangeRow(change: change) }
                    }
                }
                .frame(minHeight: 160)
                if let error { Text(error).font(.caption).foregroundStyle(Palette.orangeText) }
                HStack {
                    Spacer()
                    Button(L10n.text(.cfgWriteConfirm)) { apply() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.cfgGameRunning || value.changedFiles.isEmpty)
                        .accessibilityIdentifier("cfgSetApplyConfirm")
                }
            } else if case .failure(let failure) = plan {
                Text(failure.text).foregroundStyle(Palette.orangeText)
            }
        }
        .padding(20)
        .frame(minWidth: 560, minHeight: 320)
    }

    private func apply() {
        switch model.applyCfgSet(set) {
        case .success(let outcome): result = L10n.format(.cfgSetsApplied, set.name, String(set.entries.count))
            + (outcome.snapshot.map { "\n" + L10n.format(.cfgRestoreBackupTaken, $0.id) } ?? "")
        case .failure(let failure): error = failure.text
        }
    }
}

/// Importing a `.picfgset`: the preview first; what the forbidden list leaves out is listed.
struct CfgSetImportSheet: View {
    @Bindable var model: AppModel
    let preview: CfgSetShare.Preview
    let onClose: () -> Void
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(L10n.text(.cfgSetsImportPreview)): \(preview.name)").font(TypeScale.headline)
                Spacer()
                Button(L10n.text(.actionCancel), action: onClose).keyboardShortcut(.cancelAction)
            }
            Text(L10n.format(.cfgSetsImportOK, String(preview.accepted.count))).font(.callout)
            ForEach(preview.accepted, id: \.id) { entry in
                Text(verbatim: "\(entry.kind == .bind ? "bind " : "")\(entry.key) \"\(entry.value)\" → \(entry.target.fileName)")
                    .font(TypeScale.monoSmall)
            }
            if !preview.rejected.isEmpty {
                Text(L10n.format(.cfgSetsRejected, String(preview.rejected.count))).font(.caption).foregroundStyle(Palette.orangeText)
                ForEach(Array(preview.rejected.enumerated()), id: \.offset) { _, item in
                    Text(verbatim: "\(item.entry.key): \(item.reason.text)").font(TypeScale.monoSmall).foregroundStyle(Palette.orangeText)
                }
            }
            if let message { Text(message).font(.caption).foregroundStyle(Palette.orangeText) }
            HStack {
                Spacer()
                Button(L10n.text(.cfgSetsImport)) {
                    switch model.addCfgSet(name: preview.name, entries: preview.accepted) {
                    case .success: onClose()
                    case .failure(let error): message = error.text
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 520, minHeight: 300)
    }
}

/// Toolbar button of the main window.
struct CfgManagerToolbarButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button { openWindow(id: CfgManagerWindow.id) } label: {
            Label(L10n.text(.cfgTitle), systemImage: "doc.badge.gearshape")
        }
        .labelStyle(.iconOnly)
        .help(L10n.text(.cfgTitle))
        .accessibilityLabel(L10n.text(.cfgTitle))
        .accessibilityIdentifier("toolbarCfgManager")
    }
}


/// §92.6 the **Health** page: pick "General" or a server, Check, read the suggestions, apply the ones you tick through the
/// §91 write path (preview + confirmation), or hide a suggestion. Nothing is changed by itself.
struct CfgHealthView: View {
    @Bindable var model: AppModel
    @State private var serverID: UUID?
    @State private var report: CfgHealthReport?
    @State private var checked: Set<String> = []
    @State private var showsHidden = false
    @State private var applying: [CfgRecommendation]?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(CfgHealth.warningHeader)
                .font(.callout)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.orangeTint, in: RoundedRectangle(cornerRadius: Radius.inner))
                .accessibilityIdentifier("cfgHealthHeader")
            HStack {
                Picker(L10n.text(.cfghealthServerLabel), selection: $serverID) {
                    Text(L10n.text(.cfghealthServerGeneral)).tag(UUID?.none)
                    ForEach(model.servers) { entry in Text(entry.label).tag(UUID?.some(entry.id)) }
                }
                .fixedSize()
                .accessibilityIdentifier("cfgHealthServer")
                Button(L10n.text(.cfghealthCheck)) { check() }.accessibilityIdentifier("cfgHealthCheck")
                Spacer()
                Button(L10n.text(.cfghealthApplySelected)) { applying = selected }
                    .disabled(model.cfgGameRunning || selected.isEmpty)
                    .accessibilityIdentifier("cfgHealthApplySelected")
            }
            if model.cfgGameRunning { Text(L10n.text(.cfgGameRunning)).font(.callout).foregroundStyle(Palette.orangeText) }
            if let message { Text(message).font(.caption).foregroundStyle(Palette.text2) }
            if let report {
                content(report)
            } else {
                Spacer()
            }
        }
        .padding(12)
        .task { check() }
        .onChange(of: serverID) { check() }
        .sheet(item: Binding(get: { applying.map { Applying(items: $0) } }, set: { if $0 == nil { applying = nil } })) { sheet in
            CfgHealthApplySheet(model: model, items: sheet.items) { applying = nil; check() }
        }
    }

    private struct Applying: Identifiable { var items: [CfgRecommendation]; var id: String { items.map(\.id).joined() } }

    private var selected: [CfgRecommendation] { (report?.recommendations ?? []).filter { checked.contains($0.id) } }

    private func check() {
        Task {
            report = await model.cfgHealthReport(serverID: serverID, includeHidden: showsHidden)
            checked = checked.intersection(Set((report?.recommendations ?? []).map(\.id)))
        }
    }

    @ViewBuilder
    private func content(_ report: CfgHealthReport) -> some View {
        switch report.server {
        case .failed: Text(L10n.text(.cfghealthRulesFailed)).font(.callout).foregroundStyle(Palette.orangeText).accessibilityIdentifier("cfgHealthRulesFailed")
        case .read(let limits?): Text(L10n.format(.cfghealthRulesRead, limits.summary)).font(.caption).foregroundStyle(Palette.text2)
        case .read(nil), .notRequested: EmptyView()
        }
        if let quality = report.quality {
            Text(L10n.format(.cfghealthContext, "\(CfgHealth.format(quality.lossPct))%", quality.jitter.map { "\(CfgHealth.format($0)) ms" } ?? "—"))
                .font(.caption).foregroundStyle(Palette.text2)
        }
        if report.recommendations.isEmpty { Text(L10n.text(.cfghealthNone)).foregroundStyle(Palette.text2).accessibilityIdentifier("cfgHealthNone") }
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(report.recommendations) { recommendation in row(recommendation) }
            }
        }
        if report.hiddenCount > 0 || showsHidden {
            HStack {
                Text(L10n.format(.cfghealthHidden, String(report.hiddenCount))).font(.caption).foregroundStyle(Palette.text3)
                Button(L10n.text(.cfghealthShowHidden)) { showsHidden.toggle(); if !showsHidden { check() } else { model.unhideCfgHealth(); showsHidden = false; check() } }
                    .controlSize(.small)
            }
        }
    }

    private func row(_ recommendation: CfgRecommendation) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Toggle("", isOn: Binding(get: { checked.contains(recommendation.id) },
                                     set: { if $0 { checked.insert(recommendation.id) } else { checked.remove(recommendation.id) } }))
                .labelsHidden().accessibilityLabel(recommendation.key.rawValue)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(recommendation.severity.title).font(.caption2.weight(.semibold)).foregroundStyle(tint(recommendation.severity))
                    Text(recommendation.key.rawValue).font(TypeScale.monoStrong)
                    Text(L10n.format(.cfghealthRow, "\(CfgHealth.format(recommendation.current)) (\(recommendation.currentSource.title))", recommendation.recommendedText))
                        .font(TypeScale.monoSmall)
                    Text(recommendation.source.title).font(.caption2).foregroundStyle(Palette.text3)
                }
                Text(recommendation.reason.text).font(.caption).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(L10n.text(.cfghealthApply)) { applying = [recommendation] }
                .controlSize(.small).disabled(model.cfgGameRunning).accessibilityIdentifier("cfgHealthApply")
            Button(L10n.text(.cfghealthHide)) {
                if let key = CfgHealthKey(rawValue: recommendation.id) { model.hideCfgHealth(key) }
                check()
            }
            .controlSize(.small)
        }
        .padding(8)
        .background(Palette.inset, in: RoundedRectangle(cornerRadius: Radius.inner))
        .accessibilityElement(children: .contain)
    }

    private func tint(_ severity: CfgHealthSeverity) -> Color {
        switch severity {
        case .info: return Palette.text2
        case .suggestion: return Palette.orangeText
        case .warning: return Palette.redText
        }
    }
}

/// The §91 preview and confirmation of applying suggestions.
struct CfgHealthApplySheet: View {
    @Bindable var model: AppModel
    let items: [CfgRecommendation]
    let onClose: () -> Void
    @State private var result: String?
    @State private var error: String?

    var body: some View {
        let plan = model.cfgHealthPlan(items)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.text(.cfghealthPreviewTitle)).font(TypeScale.headline)
                Spacer()
                Button(L10n.text(.actionClose), action: onClose).keyboardShortcut(.cancelAction)
            }
            if model.cfgGameRunning { Text(L10n.text(.cfgGameRunning)).font(.callout).foregroundStyle(Palette.orangeText) }
            if let result {
                Text(result).font(.callout.weight(.semibold)).accessibilityIdentifier("cfgHealthApplied")
            } else {
                Text(L10n.text(.cfgRestorePreview)).font(.caption).foregroundStyle(Palette.text2)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        if plan.changes.isEmpty { Text(L10n.text(.cfgNoDifference)).foregroundStyle(Palette.text2) }
                        ForEach(plan.changes) { change in CfgChangeRow(change: change) }
                    }
                }
                .frame(minHeight: 140)
                if let error { Text(error).font(.caption).foregroundStyle(Palette.orangeText) }
                HStack {
                    Spacer()
                    Button(L10n.text(.cfgWriteConfirm)) { apply(plan) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.cfgGameRunning || plan.changedFiles.isEmpty)
                        .accessibilityIdentifier("cfgHealthApplyConfirm")
                }
            }
        }
        .padding(20)
        .frame(minWidth: 520, minHeight: 280)
    }

    private func apply(_ plan: CfgWritePlan) {
        switch model.applyCfgHealth(items) {
        case .success(let outcome):
            result = L10n.format(.cfghealthApplied, String(plan.changes.count))
                + (outcome.snapshot.map { "\n" + L10n.format(.cfgRestoreBackupTaken, $0.id) } ?? "")
        case .failure(let failure): error = failure.text
        }
    }
}
