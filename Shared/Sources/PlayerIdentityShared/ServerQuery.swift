import Foundation
import Network

// MARK: - §95.4 Live query: A2S_INFO only
//
// The single query of this package. It asks a server for its name, map and player count and measures the round trip.
// There is deliberately nothing else here: no `getchallenge`, no `connect`, no A2S_PLAYER / A2S_RULES — a ban check
// cannot be built from this file (§95.1: the phone never checks bans; its public address differs from the Mac's).

/// What one A2S_INFO reply says. A field the reply did not carry stays `nil` (never filled in, §85.2-4).
public struct LiveServerInfo: Sendable, Equatable {
    public var name: String?
    public var map: String?
    public var players: Int?
    public var maxPlayers: Int?
    /// Round trip of the request that produced the reply, measured on this device.
    public var pingMillis: Int?

    public init(name: String? = nil, map: String? = nil, players: Int? = nil, maxPlayers: Int? = nil, pingMillis: Int? = nil) {
        self.name = name
        self.map = map
        self.players = players
        self.maxPlayers = maxPlayers
        self.pingMillis = pingMillis
    }
}

public enum ServerQueryFailure: Error, Sendable, Equatable {
    /// Empty host or a port outside 1…65535.
    case invalidAddress
    /// No A2S_INFO reply before the deadline.
    case timedOut
    /// Replies came, but none was an A2S_INFO reply.
    case malformed
    /// The socket could not be opened or the network refused the packet.
    case unreachable
    case cancelled
}

/// A2S_INFO packets and replies (Source `0x49` and GoldSrc legacy `0x6D` layouts).
public enum A2SInfo {
    public static let header: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF]
    /// `T`
    public static let requestType: UInt8 = 0x54
    public static let challengeType: UInt8 = 0x41
    public static let sourceReplyType: UInt8 = 0x49
    public static let goldSrcReplyType: UInt8 = 0x6D
    /// Longest string kept from a reply (characters).
    public static let maxStringLength = 128
    /// Longest reply read.
    public static let maxReplyBytes = 1400

    /// `FF FF FF FF 54 "Source Engine Query" 00` [+ the 4-byte challenge of an `A` reply].
    public static func request(challenge: [UInt8] = []) -> [UInt8] {
        header + [requestType] + Array("Source Engine Query".utf8) + [0x00] + challenge
    }

    public enum Reply: Sendable, Equatable {
        case info(LiveServerInfo)
        /// `A` reply: the server wants the request again with this challenge.
        case challenge([UInt8])
        case other
    }

    public static func classify(_ reply: [UInt8]) -> Reply {
        guard reply.count >= 5, Array(reply.prefix(4)) == header else { return .other }
        switch reply[4] {
        case challengeType where reply.count >= 9: return .challenge(Array(reply[5..<9]))
        case sourceReplyType, goldSrcReplyType: return parse(reply).map(Reply.info) ?? .other
        default: return .other
        }
    }

    /// Name, map and players of an A2S_INFO reply; `nil` when it is not one. A truncated reply keeps what it had.
    public static func parse(_ reply: [UInt8]) -> LiveServerInfo? {
        let bytes = reply.count > maxReplyBytes ? Array(reply.prefix(maxReplyBytes)) : reply
        guard bytes.count >= 5, Array(bytes.prefix(4)) == header else { return nil }
        var reader = Reader(bytes: bytes[5...])
        var info = LiveServerInfo()
        switch bytes[4] {
        case sourceReplyType:
            // protocol, name, map, folder, game, app id (2), players, max
            guard reader.byte() != nil else { return info }
            info.name = reader.string().nonEmpty
            info.map = reader.string().nonEmpty
            guard reader.string() != nil, reader.string() != nil, reader.skip(2) else { return info }
            info.players = reader.byte().map(Int.init)
            info.maxPlayers = reader.byte().map(Int.init)
        case goldSrcReplyType:
            // address, name, map, folder, game, players, max
            guard reader.string() != nil else { return info }
            info.name = reader.string().nonEmpty
            info.map = reader.string().nonEmpty
            guard reader.string() != nil, reader.string() != nil else { return info }
            info.players = reader.byte().map(Int.init)
            info.maxPlayers = reader.byte().map(Int.init)
        default:
            return nil
        }
        return info
    }

    private struct Reader {
        var bytes: ArraySlice<UInt8>
        var failed = false

        mutating func byte() -> UInt8? {
            guard !failed, let first = bytes.first else { failed = true; return nil }
            bytes = bytes.dropFirst()
            return first
        }

        mutating func skip(_ count: Int) -> Bool {
            guard !failed, bytes.count >= count else { failed = true; return false }
            bytes = bytes.dropFirst(count)
            return true
        }

        /// NUL-terminated; UTF-8 or Latin-1; control characters dropped; at most `maxStringLength` characters.
        mutating func string() -> String? {
            guard !failed, let end = bytes.firstIndex(of: 0) else { failed = true; return nil }
            let raw = Array(bytes[bytes.startIndex..<end])
            bytes = bytes[(end + 1)...]
            let text = String(bytes: raw, encoding: .utf8) ?? String(bytes: raw, encoding: .isoLatin1) ?? ""
            let printable = String(String.UnicodeScalarView(text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
            return String(printable.trimmingCharacters(in: .whitespaces).prefix(maxStringLength))
        }
    }
}

private extension Optional where Wrapped == String {
    var nonEmpty: String? {
        guard let value = self, !value.isEmpty else { return nil }
        return value
    }
}

// MARK: - Transport

/// One UDP "connection" to a server.
public protocol DatagramSession: Sendable {
    /// Hands the packet to the network (fire and forget; a refusal shows up in `receive`).
    func send(_ packet: [UInt8]) throws
    /// The next datagram, or `nil` after `timeout` seconds. Throws when the network reports an error.
    func receive(timeout: TimeInterval) async throws -> [UInt8]?
    func close()
}

public protocol DatagramTransport: Sendable {
    func open(host: String, port: UInt16) throws -> any DatagramSession
}

/// UDP over Network.framework (`NWConnection`), on macOS and iOS.
public struct NetworkDatagramTransport: DatagramTransport {
    public init() {}

    public func open(host: String, port: UInt16) throws -> any DatagramSession {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw ServerQueryFailure.invalidAddress }
        return NetworkDatagramSession(connection: NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .udp))
    }
}

