import XCTest
@testable import PlayerIdentity

/// A virtual clock: `sleep` waits until the driver moves the time; nothing waits for real.
final class VirtualTime: @unchecked Sendable {
    private let lock = NSLock()
    private var time: TimeInterval = 0
    private var waiters: [(due: TimeInterval, continuation: CheckedContinuation<Void, Never>)] = []

    var now: TimeInterval { lock.withLock { time } }

    var clock: QualityClock {
        QualityClock(now: { [unowned self] in self.now }, sleep: { [unowned self] seconds in await self.sleep(seconds) })
    }

    func sleep(_ seconds: TimeInterval) async {
        await withCheckedContinuation { continuation in
            lock.withLock { waiters.append((time + seconds, continuation)) }
        }
    }

    /// Runs `work` while moving the time to the next wake-up again and again.
    func drive<T: Sendable>(_ work: @escaping @Sendable () async -> T) async -> T {
        let box = Box<T>()
        let task = Task { box.value = await work() }
        while !box.isDone(task) {
            for _ in 0..<200 { await Task.yield() }
            let due = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                guard let earliest = waiters.map(\.due).min() else { return [] }
                time = max(time, earliest)
                let ready = waiters.filter { $0.due <= time }.map(\.continuation)
                waiters.removeAll { $0.due <= time }
                return ready
            }
            due.forEach { $0.resume() }
            if due.isEmpty { await Task.yield() }
        }
        return box.value!
    }

    final class Box<T: Sendable>: @unchecked Sendable {
        var value: T?
        func isDone(_ task: Task<Void, Never>) -> Bool { value != nil }
    }
}

/// Scripted probes: record the time of every probe and answer from a function of the call index.
final class ScriptedQualityProbes: ICMPEchoing, A2SProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var gatewayTimes: [TimeInterval] = []
    private var icmpTimes: [TimeInterval] = []
    private var a2sTimes: [TimeInterval] = []
    let clock: QualityClock
    let gatewayAddress: ServerAddress?
    var gateway: @Sendable (Int) -> QualityProbeResult = { _ in .reply(2) }
    var icmp: @Sendable (Int) -> QualityProbeResult = { _ in .reply(30) }
    var a2s: @Sendable (Int) -> QualityProbeResult = { _ in .reply(42) }

    init(clock: QualityClock, gatewayAddress: ServerAddress? = ServerAddress.parse("192.0.2.1")) {
        self.clock = clock
        self.gatewayAddress = gatewayAddress
    }

    var times: (gateway: [TimeInterval], icmp: [TimeInterval], a2s: [TimeInterval]) {
        lock.withLock { (gatewayTimes, icmpTimes, a2sTimes) }
    }

    func echo(to address: ServerAddress, sequence: UInt16, timeout: TimeInterval, lateGrace: TimeInterval) async -> QualityProbeResult {
        lock.withLock {
            if address == gatewayAddress {
                gatewayTimes.append(clock.now())
                return gateway(gatewayTimes.count - 1)
            }
            icmpTimes.append(clock.now())
            return icmp(icmpTimes.count - 1)
        }
    }

    func probe(_ endpoint: UDPEndpoint, timeout: TimeInterval, lateGrace: TimeInterval) async -> QualityProbeResult {
        lock.withLock {
            a2sTimes.append(clock.now())
            return a2s(a2sTimes.count - 1)
        }
    }
}

/// Counts the UDP sessions the A2S probe opens and closes.
final class CountingUDPTransport: UDPTransport, @unchecked Sendable {
    private let inner: FakeUDPTransport
    private let lock = NSLock()
    private var madeValue = 0, closedValue = 0
    init(_ inner: FakeUDPTransport) { self.inner = inner }
    var made: Int { lock.withLock { madeValue } }
    var closed: Int { lock.withLock { closedValue } }
    var sentCount: Int { inner.sentCount }

    func makeSession(to endpoint: UDPEndpoint) throws -> any UDPSession {
        lock.withLock { madeValue += 1 }
        return Session(inner: try inner.makeSession(to: endpoint), owner: self)
    }

    private struct Session: UDPSession {
        let inner: any UDPSession
        let owner: CountingUDPTransport
        func send(_ packet: [UInt8]) throws { try inner.send(packet) }
        func receive(timeout: TimeInterval) async throws -> [UInt8]? { try await inner.receive(timeout: timeout) }
        func close() {
            owner.lock.withLock { owner.closedValue += 1 }
            inner.close()
        }
    }
}

/// §86 connection quality test: numbers, rating, sentence, schedule, rules, storage, UI model and CLI. Fake probes and a
/// virtual clock: no real network and no real waiting.
final class QualityTestTests: XCTestCase {
    private let server = ServerAddress.parse("192.0.2.10")!
    private let gatewayAddress = ServerAddress.parse("192.0.2.1")!

    private func request(duration: Int = 30, icmp: Bool = true, gateway: QualityTestRequest.GatewayState? = nil,
                         interface: QualityInterfaceKind = .wifi) -> QualityTestRequest {
        QualityTestRequest(host: "192.0.2.10", port: 27015, address: server, gateway: gateway ?? .address(gatewayAddress),
                           interface: interface, durationSeconds: duration, includeICMP: icmp, serverID: nil)
    }

