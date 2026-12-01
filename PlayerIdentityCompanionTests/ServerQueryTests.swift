import XCTest
import PlayerIdentityShared

/// §95.2 / §95.4 the shared A2S_INFO client: the packet, both reply layouts, the challenge handshake, one attempt with
/// a deadline, and the ping measured on the device.
final class ServerQueryTests: XCTestCase {
    /// Source layout (`0x49`): protocol, name, map, folder, game, app id, players, max, bots.
    static func sourceReply(name: String = "Example Server", map: String = "de_dust2", players: UInt8, max: UInt8) -> [UInt8] {
        A2SInfo.header + [0x49, 48] + Array(name.utf8) + [0] + Array(map.utf8) + [0] + Array("valve".utf8) + [0]
            + Array("Half-Life".utf8) + [0] + [0x46, 0x00, players, max, 0]
    }

    /// GoldSrc legacy layout (`0x6D`): address, name, map, folder, game, players, max, protocol, …
    static func goldSrcReply(players: UInt8, max: UInt8) -> [UInt8] {
        A2SInfo.header + [0x6D] + Array("192.0.2.30:27015".utf8) + [0] + Array("Old \u{e9}cole".utf8) + [0] + Array("crossfire".utf8) + [0]
            + Array("valve".utf8) + [0] + Array("Half-Life".utf8) + [0] + [players, max, 47, 0x64, 0x6C, 0x00, 0x00, 0x00, 0x00]
    }

    func testTheRequestIsTheStandardInfoPacket() {
        let packet = A2SInfo.request()
        XCTAssertEqual(packet, [0xFF, 0xFF, 0xFF, 0xFF] + Array("TSource Engine Query".utf8) + [0x00])
        XCTAssertEqual(A2SInfo.request(challenge: [1, 2, 3, 4]), packet + [1, 2, 3, 4])
    }

    func testBothReplyLayoutsAreParsed() {
        XCTAssertEqual(A2SInfo.parse(Self.sourceReply(players: 7, max: 32)),
                       LiveServerInfo(name: "Example Server", map: "de_dust2", players: 7, maxPlayers: 32))
        XCTAssertEqual(A2SInfo.parse(Self.goldSrcReply(players: 3, max: 18)),
                       LiveServerInfo(name: "Old \u{e9}cole", map: "crossfire", players: 3, maxPlayers: 18))
        // Latin-1 names, control characters and over-long strings
        let latin = A2SInfo.header + [0x49, 48] + [0x4E, 0xE9, 0x01, 0x00] + Array(String(repeating: "m", count: 300).utf8) + [0]
        let info = A2SInfo.parse(latin)
        XCTAssertEqual(info?.name, "N\u{e9}")
        XCTAssertEqual(info?.map?.count, A2SInfo.maxStringLength)
        XCTAssertNil(info?.players, "a truncated reply keeps what it had and fills in nothing")
        XCTAssertNil(A2SInfo.parse([0xFF, 0xFF, 0xFF, 0xFF, 0x44, 0x00]), "not an info reply")
        XCTAssertNil(A2SInfo.parse([0x01, 0x02]))
        XCTAssertEqual(A2SInfo.classify(A2SInfo.header + [0x41, 9, 8, 7, 6]), .challenge([9, 8, 7, 6]))
        XCTAssertEqual(A2SInfo.classify(A2SInfo.header + [0x41, 9]), .other)
    }

    func testTheChallengeIsAnsweredOnceInsideTheSameAttempt() async {
        let clock = MutableClock(Fixtures.t0)
        let transport = FakeDatagramTransport(clock: clock) { packet in
            packet.count == 25 ? [A2SInfo.header + [0x41, 1, 2, 3, 4]] : [Self.sourceReply(players: 1, max: 8)]
        }
        let result = await ServerQuery(transport: transport, now: { clock.now }).info(host: " 192.0.2.30 ", port: 27015)
        XCTAssertEqual(result, .success(LiveServerInfo(name: "Example Server", map: "de_dust2", players: 1, maxPlayers: 8, pingMillis: 42)))
        XCTAssertEqual(transport.opened, ["192.0.2.30:27015"])
        XCTAssertEqual(transport.packets, [A2SInfo.request(), A2SInfo.request(challenge: [1, 2, 3, 4])])
    }

