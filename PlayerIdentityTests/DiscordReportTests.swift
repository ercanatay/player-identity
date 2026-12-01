import XCTest
@testable import PlayerIdentity

/// Counts what leaves the process: a Discord webhook post only ever happens from a user's Send.
final class CountingWebhookSender: WebhookSending, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [WebhookRequest] = []
    private var queue: [WebhookResponse] = []

    var requests: [WebhookRequest] { lock.withLock { sent } }
    func script(_ responses: [WebhookResponse]) { lock.withLock { queue = responses } }

    func send(_ request: WebhookRequest) async -> WebhookResponse {
        lock.withLock {
            sent.append(request)
            return queue.isEmpty ? WebhookResponse(statusCode: 204, retryAfter: nil, failure: nil) : (queue.count > 1 ? queue.removeFirst() : queue[0])
        }
    }
}

/// §93 Discord-ready report: content, redaction, IP masking, splitting, webhook URL / storage / user-action rules, CLI.
@MainActor
final class DiscordReportTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_793_000_000)
    private let utc = TimeZone(identifier: "UTC")!
    private let token = "TOKENabc123_SECRETdef456-ghi789"
    private var webhookText: String { "https://discord.com/api/webhooks/123456789012345678/\(token)" }

    private func layer(loss: Double = 0, jitter: Double? = 4) -> LayerStats {
        LayerStats(sent: 30, recv: 30, late: 0, lossPct: loss, min: 30, avg: 41, median: 40, p95: 50, max: 70, jitter: jitter, spikes: 0)
    }

    private func quality() -> QualityRecord {
        QualityRecord(ts: t0, serverID: nil, host: "192.0.2.10", port: 27015, durationSec: 30, iface: "ethernet",
                      layers: QualityLayers(gateway: nil, icmp: nil, a2s: layer()), verdict: .good, hint: .clean)
    }

    private func route() -> RouteRecord {
        let hops = [RouteHop(n: 1, addr: "192.168.1.1", asn: nil, sent: 3, recv: 3, min: 1, median: 1, max: 2, cls: .gateway),
                    RouteHop(n: 2, addr: "198.51.100.9", asn: nil, sent: 3, recv: 3, min: 9, median: 10, max: 11, cls: .public)]
        return RouteRecord(ts: t0, serverID: nil, target: "192.0.2.10", rounds: 3, hops: hops, verdict: .ok)
    }

    private func input() -> DiscordReportInput {
        var input = DiscordReportInput(label: "Night Server", host: "192.0.2.10", port: 27015, now: t0, timeZone: utc)
        input.playerName = "Player One"
        input.cid = "0123456789abcdef0123456789abcdef"
        input.publicIP = "203.0.113.77"
        input.banStatus = .cidBanned
        input.banCheckedAt = t0
        input.diagnosisVerdict = .cidBanned
        input.quality = quality()
        input.route = route()
        input.banRecordActive = 1
        input.appeal = Appeal(sentAt: t0, channel: .discord, status: .sent)
        return input
    }

    private func english<T>(_ body: () -> T) -> T { L10n.$bundle.withValue(L10n.languageBundle("en")) { body() } }

    // MARK: content (§93.3)

    func testReportContentAndShortConnectionLines() {
        let result = DiscordReport.build(input(), options: DiscordReportOptions())
        let text = result.text
        XCTAssertTrue(text.hasPrefix("**Connection report**"))
        XCTAssertTrue(text.contains("• **Server:** Night Server (`192.0.2.10:27015`)"))
        XCTAssertTrue(text.contains("2026-10-26 07:33 UTC (07:33 local)"))                                  // UTC and local
        XCTAssertTrue(text.contains("• **Player:** Player One"))
        XCTAssertTrue(text.contains("`0123456789abcdef0123456789abcdef`"))                                  // the CID in full
        XCTAssertTrue(text.contains("• **Public IP:** `203.0.x.x`"))                                        // masked
        XCTAssertTrue(text.contains("Quality:** Good · 0% loss · jitter 4 ms (30 s)"))
        XCTAssertTrue(text.contains("Route:** 2 stops · no clear problem"))
        XCTAssertTrue(text.contains("Appeal:**"))
        XCTAssertTrue(text.contains("1 active ban(s) on record"))
        XCTAssertFalse(text.contains("198.51.100.9"))                                                       // no address of a route stop
        XCTAssertEqual(result.parts, [text])                                                                // fits: one message
        XCTAssertEqual(result.characterCount, text.count)
        // a single source only has its own lines
        var quality = DiscordReportOptions()
        quality.source = .quality
        let one = DiscordReport.build(input(), options: quality).text
        XCTAssertTrue(one.hasPrefix("**Connection quality report**"))
        XCTAssertTrue(one.contains("Quality:"))
        XCTAssertFalse(one.contains("Route:") || one.contains("Ban check:") || one.contains("Diagnosis:"))
        quality.source = .ban
        let ban = DiscordReport.build(input(), options: quality).text
        XCTAssertTrue(ban.contains("Ban check:") && ban.contains("Appeal:") && !ban.contains("Quality:"))
        // a source without data says so
        var empty = input()
        empty.quality = nil
        XCTAssertTrue(DiscordReport.build(empty, options: quality).text.contains("Ban check"))
        quality.source = .quality
        XCTAssertTrue(DiscordReport.build(empty, options: quality).text.contains("Quality:** no data yet"))
    }

    func testPlainTextHasNoMarkdown() {
        var options = DiscordReportOptions()
        options.format = .text
        let text = DiscordReport.build(input(), options: options).text
        XCTAssertFalse(text.contains("**") || text.contains("`") || text.contains("•"))
        XCTAssertTrue(text.contains("Server: Night Server (192.0.2.10:27015)"))
        XCTAssertTrue(text.contains("CID: 0123456789abcdef0123456789abcdef"))
        XCTAssertTrue(text.hasPrefix("Connection report\n"))
    }

    func testEnglishIsTheDefaultLanguageAndTheAppLanguageIsAChoice() {
        L10n.$bundle.withValue(L10n.languageBundle("tr")) {
            XCTAssertTrue(DiscordReport.build(input(), options: DiscordReportOptions()).text.hasPrefix("**Connection report**"))
            var app = DiscordReportOptions()
            app.language = .app
            XCTAssertTrue(DiscordReport.build(input(), options: app).text.hasPrefix("**Bağlantı raporu**"))
            let tr = DiscordReport.build(input(), options: app).text
            XCTAssertTrue(tr.contains("Kalite:** İyi · 0% kayıp · jitter 4 ms (30 sn)"), tr)
        }
    }

    func testNoGoldSrcCIDIsShownForAGoldSrcServer() {
        var goldSrc = input()
        goldSrc.cidNotApplicable = true
        goldSrc.cid = nil
        XCTAssertTrue(DiscordReport.build(goldSrc, options: DiscordReportOptions()).text.contains("CID:** not used (GoldSrc)"))
    }

    // MARK: IP mask (§93.7-2)

    func testThePublicIPIsMaskedUnlessTheSwitchIsOn() {
        let masked = DiscordReport.build(input(), options: DiscordReportOptions())
        XCTAssertFalse(masked.text.contains("203.0.113.77"))
        XCTAssertTrue(masked.text.contains("203.0.x.x"))
        var full = DiscordReportOptions()
        full.fullIP = true
        let shown = DiscordReport.build(input(), options: full)
        XCTAssertTrue(shown.text.contains("`203.0.113.77`"))
        XCTAssertFalse(shown.text.contains("203.0.x.x"))
        XCTAssertEqual(DiscordReport.maskedIP("2001:db8:1:2::9"), "2001:db8::x")
        XCTAssertEqual(DiscordReport.maskedIP("not an ip"), "x.x.x.x")
        // the player's own IP is masked wherever it sits in free text, too (an appeal summary)
        var leaky = input()
        leaky.appeal = Appeal(sentAt: t0, channel: "Discord", status: .sent, summary: "banned from 203.0.113.77 yesterday")
        XCTAssertFalse(DiscordReport.build(leaky, options: DiscordReportOptions()).text.contains("203.0.113.77"))
        XCTAssertTrue(DiscordReport.build(leaky, options: full).text.contains("banned from 203.0.113.77"))
        L10n.$bundle.withValue(L10n.languageBundle("tr")) { XCTAssertEqual(L10n.text(.discordUiFullIPWarning), "Bu metni yalnız sunucu yöneticisiyle paylaş.") }
    }

    // MARK: redaction (§93.7-1)

    func testNothingPrivateEverLeavesInAnyOutput() throws {
        var leaky = input()
        let raw = "10331c2dce4c91db"
        leaky.forbidden = [raw, "192.0.2.55", "ercanatay", "Ercan-MacBook-Pro", "/Users/alice", "ercan-secret-name"]
        leaky.label = "Server of ercanatay at /Users/alice/Library/Application Support/x"
        leaky.playerName = "Ercan-MacBook-Pro player"
        leaky.appeal = Appeal(sentAt: t0, channel: "Discord", status: .sent,
                              summary: "raw 10331C2DCE4C91DB lan 192.168.1.20 and 10.0.0.7 and 172.20.3.4 192.0.2.55 path /Users/alice/Desktop/proof.png ~/Documents/x.txt user ERCANATAY ercan-secret-name")
        for fullIP in [false, true] {
            for format in ReportFormat.allCases {
                for source in ReportSource.allCases {
                    var options = DiscordReportOptions()
                    options.fullIP = fullIP
                    options.format = format
                    options.source = source
                    let result = DiscordReport.build(leaky, options: options)
                    let zip = DiscordEvidence.zip(result, input: leaky)
                    for output in [result.text] + result.parts + [String(decoding: zip, as: UTF8.self)] {
                        let lowered = output.lowercased()
                        for secret in ["10331c2dce4c91db", "192.168.1.20", "10.0.0.7", "172.20.3.4", "192.0.2.55", "ercanatay", "ercan-macbook-pro", "ercan-secret-name",
                                       "/users/", "proof.png", "~/documents", "192.168.1.1"] {
                            XCTAssertFalse(lowered.contains(secret), "\(secret) in \(source) \(format) fullIP=\(fullIP)")
                        }
                    }
                }
            }
        }
        // the CID (32 hex digits) is not mistaken for a raw identity
        XCTAssertTrue(DiscordReport.build(leaky, options: DiscordReportOptions()).text.contains("0123456789abcdef0123456789abcdef"))
    }

    // MARK: 2000 characters (§93.7-3)

    func testALongReportIsSplitIntoPartsWithinTheLimit() {
        var long = input()
        long.label = String(repeating: "Long Name ", count: 450)                                             // 4500 characters on one line
        let result = DiscordReport.build(long, options: DiscordReportOptions())
        XCTAssertGreaterThan(result.characterCount, 2000)
        XCTAssertTrue(result.needsSplit)
        XCTAssertGreaterThanOrEqual(result.parts.count, 3)
        for (index, part) in result.parts.enumerated() {
            XCTAssertLessThanOrEqual(part.count, DiscordReport.messageLimit, "part \(index + 1)")
            XCTAssertTrue(part.hasPrefix("Part \(index + 1)/\(result.parts.count)\n"), part.prefix(20).description)
        }
        // nothing is lost: the parts, without their labels, give the report back
        let rejoined = result.parts.map { $0.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).dropFirst().joined(separator: "\n") }
        XCTAssertEqual(rejoined.joined().replacingOccurrences(of: "\n", with: ""), result.text.replacingOccurrences(of: "\n", with: ""),
                       "text is cut at line ends or inside a long line; joined without line breaks it is the same")
        // many short lines split at line ends
        let lines = (1...200).map { "line number \($0) with some text" }.joined(separator: "\n")
        let parts = DiscordReport.split(lines) { "Part \($0)/\($1)" }
        XCTAssertGreaterThan(parts.count, 2)
        XCTAssertTrue(parts.allSatisfy { $0.count <= 2000 })
        XCTAssertEqual(parts.map { $0.split(separator: "\n").dropFirst().joined(separator: "\n") }.joined(separator: "\n"), lines)
        XCTAssertEqual(DiscordReport.split("short") { "Part \($0)/\($1)" }, ["short"])
        XCTAssertEqual(DiscordReport.messageLimit, 2000)
        L10n.$bundle.withValue(L10n.languageBundle("tr")) { XCTAssertEqual(L10n.format(.discordPartOf, "1", "2"), "Parça 1/2") }
    }

    // MARK: webhook URL (§93.7-4)

    func testWebhookURLValidation() throws {
        for host in ["discord.com", "discordapp.com", "ptb.discord.com", "canary.discord.com"] {
            let parsed = try DiscordWebhookURL.parse("https://\(host)/api/webhooks/123456789/abc_DEF-123").get()
            XCTAssertEqual(parsed.id, "123456789")
            XCTAssertEqual(parsed.token, "abc_DEF-123")
        }
        XCTAssertEqual(try DiscordWebhookURL.parse("  https://discord.com/api/webhooks/1/a  \n").get().token, "a")
        for bad in ["", "not a url", "http://discord.com/api/webhooks/1/a", "https://example.com/api/webhooks/1/a", "https://discord.com.evil.com/api/webhooks/1/a",
                    "https://evil.com/discord.com/api/webhooks/1/a", "https://discord.com/api/webhooks/abc/a", "https://discord.com/api/webhooks/1/",
                    "https://discord.com/api/webhooks/1", "https://discord.com/api/webhooks/1/a/b", "https://discord.com/api/webhooks/1/a?wait=true",
                    "https://discord.com/api/webhooks/1/a#x", "https://user@discord.com/api/webhooks/1/a", "https://discord.com:8443/api/webhooks/1/a",
                    "https://discord.com/api/v9/webhooks/1/a", "https://discord.com/api/webhooks/1/a b", "ftp://discord.com/api/webhooks/1/a",
                    "https://cdn.discordapp.com/api/webhooks/1/a", "discord://discord.com/api/webhooks/1/a"] {
            XCTAssertEqual(DiscordWebhookURL.parse(bad), .failure(.notAWebhook), bad)
        }
        let parsed = try DiscordWebhookURL.parse(webhookText).get()
        XCTAssertFalse(parsed.masked.contains(token))
        XCTAssertEqual(parsed.masked, "https://discord.com/api/webhooks/123456789012345678/••••")
    }

    nonisolated private static func regularFiles(under root: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var files: [URL] = []
        while let item = enumerator.nextObject() as? URL {
            if (try? item.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { files.append(item) }
        }
        return files
    }

    private func make(_ configure: (inout AppDependencies) -> Void = { _ in }) throws -> (TestAppEnvironment, AppModel) {
        let env = try TestAppEnvironment()
        let model = env.makeModel(configure: configure)
        model.gameTrackerEnabled = false
        model.addServer(ServerDraft(label: "Night Server", host: "192.0.2.10"))
        model.save()
        return (env, model)
    }

    func testTheWebhookLivesOnlyInTheSecretStoreAndInNoFile() async throws {
        let store = InMemorySecretStore()
        let (env, model) = try make { $0.webhookStore = store }
        let id = model.servers[0].id
        if case .success = model.saveWebhook("https://example.com/api/webhooks/1/x", for: id) { XCTFail("must be refused") }
        XCTAssertFalse(model.hasWebhook(for: id))
        XCTAssertNoThrow(try model.saveWebhook(webhookText, for: id).get())
        XCTAssertTrue(model.hasWebhook(for: id))
        XCTAssertEqual(try store.secret(for: id.uuidString), webhookText)                                   // in the secret store …
        // … and in nothing the app writes: record, history, backups, sync, diagnostics, exports
        model.save()
        let backup = try FullBackupStore(paths: AppPaths(home: env.home), appVersion: "2.34.0").archive(kind: .manual, now: t0).data
        XCTAssertNil(backup.range(of: Data(token.utf8)))
        XCTAssertNil(backup.range(of: Data("api/webhooks".utf8)))
        let folder = env.temp.url.appendingPathComponent("shared", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        model.setSyncFolder(folder)
        await model.syncNow().value
        let sync = try Data(contentsOf: FolderSyncEngine.fileURL(in: folder))
        XCTAssertNil(sync.range(of: Data(token.utf8)))
        let suite = "DiscordReportTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let diagnostics = DiagnosticsBundle.archive(DiagnosticsInput(appInfo: .current(), paths: AppPaths(home: env.home), defaults: defaults, now: t0))
        XCTAssertNil(diagnostics.range(of: Data(token.utf8)))
        // a settings export too
        // every file under the data folder
        var scanned = 0
        let tokenData = Data(token.utf8)
        for url in Self.regularFiles(under: env.home) {
            scanned += 1
            XCTAssertNil(try Data(contentsOf: url).range(of: tokenData), url.lastPathComponent)
        }
        XCTAssertGreaterThan(scanned, 0)
        // the app defaults do not hold it either
        for (key, value) in env.defaults.dictionaryRepresentation() { XCTAssertFalse("\(key)\(value)".contains(token)) }
        model.removeWebhook(for: id)
        XCTAssertFalse(model.hasWebhook(for: id))
        XCTAssertEqual(KeychainSecretStore.discordWebhookService, "tr.ercanatay.playeridentity.discordwebhook")
    }

    // MARK: only on a user's action (§93.7-5)

    func testNothingPostsToTheWebhookUnlessTheUserPressesSend() async throws {
        let sender = CountingWebhookSender()
        let pasteboard = RecordingPasteboard()
        let opener = RecordingURLOpener()
        let (env, model) = try make { $0.webhookSender = sender; $0.pasteboard = pasteboard; $0.urlOpener = opener }
        let id = model.servers[0].id
        XCTAssertNoThrow(try model.saveWebhook(webhookText, for: id).get())
        // everything the app does by itself, and every other action of the report: no post
        await model.refresh().value
        await model.waitForHistory()
        _ = model.startSlotWait(for: id)
        model.endAllSlotWaitsForQuit()
        env.clock.advance(3600)
        model.systemDidWake()
        _ = await model.discordReport(for: id, options: DiscordReportOptions())
        XCTAssertTrue(model.copyDiscordReport("text", for: id))
        XCTAssertTrue(model.openDiscord())
        model.createDiscordAppeal(for: id)
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(sender.requests.count, 0, "a webhook is posted only by Send")
        XCTAssertEqual(pasteboard.written, ["text"])
        XCTAssertEqual(opener.opened.map(\.absoluteString), ["discord://"])                                 // discord:// first
        // Send posts once (one message) with no mention allowed
        let outcome = await model.sendDiscordReport(for: id, options: DiscordReportOptions(), attachEvidence: false)
        XCTAssertEqual(outcome, .sent(messages: 1, statusCode: 204, attachmentSent: false, attachmentSkipped: false))
        XCTAssertEqual(sender.requests.count, 1)
        XCTAssertEqual(sender.requests[0].url.absoluteString, webhookText)
        XCTAssertTrue(sender.requests[0].content.hasPrefix("**Connection report**"))
        XCTAssertNil(sender.requests[0].attachment)
        // a second Send inside 30 s is refused without a request
        env.clock.advance(10)
        let second = await model.sendDiscordReport(for: id, options: DiscordReportOptions(), attachEvidence: false)
        guard case .cooldown(let remaining) = second else { return XCTFail("\(second)") }
        XCTAssertEqual(remaining, 20, accuracy: 0.5)
        XCTAssertEqual(sender.requests.count, 1)
        env.clock.advance(25)
        let third = await model.sendDiscordReport(for: id, options: DiscordReportOptions(), attachEvidence: true)
        XCTAssertTrue(third.isSuccess)
        XCTAssertEqual(sender.requests.count, 2)
        XCTAssertEqual(sender.requests[1].attachment?.name, "evidence.zip")
        XCTAssertTrue(ZipArchive.read(try XCTUnwrap(sender.requests[1].attachment).data)?.contains { $0.name == "report.txt" } ?? false)
    }

    func testWebhookServiceRulesCooldownRetryAfterHttpAndTheAttachmentLimit() async throws {
        let webhook = try DiscordWebhookURL.parse(webhookText).get()
        let sender = CountingWebhookSender()
        let gate = DiscordWebhookGate()
        final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_793_000_000) }
        let clock = Clock()
        final class Pauses: @unchecked Sendable { var values: [TimeInterval] = [] }
        let pauses = Pauses()
        func send(_ parts: [String], attachment: WebhookAttachment? = nil, key: String = "k") async -> WebhookOutcome {
            await DiscordWebhookService.send(parts: parts, attachment: attachment, to: webhook, key: key, sender: sender, gate: gate,
                                             now: { clock.now }, pause: { pauses.values.append($0) })
        }
        // parts go out one after the other, the attachment with the first
        let zip = WebhookAttachment(name: "evidence.zip", data: Data(count: 1000))
        let multi = await send(["a", "b", "c"], attachment: zip)
        XCTAssertEqual(multi, .sent(messages: 3, statusCode: 204, attachmentSent: true, attachmentSkipped: false))
        XCTAssertEqual(sender.requests.map(\.content), ["a", "b", "c"])
        XCTAssertEqual(sender.requests.map { $0.attachment != nil }, [true, false, false])
        XCTAssertEqual(pauses.values, [1, 1])
        // 30 s per webhook; another webhook is independent
        clock.now.addTimeInterval(29)
        let waiting = await send(["x"])
        XCTAssertEqual(waiting, .cooldown(remaining: 1))
        let other = await send(["x"], key: "other")
        XCTAssertTrue(other.isSuccess)
        clock.now.addTimeInterval(2)
        // 429: retry_after is respected (it is longer than the 30 s here)
        sender.script([WebhookResponse(statusCode: 429, retryAfter: 45, failure: nil)])
        let limited = await send(["x"])
        XCTAssertEqual(limited, .rateLimited(retryAfter: 45))
        clock.now.addTimeInterval(31)
        let still = await send(["x"])
        guard case .cooldown(let left) = still else { return XCTFail("\(still)") }
        XCTAssertEqual(left, 14, accuracy: 0.01)
        clock.now.addTimeInterval(15)
        // the HTTP result is shown; a failure never carries the URL
        sender.script([WebhookResponse(statusCode: 500, retryAfter: nil, failure: nil)])
        let http = await send(["x"])
        XCTAssertEqual(http, .http(500))
        clock.now.addTimeInterval(31)
        sender.script([WebhookResponse(statusCode: 0, retryAfter: nil, failure: "offline")])
        let failed = await send(["x"])
        XCTAssertEqual(failed, .failed("offline"))
        clock.now.addTimeInterval(31)
        // a ZIP over 8 MB is not attached; the text goes and that is reported
        sender.script([WebhookResponse(statusCode: 204, retryAfter: nil, failure: nil)])
        let big = await send(["text"], attachment: WebhookAttachment(name: "evidence.zip", data: Data(count: DiscordEvidence.maxAttachmentBytes + 1)))
        XCTAssertEqual(big, .sent(messages: 1, statusCode: 204, attachmentSent: false, attachmentSkipped: true))
        XCTAssertNil(sender.requests.last?.attachment)
        clock.now.addTimeInterval(31)
        let exact = await send(["text"], attachment: WebhookAttachment(name: "evidence.zip", data: Data(count: DiscordEvidence.maxAttachmentBytes)))
        XCTAssertEqual(exact, .sent(messages: 1, statusCode: 204, attachmentSent: true, attachmentSkipped: false))
        XCTAssertEqual(DiscordWebhookGate.cooldown, 30)
        XCTAssertEqual(DiscordEvidence.maxAttachmentBytes, 8 * 1024 * 1024)
    }

    func testTheAppealQuestionComesAfterCopyOrSendOnlyWithoutAnAppeal() throws {
        let pasteboard = RecordingPasteboard()
        let (_, model) = try make { $0.pasteboard = pasteboard }
        let id = model.servers[0].id
        XCTAssertNil(model.discordAppealPrompt)
        XCTAssertTrue(model.copyDiscordReport("x", for: id))
        XCTAssertEqual(model.discordAppealPrompt, id)                                                       // asked, never created by itself
        XCTAssertNil(model.servers[0].appeal)
        model.createDiscordAppeal(for: id)
        XCTAssertNil(model.discordAppealPrompt)
        XCTAssertEqual(model.servers[0].appeal?.channel, "discord")
        XCTAssertEqual(model.servers[0].appeal?.status, .sent)
        XCTAssertTrue(model.copyDiscordReport("x", for: id))
        XCTAssertNil(model.discordAppealPrompt, "an appeal record exists: no question")
        pasteboard.fails = true
        XCTAssertFalse(model.copyDiscordReport("x", for: id))
        L10n.$bundle.withValue(L10n.languageBundle("tr")) { XCTAssertEqual(L10n.text(.discordUiAppealPrompt), "İtiraz kaydı oluşturulsun mu? (kanal: Discord, durum: gönderildi)") }
    }

    func testOpenDiscordFallsBackToTheWebApp() throws {
        final class Picky: URLOpening, @unchecked Sendable {
            var opened: [String] = []
            @MainActor func open(_ url: URL) -> Bool { opened.append(url.absoluteString); return url.scheme == "https" }       // no Discord app
        }
        let picky = Picky()
        let (_, model) = try make { $0.urlOpener = picky }
        XCTAssertTrue(model.openDiscord())
        XCTAssertEqual(picky.opened, ["discord://", "https://discord.com/app"])
    }

    // MARK: the model's report (no private data)

    func testTheModelReportCollectsTheNewestResultsWithoutPrivateData() async throws {
        let (env, model) = try make()
        await model.refresh().value
        let id = model.servers[0].id
        let paths = AppPaths(home: env.home)
        try QualityStore(fileURL: paths.qualityFile).append(QualityRecord(ts: env.clock.now, serverID: id, host: "192.0.2.10", port: 27015, durationSec: 30, iface: "wifi",
                                                                         layers: QualityLayers(gateway: nil, icmp: nil, a2s: layer(loss: 2, jitter: nil)), verdict: .fair, hint: nil), now: env.clock.now)
        try RouteStore(fileURL: paths.routesFile).append(RouteRecord(ts: env.clock.now, serverID: id, target: "192.0.2.10", rounds: 3, hops: route().hops, verdict: .ok), now: env.clock.now)
        let built = await model.discordReport(for: id, options: DiscordReportOptions())
        let result = try XCTUnwrap(built).result
        XCTAssertTrue(result.text.contains("Quality:** Fair · 2% loss · jitter n/a (30 s)"))
        XCTAssertTrue(result.text.contains("Route:**"))
        XCTAssertTrue(result.text.contains("203.0.x.x"))                                                    // the test environment's public IP, masked
        XCTAssertFalse(result.text.contains("203.0.113.7"))
        XCTAssertFalse(result.text.contains("10331C2DCE4C91DB") || result.text.lowercased().contains("10331c2dce4c91db"))   // the raw identity
        XCTAssertFalse(result.text.contains("192.0.2.10:") && result.text.contains("lan"))
        for secret in [NSUserName(), NSHomeDirectory(), env.home.path] where secret.count >= 3 { XCTAssertFalse(result.text.contains(secret), secret) }
        XCTAssertFalse(result.text.contains("/Users/"))
        XCTAssertTrue(result.text.contains("Player:** N"))                                                  // the §15 effective name of the fixture config
    }

    // MARK: CLI (§93.6)

    func testCLIParsingKeepsThePlainReportAndAddsTheDiscordOne() {
        XCTAssertEqual(CLIParser.parse(["report", "192.0.2.10"]), .success(.report(target: "192.0.2.10", window: .default, unmasked: false, out: nil)))
        XCTAssertEqual(CLIParser.parse(["report", "192.0.2.10", "--source", "all"]),
                       .success(.discordReport(target: "192.0.2.10", options: DiscordReportOptions())))
        var options = DiscordReportOptions()
        options.source = .quality
        options.format = .text
        options.language = .app
        options.fullIP = true
        XCTAssertEqual(CLIParser.parse(["report", "192.0.2.10:27016", "--source", "quality", "--format", "text", "--lang", "app", "--full-ip"]),
                       .success(.discordReport(target: "192.0.2.10:27016", options: options)))
        XCTAssertEqual(CLIParser.parse(["report", "192.0.2.10", "--full-ip"]).discordOptions?.fullIP, true)
        for bad in [["report", "192.0.2.10", "--source", "nope"], ["report", "192.0.2.10", "--format", "html"], ["report", "192.0.2.10", "--lang", "tr"],
                    ["report", "192.0.2.10", "--source", "ban", "--days", "7"], ["report", "192.0.2.10", "--source", "ban", "--unmasked"],
                    ["report", "192.0.2.10", "--source", "ban", "--json"], ["report", "--source", "ban"], ["report", "a", "b", "--source", "ban"],
                    ["status", "--full-ip"], ["trend", "192.0.2.10", "--source", "ban"], ["report", "bad host!", "--source", "ban"]] {
            guard case .failure = CLIParser.parse(bad) else { return XCTFail("\(bad) must be refused") }
        }
    }

    func testCLIPrintsAMaskedRedactedReportAndSendsNothing() async throws {
        let temp = try TempDirectory()
        let paths = AppPaths(home: temp.url)
        let entry = ServerEntry(label: "Night", host: "192.0.2.10", cid: "fedcba9876543210fedcba9876543210",
                                banCheck: BanCheck(status: .cidBanned, checkedAt: t0, detail: "", info: nil))
        let snapshot = Snapshot(savedAt: t0, gamedir: "valve", dataRoot: paths.defaultDataRoot.path, displayName: "Player One", model: "gordon",
                                rawID: "10331C2DCE4C91DB", identitySource: "x",
                                network: NetworkInfo(publicIP: "203.0.113.77", lanIPs: ["192.168.50.20"], checkedAt: t0), servers: [entry])
        try SnapshotStore(fileURL: paths.snapshotFile).save(snapshot)
        try QualityStore(fileURL: paths.qualityFile).append(quality(), now: t0)
        let stamp = t0
        var context = CLIContext(version: "2.34.0", build: "66", paths: paths, environment: [:], fileSystem: LocalFileSystem(),
                                 resolver: FakeAddressResolver(), udpTransport: FakeServer.healthy(clock: TestClock(stamp)), now: { stamp })
        context.defaultsSuite = "DiscordReportTests-unused"
        let masked = await CLIRunner.run(arguments: ["report", "192.0.2.10", "--source", "all"], context: context)
        XCTAssertEqual(masked.exitCode, 0, masked.stderr)
        XCTAssertTrue(masked.stdout.contains("203.0.x.x"))
        XCTAssertFalse(masked.stdout.contains("203.0.113.77"))
        XCTAssertTrue(masked.stdout.contains("fedcba9876543210fedcba9876543210"))                           // the CID in full
        XCTAssertTrue(masked.stdout.contains("Player One"))
        for secret in ["10331C2DCE4C91DB", "192.168.50.20", NSUserName(), temp.url.path, "/Users/"] where secret.count >= 3 {
            XCTAssertFalse(masked.stdout.lowercased().contains(secret.lowercased()), secret)
        }
        let full = await CLIRunner.run(arguments: ["report", "192.0.2.10", "--source", "ban", "--format", "text", "--full-ip"], context: context)
        XCTAssertTrue(full.stdout.contains("Public IP: 203.0.113.77"))
        XCTAssertFalse(full.stdout.contains("**"))
        // the plain `report` is still the diagnosis report (no diagnosis in the history: exit 3, as before)
        let plain = await CLIRunner.run(arguments: ["report", "192.0.2.10"], context: context)
        XCTAssertEqual(plain.exitCode, 3)
        XCTAssertFalse(plain.stdout.contains("Connection report"))
    }
}

private extension CLIParser {
    static func discordOptionsOf(_ result: Result<CLICommand, CLIUsageError>) -> DiscordReportOptions? {
        if case .success(.discordReport(_, let options)) = result { return options }
        return nil
    }
}

private extension Result where Success == CLICommand {
    var discordOptions: DiscordReportOptions? {
        if case .success(.discordReport(_, let options)) = self { return options }
        return nil
    }
}
