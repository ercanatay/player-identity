import Darwin
import Foundation

// MARK: - Model (§13.3, §13.4)

/// Ban check result. The stored `status` is the last step the check triple reached:
/// (a) no reply → `unreachable`; (b) → `ipBanned` / `unknown`; if (b) is `ipOk` and (c) ran, the result of (c).
/// (c) runs only if the row has a CID; otherwise the result stays `ipOk`.
enum BanStatus: String, Codable, Sendable, CaseIterable {
    case ipOk
    case ipBanned
    case cidOk
    case cidBanned
    case cidNotApplicable
    case cidUnknown
    case unreachable
    case unknown
    /// §75.13 GoldSrc 48 server: the app's null-ticket checks cannot verify a ban (never "no block").
    case goldSrcUnverified
    /// §75.13 GoldSrc 48 server: the engine log of the last GoldSrc connection says the server banned it.
    case goldSrcBanned

    /// §13.3 display text.
    var label: String {
        switch self {
        case .ipBanned: return L10n.text(.banStatusIPBanned)
        case .cidBanned: return L10n.text(.banStatusCIDBanned)
        case .cidOk, .cidNotApplicable: return L10n.text(.banStatusNoBlock)
        case .unreachable: return L10n.text(.banStatusUnreachable)
        case .unknown, .cidUnknown, .ipOk: return L10n.text(.banStatusUnknown)
        case .goldSrcUnverified: return L10n.text(.banStatusGoldSrcUnverified)
        case .goldSrcBanned: return L10n.text(.banStatusGoldSrcBanned)
        }
    }

    /// Effect on the overall status (§13.3): ban → red, unreachable/unknown → orange, no block → green.
    var level: StatusLevel {
        switch self {
        case .ipBanned, .cidBanned, .goldSrcBanned: return .red
        case .cidOk, .cidNotApplicable: return .green
        case .unreachable, .unknown, .cidUnknown, .ipOk, .goldSrcUnverified: return .orange
        }
    }

    /// 🔴 / 🟢 / ⚪
    var symbolName: String {
        switch level {
        case .red: return StatusLevel.red.symbolName
        case .green: return StatusLevel.green.symbolName
        case .orange: return "circle"
        }
    }

    /// Reason / row message code (§13.5).
    var messageCode: MessageCode? {
        switch self {
        case .ipBanned: return .ipBanned
        case .cidBanned: return .cidBanned
        case .unreachable: return .unreachable
        case .unknown, .cidUnknown, .ipOk: return .banUnknown
        case .cidNotApplicable: return .cidNotApplicable
        case .goldSrcUnverified: return .goldSrcBanUnverified
        case .goldSrcBanned: return .goldSrcBanned
        case .cidOk: return nil
        }
    }
}

/// `ServerEntry.banCheck` (§13.4).
struct BanCheck: Codable, Sendable, Equatable {
    var status: BanStatus
    var checkedAt: Date
    var detail: String
    /// §21: parsed A2S_INFO reply of step (a); optional, absent in older records.
    var info: ServerInfo? = nil
}

// MARK: - UDP transport (DI)

struct UDPEndpoint: Sendable, Equatable {
    let address: ServerAddress
    let port: UInt16

    /// Key of the 10 s throttle.
    var key: String { "\(CIDCalculator.hexLower(address.bytes)):\(port)" }
}

protocol UDPSession: Sendable {
    func send(_ packet: [UInt8]) throws
    /// Waits at most `timeout` seconds; returns `nil` when it expires. Throws `CancellationError` on cancellation.
    func receive(timeout: TimeInterval) async throws -> [UInt8]?
    func close()
}

protocol UDPTransport: Sendable {
    func makeSession(to endpoint: UDPEndpoint) throws -> any UDPSession
}

// MARK: - Packets (§13.2)

