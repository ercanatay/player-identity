import Foundation

// MARK: - §93 Discord-ready report

enum ReportSource: String, CaseIterable, Sendable, Equatable {
    case ban, diagnose, quality, route, all
}

enum ReportFormat: String, CaseIterable, Sendable, Equatable {
    case discord, text
}

enum ReportLanguage: String, CaseIterable, Sendable, Equatable {
    /// §93.4 default: server admins are multilingual.
    case english = "en"
    case app
}

struct DiscordReportOptions: Sendable, Equatable {
    var source = ReportSource.all
    var format = ReportFormat.discord
    var language = ReportLanguage.english
    /// "Show the full IP" (for an IP-ban appeal); the default is the masked `203.0.x.x`.
    var fullIP = false
}

/// What a report is made from (collected by the app or the CLI; the report itself reads nothing).
struct DiscordReportInput: Sendable {
    var label: String
    var host: String
    var port: Int
    var now: Date
    var timeZone = TimeZone.current
    /// §15 effective player name.
    var playerName: String?
    /// The full CID; `nil` without one. GoldSrc 48 servers use none.
    var cid: String?
    var cidNotApplicable = false
    var publicIP: String?

    var banStatus: BanStatus?
    var banCheckedAt: Date?
    var diagnosisVerdict: DiagnosisVerdict?
    var diagnosisAt: Date?
    var quality: QualityRecord?
    var route: RouteRecord?
    var banRecordActive: Int?
    var appeal: Appeal?

    /// Never in any output (§93.3): raw identity, LAN IPs, computer / user names, the home path.
    var forbidden: [String] = []
}

struct DiscordReportResult: Sendable, Equatable {
    var text: String
    /// ≤ 2000 characters each; one entry when the report fits, else "Part i/n" pieces.
    var parts: [String]
    var options: DiscordReportOptions

    var characterCount: Int { text.count }
    var needsSplit: Bool { parts.count > 1 }
}

enum DiscordReport {
    static let messageLimit = 2000

    /// §93.3 the public IP as `203.0.x.x`.
    static func maskedIP(_ ip: String) -> String {
        ServerAddress.parse(ip).map(Redactor.mask) ?? "x.x.x.x"
    }

    static func build(_ input: DiscordReportInput, options: DiscordReportOptions) -> DiscordReportResult {
        let text: String
        switch options.language {
        case .english: text = L10n.$bundle.withValue(L10n.languageBundle("en")) { compose(input, options) }
        case .app: text = compose(input, options)
        }
        let clean = scrub(text, input: input, fullIP: options.fullIP)
        let english = options.language == .english
        let label: (String, String) -> String = { index, total in
            english ? L10n.$bundle.withValue(L10n.languageBundle("en")) { L10n.format(.discordPartOf, index, total) }
                    : L10n.format(.discordPartOf, index, total)
        }
        return DiscordReportResult(text: clean, parts: split(clean, partLabel: label), options: options)
    }

    // MARK: composing