    func testOneAttemptThenTimeOutWithoutARetry() async {
        let clock = MutableClock(Fixtures.t0)
        let transport = FakeDatagramTransport(clock: clock)
        let start = clock.now
        let result = await ServerQuery(transport: transport, timeout: 3, now: { clock.now }).info(host: "192.0.2.30", port: 27015)
        XCTAssertEqual(result, .failure(.timedOut))
        XCTAssertEqual(transport.packets.count, 1, "a single packet: nothing is retried")
        XCTAssertEqual(clock.now.timeIntervalSince(start), 3, accuracy: 0.001, "the deadline is the timeout")
        XCTAssertEqual(ServerQuery.defaultTimeout, 3)
    }

    func testARepeatedChallengeOrJunkEndsAsMalformed() async {
        let clock = MutableClock(Fixtures.t0)
        let transport = FakeDatagramTransport(clock: clock) { _ in [A2SInfo.header + [0x41, 1, 2, 3, 4]] }
        let result = await ServerQuery(transport: transport, now: { clock.now }).info(host: "192.0.2.30", port: 27015)
        XCTAssertEqual(result, .failure(.malformed))
        XCTAssertEqual(transport.packets.count, 2, "the challenge is answered once, never in a loop")
    }

    func testAnInvalidAddressOpensNoSocket() async {
        let clock = MutableClock(Fixtures.t0)
        let transport = FakeDatagramTransport(clock: clock)
        let query = ServerQuery(transport: transport, now: { clock.now })
        let empty = await query.info(host: "  ", port: 27015)
        let zero = await query.info(host: "192.0.2.30", port: 0)
        let high = await query.info(host: "192.0.2.30", port: 70_000)
        XCTAssertEqual([empty, zero, high], [.failure(.invalidAddress), .failure(.invalidAddress), .failure(.invalidAddress)])
        XCTAssertEqual(transport.opened, [])
    }

    /// The real Network.framework session on the loopback: a local UDP echo of an info reply, no internet.
    func testTheNetworkTransportTalksToALocalServer() async throws {
        let server = try LoopbackInfoServer(reply: Self.sourceReply(players: 2, max: 10))
        defer { server.stop() }
        let result = await ServerQuery(timeout: 2).info(host: "127.0.0.1", port: Int(server.port))
        guard case .success(let info) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(info.players, 2)
        XCTAssertEqual(info.maxPlayers, 10)
        XCTAssertNotNil(info.pingMillis)
        XCTAssertEqual(server.received.first, A2SInfo.request())
        // nobody listening: a refusal or a timeout, never an invented answer
        let silent = await ServerQuery(timeout: 0.5).info(host: "127.0.0.1", port: Int(server.port) + 1)
        XCTAssertTrue(silent == .failure(.unreachable) || silent == .failure(.timedOut), "\(silent)")
    }
}

/// A one-socket UDP server on 127.0.0.1 that answers every datagram with `reply`.
final class LoopbackInfoServer: @unchecked Sendable {
    let port: UInt16
    private let descriptor: Int32
    private let thread: Thread

    var received: [[UInt8]] { box.packets }

    init(reply: [UInt8]) throws {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0 else { close(fd); throw POSIXError(.EADDRINUSE) }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
        var timeout = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        descriptor = fd
        port = UInt16(bigEndian: address.sin_port)
        let box = ThreadBox()
        thread = Thread {
            var buffer = [UInt8](repeating: 0, count: 2048)
            while !box.stopped {
                var peer = sockaddr_in()
                var peerLength = socklen_t(MemoryLayout<sockaddr_in>.size)
                let count = withUnsafeMutablePointer(to: &peer) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buffer, buffer.count, 0, $0, &peerLength) }
                }
                guard count > 0 else { continue }
                box.record(Array(buffer.prefix(count)))
                _ = reply.withUnsafeBufferPointer { bytes in
                    withUnsafePointer(to: &peer) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, bytes.baseAddress, bytes.count, 0, $0, peerLength) }
                    }
                }
            }
        }
        self.box = box
        thread.start()
    }

    private let box: ThreadBox

    func stop() {
        box.stopped = true
        usleep(250_000)
        close(descriptor)
    }

    final class ThreadBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stop = false
        private var list: [[UInt8]] = []
        var stopped: Bool {
            get { lock.withLock { stop } }
            set { lock.withLock { stop = newValue } }
        }
        var packets: [[UInt8]] { lock.withLock { list } }
        func record(_ packet: [UInt8]) { lock.withLock { list.append(packet) } }
    }
}
