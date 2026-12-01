import SwiftUI

/// §90.5 "Map rules": the list of a scope (one server in its details, or all watched servers in Settings) with add, edit
/// and delete. A rule of an unwatched server says it does not run.
struct MapRulesSection: View {
    @Bindable var model: AppModel
    let scope: MapRule.Scope
    var title: String = L10n.text(.mapruleTitle)
    @State private var editing: MapRuleDraft?

    private var rules: [MapRule] { model.mapRules(for: scope) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(L10n.text(.mapruleAdd)) { editing = MapRuleDraft(scope: scope) }
                    .controlSize(.small)
                    .disabled(model.mapRules.count >= MapRule.maxRules)
                    .accessibilityIdentifier("mapRuleAdd")
            }
            Text(L10n.text(.mapruleDescription)).font(.caption).foregroundStyle(Palette.text2)
                .fixedSize(horizontal: false, vertical: true)
            if rules.isEmpty {
                Text(L10n.text(.mapruleEmpty)).font(.callout).foregroundStyle(Palette.text3)
            }
            ForEach(rules) { rule in
                HStack(spacing: 8) {
                    Toggle(L10n.text(.mapruleEnabled), isOn: Binding(
                        get: { rule.enabled },
                        set: { var changed = rule; changed.enabled = $0; model.updateMapRule(changed) }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .accessibilityLabel("\(L10n.text(.mapruleEnabled)): \(rule.summary)")
                    VStack(alignment: .leading, spacing: 1) {
                        Text(rule.summary).font(.callout).lineLimit(2)
                        if model.mapRuleIsInactive(rule) {
                            Text(L10n.text(.mapruleNotWatched)).font(.caption2).foregroundStyle(Palette.orangeText)
                        }
                    }
                    Spacer()
                    Button(L10n.text(.mapruleEdit)) { editing = MapRuleDraft(rule: rule) }.controlSize(.small)
                    Button(L10n.text(.actionDelete), role: .destructive) { model.removeMapRule(id: rule.id) }.controlSize(.small)
                }
                .accessibilityElement(children: .contain)
            }
        }
        .accessibilityIdentifier("mapRules")
        .onAppear { model.reloadMapRules() }
        .sheet(item: $editing) { draft in
            MapRuleSheet(model: model, draft: draft) { editing = nil }
        }
    }
}

/// The editor's fields as text; `rule` turns them into a `MapRule`.
struct MapRuleDraft: Identifiable, Equatable {
    var id: UUID
    var scope: MapRule.Scope
    var mapsText = ""
    var minPlayersText = ""
    var minFreeText = ""
    var enabled = true
    var isNew = true

    init(scope: MapRule.Scope) {
        id = UUID()
        self.scope = scope
    }

    init(rule: MapRule) {
        id = rule.id
        scope = rule.scope
        mapsText = rule.maps.joined(separator: "\n")
        minPlayersText = rule.minPlayers.map(String.init) ?? ""
        minFreeText = rule.minFreeSlots.map(String.init) ?? ""
        enabled = rule.enabled
        isNew = false
    }

    /// `nil` when a number field holds something that is not a whole number (reported as the numbers problem).
    var rule: MapRule? {
        func number(_ text: String) -> Int?? {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { return .some(nil) }
            guard trimmed.allSatisfy({ $0.isASCII && $0.isNumber }), let value = Int(trimmed) else { return nil }
            return .some(value)
        }
        guard let players = number(minPlayersText), let free = number(minFreeText) else { return nil }
        return MapRule(id: id, scope: scope, maps: MapPattern.parse(mapsText), minPlayers: players, minFreeSlots: free, enabled: enabled)
    }
}

/// §90.3 add / edit a rule: maps, the two optional conditions, the "already on" line, and the watch offer.
struct MapRuleSheet: View {
    @Bindable var model: AppModel
    @State var draft: MapRuleDraft
    let onClose: () -> Void
    @State private var suggestions: [String] = []
    @State private var message: String?
    @State private var asksAboutWatching = false