    private static func compose(_ input: DiscordReportInput, _ options: DiscordReportOptions) -> String {
        let markdown = options.format == .discord
        func bold(_ text: String) -> String { markdown ? "**\(text)**" : text }
        func code(_ text: String) -> String { markdown ? "`\(text)`" : text }
        func line(_ title: String, _ value: String) -> String { markdown ? "• **\(title):** \(value)" : "\(title): \(value)" }
        let server = "\(input.label.isEmpty ? input.host : input.label) (\(code(ServerAddressText.hostPort(host: input.host, port: input.port))))"

        var lines: [String] = []
        lines.append(bold(title(options.source)))
        lines.append(line(L10n.text(.discordServer), server))
        lines.append(line(L10n.text(.discordDate), dateText(input.now, input.timeZone)))
        if let name = input.playerName, !name.isEmpty { lines.append(line(L10n.text(.discordPlayer), name)) }
        if input.cidNotApplicable {
            lines.append(line(L10n.text(.discordCid), L10n.text(.discordCidNotUsed)))
        } else if let cid = input.cid, !cid.isEmpty {
            lines.append(line(L10n.text(.discordCid), code(cid)))                          // §93.3 full by default
        }
        if let ip = input.publicIP, !ip.isEmpty {
            lines.append(line(L10n.text(.discordPublicIP), code(options.fullIP ? ip : maskedIP(ip))))
        }
        let all = options.source == .all
        if all || options.source == .ban {
            lines.append(line(L10n.text(.discordBan), input.banStatus.map { status in
                status.label + (input.banCheckedAt.map { " (\(dateText($0, input.timeZone)))" } ?? "")
            } ?? L10n.text(.discordNoData)))
            if let active = input.banRecordActive {
                lines.append(line(L10n.text(.discordBanRecord), L10n.format(.discordBanRecordLine, String(active))))
            }
        }
        if all || options.source == .diagnose {
            lines.append(line(L10n.text(.discordDiagnosis), input.diagnosisVerdict.map { $0.sentence } ?? L10n.text(.discordNoData)))
        }
        if all || options.source == .quality {
            lines.append(line(L10n.text(.discordQuality), input.quality.map(qualityLine) ?? L10n.text(.discordNoData)))
        }
        if all || options.source == .route {
            lines.append(line(L10n.text(.discordRoute), input.route.map(routeLine) ?? L10n.text(.discordNoData)))
        }
        if all || options.source == .ban, let appeal = input.appeal {
            lines.append(line(L10n.text(.discordAppeal), L10n.format(.discordAppealLine, appeal.status.label,
                                                                   appeal.channelLabel, dateText(appeal.sentAt, input.timeZone))
                              + (appeal.summary.isEmpty ? "" : " — " + appeal.summary)))
        }
        return lines.joined(separator: "\n")
    }

    private static func title(_ source: ReportSource) -> String {
        switch source {
        case .all: return L10n.text(.discordTitleAll)
        case .ban: return L10n.text(.discordTitleBan)
        case .diagnose: return L10n.text(.discordTitleDiagnose)
        case .quality: return L10n.text(.discordTitleQuality)
        case .route: return L10n.text(.discordTitleRoute)
        }
    }

