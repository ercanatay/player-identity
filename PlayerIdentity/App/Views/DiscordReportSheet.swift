import SwiftUI

/// §93 "Report for the Server Admin": pick the source, the format, the language and whether to show the full IP; read the
/// preview with its character counter; Copy, Open Discord, or (optional, per server) Send via Webhook. The webhook only
/// posts when you press Send.
struct DiscordReportSheet: View {
    @Bindable var model: AppModel
    let serverID: UUID
    let onClose: () -> Void
    @State private var options = DiscordReportOptions()
    @State private var result: DiscordReportResult?
    @State private var attachEvidence = false
    @State private var webhookText = ""
    @State private var message: String?
    @State private var copiedPart: Int?
    @State private var sending = false

    init(model: AppModel, serverID: UUID, source: ReportSource = .all, onClose: @escaping () -> Void) {
        self.model = model
        self.serverID = serverID
        self.onClose = onClose
        var initial = DiscordReportOptions()
        initial.source = source
        _options = State(initialValue: initial)
    }

    private var entry: ServerEntry? { model.servers.first { $0.id == serverID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(L10n.text(.discordUiTitle)) · \(entry?.label ?? "")").font(TypeScale.headline)
                Spacer()
                Button(L10n.text(.actionClose), action: onClose).keyboardShortcut(.cancelAction)
            }
            controls
            if options.fullIP {
                Text(L10n.text(.discordUiFullIPWarning)).font(.callout).foregroundStyle(Palette.orangeText).accessibilityIdentifier("discordFullIPWarning")
            }
            preview
            actions
            webhook
            if let message { Text(message).font(.callout).foregroundStyle(Palette.text2).accessibilityIdentifier("discordMessage") }
        }
        .padding(20)
        .frame(minWidth: 620, minHeight: 520)
        .task(id: options) { result = await model.discordReport(for: serverID, options: options)?.result }
        .alert(L10n.text(.discordUiAppealPrompt), isPresented: Binding(get: { model.discordAppealPrompt == serverID },
                                                                      set: { if !$0 { model.discordAppealPrompt = nil } })) {
            Button(L10n.text(.actionCancel), role: .cancel) { model.discordAppealPrompt = nil }
            Button(L10n.text(.discordUiAppealCreate)) { model.createDiscordAppeal(for: serverID) }
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Picker(L10n.text(.discordUiSource), selection: $options.source) {
                Text(L10n.text(.discordUiSourceAll)).tag(ReportSource.all)
                Text(L10n.text(.discordBan)).tag(ReportSource.ban)
                Text(L10n.text(.discordDiagnosis)).tag(ReportSource.diagnose)
                Text(L10n.text(.discordQuality)).tag(ReportSource.quality)
                Text(L10n.text(.discordRoute)).tag(ReportSource.route)
            }
            .fixedSize().accessibilityIdentifier("discordSource")
            Picker(L10n.text(.discordUiFormat), selection: $options.format) {
                Text(L10n.text(.discordUiFormatDiscord)).tag(ReportFormat.discord)
                Text(L10n.text(.discordUiFormatText)).tag(ReportFormat.text)
            }
            .fixedSize().accessibilityIdentifier("discordFormat")
            Picker(L10n.text(.discordUiLanguage), selection: $options.language) {
                Text(L10n.text(.discordUiLanguageEnglish)).tag(ReportLanguage.english)
                Text(L10n.text(.discordUiLanguageApp)).tag(ReportLanguage.app)
            }
            .fixedSize().accessibilityIdentifier("discordLanguage")
            Toggle(L10n.text(.discordUiFullIP), isOn: $options.fullIP).accessibilityIdentifier("discordFullIP")
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let result {
                ScrollView {
                    Text(verbatim: result.text).font(TypeScale.monoSmall).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 160)
                .padding(8)
                .background(Palette.inset, in: RoundedRectangle(cornerRadius: Radius.inner))
                .accessibilityIdentifier("discordPreview")
                Text(L10n.format(.discordUiCounter, String(result.characterCount), String(DiscordReport.messageLimit)))
                    .font(.caption).foregroundStyle(result.needsSplit ? Palette.orangeText : Palette.text2)
                    .accessibilityIdentifier("discordCounter")
                if result.needsSplit { Text(L10n.format(.discordUiParts, String(result.parts.count))).font(.caption).foregroundStyle(Palette.orangeText) }
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 160)
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if let result {
                if result.parts.count == 1 {
                    Button(copiedPart == 0 ? L10n.text(.discordUiCopied) : L10n.text(.discordUiCopy)) { copy(result.parts[0], index: 0) }
                        .accessibilityIdentifier("discordCopy")
                } else {
                    ForEach(Array(result.parts.enumerated()), id: \.offset) { index, part in
                        Button(copiedPart == index ? L10n.text(.discordUiCopied) : L10n.format(.discordUiCopyPart, String(index + 1))) { copy(part, index: index) }
                    }
                }
            }
            Button(L10n.text(.discordUiOpenDiscord)) { model.openDiscord() }.accessibilityIdentifier("discordOpen")
            Spacer()
        }
    }

    private var webhook: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.hasWebhook(for: serverID) {
                HStack {
                    Text(L10n.text(.discordUiWebhookSaved)).font(.caption).foregroundStyle(Palette.text2)
                    Spacer()
                    Button(L10n.text(.discordUiWebhookRemove)) { model.removeWebhook(for: serverID); message = nil }.controlSize(.small)
                }
                Toggle(L10n.text(.discordUiAttachEvidence), isOn: $attachEvidence).font(.caption)
                HStack {
                    Spacer()
                    Button(L10n.text(.discordUiSend)) { send() }
                        .disabled(result == nil || sending)
                        .accessibilityIdentifier("discordSend")
                }
            } else {
                HStack {
                    SecureField(L10n.text(.discordUiWebhook), text: $webhookText).accessibilityIdentifier("discordWebhookField")
                    Button(L10n.text(.discordUiWebhookSave)) { saveWebhook() }.disabled(webhookText.isEmpty)
                }
            }
        }
    }

    private func copy(_ text: String, index: Int) {
        if model.copyDiscordReport(text, for: serverID) {
            copiedPart = index
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                if copiedPart == index { copiedPart = nil }
            }
        }
    }

    private func saveWebhook() {
        switch model.saveWebhook(webhookText, for: serverID) {
        case .success: webhookText = ""; message = nil
        case .failure(.invalid): message = L10n.text(.discordUiWebhookInvalid)
        case .failure(.storage(let reason)): message = L10n.format(.discordUiWebhookFailed, reason)
        }
    }

    private func send() {
        sending = true
        Task {
            let outcome = await model.sendDiscordReport(for: serverID, options: options, attachEvidence: attachEvidence)
            sending = false
            switch outcome {
            case .sent(let messages, let status, _, let skipped):
                message = (messages > 1 ? L10n.format(.discordUiSentParts, String(messages)) : L10n.format(.discordUiSentOK, String(status)))
                    + (skipped ? " " + L10n.text(.discordUiAttachmentSkipped) : "")
            case .cooldown(let remaining): message = L10n.format(.discordUiCooldown, String(Int(remaining.rounded(.up))))
            case .rateLimited(let retry): message = L10n.format(.discordUiRateLimited, String(Int(retry.rounded(.up))))
            case .http(let status): message = L10n.format(.discordUiHttpError, String(status))
            case .failed(let reason): message = L10n.format(.discordUiSendFailed, reason)
            }
        }
    }
}
