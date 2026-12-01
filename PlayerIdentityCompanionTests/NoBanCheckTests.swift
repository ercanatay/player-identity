import XCTest
import PlayerIdentityShared

/// §95.7-4 / §95.1 / §85.2: a ban check can't be started from the iPhone — not from a screen, the background refresh,
/// a notification or the widget. The companion has no ban-check code, no Mac core sources, no HTTP, and its only
/// network use sends A2S_INFO.
@MainActor
final class NoBanCheckTests: XCTestCase {
    func testNoBanCheckCodeOrHTTPInTheCompanionAndTheSharedPackage() throws {
        let sources = try CompanionSources.all()
        XCTAssertTrue(sources.contains { $0.0 == "Sources/ServerQuery.swift" }, "the shared package is scanned")
        XCTAssertTrue(sources.contains { $0.0 == "PlayerIdentityCompanion/CompanionModel.swift" })
        XCTAssertTrue(sources.contains { $0.0 == "PlayerIdentityCompanionWidget/CompanionWidget.swift" })
        let forbidden = [
            "getchallenge", "connect 4", "\"connect", "cl_ticket", "BanChecker", "BanCheckRunner", "BanCheckRequest",
            "BanCheckScheduler", "BanPackets", "BanReplies", ".banCheck", "checkBan", "BanStatus(",
            "A2S_PLAYER", "A2S_RULES", "0x55", "0x56", "0x57",          // player / rules / challenge requests
            "URLSession", "URLRequest", "http://", "https://", "ipify",  // no HTTP at all: no telemetry, no public IP lookup
            ".xash_id", "rawID", "CIDCalculator", "Process(",          // no identity, no CID computation, no processes
        ]
        for (name, code) in sources {
            for token in forbidden {
                XCTAssertFalse(code.contains(token), "\(name) contains \(token)")
            }
        }
    }

    func testTheCompanionTargetsCompileNoMacCoreSources() throws {
        let url = try XCTUnwrap(CompanionTestBundle.bundle.url(forResource: "project", withExtension: "yml"))
        let project = try String(contentsOf: url, encoding: .utf8)
        for (target, next) in [("  PlayerIdentityCompanion:\n", "  PlayerIdentityCompanionWidget:\n"),
                               ("  PlayerIdentityCompanionWidget:\n", "  PlayerIdentityCompanionTests:\n")] {
            let start = try XCTUnwrap(project.range(of: target), target)
            let end = try XCTUnwrap(project.range(of: next, range: start.upperBound..<project.endIndex), next)
            let block = String(project[start.upperBound..<end.lowerBound])
            XCTAssertTrue(block.contains("platform: iOS"), target)
            for macOnly in ["PlayerIdentity/Core", "PlayerIdentity/App", "PlayerIdentity/CLI", "PlayerIdentityCLI", "target: PlayerIdentity\n"] {
                XCTAssertFalse(block.contains(macOnly), "\(target.trimmingCharacters(in: .whitespacesAndNewlines)) uses \(macOnly)")
            }
        }
    }

    func testReadingRefreshingAndNotifyingNeverTouchTheNetwork() async throws {
        let harness = CompanionHarness(responder: { _ in XCTFail("no packet may be sent"); return [] })
        try harness.macWrites(Fixtures.snapshot())
        await harness.model.chooseFolder(Fixtures.syncFolder)
        await harness.model.reload()
        try harness.macWrites(Fixtures.snapshot(writtenAt: Fixtures.t0.addingTimeInterval(30),
                                                servers: [Fixtures.server(Fixtures.serverA, "Night", verdict: "ipBanned")]))
        let notes = await harness.model.backgroundRefresh()
        XCTAssertFalse(notes.isEmpty)
        XCTAssertEqual(harness.transport.opened, [], "no socket for reading, refreshing or notifying")
        XCTAssertEqual(harness.transport.packets, [])
    }

    func testTheLiveQuerySendsOnlyA2SInfoAndNeverChangesTheMacsDecision() async throws {
        let challenge: [UInt8] = [0x0A, 0x0B, 0x0C, 0x0D]
        let harness = CompanionHarness(responder: { packet in
            packet.count == 25 ? [A2SInfo.header + [0x41] + challenge] : [ServerQueryTests.sourceReply(players: 15, max: 16)]
        })
        try harness.macWrites(Fixtures.snapshot())
        await harness.model.chooseFolder(Fixtures.syncFolder)
        let before = try XCTUnwrap(harness.model.server(Fixtures.serverB))
        XCTAssertEqual(before.verdictGroup, .banned)

        await harness.model.liveQuery(Fixtures.serverB)
        guard case .done(let info)? = harness.model.liveQueries[Fixtures.serverB] else { return XCTFail("expected a live result") }
        XCTAssertEqual(info.players, 15)
        XCTAssertEqual(info.pingMillis, 42, "measured on the phone")
        XCTAssertEqual(harness.transport.opened, ["192.0.2.30:27015"])
        XCTAssertEqual(harness.transport.packets, [A2SInfo.request(), A2SInfo.request(challenge: challenge)])
        for packet in harness.transport.packets {
            XCTAssertEqual(Array(packet.prefix(5)), [0xFF, 0xFF, 0xFF, 0xFF, 0x54], "A2S_INFO only")
            XCTAssertFalse(String(decoding: packet, as: UTF8.self).contains("connect"))
        }
        XCTAssertEqual(harness.model.server(Fixtures.serverB), before, "the Mac's decision stays as it was")
        XCTAssertEqual(harness.model.snapshot?.servers.map(\.verdict), ["cidOk", "cidBanned"])
        XCTAssertEqual(harness.files.writes(under: Fixtures.syncFolder), [])
    }

    func testAServerTheMacDidNotSendCanNotBeQueried() async throws {
        let harness = CompanionHarness()
        try harness.macWrites(Fixtures.snapshot())
        await harness.model.chooseFolder(Fixtures.syncFolder)
        await harness.model.liveQuery(Fixtures.serverC)
        XCTAssertNil(harness.model.liveQueries[Fixtures.serverC])
        XCTAssertEqual(harness.transport.opened, [])
    }
}