enum BanPackets {
    static let header: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF]
    static let protocolVersion = 49

    /// `FF FF FF FF` + `TSource Engine Query` + `00` [+ 4-byte challenge]
    static func info(challenge: [UInt8] = []) -> [UInt8] {
        header + Array("TSource Engine Query".utf8) + [0x00] + challenge
    }

    /// `FF FF FF FF` + `getchallenge` + `\n`
    static func getChallenge() -> [UInt8] {
        header + Array("getchallenge\n".utf8)
    }

    /// §75.3 (v5.4.5) placeholder CID of the protocol capability probe: never a real CID, never derived from the identity.
    static let capabilityCID = String(repeating: "0", count: 32)

    /// §75.3 the CID-less capability probe: connect 49 with the all-zero placeholder CID. Its only purpose is the
    /// server's protocol answer ("older protocol ( 48 )" → GoldSrc 48), before any real CID is sent.
    static func capabilityProbe(challenge: UInt32, qport: UInt16, name: String) -> [UInt8] {
        connect(challenge: challenge, cid: capabilityCID, qport: qport, name: name)
    }

    /// `FF FF FF FF` + `connect 49 <challenge> "<protinfo>" "<userinfo>"` + `\n`
    static func connect(challenge: UInt32, cid: String, qport: UInt16, name: String) -> [UInt8] {
        let protinfo = "prot=cidtest; uuid=\(cid); qport=\(qport); ext=0; d=1"
        let userinfo = "name=\(name)"
        let text = "connect \(protocolVersion) \(Int32(bitPattern: challenge)) \"\(protinfo)\" \"\(userinfo)\"\n"
        return header + Array(text.utf8)
    }
}

enum BanReplies {
    enum Info: Equatable {
        case info
        case challenge([UInt8])
        case other
    }

    enum GetChallenge: Equatable {
        case banned(String)
        case challenge(UInt32)
        case unrecognized(String)
    }

    enum Connect: Equatable {
        case ok
        case banned(String)
        case notApplicable(String)
        case unrecognized(String)
    }

    static func isOutOfBand(_ reply: [UInt8]) -> Bool {
        reply.count >= 5 && Array(reply.prefix(4)) == BanPackets.header
    }

    static func type(_ reply: [UInt8]) -> UInt8? {
        isOutOfBand(reply) ? reply[4] : nil
    }

    /// Text after the 4-byte header + 1-byte type.
    static func body(_ reply: [UInt8]) -> String {
        guard reply.count > 5 else { return "" }
        return String(decoding: reply[5...], as: UTF8.self)
    }

    /// Text after the 4-byte header (type byte included; for text replies such as `client_connect`, `errormsg`).
    static func text(_ reply: [UInt8]) -> String {
        guard reply.count > 4 else { return "" }
        return String(decoding: reply[4...], as: UTF8.self)
    }

    /// Late A2S_INFO reply; ignored during steps (b)/(c).
    static func isInfoReply(_ reply: [UInt8]) -> Bool {
        type(reply) == 0x6D || type(reply) == 0x49
    }

    static func classifyInfo(_ reply: [UInt8]) -> Info {
        switch type(reply) {
        case 0x6D, 0x49: return .info
        case 0x41 where reply.count >= 9: return .challenge(Array(reply[5..<9]))
        default: return .other
        }
    }

