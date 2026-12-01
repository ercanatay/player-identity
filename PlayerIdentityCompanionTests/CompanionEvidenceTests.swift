import SwiftUI
import XCTest
import PlayerIdentityShared

/// §95 evidence without an iOS simulator: a real folder with a Mac-written `status-snapshot.json`, read through the real
/// file system and bookmark code, and what each screen shows from it. With `PI_COMPANION_EVIDENCE_DIR` set
/// (`TEST_RUNNER_PI_COMPANION_EVIDENCE_DIR` for xcodebuild) the texts and the widget renders are written there; if that
/// folder holds `sync/status-snapshot.json` (from the Mac's `testLiveWriterEvidence`), that file is the input.
@MainActor
final class CompanionEvidenceTests: XCTestCase {
    func testTheScreensReadASnapshotFromAFolder() async throws {
        let evidence = ProcessInfo.processInfo.environment["PI_COMPANION_EVIDENCE_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        let work = evidence ?? FileManager.default.temporaryDirectory.appendingPathComponent("companion-evidence-\(UUID().uuidString)", isDirectory: true)
        defer { if evidence == nil { try? FileManager.default.removeItem(at: work) } }

        // (1) a snapshot whose first server is a local test server (waits, an owner outage, a quality result)
        let server = try LoopbackInfoServer(reply: ServerQueryTests.sourceReply(name: "Example Server", map: "crossfire", players: 9, max: 16))
        defer { server.stop() }
        let fixture = try await scenario("fixture", input: Self.sample(port: Int(server.port)).encoded(), work: work, evidence: evidence)
        guard case .done(let info)? = fixture.model.liveQueries[fixture.snapshot.servers[0].id] else {
            return XCTFail("live query: \(String(describing: fixture.model.liveQueries))")
        }
        XCTAssertEqual(info.players, 9)
        XCTAssertEqual(server.received, [A2SInfo.request()], "one A2S_INFO, nothing else")
        XCTAssertNotNil(fixture.model.staleBanner(now: Date()), "the sample is three hours old")

        // (2) the file the Mac's own writer produced (StatusSnapshotTests.testLiveWriterEvidence), when it is there
        let macFile = work.appendingPathComponent("sync/\(StatusSnapshot.fileName)")
        if FileManager.default.fileExists(atPath: macFile.path) {
            _ = try await scenario("mac", input: Data(contentsOf: macFile), work: work, evidence: evidence)
        }
    }

    /// Puts `input` into a fresh folder, picks it like the document picker would, reads it with the real file system and
    /// bookmark code, runs the live query on loopback servers only (tests never leave the machine), and checks that the
    /// folder is byte for byte unchanged.
    private func scenario(_ name: String, input: Data, work: URL, evidence: URL?) async throws -> (model: CompanionModel, snapshot: StatusSnapshot) {
        let folder = work.appendingPathComponent("\(name)-folder", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try input.write(to: SnapshotReader.snapshotURL(in: folder))
        let before = try Self.listing(folder)

        let cache = work.appendingPathComponent("\(name)-app-group/\(CompanionWidgetCache.fileName)")
        let deps = CompanionDependencies(files: LocalCompanionFileSystem(), folders: SecurityScopedFolderAccess(), preferences: MemoryPreferences(),
                                         query: ServerQuery(timeout: 2), widgetCacheURL: cache, reloadWidgets: {}, now: { Date() })
        let model = CompanionModel(deps: deps)
        await model.chooseFolder(folder)
        let snapshot = try XCTUnwrap(model.snapshot, "\(name): \(model.load)")
        XCTAssertEqual(snapshot, try StatusSnapshot.decode(input), name)
        if let first = snapshot.servers.first, first.host == "127.0.0.1" { await model.liveQuery(first.id) }

        var report = "scenario: \(name)\nfolder before: \(before)\n"
        for language in ["tr", "en"] {
            let text = CompanionL10n.$bundle.withValue(CompanionTestBundle.language(language)) {
                Self.screens(model, snapshot: snapshot, now: Date())
            }
            report += "\n===== \(language) =====\n" + text
        }
        let after = try Self.listing(folder)
        report += "\nfolder after: \(after)\n"
        XCTAssertEqual(after, before, "\(name): the folder is exactly as the Mac left it")
        XCTAssertEqual(try Data(contentsOf: SnapshotReader.snapshotURL(in: folder)), input, name)
        XCTAssertEqual(try Data(contentsOf: cache).isEmpty, false, "\(name): the widget copy is in the companion's own container")

        if let evidence {
            try report.write(to: evidence.appendingPathComponent("screens-\(name).txt"), atomically: true, encoding: .utf8)
            for language in ["tr", "en"] {
                try CompanionL10n.$bundle.withValue(CompanionTestBundle.language(language)) {
                    let content = StatusWidgetContent(companion: snapshot)
                    try Self.render(StatusWidgetSmallView(content: content), size: CGSize(width: 170, height: 170),
                                    to: evidence.appendingPathComponent("widget-small-\(name)-\(language).png"))
                    try Self.render(StatusWidgetMediumView(content: content), size: CGSize(width: 364, height: 170),
                                    to: evidence.appendingPathComponent("widget-medium-\(name)-\(language).png"))
                }
            }
        }
        return (model, snapshot)
    }

    // MARK: Helpers

    /// What each screen shows (the same helpers the SwiftUI views use).
    static func screens(_ model: CompanionModel, snapshot: StatusSnapshot, now: Date) -> String {
        var lines: [String] = []
        if let banner = model.staleBanner(now: now) { lines.append("[strip] \(banner)") }
        if let problem = model.problemKey { lines.append("[problem] \(CompanionL10n.text(problem))") }
        lines.append("# \(CompanionL10n.text(.tabServers))")
        for server in snapshot.servers {
            lines.append("- \(server.label) | \(server.verdictGroup.text) | \(macAgo(server.lastCheck, now: now))"
                         + (server.detailsLine.map { " | \($0)" } ?? "") + (server.owner ? " | \(CompanionL10n.text(.serverOwner))" : ""))
        }
        if let server = snapshot.servers.first {
            lines.append("# \(server.label)")
            lines.append("  \(CompanionL10n.text(.detailLastDecision)): \(server.verdictGroup.text) — \(macAgo(server.lastCheck, now: now))")
            if let cid = server.cid { lines.append("  CID: \(cid) [\(CompanionL10n.text(.actionCopy))]") }
            lines.append("  \(CompanionL10n.text(.detailFromMac)): \(CompanionL10n.text(.detailPlayers)) \(server.playersText ?? "—"), "
                         + "\(CompanionL10n.text(.detailMap)) \(server.map ?? "—"), \(server.host):\(server.port)")
            if let quality = snapshot.quality(for: server.id) {
                lines.append("  \(CompanionL10n.text(.detailQuality)): \(QualityText.verdict(quality.verdict)), \(CompanionL10n.text(.detailLoss)) "
                             + "\(QualityText.loss(quality.lossPct)), Jitter \(QualityText.jitter(quality.jitterMs))")
            }
            switch model.liveQueries[server.id] {
            case .done(let info)?:
                lines.append("  \(CompanionL10n.text(.detailLiveQuery)): \(CompanionL10n.text(.detailPlayers)) \(info.players.map(String.init) ?? "—")/"
                             + "\(info.maxPlayers.map(String.init) ?? "—"), \(CompanionL10n.text(.detailMap)) \(info.map ?? "—"), "
                             + "\(CompanionL10n.text(.detailPingPhone)) \(info.pingMillis.map { "\($0) ms" } ?? "—")")
            case .failed?: lines.append("  \(CompanionL10n.text(.detailLiveQuery)): \(CompanionL10n.text(.detailLiveFailed))")
            default: break
            }
            lines.append("  (\(CompanionL10n.text(.detailNoBanCheck)))")
        }
        lines.append("# \(CompanionL10n.text(.tabWaits))")
        if snapshot.waits.isEmpty { lines.append("- \(CompanionL10n.text(.waitsEmpty))") }
        for wait in snapshot.waits {
            lines.append("- \(wait.label) | \(wait.players.map(String.init) ?? "—")/\(wait.maxPlayers.map(String.init) ?? "—") | "
                         + "\(CompanionL10n.format(.waitsNeeds, String(wait.needSlots))) | \(macAgo(wait.startedAt, now: now))")
        }
        lines.append("  (\(CompanionL10n.text(.waitsReadOnly)))")
        lines.append("# \(CompanionL10n.text(.tabOwner))")
        if model.ownerServers.isEmpty { lines.append("- \(CompanionL10n.text(.ownerEmpty))") }
        for server in model.ownerServers {
            lines.append("- \(server.label) | \(server.verdictGroup.text)")
            let incidents = model.incidents(for: server.id)
            if incidents.isEmpty { lines.append("  \(CompanionL10n.text(.ownerNoOutages))") }
            for incident in incidents {
                let state = incident.end == nil ? CompanionL10n.text(.ownerOngoing)
                    : CompanionL10n.format(.ownerLasted, CompanionL10n.duration(seconds: incident.durationSec ?? 0))
                lines.append("  \(CompanionL10n.dateTime(incident.start)) — \(state)")
            }
        }
        let widget = StatusWidgetContent(companion: snapshot)
        lines.append("# Widget: \(widget.title) | \(widget.badge ?? "-") | \(widget.footer)")
        for row in widget.rows { lines.append("- \(row.label) | \(row.status) | \(row.trailing)") }
        return lines.joined(separator: "\n") + "\n"
    }

    static func sample(port: Int) -> StatusSnapshot {
        let now = Date()
        let night = UUID(), mine = UUID()
        return StatusSnapshot(
            writtenAt: now.addingTimeInterval(-3 * 3600 - 120), appVersion: "3.0.0",
            servers: [
                .init(id: night, label: "Night Server", host: "127.0.0.1", port: port, lastCheck: now.addingTimeInterval(-3 * 3600 - 840),
                      verdict: "cidBanned", cid: "668afa7c2daff879e69f6aae714ef3b4", players: 16, maxPlayers: 16, map: "de_dust2", watched: true, owner: false),
                .init(id: mine, label: "My Server", host: "192.0.2.31", port: 27016, lastCheck: now.addingTimeInterval(-3 * 3600 - 300),
                      verdict: "cidOk", cid: nil, players: 4, maxPlayers: 20, map: "crossfire", watched: true, owner: true),
            ],
            waits: [.init(id: UUID(), serverID: night, label: "Night Server", host: "127.0.0.1", port: port,
                          startedAt: now.addingTimeInterval(-3 * 3600 - 600), needSlots: 2, players: 16, maxPlayers: 16, map: "de_dust2")],
            ownerIncidents: [.init(id: UUID(), serverID: mine, start: now.addingTimeInterval(-26 * 3600), end: now.addingTimeInterval(-26 * 3600 + 840),
                                   durationSec: 840, lastMap: "crossfire")],
            quality: [night.uuidString: .init(ts: now.addingTimeInterval(-4 * 3600), verdict: "fair", lossPct: 1.5, jitterMs: 4, durationSec: 30)])
    }

    static func listing(_ folder: URL) throws -> String {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted().map { name in
            let attributes = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
            return "\(name) (\(attributes[.size] ?? 0) B, \(attributes[.modificationDate] ?? ""))"
        }.joined(separator: ", ")
    }

    static func render<V: View>(_ view: V, size: CGSize, to url: URL) throws {
        let framed = view.padding(16).frame(width: size.width, height: size.height)
            .background(Color(white: 0.93)).environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: framed)
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
    }
}