/// Buffers incoming datagrams so a reply that arrives between two `receive` calls is never lost.
final class NetworkDatagramSession: DatagramSession, @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "tr.ercanatay.playeridentity.shared.udp")
    private let lock = NSLock()
    private var inbox: [[UInt8]] = []
    private var failure: (any Error)?
    private var closed = false
    private var waiter: (id: UInt64, continuation: CheckedContinuation<[UInt8]?, any Error>)?
    private var nextWaiterID: UInt64 = 0

    init(connection: NWConnection) {
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state { self?.fail(error) }
        }
        connection.start(queue: queue)
        receiveNext()
    }

    func send(_ packet: [UInt8]) throws {
        let closed = lock.withLock { self.closed }
        guard !closed else { throw ServerQueryFailure.unreachable }
        connection.send(content: Data(packet), completion: .contentProcessed { [weak self] error in
            if let error { self?.fail(error) }
        })
    }

    func receive(timeout: TimeInterval) async throws -> [UInt8]? {
        let id: UInt64 = lock.withLock {
            nextWaiterID += 1
            return nextWaiterID
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[UInt8]?, any Error>) in
                lock.lock()
                if !inbox.isEmpty {
                    let first = inbox.removeFirst()
                    lock.unlock()
                    continuation.resume(returning: first)
                    return
                }
                if let failure {
                    lock.unlock()
                    continuation.resume(throwing: failure)
                    return
                }
                if closed || Task.isCancelled {
                    lock.unlock()
                    if Task.isCancelled { continuation.resume(throwing: CancellationError()) } else { continuation.resume(returning: nil) }
                    return
                }
                guard waiter == nil else {                  // one receiver at a time; a second one is refused, never lost
                    lock.unlock()
                    continuation.resume(throwing: ServerQueryFailure.unreachable)
                    return
                }
                waiter = (id, continuation)
                lock.unlock()
                queue.asyncAfter(deadline: .now() + max(0, timeout)) { [weak self] in
                    self?.takeWaiter(id)?.resume(returning: nil)
                }
            }
        } onCancel: {
            takeWaiter(id)?.resume(throwing: CancellationError())
        }
    }

    func close() {
        let pending: CheckedContinuation<[UInt8]?, any Error>? = lock.withLock {
            closed = true
            defer { waiter = nil }
            return waiter?.continuation
        }
        connection.cancel()
        pending?.resume(returning: nil)
    }

    private func takeWaiter(_ id: UInt64) -> CheckedContinuation<[UInt8]?, any Error>? {
        lock.withLock {
            guard let current = waiter, current.id == id else { return nil }
            waiter = nil
            return current.continuation
        }
    }

    private func deliver(_ datagram: [UInt8]) {
        let pending: CheckedContinuation<[UInt8]?, any Error>? = lock.withLock {
            guard !closed else { return nil }
            if let current = waiter {
                waiter = nil
                return current.continuation
            }
            inbox.append(datagram)
            return nil
        }
        pending?.resume(returning: datagram)
    }

    private func fail(_ error: any Error) {
        let pending: CheckedContinuation<[UInt8]?, any Error>? = lock.withLock {
            guard !closed, failure == nil else { return nil }
            failure = error
            defer { waiter = nil }
            return waiter?.continuation
        }
        pending?.resume(throwing: error)
    }

    private func receiveNext() {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, !data.isEmpty { self.deliver([UInt8](data)) }
            if let error {
                self.fail(error)
                return
            }
            let closed = self.lock.withLock { self.closed }
            if !closed { self.receiveNext() }
        }
    }
}