    init(model: AppModel, draft: MapRuleDraft, onClose: @escaping () -> Void) {
        self.model = model
        _draft = State(initialValue: draft)
        self.onClose = onClose
    }

    private var current: MapRule? { draft.rule }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.text(.mapruleSheetTitle)).font(TypeScale.headline)
                Spacer()
                Button(L10n.text(.actionCancel), action: onClose).keyboardShortcut(.cancelAction)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.text(.mapruleMaps)).font(.caption).foregroundStyle(Palette.text2)
                TextEditor(text: $draft.mapsText)
                    .font(TypeScale.mono)
                    .frame(height: 72)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Palette.border))
                    .accessibilityLabel(L10n.text(.mapruleMaps))
                    .accessibilityIdentifier("mapRuleMaps")
                Text(L10n.text(.mapruleMapsHint)).font(.caption2).foregroundStyle(Palette.text3)
            }
            if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.text(.mapruleSuggestions)).font(.caption).foregroundStyle(Palette.text2)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(suggestions, id: \.self) { name in
                                Button(name) { add(name) }.controlSize(.small).accessibilityIdentifier("mapRuleSuggestion")
                            }
                        }
                    }
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow {
                    Text(L10n.text(.mapruleMinPlayers)).foregroundStyle(Palette.text2)
                    TextField("", text: $draft.minPlayersText).frame(width: 60).accessibilityIdentifier("mapRuleMinPlayers")
                }
                GridRow {
                    Text(L10n.text(.mapruleMinFree)).foregroundStyle(Palette.text2)
                    TextField("", text: $draft.minFreeText).frame(width: 60).accessibilityIdentifier("mapRuleMinFree")
                }
            }
            Toggle(L10n.text(.mapruleEnabled), isOn: $draft.enabled)
            if let rule = current {
                ForEach(Array(model.mapRuleAlreadyOn(rule).enumerated()), id: \.offset) { _, item in
                    Text(MapRuleText.alreadyOnLine(item.observation) + (isAllWatched ? " — \(item.label)" : ""))
                        .font(.caption).foregroundStyle(Palette.accentText)
                        .accessibilityIdentifier("mapRuleAlreadyOn")
                }
            }
            if let message {
                Text(message).font(.caption).foregroundStyle(Palette.orangeText).accessibilityIdentifier("mapRuleMessage")
            }
            HStack {
                Spacer()
                Button(L10n.text(.actionSave)) { save() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("mapRuleSave")
            }
        }
        .padding(20)
        .frame(minWidth: 460)
        .task { suggestions = await model.mapSuggestions(for: draft.scope) }
        // §90.3 a server that is not watched never runs its rules: offer to turn watching on.
        .alert(L10n.text(.mapruleWatchOnly), isPresented: $asksAboutWatching) {
            Button(L10n.text(.mapruleWatchOn)) { commit(turningWatchOn: true) }
            Button(L10n.text(.mapruleSaveOnly)) { commit(turningWatchOn: false) }
            Button(L10n.text(.actionCancel), role: .cancel) {}
        }
    }

    private var isAllWatched: Bool { draft.scope == .allWatched }

    private func add(_ name: String) {
        var maps = MapPattern.parse(draft.mapsText)
        if !maps.contains(where: { $0.lowercased() == name.lowercased() }) { maps.append(name) }
        draft.mapsText = maps.joined(separator: "\n")
    }

    private func save() {
        guard let rule = current else { message = L10n.text(.mapruleInvalidNumbers); return }
        if let problem = rule.problem { message = problem.text; return }
        if case .server(let id) = rule.scope, rule.enabled, !model.isWatched(id) {
            asksAboutWatching = true
        } else {
            commit(turningWatchOn: false)
        }
    }

    private func commit(turningWatchOn: Bool) {
        guard let rule = current else { return }
        if turningWatchOn, case .server(let id) = rule.scope { model.setWatch(true, for: id) }
        let result = draft.isNew ? model.addMapRule(rule) : model.updateMapRule(rule)
        switch result {
        case .success: onClose()
        case .failure(let error): message = error.text
        }
    }
}