    private func stats(sent: Int = 60, recv: Int? = nil, late: Int = 0, loss: Double? = nil, jitter: Double? = 3, p95: Double? = 50,
                       median: Double? = 40, noReply: Bool = false) -> LayerStats {
        let received = noReply ? 0 : (recv ?? sent)
        return LayerStats(sent: sent, recv: received, late: late, lossPct: loss ?? Double(sent - received) / Double(max(1, sent)) * 100,
                          min: 30, avg: 41, median: median, p95: p95, max: 70, jitter: jitter, spikes: 0)
    }

    private func results(_ rtts: [Double?]) -> [QualityProbeResult] {
        rtts.map { $0.map(QualityProbeResult.reply) ?? .lost }
    }

    // MARK: §86.4 numbers

    func testJitterIsTheMeanOfConsecutiveDifferences() {
        // 40, 50, 40, 50 … → 10 ms (twelve samples: at least ten are needed).
        let alternating = (0..<12).map { $0 % 2 == 0 ? 40.0 : 50.0 }
        XCTAssertEqual(QualityMath.jitter(alternating), 10)
        XCTAssertNil(QualityMath.jitter([40, 50, 40, 50]))             // fewer than 10 successes: could not be measured
        XCTAssertNil(QualityMath.jitter(Array(alternating.prefix(9))))
        XCTAssertEqual(QualityMath.jitter(Array(repeating: 42.0, count: 10)), 0)
        // Lost probes are skipped: only consecutive successful round trips count.
        let withLoss = QualityMath.stats(results([40, nil, 50, 40, nil, nil, 50, 40, 50, 40, 50, 40, 50]))
        XCTAssertEqual(try XCTUnwrap(withLoss.jitter), 10, accuracy: 0.0001)
    }

    func testPercentilesMedianLossAndSpikes() throws {
        let all = QualityMath.stats(results((1...100).map { Double($0) }))
        XCTAssertEqual(all.min, 1)
        XCTAssertEqual(all.max, 100)
        XCTAssertEqual(try XCTUnwrap(all.median), 50.5, accuracy: 0.0001)
        XCTAssertEqual(all.p95, 95)
        XCTAssertEqual(try XCTUnwrap(all.avg), 50.5, accuracy: 0.0001)
        XCTAssertEqual(all.lossPct, 0)
        // 3 of 60 lost → 5 %.
        let lossy = QualityMath.stats(results(Array(repeating: 40.0, count: 57) + [nil, nil, nil]))
        XCTAssertEqual(lossy.sent, 60)
        XCTAssertEqual(lossy.recv, 57)
        XCTAssertEqual(lossy.lossPct, 5, accuracy: 0.0001)
        // Spikes: more than twice the median AND more than median + 50 ms.
        let spiky = QualityMath.stats(results([40, 40, 40, 40, 40, 40, 40, 40, 40, 40, 121, 85, 90, 200]))
        XCTAssertEqual(spiky.spikes, 2)                                 // 121 and 200 (85 and 90 are not above median + 50)
        // Nothing answered: no numbers at all.
        let silent = QualityMath.stats(results([nil, nil, nil]))
        XCTAssertNil(silent.median)
        XCTAssertNil(silent.p95)
        XCTAssertTrue(silent.noReply)
    }

    func testALateReplyIsLossButCountedApart() {
        let mixed = QualityMath.stats([.reply(40), .late(1200), .reply(42), .lost])
        XCTAssertEqual(mixed.sent, 4)
        XCTAssertEqual(mixed.recv, 2)
        XCTAssertEqual(mixed.late, 1)
        XCTAssertEqual(mixed.lossPct, 50)                               // the late reply is not a received one
    }

    // MARK: §86.5 rating and sentence

    func testRatingThresholds() {
        XCTAssertEqual(QualityEvaluator.verdict(a2s: stats(loss: 0, jitter: 5, p95: 50)), .good)
        XCTAssertEqual(QualityEvaluator.verdict(a2s: stats(loss: 0.9, jitter: 9.9, p95: 99)), .good)
        XCTAssertEqual(QualityEvaluator.verdict(a2s: stats(loss: 1, jitter: 5, p95: 50)), .fair)      // loss reaches 1 %
        XCTAssertEqual(QualityEvaluator.verdict(a2s: stats(loss: 0, jitter: 10, p95: 50)), .fair)
        XCTAssertEqual(QualityEvaluator.verdict(a2s: stats(loss: 0, jitter: 5, p95: 100)), .fair)
        XCTAssertEqual(QualityEvaluator.verdict(a2s: stats(loss: 4.9, jitter: 24.9, p95: 179)), .fair)
        XCTAssertEqual(QualityEvaluator.verdict(a2s: stats(loss: 5, jitter: 5, p95: 50)), .poor)
        XCTAssertEqual(QualityEvaluator.verdict(a2s: stats(loss: 0, jitter: 25, p95: 50)), .poor)
        XCTAssertEqual(QualityEvaluator.verdict(a2s: stats(loss: 0, jitter: 5, p95: 180)), .poor)
        XCTAssertEqual(QualityEvaluator.verdict(a2s: stats(loss: 0, jitter: nil, p95: 50)), .poor)    // unmeasurable jitter never rates well
        XCTAssertEqual(QualityEvaluator.verdict(a2s: stats(noReply: true)), .unmeasurable)
        XCTAssertEqual(QualityVerdict.good.exitCode, 0)
        XCTAssertEqual(QualityVerdict.fair.exitCode, 10)
        XCTAssertEqual(QualityVerdict.poor.exitCode, 11)
        XCTAssertEqual(QualityVerdict.unmeasurable.exitCode, 3)
    }