    /// `2026-12-02 10:15 UTC (13:15 local)`.
    static func dateText(_ date: Date, _ timeZone: TimeZone) -> String {
        func format(_ pattern: String, _ zone: TimeZone) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = zone
            formatter.dateFormat = pattern
            return formatter.string(from: date)
        }
        return "\(format("yyyy-MM-dd HH:mm", TimeZone(identifier: "UTC") ?? .gmt)) UTC (\(format("HH:mm", timeZone)) \(L10n.text(.discordLocal)))"
    }

    /// §93.3 "Quality: Good · 0% loss · jitter 4 ms (30 s)".
    static func qualityLine(_ record: QualityRecord) -> String {
        let a2s = record.layers.a2s
        let jitter = a2s.jitter.map { "\(QualityRecord.format($0)) ms" } ?? "n/a"
        return L10n.format(.discordQualityLine, record.verdict.title, "\(QualityRecord.format(a2s.lossPct))%", jitter, String(record.durationSec))
    }

    /// `12 stops · no clear problem`: no address of any stop.
    static func routeLine(_ record: RouteRecord) -> String {
        let analysis = RouteAnalyzer.analyze(record.hops, target: record.target)
        let sentence: String
        switch analysis.hint {
        case .ok: sentence = L10n.text(.discordRouteOK)
        case .loss(let hop): sentence = L10n.format(.discordRouteLoss, String(hop))
        case .jump(let hop, _): sentence = L10n.format(.discordRouteJump, String(hop))
        }
        return L10n.format(.discordRouteLine, String(record.hops.count), sentence)
    }

    // MARK: redaction (§93.3)

    /// Defence in depth: whatever the sources hold (a server text, an appeal summary, a label), the finished report never
    /// carries the raw identity, a LAN / private address, the home path or a user / computer name; the player's public IP
    /// is masked unless "show the full IP" is on.
    static func scrub(_ text: String, input: DiscordReportInput, fullIP: Bool) -> String {
        var result = text
        if !fullIP, let ip = input.publicIP, !ip.isEmpty {
            result = result.replacingOccurrences(of: ip, with: maskedIP(ip))
        }
        result = replace(result, pattern: #"(?<![\w.])(?:10(?:\.\d{1,3}){3}|192\.168(?:\.\d{1,3}){2}|172\.(?:1[6-9]|2\d|3[01])(?:\.\d{1,3}){2}|169\.254(?:\.\d{1,3}){2})(?![\w.])"#, with: "[removed]")
        result = replace(result, pattern: #"(?:/Users|/Volumes|/private|/var|/Library|~)/[^\s`)\]"']+"#, with: "[removed]")
        for token in input.forbidden where token.count >= 3 {
            result = result.replacingOccurrences(of: token, with: "[removed]", options: .caseInsensitive)
        }
        result = replace(result, pattern: #"(?i)\b[0-9a-f]{16}\b"#, with: "[removed]", except: input.cid)             // a raw identity (16 hex digits)
        return result
    }

    private static func replace(_ text: String, pattern: String, with replacement: String, except protected: String? = nil) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        var output = text
        for match in regex.matches(in: text, range: range).reversed() {
            guard let swiftRange = Range(match.range, in: output) else { continue }
            if let protected, protected.localizedCaseInsensitiveContains(String(output[swiftRange])) { continue }
            output.replaceSubrange(swiftRange, with: replacement)
        }
        return output
    }

    // MARK: splitting (§93.4)

    /// One message when it fits in 2000 characters, else "Part i/n" pieces cut at line ends (a line longer than a message
    /// is cut hard). Each piece, with its label, stays within the limit.
    static func split(_ text: String, limit: Int = messageLimit, partLabel: (String, String) -> String) -> [String] {
        guard text.count > limit else { return [text] }
        for total in 2...50 {
            let label = partLabel("\(total)", "\(total)")
            let room = limit - label.count - 1
            guard room > 20 else { break }
            var parts: [String] = []
            var current = ""
            func flush() { if !current.isEmpty { parts.append(current); current = "" } }
            for var line in text.components(separatedBy: "\n") {
                while line.count > room {
                    flush()
                    parts.append(String(line.prefix(room)))
                    line = String(line.dropFirst(room))
                }
                let candidate = current.isEmpty ? line : current + "\n" + line
                if candidate.count > room { flush(); current = line } else { current = candidate }
            }
            flush()
            if parts.count == total || parts.count < total {
                let n = parts.count
                return parts.enumerated().map { "\(partLabel(String($0.offset + 1), String(n)))\n\($0.element)" }
            }
        }
        return [text]
    }
}

// MARK: - Evidence ZIP (§93.4, §93.5)

enum DiscordEvidence {
    static let maxAttachmentBytes = 8 * 1024 * 1024

    /// The evidence archive: the full report text plus the quality and route details of the report's sources. Addresses of
    /// route stops are left out; the same redaction as the report applies.
    static func zip(_ result: DiscordReportResult, input: DiscordReportInput) -> Data {
        var entries = [ZipEntry(name: "report.txt", data: Data(result.text.utf8))]
        if let quality = input.quality {
            let layers = quality.layers
            var lines = [DiscordReport.qualityLine(quality)]
            for (name, stats) in [("gateway", layers.gateway), ("icmp", layers.icmp), ("a2s", Optional(layers.a2s))] {
                guard let stats else { continue }
                lines.append("\(name): loss \(QualityRecord.format(stats.lossPct))% · median \(stats.median.map { QualityRecord.format($0) } ?? "-") ms · p95 \(stats.p95.map { QualityRecord.format($0) } ?? "-") ms")
            }
            entries.append(ZipEntry(name: "quality.txt", data: Data(DiscordReport.scrub(lines.joined(separator: "\n"), input: input, fullIP: result.options.fullIP).utf8)))
        }
        if let route = input.route {
            var lines = [DiscordReport.routeLine(route)]
            for hop in route.hops {
                lines.append("\(hop.n)  \(hop.cls.rawValue)  loss \(QualityRecord.format(hop.lossPct))%  median \(hop.median.map { QualityRecord.format($0) } ?? "-") ms")
            }
            entries.append(ZipEntry(name: "route.txt", data: Data(DiscordReport.scrub(lines.joined(separator: "\n"), input: input, fullIP: result.options.fullIP).utf8)))
        }
        return ZipArchive.make(entries, modified: input.now)
    }
}