    static func classifyGetChallenge(_ reply: [UInt8]) -> GetChallenge {
        guard isOutOfBand(reply) else { return .unrecognized("") }
        let body = body(reply)
        if body.lowercased().contains("banned") { return .banned(body) }
        if reply[4] == 0x41, reply.count >= 9 {
            let value = reply[5..<9].enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }
            return .challenge(value)
        }
        return .unrecognized(body)
    }

    /// §75.3 (v5.4.6) what the CID-less capability probe allows — one rule for the automatic check and the diagnosis.
    enum Capability: Equatable {
        /// "older/unsupported protocol": GoldSrc 48; the real CID is never sent.
        case goldSrc(String)
        /// A ban text to the placeholder CID: a general/IP refusal (no CID was involved); no second packet.
        case banned(String)
        /// An explicit accept (`B` / `client_connect`): only now may the real CID be sent.
        case proceed
        /// Anything else (or no reply): undecided; no second packet, never "not banned".
        case unverified(String)
    }

    static func capability(_ reply: [UInt8]?) -> Capability {
        guard let reply else { return .unverified("noReply") }
        switch classifyConnect(reply) {
        case .ok: return .proceed
        case .notApplicable(let text): return .goldSrc(text)
        case .banned(let text): return .banned(text)
        case .unrecognized(let text): return .unverified(text)
        }
    }

    static func classifyConnect(_ reply: [UInt8]) -> Connect {
        guard isOutOfBand(reply) else { return .unrecognized("") }
        let text = text(reply)
        let lower = text.lowercased()
        if reply[4] == 0x42 || lower.hasPrefix("client_connect") { return .ok }
        let isReject = lower.hasPrefix("errormsg") || lower.hasPrefix("disconnect") || reply[4] == 0x39
        if isReject, lower.contains("ban") { return .banned(text) }
        if lower.contains("unsupported protocol") || lower.contains("protocol") { return .notApplicable(text) }
        return .unrecognized(text)
    }

    /// Printable, truncated server text for `detail`.
    static func printable(_ text: String, limit: Int = 120) -> String {
        let cleaned = String(text.unicodeScalars.map { scalar -> Character in
            scalar.properties.generalCategory == .control || scalar == "\u{FFFD}" ? " " : Character(scalar)
        })
        let collapsed = cleaned.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.count > limit ? String(collapsed.prefix(limit)) + "…" : collapsed
    }
}

// MARK: - Check (§13.1, §13.2)

struct BanCheckRequest: Sendable, Equatable {
    let serverID: UUID
    let host: String
    let port: Int
    let endpoint: UDPEndpoint
    /// An explicit CID (`playeridentityctl ban --cid`); used only when this check's A2S reply is `source49`.
    let cid: String?
    /// Display name from the profile.
    let name: String
    /// §75.3 raw identity the CID is derived from — only after this check's A2S reply proved `source49` (never for an
    /// unknown or GoldSrc 48 server).
    var rawID: UInt64? = nil
    /// §75.4 the server's last decided protocol (saved row / this session), used when this A2S reply decides nothing.
    var knownProtocol: ServerProtocol = .unknown

    /// The CID step (c) would send for a `source49` server.
    var sourceCID: String? { cid ?? rawID.map { CIDCalculator.cid(rawID: $0, address: endpoint.address) } }
}

/// One check triple per server; no retries. 4 s per step, 12 s in total.
struct BanChecker: Sendable {
    static let stepTimeout: TimeInterval = 4
    static let totalTimeout: TimeInterval = 12

    let transport: any UDPTransport
    let now: @Sendable () -> Date
    let qport: @Sendable () -> UInt16
    /// Per-step timeout (4 s in the app; `playeridentityctl ban --timeout` changes it). Total = 3 steps.
    let step: TimeInterval
    var total: TimeInterval { step * 3 }

    init(transport: any UDPTransport,
         now: @escaping @Sendable () -> Date,
         qport: @escaping @Sendable () -> UInt16 = { UInt16.random(in: 1...UInt16.max) },
         stepTimeout: TimeInterval = BanChecker.stepTimeout) {
        self.transport = transport
        self.now = now
        self.qport = qport
        self.step = stepTimeout
    }

