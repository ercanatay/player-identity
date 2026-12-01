import SwiftUI

/// §89.2 the start sheet of the free-slot wait: slots needed, longest wait, count bots. Shows the running wait instead
/// when the server already has one; a ban decision asks "Wait anyway?" first. Nothing here starts the game.
struct SlotWaitSheet: View {
    @Bindable var model: AppModel
    let serverID: UUID
    let onClose: () -> Void
    @State private var slots: Int
    @State private var timeout = SlotWaitTimeout.default
    @State private var countBots = false
    @State private var asksAboutBan = false
    @State private var message: String?

    init(model: AppModel, serverID: UUID, slots: Int, onClose: @escaping () -> Void) {
        self.model = model
        self.serverID = serverID
        self.onClose = onClose
        _slots = State(initialValue: SlotWaitSettings(slots: slots).slots)
    }

    private var entry: ServerEntry? { model.servers.first { $0.id == serverID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("\(L10n.text(.waitSheetTitle)) · \(entry?.label ?? "")").font(TypeScale.headline)
                Spacer()
                Button(L10n.text(.actionClose), action: onClose).keyboardShortcut(.cancelAction)
            }
            if let wait = model.slotWait(for: serverID) {
                Text(L10n.text(.waitExisting)).font(.callout).foregroundStyle(Palette.text2)
                SlotWaitCard(model: model, wait: wait)
            } else {
                if !model.isServerFull(serverID) {
                    Text(L10n.text(.waitNotFull)).font(.callout).foregroundStyle(Palette.orangeText)
                        .accessibilityIdentifier("slotWaitNotFull")
                }
                form
                if !model.notificationsEnabled {
                    Text(L10n.text(.waitNotifOff)).font(.caption).foregroundStyle(Palette.orangeText)
                }
                if let message {
                    Text(message).font(.caption).foregroundStyle(Palette.orangeText).accessibilityIdentifier("slotWaitMessage")
                }
                HStack {
                    Spacer()
                    Button(L10n.text(.waitBegin)) { begin() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!model.isServerFull(serverID))
                        .accessibilityIdentifier("slotWaitBegin")
                }
            }
        }
        .padding(20)
        .frame(minWidth: 420)
        .accessibilityIdentifier("slotWaitSheet")
        .alert(L10n.text(.waitBanWarning), isPresented: $asksAboutBan) {
            Button(L10n.text(.actionCancel), role: .cancel) {}
            Button(L10n.text(.waitBanConfirm)) { start() }
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Picker(L10n.text(.waitSlots), selection: $slots) {
                    ForEach(Array(SlotWaitSettings.slotRange), id: \.self) { Text(String($0)).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("slotWaitSlots")
                Text(L10n.text(.waitSlotsHint)).font(.caption).foregroundStyle(Palette.text2)
            }
            Picker(L10n.text(.waitTimeout), selection: $timeout) {
                ForEach(SlotWaitTimeout.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("slotWaitTimeout")
            Toggle(L10n.text(.waitCountBots), isOn: $countBots)
                .accessibilityIdentifier("slotWaitCountBots")
        }
    }

    private func begin() {
        Task {
            if await model.isBannedForWait(serverID) { asksAboutBan = true } else { start() }
        }
    }

    private func start() {
        let settings = SlotWaitSettings(slots: slots, timeout: timeout, countBots: countBots, interval: model.slotWaitInterval)
        switch model.startSlotWait(for: serverID, settings: settings) {
        case .started: onClose()
        case .refused(.limit): message = L10n.text(.waitLimit)
        case .refused(.exists): message = L10n.text(.waitExisting)
        case .unknownServer: onClose()
        }
    }
}

/// §89.5 the running wait: live player count, time left, what it needs; End.
struct SlotWaitCard: View {
    @Bindable var model: AppModel
    let wait: SlotWait

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "hourglass").foregroundStyle(Palette.accentText)
                    Text(L10n.text(.waitCardTitle)).font(.callout.weight(.semibold))
                }
                HStack(spacing: 12) {
                    Text(wait.isSilent ? L10n.text(.waitCardSilent)
                         : L10n.format(.waitCardPlayers, wait.players.map(String.init) ?? "—", wait.maxPlayers.map(String.init) ?? "—"))
                        .foregroundStyle(wait.isSilent ? Palette.orangeText : Palette.text)
                    Text(L10n.format(.waitCardRemaining, SlotWaitText.clock(wait.remaining(at: context.date))))
                        .monospacedDigit()
                    Text(L10n.format(.waitCardNeeds, String(wait.settings.slots))).foregroundStyle(Palette.text2)
                }
                .font(.callout)
                Button(L10n.text(.waitEnd)) { model.endSlotWait(wait.id, reason: .ended) }
                    .controlSize(.small)
                    .accessibilityIdentifier("slotWaitEnd")
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.accentTint, in: RoundedRectangle(cornerRadius: Radius.inner))
            .accessibilityElement(children: .combine)
            .accessibilityLabel(L10n.text(.waitCardTitle))
            .accessibilityValue(SlotWaitText.line(wait, now: context.date))
        }
        .accessibilityIdentifier("slotWaitCard")
    }
}

/// §89.5 the details section: the wait card, the way a wait ended, or the offer to start one (while the server is full).
struct SlotWaitSection: View {
    @Bindable var model: AppModel
    let serverID: UUID
    @State private var showsSheet = false

    var body: some View {
        if let wait = model.slotWait(for: serverID) {
            SlotWaitCard(model: model, wait: wait)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                if let message = model.slotWaitMessages[serverID] {
                    Text(message).font(.caption).foregroundStyle(Palette.orangeText).accessibilityIdentifier("slotWaitEndedNotice")
                }
                if model.isServerFull(serverID) {
                    Button(L10n.text(.waitStart)) { showsSheet = true }
                        .controlSize(.small)
                        .accessibilityIdentifier("slotWaitStart")
                }
            }
            .sheet(isPresented: $showsSheet) {
                SlotWaitSheet(model: model, serverID: serverID, slots: 1) { showsSheet = false }
            }
        }
    }
}

/// ⏳ on the server row while a wait runs.
struct SlotWaitBadge: View {
    var body: some View {
        Image(systemName: "hourglass")
            .font(.system(size: 11))
            .foregroundStyle(Palette.accentText)
            .help(L10n.text(.waitBadge))
            .accessibilityLabel(L10n.text(.waitBadge))
            .accessibilityIdentifier("slotWaitBadge")
    }
}