    func testTheSentenceFollowsTheRulesInOrder() {
        let clean = stats(loss: 0, jitter: 3)
        let lossy = stats(loss: 3, jitter: 3)
        // 1. local network (loss or jitter at the gateway) wins over everything below.
        XCTAssertEqual(QualityEvaluator.hint(gateway: stats(loss: 2, jitter: 3), icmp: lossy, a2s: lossy), .localNetwork)
        XCTAssertEqual(QualityEvaluator.hint(gateway: stats(loss: 0, jitter: 15), icmp: clean, a2s: clean), .localNetwork)
        XCTAssertNotEqual(QualityEvaluator.hint(gateway: stats(loss: 1.9, jitter: 14.9), icmp: clean, a2s: clean), .localNetwork)
        // 2. gateway clean, ICMP path lossy.
        XCTAssertEqual(QualityEvaluator.hint(gateway: clean, icmp: stats(loss: 2, jitter: 3), a2s: lossy), .path)
        // 3. gateway and ICMP clean, A2S lossy.
        XCTAssertEqual(QualityEvaluator.hint(gateway: clean, icmp: clean, a2s: stats(loss: 2, jitter: 3)), .server)
        // 4. ICMP blocked, A2S clean: no sentence.
        XCTAssertNil(QualityEvaluator.hint(gateway: clean, icmp: stats(noReply: true), a2s: clean))
        // 5. everything clean.
        XCTAssertEqual(QualityEvaluator.hint(gateway: clean, icmp: clean, a2s: clean), .clean)
        // Layers that were not measured (VPN, --no-icmp) are not blamed.
        XCTAssertEqual(QualityEvaluator.hint(gateway: nil, icmp: clean, a2s: clean), .clean)
        XCTAssertEqual(QualityEvaluator.hint(gateway: nil, icmp: nil, a2s: clean), .clean)
        XCTAssertNil(QualityEvaluator.hint(gateway: nil, icmp: nil, a2s: lossy))
    }

    func testTheWifiTipIsAddedOnlyOnWifi() throws {
        try L10n.$bundle.withValue(XCTUnwrap(L10n.languageBundle("en"))) {
            let wifi = QualityHint.localNetwork.text(wifi: true)
            let wired = QualityHint.localNetwork.text(wifi: false)
            XCTAssertTrue(wifi.hasPrefix(wired))
            XCTAssertTrue(wifi.contains("cable"))
            XCTAssertFalse(wired.contains("cable"))
        }
    }

    // MARK: §86.3 schedule

    func testThirtySecondsSendsSixtyProbesPerLayerAtMostTwoPerSecond() async {
        let time = VirtualTime()
        let probes = ScriptedQualityProbes(clock: time.clock)
        let runner = QualityTestRunner(icmp: probes, a2s: probes, clock: time.clock, now: { Date(timeIntervalSince1970: 1_800_000_000) })
        let req = request()
        let outcome = await time.drive { await runner.run(req) }
        guard case .completed(let result) = outcome else { return XCTFail("completed expected") }
        let times = probes.times
        for (name, list) in [("gateway", times.gateway), ("icmp", times.icmp), ("a2s", times.a2s)] {
            XCTAssertTrue((58...62).contains(list.count), "\(name): \(list.count) probes")
            // The rate never exceeds 2 per second: consecutive probes are at least 500 ms apart.
            let gaps = zip(list.sorted().dropFirst(), list.sorted()).map { $0 - $1 }
            XCTAssertGreaterThanOrEqual(gaps.min() ?? 1, 0.5 - 0.0001, name)
            // … and every window of one second holds at most two.
            for start in stride(from: 0.0, through: 29.0, by: 0.25) {
                XCTAssertLessThanOrEqual(list.filter { $0 >= start && $0 < start + 1 }.count, 2, "\(name) at \(start)")
            }
        }
        XCTAssertEqual(result.record.layers.a2s.sent, 60)
        XCTAssertEqual(result.record.layers.gateway?.sent, 60)
        XCTAssertEqual(result.record.layers.icmp?.sent, 60)
        XCTAssertEqual(result.record.verdict, .good)
        XCTAssertEqual(result.record.hint, .clean)
        XCTAssertEqual(QualityTestRunner.interval, 0.5)
        XCTAssertEqual(QualityTestRunner.timeout, 1.0)
    }

    func testFifteenAndSixtySecondTestsAndTheNoIcmpMode() async {
        for (seconds, expected) in [(15, 30), (60, 120)] {
            let time = VirtualTime()
            let probes = ScriptedQualityProbes(clock: time.clock)
            let runner = QualityTestRunner(icmp: probes, a2s: probes, clock: time.clock)
            let req = request(duration: seconds)
            guard case .completed(let result) = await time.drive({ await runner.run(req) }) else { return XCTFail() }
            XCTAssertEqual(result.record.layers.a2s.sent, expected)
        }
        // `--no-icmp`: neither ICMP layer is sent or reported.
        let time = VirtualTime()
        let probes = ScriptedQualityProbes(clock: time.clock)
        let runner = QualityTestRunner(icmp: probes, a2s: probes, clock: time.clock)
        let req = request(duration: 15, icmp: false)
        guard case .completed(let result) = await time.drive({ await runner.run(req) }) else { return XCTFail() }
        XCTAssertNil(result.record.layers.gateway)
        XCTAssertNil(result.record.layers.icmp)
        XCTAssertEqual(probes.times.gateway.count + probes.times.icmp.count, 0)
        XCTAssertEqual(result.record.hint, .clean)
    }

