import XCTest
@testable import PlayerIdentity

/// §87 route test: parser, classification, reading rules, rounds, 120 s limit, ASN switch, CLI. No process, no network.
final class RouteTestTests: XCTestCase {
    private let sample = """
    traceroute to 192.0.2.10 (192.0.2.10), 30 hops max, 40 byte packets
     1  192.168.1.1  1.201 ms  1.100 ms  1.300 ms
     2  * * *
     3  100.64.0.1  9.5 ms  10.5 ms  *
     4  203.0.113.5  20.0 ms  21.0 ms  22.0 ms
     5  192.0.2.10  25.0 ms  26.0 ms  27.0 ms
    """

    final class Scripted: TracerouteRunning, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var calls: [[String]] = []
        let outputs: [TracerouteOutput?]
        let onRun: @Sendable () -> Void
        init(_ outputs: [TracerouteOutput?], onRun: @escaping @Sendable () -> Void = {}) { self.outputs = outputs; self.onRun = onRun }
        func run(_ argv: [String], timeout: TimeInterval, stopWhen: @escaping @Sendable (String) -> Bool) async -> TracerouteOutput? {
            let index = lock.withLock { () -> Int in calls.append(argv); return calls.count - 1 }
            onRun()
            return index < outputs.count ? outputs[index] : outputs.last ?? nil
        }
    }

    final class CountingASN: RouteASNLooking, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var asked: [String] = []
        func ownerName(of address: String) async -> String? { lock.withLock { asked.append(address) }; return "AS64500 Example" }
    }

    private func out(_ text: String, timedOut: Bool = false) -> TracerouteOutput { .init(text: text, status: 0, timedOut: timedOut) }
    private func request(rounds: Int = 3, asn: Bool = false, address: String = "192.0.2.10") -> RouteTestRequest {
        RouteTestRequest(host: address, address: ServerAddress.parse(address)!, rounds: rounds, showASN: asn, serverID: nil)
    }

    func testParserReadsHopsStarsAndSkipsNoise() {
        let hops = TracerouteParser.parse(sample + "\n 6  192.0.2.10  1 ms !H  2 ms  3 ms")
        XCTAssertEqual(hops.map(\.ttl), [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(hops[1].probes, [TracerouteProbe(address: nil, rtt: nil), TracerouteProbe(address: nil, rtt: nil), TracerouteProbe(address: nil, rtt: nil)])
        XCTAssertEqual(hops[2].probes.map(\.rtt), [9.5, 10.5, nil])
        XCTAssertEqual(hops[0].probes.first?.address, "192.168.1.1")
        XCTAssertEqual(TracerouteParser.parse("traceroute: unknown host x\n"), [])
    }

    func testArgumentsAndClassification() {
        XCTAssertEqual(RouteTestRunner.arguments(for: ServerAddress.parse("192.0.2.10")!),
                       ["/usr/sbin/traceroute", "-n", "-q", "3", "-w", "1", "-m", "30", "192.0.2.10"])
        XCTAssertEqual(RouteTestRunner.arguments(for: ServerAddress.parse("2001:db8::1")!)?.first, "/usr/sbin/traceroute6")
        XCTAssertEqual(RouteClassifier.classify(ttl: 1, address: "203.0.113.1"), .gateway)
        XCTAssertEqual(RouteClassifier.classify(ttl: 2, address: "10.1.2.3"), .local)
        XCTAssertEqual(RouteClassifier.classify(ttl: 2, address: "172.31.0.1"), .local)
        XCTAssertEqual(RouteClassifier.classify(ttl: 2, address: "172.32.0.1"), .public)
        XCTAssertEqual(RouteClassifier.classify(ttl: 2, address: "192.168.0.1"), .local)
        XCTAssertEqual(RouteClassifier.classify(ttl: 3, address: "100.64.0.1"), .cgnat)
        XCTAssertEqual(RouteClassifier.classify(ttl: 3, address: "100.128.0.1"), .public)
        XCTAssertEqual(RouteClassifier.classify(ttl: 3, address: nil), .silent)
    }

    private func hop(_ n: Int, sent: Int = 9, recv: Int = 9, median: Double? = 10, addr: String? = "203.0.113.9") -> RouteHop {
        RouteHop(n: n, addr: addr, asn: nil, sent: sent, recv: recv, min: median, median: median, max: median,
                 cls: RouteClassifier.classify(ttl: n, address: addr))
    }

    func testRateLimitedMiddleStopIsGrayAndNotAProblem() {
        let hops = [hop(1, addr: "192.168.1.1"), hop(2, sent: 9, recv: 0, median: nil, addr: nil), hop(3, median: 12, addr: "192.0.2.10")]
        let analysis = RouteAnalyzer.analyze(hops, target: "192.0.2.10")
        XCTAssertEqual(analysis.states[2], .rateLimited)
        XCTAssertEqual(analysis.hint, .ok)
        XCTAssertEqual(analysis.verdict.exitCode, 0)
        XCTAssertTrue(analysis.destinationReached)
        // a lossy single stop with clean later stops: gray as well
        let lossy = [hop(1), hop(2, recv: 3), hop(3), hop(4, addr: "192.0.2.10")]
        XCTAssertEqual(RouteAnalyzer.analyze(lossy, target: "192.0.2.10").states[2], .rateLimited)
    }

    func testPersistentLossIsRedAndSilentTargetIsNotLoss() {
        let hops = [hop(1), hop(2), hop(3, recv: 5), hop(4, recv: 5), hop(5, recv: 5, addr: "192.0.2.10")]
        let analysis = RouteAnalyzer.analyze(hops, target: "192.0.2.10")
        XCTAssertEqual(analysis.states[3], .loss)
        XCTAssertEqual(analysis.hint, .loss(hop: 3))
        XCTAssertEqual(analysis.verdict.exitCode, 12)
        XCTAssertFalse(analysis.pointsToLocalNetwork)
        let silent = [hop(1), hop(2), hop(3), hop(4, recv: 0, median: nil, addr: nil)]
        let quiet = RouteAnalyzer.analyze(silent, target: "192.0.2.10")
        XCTAssertEqual(quiet.hint, .ok)
        XCTAssertTrue(quiet.destinationSilent)
        XCTAssertFalse(quiet.destinationReached)
    }

    func testDelayJumpAndLocalNetworkTail() {
        let hops = [hop(1, median: 1), hop(2, median: 2), hop(3, median: 150), hop(4, median: 152, addr: "192.0.2.10")]
        let analysis = RouteAnalyzer.analyze(hops, target: "192.0.2.10")
        XCTAssertEqual(analysis.hint, .jump(hop: 3, asnChange: nil))
        XCTAssertEqual(analysis.states[3], .jump)
        XCTAssertFalse(analysis.pointsToLocalNetwork)
        // a jump that does not hold is no jump
        let spike = [hop(1, median: 1), hop(2, median: 100), hop(3, median: 3), hop(4, median: 4, addr: "192.0.2.10")]
        XCTAssertEqual(RouteAnalyzer.analyze(spike, target: "192.0.2.10").hint, .ok)
        let early = [hop(1, median: 1), hop(2, median: 90), hop(3, median: 92, addr: "192.0.2.10")]
        XCTAssertTrue(RouteAnalyzer.analyze(early, target: "192.0.2.10").pointsToLocalNetwork)
    }

    // §87.8
    func testJumpAtTheLastAnsweringStopIsNotVerifiable() {
        let hops = [hop(1, median: 1), hop(2, median: 7), hop(3, median: 52, addr: "203.0.113.7"),
                    hop(4, recv: 0, median: nil, addr: nil), hop(5, recv: 0, median: nil, addr: nil)]
        let analysis = RouteAnalyzer.analyze(hops, target: "192.0.2.10")
        XCTAssertEqual(analysis.states[3], .unverified)
        XCTAssertEqual(analysis.hint, .ok)
        XCTAssertEqual(analysis.verdict.exitCode, 0)
    }

    func testJumpConfirmedByALaterAnsweringStop() {
        let hops = [hop(1, median: 1), hop(2, median: 7), hop(3, median: 52), hop(4, recv: 0, median: nil, addr: nil),
                    hop(5, median: 55, addr: "192.0.2.10")]
        let analysis = RouteAnalyzer.analyze(hops, target: "192.0.2.10")
        XCTAssertEqual(analysis.hint, .jump(hop: 3, asnChange: nil))
        XCTAssertEqual(analysis.states[3], .jump)
        XCTAssertEqual(analysis.verdict.exitCode, 12)
        // the later stop falls back: no jump, and the earlier silent stop is no confirmation either
        let back = [hop(1, median: 1), hop(2, median: 60), hop(3, median: 5), hop(4, median: 6, addr: "192.0.2.10")]
        XCTAssertEqual(RouteAnalyzer.analyze(back, target: "192.0.2.10").hint, .ok)
    }

    func testSilentTailDetectionAndEarlyEnd() async {
        let five = " 1  192.168.1.1  1 ms  1 ms  1 ms\n 2  203.0.113.5  5 ms  5 ms  5 ms\n"
            + (3...7).map { " \($0)  * * *\n" }.joined()
        XCTAssertTrue(TracerouteParser.hasSilentTail(five))
        XCTAssertFalse(TracerouteParser.hasSilentTail(String(five.dropLast(" 7  * * *\n".count))))      // only four
        XCTAssertFalse(TracerouteParser.hasSilentTail(five + " 8  192.0.2.10  9 ms  9 ms  9 ms\n"))
        XCTAssertFalse(TracerouteParser.hasSilentTail(String(five.dropLast(2))))                         // last line incomplete
        XCTAssertFalse(TracerouteParser.hasSilentTail((1...6).map { " \($0)  * * *\n" }.joined()))     // nothing ever answered
    }

    func testEarlyEndedRoundsCompleteWithoutATimeLimit() async {
        let ended = TracerouteOutput(text: " 1  192.168.1.1  1 ms  1 ms  1 ms\n 2  203.0.113.5  5 ms  5 ms  5 ms\n"
                                     + (3...7).map { " \($0)  * * *\n" }.joined(), status: 15, timedOut: false, endedEarly: true)
        final class Box: @unchecked Sendable { let lock = NSLock(); var t: TimeInterval = 0
            func add(_ s: TimeInterval) { lock.withLock { t += s } }; var now: TimeInterval { lock.withLock { t } } }
        let box = Box()
        let clock = QualityClock(now: { box.now }, sleep: { _ in })
        let runner = Scripted([ended], onRun: { box.add(10) })
        guard case .completed(let value) = await RouteTestRunner(traceroute: runner, clock: clock).run(request(rounds: 3)) else { return XCTFail() }
        XCTAssertEqual(value.completedRounds, 3)
        XCTAssertFalse(value.timeLimited)
        XCTAssertEqual(runner.calls.count, 3)
        XCTAssertEqual(runner.calls[0].last, "192.0.2.10")
        XCTAssertTrue(runner.calls[0].contains("30"))                    // `-m 30` stays
    }

    func testRoundsRunInOrderAndAreMerged() async {
        let runner = Scripted([out(sample), out(sample)])
        let result = await RouteTestRunner(traceroute: runner).run(request(rounds: 2))
        guard case .completed(let value) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(runner.calls.count, 2)
        XCTAssertEqual(value.completedRounds, 2)
        XCTAssertEqual(value.record.hops.first?.sent, 6)
        XCTAssertEqual(value.record.hops.first?.cls, .gateway)
        XCTAssertFalse(value.timeLimited)
        XCTAssertEqual(value.record.hops[2].cls, .cgnat)
        XCTAssertTrue(value.analysis.destinationReached)
        XCTAssertEqual(RouteTestRequest.defaultRounds, 3)
    }

    func testRoundsAreClampedToOneThroughFive() async {
        let many = Scripted([out(sample)])
        _ = await RouteTestRunner(traceroute: many).run(request(rounds: 99))
        XCTAssertEqual(many.calls.count, 5)
        let none = Scripted([out(sample)])
        _ = await RouteTestRunner(traceroute: none).run(request(rounds: 0))
        XCTAssertEqual(none.calls.count, 1)
    }

    func testTimeLimitStopsWithWhatIsThere() async {
        final class Box: @unchecked Sendable { let lock = NSLock(); var t: TimeInterval = 0
            func add(_ s: TimeInterval) { lock.withLock { t += s } }; var now: TimeInterval { lock.withLock { t } } }
        let box = Box()
        let clock = QualityClock(now: { box.now }, sleep: { _ in })
        let runner = Scripted([out(sample)], onRun: { box.add(70) })     // each round "takes" 70 s
        let result = await RouteTestRunner(traceroute: runner, clock: clock).run(request(rounds: 5))
        guard case .completed(let value) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(runner.calls.count, 2)
        XCTAssertEqual(value.completedRounds, 2)
        XCTAssertTrue(value.timeLimited)
        XCTAssertEqual(RouteTestRequest.timeLimit, 120)
        // a process cut off at the limit still gives its partial output
        let cut = Scripted([out(" 1  192.168.1.1  1 ms  1 ms  1 ms\n", timedOut: true)])
        guard case .completed(let partial) = await RouteTestRunner(traceroute: cut).run(request()) else { return XCTFail("partial") }
        XCTAssertTrue(partial.timeLimited)
        XCTAssertEqual(partial.record.hops.count, 1)
    }

    func testFailureWhenNothingReadable() async {
        let r1 = await RouteTestRunner(traceroute: Scripted([nil])).run(request())
        XCTAssertEqual(r1, .failed)
        let r2 = await RouteTestRunner(traceroute: Scripted([out("traceroute: bad\n")])).run(request())
        XCTAssertEqual(r2, .failed)
    }

    func testASNIsOnlyAskedWhenSwitchedOnAndOnlyForPublicStops() async {
        let off = CountingASN()
        _ = await RouteTestRunner(traceroute: Scripted([out(sample)]), asn: off).run(request(rounds: 1, asn: false))
        XCTAssertEqual(off.asked, [])
        let on = CountingASN()
        guard case .completed(let value) = await RouteTestRunner(traceroute: Scripted([out(sample)]), asn: on).run(request(rounds: 1, asn: true)) else { return XCTFail() }
        XCTAssertEqual(Set(on.asked), ["203.0.113.5", "192.0.2.10"])         // no gateway, local, CGNAT or silent stop
        XCTAssertEqual(value.record.hops[3].asn, "AS64500 Example")
        XCTAssertNil(value.record.hops[0].asn)
    }

    func testStorePrunesAndReportMasks() throws {
        let temp = try TempDirectory()
        let store = RouteStore(fileURL: temp.url.appendingPathComponent("routes.jsonl"))
        let now = Date()
        let id = UUID()
        for i in 0..<25 {
            try store.append(RouteRecord(ts: now.addingTimeInterval(Double(i)), serverID: id, target: "192.0.2.10", rounds: 3, hops: [], verdict: .ok), now: now)
        }
        try store.append(RouteRecord(ts: now.addingTimeInterval(-91 * 86400), serverID: UUID(), target: "x", rounds: 1, hops: [], verdict: .ok), now: now)
        XCTAssertEqual(store.load().count, RouteStore.perServerLimit)
        XCTAssertNotNil(store.latest(serverID: id, target: "192.0.2.10"))

        L10n.$bundle.withValue(L10n.languageBundle("en")) {
            let hops = [hop(1, addr: "192.168.1.1"), hop(2, addr: "10.0.0.1"), hop(3, addr: "100.64.0.1"), hop(4, addr: "203.0.113.5")]
            let record = RouteRecord(ts: now, serverID: nil, target: "192.0.2.10", rounds: 1, hops: hops, verdict: .ok)
            let result = RouteTestResult(record: record, completedRounds: 1, timeLimited: false,
                                         analysis: RouteAnalyzer.analyze(hops, target: "192.0.2.10"))
            let masked = RouteReportText.text(result, serverLabel: "S")
            XCTAssertFalse(masked.contains("192.168.1.1")); XCTAssertFalse(masked.contains("10.0.0.1")); XCTAssertFalse(masked.contains("100.64.0.1"))
            XCTAssertTrue(masked.contains("203.0.113.5"))
            XCTAssertTrue(RouteReportText.text(result, serverLabel: "S", maskAddresses: false).contains("192.168.1.1"))
        }
    }

    func testCLIParsingAndRun() async throws {
        XCTAssertEqual(CLIParser.parse(["route", "192.0.2.10:27016"]), .success(.route(host: "192.0.2.10", rounds: 3, asn: false, json: false)))
        XCTAssertEqual(CLIParser.parse(["route", "192.0.2.10", "--rounds", "5", "--asn", "--json"]),
                       .success(.route(host: "192.0.2.10", rounds: 5, asn: true, json: true)))
        for bad in [["route"], ["route", "a", "b"], ["route", "192.0.2.10", "--rounds", "6"], ["route", "192.0.2.10", "--rounds", "0"], ["status", "--asn"]] {
            guard case .failure = CLIParser.parse(bad) else { return XCTFail("\(bad) must be refused") }
        }
        let temp = try TempDirectory()
        let clock = TestClock()
        func context(_ runner: Scripted) -> CLIContext {
            var c = CLIContext(version: "2.31.0", build: "63", paths: AppPaths(home: temp.url), environment: [:],
                               fileSystem: LocalFileSystem(), resolver: FakeAddressResolver(),
                               udpTransport: FakeServer.healthy(clock: clock), now: { clock.now })
            c.routeRunner = RouteTestRunner(traceroute: runner)
            c.defaultsSuite = "RouteTestTests-unused"
            return c
        }
        let ok = await CLIRunner.run(arguments: ["route", "192.0.2.10", "--rounds", "1", "--json"], context: context(Scripted([out(sample)])))
        XCTAssertEqual(ok.exitCode, 0, ok.stderr)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(ok.stdout.utf8)) as? [String: Any])
        XCTAssertEqual(object["command"] as? String, "route")
        XCTAssertEqual((object["hops"] as? [Any])?.count, 5)
        XCTAssertEqual(object["verdict"] as? String, "ok")
        let loss = sample.replacingOccurrences(of: " 4  203.0.113.5  20.0 ms  21.0 ms  22.0 ms", with: " 4  * * *")
            .replacingOccurrences(of: " 5  192.0.2.10  25.0 ms  26.0 ms  27.0 ms", with: " 5  192.0.2.10  25 ms * *")
        let bad = await CLIRunner.run(arguments: ["route", "192.0.2.10", "--rounds", "1"], context: context(Scripted([out(loss)])))
        XCTAssertEqual(bad.exitCode, 12, bad.stdout)
        let failed = await CLIRunner.run(arguments: ["route", "192.0.2.10"], context: context(Scripted([nil])))
        XCTAssertEqual(failed.exitCode, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: AppPaths(home: temp.url).routesFile.path))
    }
}