    func check(_ request: BanCheckRequest) async throws -> BanCheck {
        let start = now()
        let overallDeadline = start.addingTimeInterval(total)
        var info: ServerInfo?
        func result(_ status: BanStatus, _ trail: [BanStatus], _ serverText: String = "") -> BanCheck {
            var detail = trail.map(\.rawValue).joined(separator: " → ")
            let text = BanReplies.printable(serverText)
            if !text.isEmpty { detail += ": " + text }
            return BanCheck(status: status, checkedAt: now(), detail: detail, info: info)
        }

        guard let session = try? transport.makeSession(to: request.endpoint) else {
            return result(.unreachable, [.unreachable])
        }
        defer { session.close() }

        // (a) A2S_INFO; its reply also yields the server info (§21), no extra query.
        let infoDeadline = min(start.addingTimeInterval(step), overallDeadline)
        var infoSentAt = now()
        guard var infoReply = try await exchangeInfo(session, BanPackets.info(), until: infoDeadline) else {
            return result(.unreachable, [.unreachable])
        }
        var infoReceivedAt = infoReply.receivedAt
        if case .challenge(let challenge) = BanReplies.classifyInfo(infoReply.bytes) {
            // The same packet is re-sent once with the challenge (a protocol step, not a retry).
            infoSentAt = now()
            if let reply = try await exchangeInfo(session, BanPackets.info(challenge: challenge), until: infoDeadline) {
                infoReply = reply
                infoReceivedAt = reply.receivedAt
            }
        }
        if var parsed = ServerInfoParser.parse(infoReply.bytes) {
            parsed.pingMillis = max(0, Int((infoReceivedAt.timeIntervalSince(infoSentAt) * 1000).rounded()))
            info = parsed
        }

        // (b) getchallenge
        let challengeDeadline = min(now().addingTimeInterval(step), overallDeadline)
        guard let challengeReply = try await exchange(session, BanPackets.getChallenge(),
                                                      until: challengeDeadline, ignoreInfo: true) else {
            return result(.unknown, [.unknown])
        }
        let challenge: UInt32
        switch BanReplies.classifyGetChallenge(challengeReply) {
        case .banned(let text): return result(.ipBanned, [.ipBanned], text)
        case .unrecognized(let text): return result(.unknown, [.unknown], text)
        case .challenge(let value): challenge = value
        }

        // §75.3/§75.5: a GoldSrc 48 server never gets a CID or the modern connect 49 packet; the legacy probe runs
        // only on a user request (diagnosis), never in this automatic check.
        // §75.13: such a check can never prove "no ban" (the ban comes after the connection), so the result is
        // `goldSrcUnverified`, never a green "no block"; the engine log may turn it into `goldSrcBanned`.
        var serverProtocol = info?.serverProtocol ?? .unknown
        if serverProtocol == .unknown { serverProtocol = request.knownProtocol }
        if serverProtocol == .goldsrc48 {
            return result(.goldSrcUnverified, [.ipOk, .goldSrcUnverified], ServerProtocol.goldsrc48.rawValue)
        }
        // §75.4: connect 49 (and the CID in it) only for a proven Source 49 server; `unknown` never gets it.
        guard serverProtocol == .source49 else { return result(.ipOk, [.ipOk]) }

        // (c) connect handshake (only if a challenge was received and a CID exists)
        guard let cid = request.sourceCID else { return result(.ipOk, [.ipOk]) }
        let connectDeadline = min(now().addingTimeInterval(step), overallDeadline)
        // §75.3: first the CID-less capability probe — a GoldSrc 48 server answers "older protocol ( 48 )" and never
        // receives the real CID; only a server that does not say so gets the real CID in a second packet.
        let capability = BanPackets.capabilityProbe(challenge: challenge, qport: qport(), name: request.name)
        let capabilityReply = try await exchange(session, capability, until: connectDeadline, ignoreInfo: true)
        switch BanReplies.capability(capabilityReply) {
        case .goldSrc(let text):
            var decided = info ?? ServerInfo()
            decided.serverProtocol = .goldsrc48
            info = decided
            return result(.goldSrcUnverified, [.ipOk, .goldSrcUnverified], text)
        case .banned(let text):
            // Refused before any CID: a general/IP ban, not a CID ban.
            return result(.ipBanned, [.ipBanned], text)
        case .unverified(let text):
            return result(.cidUnknown, [.ipOk, .cidUnknown], text == "noReply" ? "" : text)
        case .proceed:
            break
        }
        // The real CID only after an explicit accept and only while the overall budget lasts.
        guard now() < overallDeadline else { return result(.cidUnknown, [.ipOk, .cidUnknown]) }
        let cidDeadline = min(now().addingTimeInterval(step), overallDeadline)
        let packet = BanPackets.connect(challenge: challenge, cid: cid, qport: qport(), name: request.name)
        guard let connectReply = try await exchange(session, packet, until: cidDeadline, ignoreInfo: true) else {
            return result(.cidUnknown, [.ipOk, .cidUnknown])
        }
        switch BanReplies.classifyConnect(connectReply) {
        case .ok: return result(.cidOk, [.ipOk, .cidOk])   // stop immediately: no further packets
        case .banned(let text): return result(.cidBanned, [.ipOk, .cidBanned], text)
        // §75.13: "older protocol 48" means a GoldSrc 48 server: its effective protocol becomes `goldsrc48` (CID not
        // applicable, Join Game uses `gs`) and the result is unverified, never a green "no block".
        case .notApplicable(let text):
            var decided = info ?? ServerInfo()
            decided.serverProtocol = .goldsrc48
            info = decided
            return result(.goldSrcUnverified, [.ipOk, .goldSrcUnverified], text)
        case .unrecognized(let text): return result(.cidUnknown, [.ipOk, .cidUnknown], text)
        }
    }