    func testLateRepliesAreCountedApartAndCountAsLoss() async throws {
        let time = VirtualTime()
        let probes = ScriptedQualityProbes(clock: time.clock)
        probes.a2s = { $0 % 10 == 3 ? .late(1400) : .reply(40) }
        let runner = QualityTestRunner(icmp: probes, a2s: probes, clock: time.clock)
        let req = request(duration: 15)
        guard case .completed(let result) = await time.drive({ await runner.run(req) }) else { return XCTFail() }
        XCTAssertEqual(result.record.layers.a2s.late, 3)
        XCTAssertEqual(result.record.layers.a2s.recv, 27)
        XCTAssertEqual(result.record.layers.a2s.lossPct, 10, accuracy: 0.0001)
        XCTAssertEqual(result.record.verdict, .poor)
    }

    func testIcmpBlockedStillRatesFromA2S() async {
        let time = VirtualTime()
        let probes = ScriptedQualityProbes(clock: time.clock)
        probes.icmp = { _ in .lost }                                   // the server drops ICMP echo
        probes.a2s = { $0 % 2 == 0 ? .reply(40) : .reply(48) }
        let runner = QualityTestRunner(icmp: probes, a2s: probes, clock: time.clock)
        let req = request(duration: 15)
        guard case .completed(let result) = await time.drive({ await runner.run(req) }) else { return XCTFail() }
        XCTAssertEqual(result.record.verdict, .good)                   // not "could not be measured"
        XCTAssertEqual(result.record.layers.icmp?.noReply, true)
        XCTAssertNil(result.record.hint)                               // a blocked ICMP is normal: no sentence
    }

    func testAServerThatNeverAnswersIsNotMeasurable() async {
        let time = VirtualTime()
        let probes = ScriptedQualityProbes(clock: time.clock)
        probes.a2s = { _ in .lost }
        let runner = QualityTestRunner(icmp: probes, a2s: probes, clock: time.clock)
        let req = request(duration: 15)
        guard case .completed(let result) = await time.drive({ await runner.run(req) }) else { return XCTFail() }
        XCTAssertEqual(result.record.verdict, .unmeasurable)
        XCTAssertNil(result.record.hint)
    }

    func testVPNSkipsTheGatewayLayer() async {
        let time = VirtualTime()
        let probes = ScriptedQualityProbes(clock: time.clock)
        let runner = QualityTestRunner(icmp: probes, a2s: probes, clock: time.clock)
        let req = request(duration: 15, gateway: .vpn, interface: .vpn)
        guard case .completed(let result) = await time.drive({ await runner.run(req) }) else { return XCTFail() }
        XCTAssertNil(result.record.layers.gateway)
        XCTAssertEqual(probes.times.gateway.count, 0)
        XCTAssertNotNil(result.record.layers.icmp)
        try? L10n.$bundle.withValue(XCTUnwrap(L10n.languageBundle("en"))) {
            XCTAssertEqual(QualityReportText.layerLine(result.record, .gateway, .vpn), "VPN tunnel — local network not measured")
        }
    }

    func testCancellingEndsTheTestWithoutAResult() async {
        let time = VirtualTime()
        let probes = ScriptedQualityProbes(clock: time.clock)
        let runner = QualityTestRunner(icmp: probes, a2s: probes, clock: time.clock)
        let req = request()
        let task = Task { await runner.run(req) }
        for _ in 0..<40 { await Task.yield() }
        task.cancel()
        // Wake the sleeping schedule so the cancelled task can finish.
        let outcome = await time.drive { await task.value }
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertLessThan(probes.times.a2s.count, 60)
    }

    // MARK: A2S probe on its own sockets (§86.3)

    func testEveryA2SAttemptUsesItsOwnSocketAndAChallengeReplyIsAReply() async {
        let clock = TestClock()
        let inner = FakeUDPTransport(clock: clock) { _, packet in
            // Servers of the newer kind answer A2S_INFO with a challenge first (`0x41`).
            FakeServer.isInfo(packet) ? [FakeReply(bytes: FakeServer.oob(0x41, FakeServer.challengeBytes))] : []
        }
        let counting = CountingUDPTransport(inner)
        let probe = UDPA2SProbe(transport: counting, clock: QualityClock(now: { clock.now.timeIntervalSince1970 }, sleep: { _ in }))
        let endpoint = UDPEndpoint(address: server, port: 27015)
        for _ in 0..<5 {
            let result = await probe.probe(endpoint, timeout: 1, lateGrace: 2)
            guard case .reply = result else { return XCTFail("a challenge answer is the reply: \(result)") }
        }
        XCTAssertEqual(counting.made, 5)                              // a new source port for every attempt
        XCTAssertEqual(counting.closed, 5)                            // and every socket is closed
        XCTAssertEqual(counting.sentCount, 5)                         // one packet per attempt: the challenge is not answered
    }

    func testASilentServerIsLostAndItsSocketIsClosed() async {
        let clock = TestClock()
        let counting = CountingUDPTransport(FakeUDPTransport(clock: clock) { _, _ in [] })
        let probe = UDPA2SProbe(transport: counting, clock: QualityClock(now: { clock.now.timeIntervalSince1970 }, sleep: { _ in }))
        let result = await probe.probe(UDPEndpoint(address: server, port: 27015), timeout: 1, lateGrace: 2)
        XCTAssertEqual(result, .lost)
        XCTAssertEqual(counting.closed, 1)
    }

    // MARK: rules of §86.3