// MARK: - Query

/// One A2S_INFO attempt with a deadline (default 3 s); nothing is retried. When the server answers with an `A` challenge
/// (Source servers since 2020), the request is sent once more with that challenge inside the same deadline — that is
/// the protocol's handshake, not a second attempt.
public struct ServerQuery: Sendable {
    public static let defaultTimeout: TimeInterval = 3

    public let transport: any DatagramTransport
    public let timeout: TimeInterval
    public let now: @Sendable () -> Date

    public init(transport: any DatagramTransport = NetworkDatagramTransport(), timeout: TimeInterval = ServerQuery.defaultTimeout,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.transport = transport
        self.timeout = timeout
        self.now = now
    }

    public func info(host: String, port: Int) async -> Result<LiveServerInfo, ServerQueryFailure> {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, (1...65_535).contains(port) else { return .failure(.invalidAddress) }
        let session: any DatagramSession
        do {
            session = try transport.open(host: trimmed, port: UInt16(port))
        } catch {
            return .failure(.unreachable)
        }
        defer { session.close() }
        let deadline = now().addingTimeInterval(timeout)
        var challengeSent = false
        var sawOther = false
        do {
            try session.send(A2SInfo.request())
            var sentAt = now()
            while true {
                let remaining = deadline.timeIntervalSince(now())
                guard remaining > 0, let reply = try await session.receive(timeout: remaining) else {
                    return .failure(sawOther ? .malformed : .timedOut)
                }
                switch A2SInfo.classify(reply) {
                case .info(var info):
                    info.pingMillis = max(0, Int((now().timeIntervalSince(sentAt) * 1000).rounded()))
                    return .success(info)
                case .challenge(let challenge) where !challengeSent:
                    challengeSent = true
                    try session.send(A2SInfo.request(challenge: challenge))
                    sentAt = now()
                case .challenge, .other:
                    sawOther = true
                }
            }
        } catch is CancellationError {
            return .failure(.cancelled)
        } catch {
            return .failure(.unreachable)
        }
    }
}