    /// §75.2 how long a Source-layout reply of a GoldSrc 48 server waits for the same server's legacy `0x6D` reply.
    static let legacyReplyWindow: TimeInterval = 0.3

    /// A2S_INFO exchange that prefers the legacy reply: when the first reply is a Source-layout (`0x49`) reply of a
    /// GoldSrc 48 server, a `0x6D` reply arriving within a short window (≤ 0.3 s, never past `deadline`) replaces it.
    func exchangeInfo(_ session: any UDPSession, _ packet: [UInt8],
                      until deadline: Date) async throws -> (bytes: [UInt8], receivedAt: Date)? {
        guard let first = try await exchange(session, packet, until: deadline, ignoreInfo: false) else { return nil }
        let receivedAt = now()
        guard BanReplies.type(first) == ServerInfoParser.sourceType,
              ServerInfoParser.parse(first)?.serverProtocol == .goldsrc48 else { return (first, receivedAt) }
        let windowEnd = min(receivedAt.addingTimeInterval(Self.legacyReplyWindow), deadline)
        while true {
            let remaining = windowEnd.timeIntervalSince(now())
            guard remaining > 0 else { break }
            let next: [UInt8]?
            do {
                next = try await session.receive(timeout: remaining)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                break
            }
            guard let next else { break }
            if BanReplies.type(next) == ServerInfoParser.goldSrcType { return (next, receivedAt) }
        }
        return (first, receivedAt)
    }

    /// Sends the packet once and waits for the first matching reply until the deadline. Send error = no reply.
    /// Also used step by step by the §64 connection diagnosis.
    func exchange(_ session: any UDPSession, _ packet: [UInt8], until deadline: Date,
                          ignoreInfo: Bool) async throws -> [UInt8]? {
        try Task.checkCancellation()
        do { try session.send(packet) } catch { return nil }
        while true {
            let remaining = deadline.timeIntervalSince(now())
            guard remaining > 0 else { return nil }
            let received: [UInt8]?
            do {
                received = try await session.receive(timeout: remaining)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return nil
            }
            guard let reply = received else { return nil }
            if ignoreInfo, BanReplies.isInfoReply(reply) { continue }
            return reply
        }
    }
}

/// At least 10 s between two checks of the same server (§13.1).
actor BanCheckScheduler {
    static let minimumInterval: TimeInterval = 10

    private var lastStart: [String: Date] = [:]

    /// If allowed, records the check time and returns `true`.
    func reserve(_ key: String, now: Date) -> Bool {
        if let last = lastStart[key], now.timeIntervalSince(last) < Self.minimumInterval { return false }
        lastStart[key] = now
        return true
    }
}

enum BanCheckRunner {
    /// Runs checks in parallel (at most `pacing.limit` at once, §82.5, each after the pacing pause); requests hitting
    /// the 10 s throttle are omitted from the result. Cancellable.
    static func run(_ requests: [BanCheckRequest], checker: BanChecker,
                    scheduler: BanCheckScheduler, pacing: BanCheckPacing = .immediate) async -> [UUID: BanCheck] {
        await withTaskGroup(of: (UUID, BanCheck?).self) { group in
            var next = requests.makeIterator()
            var running = 0
            func addNext() -> Bool {
                guard let request = next.next() else { return false }
                group.addTask {
                    await pacing.jitter()
                    guard !Task.isCancelled, await scheduler.reserve(request.endpoint.key, now: checker.now()) else {
                        return (request.serverID, nil)
                    }
                    return (request.serverID, try? await checker.check(request))
                }
                return true
            }
            while running < max(1, pacing.limit), addNext() { running += 1 }
            var results: [UUID: BanCheck] = [:]
            for await (id, check) in group {
                if let check { results[id] = check }
                _ = addNext()
            }
            return results
        }
    }