    func testOneTestPerServerCooldownAndAtMostFourAtOnce() {
        var gate = QualityTestGate()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertNil(gate.begin("a:1", now: t0))
        XCTAssertEqual(gate.begin("a:1", now: t0), .alreadyRunning)            // one test per server
        gate.end("a:1", now: t0.addingTimeInterval(30))
        XCTAssertEqual(gate.begin("a:1", now: t0.addingTimeInterval(50)), .cooldown(remaining: 40))
        XCTAssertNil(gate.begin("a:1", now: t0.addingTimeInterval(90)))        // 60 s after the end
        gate.end("a:1", now: t0.addingTimeInterval(100))
        for key in ["b:1", "c:1", "d:1", "e:1"] {
            XCTAssertNil(gate.begin(key, now: t0.addingTimeInterval(200)))
            if key == "e:1" { continue }
        }
        XCTAssertEqual(gate.runningCount, 4)
        XCTAssertEqual(gate.begin("f:1", now: t0.addingTimeInterval(200)), .tooManyRunning)   // the global limit
        gate.end("b:1", now: t0.addingTimeInterval(210))
        XCTAssertNil(gate.begin("f:1", now: t0.addingTimeInterval(211)))
        XCTAssertEqual(QualityTestGate.maxConcurrent, 4)
        XCTAssertEqual(QualityTestGate.cooldown, 60)
    }

    // MARK: storage (§86.7)

    private func record(_ ts: Date, serverID: UUID, verdict: QualityVerdict = .good) -> QualityRecord {
        QualityRecord(ts: ts, serverID: serverID, host: "192.0.2.10", port: 27015, durationSec: 30, iface: "wifi",
                      layers: QualityLayers(gateway: stats(), icmp: stats(), a2s: stats()), verdict: verdict, hint: .clean)
    }