    /// Builds requests from rows; invalid, unresolved or failed host, local machine or invalid port → no check.
    /// Hostnames use their resolved address from `resolutions` (§20).
    static func requests(servers: [ServerEntry], rawID: UInt64?, name: String,
                         resolutions: [String: HostResolution] = [:],
                         knownProtocols: [UUID: ServerProtocol] = [:]) -> [BanCheckRequest] {
        servers.compactMap { entry in
            guard let address = HostAddressing.address(for: entry.host, in: resolutions), address != .localMachine,
                  HostValidator.isValidPort(entry.port) else { return nil }
            return BanCheckRequest(serverID: entry.id,
                                   host: entry.host,
                                   port: entry.port,
                                   endpoint: UDPEndpoint(address: address, port: UInt16(entry.port)),
                                   // §75.3: no CID is computed here; the check derives it only when its own A2S
                                   // reply (or the known protocol) proves Source 49 — never for GoldSrc 48/unknown.
                                   cid: nil, name: name, rawID: rawID,
                                   knownProtocol: knownProtocols[entry.id] ?? StatusEvaluator.protocolOf(entry))
        }
    }
}

// MARK: - Real UDP (BSD socket, non-blocking)

enum UDPSocketError: Error, Equatable {
    case unsupportedAddress
    case system(Int32)
}

struct BSDUDPTransport: UDPTransport {
    init() {}

    func makeSession(to endpoint: UDPEndpoint) throws -> any UDPSession {
        try BSDUDPSession(endpoint: endpoint)
    }
}

final class BSDUDPSession: UDPSession, @unchecked Sendable {
    private let fd: Int32
    private let lock = NSLock()
    private var closed = false

    init(endpoint: UDPEndpoint) throws {
        let family: Int32
        switch endpoint.address {
        case .ipv4: family = AF_INET
        case .ipv6: family = AF_INET6
        case .localMachine: throw UDPSocketError.unsupportedAddress
        }
        let socketFD = socket(family, SOCK_DGRAM, IPPROTO_UDP)
        guard socketFD >= 0 else { throw UDPSocketError.system(errno) }

        let flags = fcntl(socketFD, F_GETFL, 0)
        _ = fcntl(socketFD, F_SETFL, flags | O_NONBLOCK)

        let status: Int32
        switch endpoint.address {
        case .ipv4(let bytes):
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = endpoint.port.bigEndian
            withUnsafeMutableBytes(of: &addr.sin_addr) { $0.copyBytes(from: bytes) }
            status = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        case .ipv6(let bytes):
            var addr = sockaddr_in6()
            addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            addr.sin6_family = sa_family_t(AF_INET6)
            addr.sin6_port = endpoint.port.bigEndian
            withUnsafeMutableBytes(of: &addr.sin6_addr) { $0.copyBytes(from: bytes) }
            status = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
        case .localMachine:
            status = -1
        }
        guard status == 0 else {
            let error = errno
            Darwin.close(socketFD)
            throw UDPSocketError.system(error)
        }
        fd = socketFD
    }

    deinit { close() }

    func send(_ packet: [UInt8]) throws {
        let sent = packet.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
        guard sent == packet.count else { throw UDPSocketError.system(errno) }
    }

    func receive(timeout: TimeInterval) async throws -> [UInt8]? {
        let deadline = Date().addingTimeInterval(timeout)
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            try Task.checkCancellation()
            let count = buffer.withUnsafeMutableBytes { Darwin.recv(fd, $0.baseAddress, $0.count, 0) }
            if count >= 0 { return Array(buffer[0..<count]) }
            let error = errno
            // EAGAIN: no data yet; ECONNREFUSED: ICMP port closed → treated as no reply.
            guard error == EAGAIN || error == EWOULDBLOCK || error == ECONNREFUSED || error == EINTR else {
                throw UDPSocketError.system(error)
            }
            if Date() >= deadline { return nil }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        Darwin.close(fd)
    }
}