    func testStoreKeepsFiftyPerServerAndNinetyDaysAndSurvivesARoundTrip() throws {
        let temp = try TempDirectory()
        let store = QualityStore(fileURL: temp.url.appendingPathComponent("quality.jsonl"))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let a = UUID(), b = UUID()
        for index in 0..<55 { try store.append(record(now.addingTimeInterval(Double(index - 55) * 60), serverID: a), now: now) }
        try store.append(record(now.addingTimeInterval(-60), serverID: b), now: now)
        try store.append(record(now.addingTimeInterval(-91 * 86400), serverID: b), now: now)          // too old
        let all = store.load()
        XCTAssertEqual(all.filter { $0.serverID == a }.count, 50)
        XCTAssertEqual(all.filter { $0.serverID == b }.count, 1)
        // The newest survive.
        XCTAssertEqual(all.filter { $0.serverID == a }.map(\.ts).min(), now.addingTimeInterval(-50 * 60))
        let recent = store.recent(serverID: a, host: "192.0.2.10", port: 27015, limit: 5)
        XCTAssertEqual(recent.count, 5)
        XCTAssertEqual(recent.map(\.ts), recent.map(\.ts).sorted(by: >))
        // The line has the keys of §86.7 and nothing else of the player.
        let line = try String(contentsOf: store.fileURL, encoding: .utf8).split(separator: "\n").first.map(String.init) ?? ""
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["ts", "serverID", "host", "port", "durationSec", "iface", "layers", "verdict", "hint"])
        XCTAssertEqual(Set(try XCTUnwrap(object["layers"] as? [String: Any]).keys), ["gateway", "icmp", "a2s"])
        XCTAssertEqual(Set(try XCTUnwrap((object["layers"] as? [String: Any])?["a2s"] as? [String: Any]).keys),
                       ["sent", "recv", "late", "lossPct", "min", "avg", "median", "p95", "max", "jitter", "spikes"])
    }

    func testAWriteErrorIsThrown() throws {
        let temp = try TempDirectory()
        try FileManager.default.createDirectory(at: temp.url.appendingPathComponent("quality.jsonl"), withIntermediateDirectories: true)
        let store = QualityStore(fileURL: temp.url.appendingPathComponent("quality.jsonl"))
        XCTAssertThrowsError(try store.append(record(Date(), serverID: UUID()), now: Date()))
    }

    // MARK: gateway and interface

    func testGatewayParsing() {
        let output = """
           route to: default
        destination: default
               mask: default
            gateway: 192.0.2.1
          interface: en0
              flags: <UP,GATEWAY,DONE,STATIC,PRCLONING,GLOBAL>
        """
        XCTAssertEqual(SystemGatewayProvider.parse(output), GatewayInfo(address: ServerAddress.parse("192.0.2.1")!, interface: "en0"))
        XCTAssertNil(SystemGatewayProvider.parse("route: writing to routing socket: not in table"))
        XCTAssertNil(SystemGatewayProvider.parse("gateway: link#14\\n  interface: en0"))
    }

    struct FixedGateway: DefaultGatewayProviding {
        let info: GatewayInfo?
        func defaultGateway() async -> GatewayInfo? { info }
    }
    struct FixedKinds: InterfaceKindProviding {
        func kind(of interface: String) -> QualityInterfaceKind { interface == "en0" ? .wifi : .other }
    }

    func testPrepareBuildsTheGatewayAndTheVPNCase() async throws {
        let wifi = QualityTestService(resolver: FakeAddressResolver(),
                                      gateway: FixedGateway(info: GatewayInfo(address: gatewayAddress, interface: "en0")),
                                      kinds: FixedKinds(),
                                      interfaces: InterfaceReporter(lister: FakeInterfaceLister([]), egress: FakeEgressRoute("en0")))
        let ok = try await wifi.prepare(host: "192.0.2.10", port: 27015, durationSeconds: 30, includeICMP: true, serverID: nil).get()
        XCTAssertEqual(ok.gateway, .address(gatewayAddress))
        XCTAssertEqual(ok.interface, .wifi)
        // A tunnel carries the default route: the gateway row says so and nothing is sent to it.
        let vpn = QualityTestService(resolver: FakeAddressResolver(),
                                     gateway: FixedGateway(info: GatewayInfo(address: gatewayAddress, interface: "utun3")),
                                     kinds: FixedKinds(),
                                     interfaces: InterfaceReporter(lister: FakeInterfaceLister([]), egress: FakeEgressRoute("utun3")))
        let tunnel = try await vpn.prepare(host: "192.0.2.10", port: 27015, durationSeconds: 30, includeICMP: true, serverID: nil).get()
        XCTAssertEqual(tunnel.gateway, .vpn)
        XCTAssertEqual(tunnel.interface, .vpn)
        // Invalid duration falls back to 30; a host that does not resolve is refused.
        let fallback = try await wifi.prepare(host: "192.0.2.10", port: 27015, durationSeconds: 7, includeICMP: true, serverID: nil).get()
        XCTAssertEqual(fallback.durationSeconds, 30)
        let missing = await wifi.prepare(host: "missing.example.test", port: 27015, durationSeconds: 30, includeICMP: true, serverID: nil)
        guard case .failure(.unresolved) = missing else { return XCTFail("unresolved expected") }
    }

    // MARK: the model

    /// A runner whose waiting costs nothing: the clock jumps on every sleep.
    private func fastRunner(_ probes: ScriptedQualityProbes?) -> QualityTestRunner {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value: TimeInterval = 0
            func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
            var now: TimeInterval { lock.withLock { value } }
        }
        let counter = Counter()
        let clock = QualityClock(now: { counter.now }, sleep: { counter.advance($0) })
        let scripted = probes ?? ScriptedQualityProbes(clock: clock)
        return QualityTestRunner(icmp: scripted, a2s: scripted, clock: clock, now: { Date(timeIntervalSince1970: 1_800_000_000) })
    }

    @MainActor
    private func model(_ env: TestAppEnvironment, runner: QualityTestRunner) -> (AppModel, UUID) {
        let model = env.makeModel { deps in
            deps.qualityRunner = runner
            deps.qualityGateway = FixedGateway(info: GatewayInfo(address: self.gatewayAddress, interface: "en0"))
            deps.qualityKinds = FixedKinds()
            deps.interfaceReporter = InterfaceReporter(lister: FakeInterfaceLister([]), egress: FakeEgressRoute("en0"))
        }
        model.gameTrackerEnabled = false
        model.addServer(ServerDraft(label: "A", host: "192.0.2.10"))
        return (model, model.servers[0].id)
    }

    @MainActor
    func testTheModelRunsStoresAndRecordsTheTest() async throws {
        let env = try TestAppEnvironment()
        let (model, id) = model(env, runner: fastRunner(nil))
        XCTAssertNil(model.qualityMenuLine(for: id))                              // never tested: no menu line
        let task = try XCTUnwrap(model.startQualityTest(for: id, duration: 15))
        XCTAssertNotNil(model.qualityRuns[id])
        await task.value
        XCTAssertNil(model.qualityRuns[id])
        let result = try XCTUnwrap(model.qualityResults[id])
        XCTAssertEqual(result.record.verdict, .good)
        XCTAssertEqual(result.record.layers.a2s.sent, 30)
        // quality.jsonl and the history have it.
        let stored = QualityStore(fileURL: AppPaths(home: env.home).qualityFile).load()
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored.first?.serverID, id)
        XCTAssertEqual(model.qualityRecords[id]?.count, 1)
        await model.waitForHistory()
        let history = HistoryStore(fileURL: AppPaths(home: env.home).historyFile).load()
        XCTAssertTrue(history.contains { $0.kind == .qualityTest && $0.new == "good" && $0.host == "192.0.2.10:27015" })
        XCTAssertNil(model.qualityMessages[id])
        // The menu bar line.
        try L10n.$bundle.withValue(XCTUnwrap(L10n.languageBundle("en"))) {
            XCTAssertEqual(model.qualityMenuLine(for: id), "Quality test: " + result.record.summary)
            XCTAssertTrue(result.record.summary.hasPrefix("Good · 0% loss"))
        }
    }

    @MainActor
    func testCooldownAndAlreadyRunningAreExplained() async throws {
        let env = try TestAppEnvironment()
        let (model, id) = model(env, runner: fastRunner(nil))
        let first = try XCTUnwrap(model.startQualityTest(for: id, duration: 15))
        XCTAssertNil(model.startQualityTest(for: id, duration: 15))               // one test per server at a time
        XCTAssertEqual(model.qualityMessages[id], .alreadyRunning)
        await first.value
        XCTAssertNil(model.startQualityTest(for: id, duration: 15))               // the 60 s cooldown
        guard case .cooldown(let remaining)? = model.qualityMessages[id] else { return XCTFail("cooldown expected") }
        XCTAssertTrue((1...60).contains(remaining))
        env.clock.advance(61)
        XCTAssertNotNil(model.startQualityTest(for: id, duration: 15))            // after the cooldown
        XCTAssertNil(model.qualityMessages[id])
    }

    @MainActor
    func testCancelAndSleepEndTheTestAndSayWhy() async throws {
        let env = try TestAppEnvironment()
        // A runner that really waits (the system clock) so there is something to cancel.
        let slowProbes = ScriptedQualityProbes(clock: .system)
        let slow = QualityTestRunner(icmp: slowProbes, a2s: slowProbes, clock: .system)
        let (model, id) = model(env, runner: slow)
        let first = try XCTUnwrap(model.startQualityTest(for: id, duration: 60))
        for _ in 0..<50 where model.qualityRuns[id] == nil { await Task.yield() }
        model.cancelQualityTest(for: id)
        await first.value
        XCTAssertNil(model.qualityRuns[id])
        XCTAssertEqual(model.qualityMessages[id], .cancelled)
        XCTAssertNil(model.qualityResults[id])                                    // no result is stored
        XCTAssertEqual(QualityStore(fileURL: AppPaths(home: env.home).qualityFile).load().count, 0)

        env.clock.advance(61)
        let (other, otherID) = self.model(env, runner: slow)
        let second = try XCTUnwrap(other.startQualityTest(for: otherID, duration: 60))
        for _ in 0..<50 where other.qualityRuns[otherID] == nil { await Task.yield() }
        other.systemWillSleep()                                                   // the Mac goes to sleep
        await second.value
        XCTAssertEqual(other.qualityMessages[otherID], .interruptedBySleep)
        try L10n.$bundle.withValue(XCTUnwrap(L10n.languageBundle("tr"))) {
            XCTAssertEqual(AppModel.QualityMessage.interruptedBySleep.text, "Mac uyku moduna geçti, test yarıda kaldı.")
        }
    }

    @MainActor
    func testAWriteErrorIsShownInTheDetails() async throws {
        let env = try TestAppEnvironment()
        let (model, id) = model(env, runner: fastRunner(nil))
        try FileManager.default.createDirectory(at: AppPaths(home: env.home).qualityFile, withIntermediateDirectories: true)
        await model.startQualityTest(for: id, duration: 15)?.value
        guard case .writeFailed? = model.qualityMessages[id] else { return XCTFail("a visible write error expected") }
        XCTAssertNotNil(model.qualityResults[id])                                // the result itself is still shown
    }

    @MainActor
    func testTheIntentGetsAShortSummary() async throws {
        let env = try TestAppEnvironment()
        let (model, id) = model(env, runner: fastRunner(nil))
        let result = await model.qualityTestForIntent(id)
        let record = try result.get()
        XCTAssertEqual(record.verdict, .good)
        XCTAssertEqual(record.durationSec, 15)
        let missing = await model.qualityTestForIntent(UUID())
        XCTAssertEqual(missing, .failure(.serverNotFound(missing.failureValue ?? "")))
    }

    func testSummaryAndMenuLineFormat() throws {
        let id = UUID()
        var good = record(Date(), serverID: id)
        good.layers.a2s = stats(loss: 0, jitter: 4)
        try L10n.$bundle.withValue(XCTUnwrap(L10n.languageBundle("en"))) {
            XCTAssertEqual(good.summary, "Good · 0% loss · 4 ms jitter")
        }
        try L10n.$bundle.withValue(XCTUnwrap(L10n.languageBundle("tr"))) {
            XCTAssertEqual(good.summary, "İyi · %0 kayıp · 4 ms jitter")
        }
        good.layers.a2s = stats(loss: 2.5, jitter: nil)
        try L10n.$bundle.withValue(XCTUnwrap(L10n.languageBundle("en"))) {
            XCTAssertEqual(good.summary, "Good · 2.5% loss · jitter —")
        }
        let choice = MenuBarServerChoice(id: id, label: "A", cid: nil, canRecheck: false, qualityLine: "Quality test: Good")
        XCTAssertEqual(choice.items.last, .qualityLine("Quality test: Good"))
        XCTAssertNil(MenuBarServerChoice(id: id, label: "A", cid: nil, canRecheck: false).items.compactMap { item -> String? in
            if case .qualityLine(let line) = item { return line }
            return nil
        }.first)
    }

    func testChartSummaryForVoiceOver() throws {
        let series = (0..<60).map { _ in QualityProbeResult.reply(42) }
        let summary = QualityMath.stats(series)
        try L10n.$bundle.withValue(XCTUnwrap(L10n.languageBundle("en"))) {
            XCTAssertEqual(QualityReportText.chartSummary(series, summary), "60 samples, loss 0 percent, median 42 ms")
        }
    }

    func testTheReportTextCarriesNoPlayerData() throws {
        let rec = record(Date(), serverID: UUID())
        try L10n.$bundle.withValue(XCTUnwrap(L10n.languageBundle("en"))) {
            let text = QualityReportText.text(rec, serverLabel: "Example Server", gatewayState: .address(gatewayAddress))
            XCTAssertTrue(text.contains("Example Server"))
            XCTAssertFalse(text.contains("192.0.2.1"))                         // not even the gateway address
            XCTAssertFalse(text.contains(NSUserName()))
        }
    }

    // MARK: CLI (§86.8)

    private func cli(_ probes: ScriptedQualityProbes, home: URL, time: VirtualTime? = nil) -> CLIContext {
        let clock = TestClock()
        var context = CLIContext(version: "2.31.0", build: "63", paths: AppPaths(home: home), environment: [:],
                                 fileSystem: LocalFileSystem(), resolver: FakeAddressResolver(),
                                 udpTransport: FakeServer.healthy(clock: clock), now: { clock.now })
        context.qualityRunner = QualityTestRunner(icmp: probes, a2s: probes, clock: probes.clock)
        context.qualityGateway = FixedGateway(info: GatewayInfo(address: gatewayAddress, interface: "en0"))
        context.qualityKinds = FixedKinds()
        context.qualityInterfaces = InterfaceReporter(lister: FakeInterfaceLister([]), egress: FakeEgressRoute("en0"))
        context.defaultsSuite = "QualityTestTests-unused"
        return context
    }

    private func fastClock() -> QualityClock {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value: TimeInterval = 0
            func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
            var now: TimeInterval { lock.withLock { value } }
        }
        let counter = Counter()
        return QualityClock(now: { counter.now }, sleep: { counter.advance($0) })
    }

    func testCLIParsing() {
        XCTAssertEqual(CLIParser.parse(["quality", "192.0.2.10:27016"]),
                       .success(.quality(host: "192.0.2.10", port: 27016, duration: 30, includeICMP: true, json: false)))
        XCTAssertEqual(CLIParser.parse(["quality", "192.0.2.10", "--duration", "15", "--no-icmp", "--json"]),
                       .success(.quality(host: "192.0.2.10", port: 27015, duration: 15, includeICMP: false, json: true)))
        for bad in [["quality"], ["quality", "a", "b"], ["quality", "192.0.2.10", "--duration", "20"],
                    ["quality", "192.0.2.10", "--duration", "0"], ["status", "--no-icmp"], ["quality", "192.0.2.10", "--minutes", "5"]] {
            guard case .failure = CLIParser.parse(bad) else { return XCTFail("\(bad) must be refused") }
        }
    }

    func testCLIExitCodesAndJSON() async throws {
        let temp = try TempDirectory()
        let home = temp.url.appendingPathComponent("home", isDirectory: true)
        func run(_ configure: (ScriptedQualityProbes) -> Void, _ arguments: [String]) async -> CLIResult {
            let clock = fastClock()
            let probes = ScriptedQualityProbes(clock: clock)
            configure(probes)
            return await CLIRunner.run(arguments: ["quality", "192.0.2.10", "--duration", "15"] + arguments, context: cli(probes, home: home))
        }
        let good = await run({ _ in }, ["--json"])
        XCTAssertEqual(good.exitCode, 0, good.stderr)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(good.stdout.utf8)) as? [String: Any])
        XCTAssertEqual(object["schemaVersion"] as? Int, 1)
        XCTAssertEqual(object["command"] as? String, "quality")
        XCTAssertEqual(object["verdict"] as? String, "good")
        XCTAssertEqual(object["hint"] as? String, "clean")
        XCTAssertEqual(object["interface"] as? String, "wifi")
        let layers = try XCTUnwrap(object["layers"] as? [String: Any])
        XCTAssertEqual(Set(layers.keys), ["gateway", "icmp", "a2s"])
        let a2s = try XCTUnwrap(layers["a2s"] as? [String: Any])
        XCTAssertEqual(a2s["sent"] as? Int, 30)
        XCTAssertEqual(a2s["recv"] as? Int, 30)
        XCTAssertEqual(a2s["median"] as? Double, 42)
        // Fair (jitter 15 ms), poor (10 % loss), not measurable (silent server).
        let fair = await run({ $0.a2s = { _ in .reply(120) } }, [])          // p95 above 100 ms, no loss, no jitter
        XCTAssertEqual(fair.exitCode, 10)
        let poor = await run({ $0.a2s = { $0 % 10 == 0 ? .lost : .reply(40) } }, [])
        XCTAssertEqual(poor.exitCode, 11)
        let silent = await run({ $0.a2s = { _ in .lost } }, [])
        XCTAssertEqual(silent.exitCode, 3)
        XCTAssertTrue(silent.stdout.contains("the server does not respond"), silent.stdout)
        // The text output is English and has the three layers.
        let text = await run({ _ in }, [])
        XCTAssertTrue(text.stdout.contains("Local network:") && text.stdout.contains("Path (ICMP):") && text.stdout.contains("Server (A2S):"))
        XCTAssertTrue(text.stdout.contains("Your connection is clean for this server."))
        // `--no-icmp` sends no ICMP.
        let clock = fastClock()
        let probes = ScriptedQualityProbes(clock: clock)
        let noIcmp = await CLIRunner.run(arguments: ["quality", "192.0.2.10", "--duration", "15", "--no-icmp", "--json"], context: cli(probes, home: home))
        XCTAssertEqual(noIcmp.exitCode, 0)
        XCTAssertEqual(probes.times.gateway.count + probes.times.icmp.count, 0)
        let noIcmpObject = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(noIcmp.stdout.utf8)) as? [String: Any])
        XCTAssertTrue((noIcmpObject["layers"] as? [String: Any])?["icmp"] is NSNull)
        // The results went to quality.jsonl.
        XCTAssertGreaterThanOrEqual(QualityStore(fileURL: AppPaths(home: home).qualityFile).load().count, 5)
        // An unusable host is refused with the usual codes.
        let bad = await CLIRunner.run(arguments: ["quality", "missing.example.test", "--json"], context: cli(probes, home: home))
        XCTAssertEqual(bad.exitCode, CLIExit.network)
    }
}

private extension Result where Failure == IntentFailure {
    var failureValue: String? {
        if case .failure(.serverNotFound(let value)) = self { return value }
        return nil
    }
}
