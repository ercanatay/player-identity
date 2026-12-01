import Darwin
import SystemConfiguration
import Foundation

// MARK: - §86 connection quality test (jitter and packet loss)

/// §86.2 the three measured layers.
enum QualityLayer: String, Codable, Sendable, CaseIterable {
    case gateway, icmp, a2s
}

/// One probe: a reply within the timeout (milliseconds), a reply after it ("late", counted as lost but shown apart), or
/// nothing.
enum QualityProbeResult: Sendable, Equatable {
    case reply(Double)
    case late(Double)
    case lost
}

/// §86.4 the values of one layer.
struct LayerStats: Codable, Sendable, Equatable {
    var sent: Int
    var recv: Int
    var late: Int
    var lossPct: Double
    var min: Double?
    var avg: Double?
    var median: Double?
    var p95: Double?
    var max: Double?
    /// Mean absolute difference of consecutive successful RTTs; `nil` = could not be measured (< 10 successes).
    var jitter: Double?
    var spikes: Int

    /// Probes were sent but nothing came back (an ICMP layer: "no reply — common, not a problem").
    var noReply: Bool { sent > 0 && recv == 0 }
}

enum QualityMath {
    static let minSamplesForJitter = 10
    static let spikeFactor = 2.0
    static let spikeMargin = 50.0

    static func stats(_ results: [QualityProbeResult]) -> LayerStats {
        let rtts = results.compactMap { result -> Double? in
            if case .reply(let value) = result { return value }
            return nil
        }
        let late = results.filter { if case .late = $0 { return true } else { return false } }.count
        let sent = results.count
        let recv = rtts.count
        let loss = sent == 0 ? 0 : Double(sent - recv) / Double(sent) * 100
        let sorted = rtts.sorted()
        let med = median(sorted)
        return LayerStats(sent: sent, recv: recv, late: late, lossPct: loss, min: sorted.first,
                          avg: rtts.isEmpty ? nil : rtts.reduce(0, +) / Double(rtts.count), median: med,
                          p95: percentile(sorted, 0.95), max: sorted.last, jitter: jitter(rtts),
                          spikes: med.map { spikes(rtts, median: $0) } ?? 0)
    }

    static func median(_ sorted: [Double]) -> Double? {
        guard !sorted.isEmpty else { return nil }
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    /// Nearest-rank percentile of an ascending list.
    static func percentile(_ sorted: [Double], _ fraction: Double) -> Double? {
        guard !sorted.isEmpty else { return nil }
        let rank = Int((fraction * Double(sorted.count)).rounded(.up))
        return sorted[Swift.min(Swift.max(rank, 1), sorted.count) - 1]
    }

    /// Mean of the absolute differences of consecutive successful RTTs; at least 10 successes are needed.
    static func jitter(_ rtts: [Double]) -> Double? {
        guard rtts.count >= minSamplesForJitter else { return nil }
        var total = 0.0
        for index in 1..<rtts.count { total += abs(rtts[index] - rtts[index - 1]) }
        return total / Double(rtts.count - 1)
    }

    /// RTT > median × 2 and > median + 50 ms.
    static func spikes(_ rtts: [Double], median: Double) -> Int {
        rtts.filter { $0 > median * spikeFactor && $0 > median + spikeMargin }.count
    }
}

/// §86.5 the overall rating (from the A2S layer).
enum QualityVerdict: String, Codable, Sendable, Equatable {
    case good, fair, poor, unmeasurable

    var title: String {
        switch self {
        case .good: return L10n.text(.qualityVerdictGood)
        case .fair: return L10n.text(.qualityVerdictFair)
        case .poor: return L10n.text(.qualityVerdictPoor)
        case .unmeasurable: return L10n.text(.qualityVerdictUnmeasurable)
        }
    }

    /// CLI exit codes (§86.8): 0 good, 10 fair, 11 poor, 3 not measurable.
    var exitCode: Int32 {
        switch self {
        case .good: return 0
        case .fair: return 10
        case .poor: return 11
        case .unmeasurable: return 3
        }
    }
}

/// §86.5 the one diagnosis sentence (the first rule that fits).
enum QualityHint: String, Codable, Sendable, Equatable {
    case localNetwork, path, server, clean

    func text(wifi: Bool) -> String {
        switch self {
        case .localNetwork:
            return wifi ? L10n.text(.qualityHintLocal) + " " + L10n.text(.qualityHintLocalWifiTip) : L10n.text(.qualityHintLocal)
        case .path: return L10n.text(.qualityHintPath)
        case .server: return L10n.text(.qualityHintServer)
        case .clean: return L10n.text(.qualityHintClean)
        }
    }
}

enum QualityEvaluator {
    /// Good: loss < 1 % and jitter < 10 ms and p95 < 100 ms; fair: loss < 5 % and jitter < 25 ms and p95 < 180 ms;
    /// poor: anything else; not measurable: the server never answered. An unmeasurable jitter never rates good or fair.
    static func verdict(a2s: LayerStats) -> QualityVerdict {
        if a2s.sent > 0, a2s.recv == 0 { return .unmeasurable }
        guard let jitter = a2s.jitter, let p95 = a2s.p95 else { return .poor }
        if a2s.lossPct < 1, jitter < 10, p95 < 100 { return .good }
        if a2s.lossPct < 5, jitter < 25, p95 < 180 { return .fair }
        return .poor
    }

    /// The rules in the order of §86.5; at most one sentence. `nil` layers are not measured (VPN, `--no-icmp`) and
    /// are not blamed.
    static func hint(gateway: LayerStats?, icmp: LayerStats?, a2s: LayerStats) -> QualityHint? {
        // 1. local network
        if let gateway, gateway.sent > 0, gateway.lossPct >= 2 || (gateway.jitter ?? 0) >= 15 { return .localNetwork }
        // 2. the internet path
        let icmpAnswers = icmp.map { $0.sent > 0 && $0.recv > 0 } ?? false
        if icmpAnswers, let icmp, icmp.lossPct >= 2 { return .path }
        // 3. the server process
        if icmpAnswers, a2s.lossPct >= 2 { return .server }
        // 4. ICMP blocked, A2S clean: no sentence (a blocked ICMP is normal)
        if let icmp, icmp.noReply, a2s.lossPct < 2 { return nil }
        // 5. everything clean
        if a2s.sent > 0, a2s.recv > 0, a2s.lossPct < 2, (icmp == nil || icmpAnswers) { return .clean }
        return nil
    }
}

/// How the Mac reaches the network (Wi-Fi hint, VPN gateway line).
enum QualityInterfaceKind: String, Codable, Sendable, Equatable {
    case wifi, ethernet, vpn, other

    var title: String {
        switch self {
        case .wifi: return L10n.text(.qualityIfaceWifi)
        case .ethernet: return L10n.text(.qualityIfaceEthernet)
        case .vpn: return L10n.text(.qualityIfaceVpn)
        case .other: return L10n.text(.qualityIfaceOther)
        }
    }
}

// MARK: - Probes and clock (injectable; tests use fakes)

/// Monotonic time and waiting; tests drive a virtual clock.
struct QualityClock: Sendable {
    var now: @Sendable () -> TimeInterval
    var sleep: @Sendable (TimeInterval) async -> Void

    static let system = QualityClock(now: { ProcessInfo.processInfo.systemUptime }, sleep: { seconds in
        try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    })
}

/// One ICMP echo (gateway or server IP); never throws.
protocol ICMPEchoing: Sendable {
    func echo(to address: ServerAddress, sequence: UInt16, timeout: TimeInterval, lateGrace: TimeInterval) async -> QualityProbeResult
}

/// One A2S_INFO attempt on its own temporary UDP socket; never throws.
protocol A2SProbing: Sendable {
    func probe(_ endpoint: UDPEndpoint, timeout: TimeInterval, lateGrace: TimeInterval) async -> QualityProbeResult
}

/// Default when nothing is injected (tests): nothing is sent, nothing answers.
struct UnavailableQualityProbes: ICMPEchoing, A2SProbing {
    init() {}
    func echo(to address: ServerAddress, sequence: UInt16, timeout: TimeInterval, lateGrace: TimeInterval) async -> QualityProbeResult { .lost }
    func probe(_ endpoint: UDPEndpoint, timeout: TimeInterval, lateGrace: TimeInterval) async -> QualityProbeResult { .lost }
}

/// §86.3 A2S_INFO over a fresh UDP socket (a fresh source port per attempt, so reply and attempt always match). The
/// first reply packet ends the measurement — also the `0x41` challenge answer, which is never answered.
struct UDPA2SProbe: A2SProbing {
    let transport: any UDPTransport
    let clock: QualityClock

    init(transport: any UDPTransport = BSDUDPTransport(), clock: QualityClock = .system) {
        self.transport = transport
        self.clock = clock
    }

    func probe(_ endpoint: UDPEndpoint, timeout: TimeInterval, lateGrace: TimeInterval) async -> QualityProbeResult {
        guard let session = try? transport.makeSession(to: endpoint) else { return .lost }
        defer { session.close() }
        let started = clock.now()
        do {
            try session.send(BanPackets.info())
            if try await session.receive(timeout: timeout) != nil { return .reply((clock.now() - started) * 1000) }
            if try await session.receive(timeout: lateGrace) != nil { return .late((clock.now() - started) * 1000) }
        } catch {
            return .lost
        }
        return .lost
    }
}

/// §86.3 ICMP echo without root: `SOCK_DGRAM` + `IPPROTO_ICMP` (ICMPv6 for IPv6 targets).
struct SystemICMPEcho: ICMPEchoing {
    let clock: QualityClock

    init(clock: QualityClock = .system) { self.clock = clock }

    func echo(to address: ServerAddress, sequence: UInt16, timeout: TimeInterval, lateGrace: TimeInterval) async -> QualityProbeResult {
        let clock = self.clock
        let flag = CancelFlag()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: Self.blockingEcho(address, sequence, timeout, lateGrace, clock, flag))
                }
            }
        } onCancel: { flag.cancel() }
    }

    private final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func cancel() { lock.withLock { value = true } }
        var isCancelled: Bool { lock.withLock { value } }
    }

    private static func checksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var index = 0
        while index + 1 < bytes.count {
            sum += UInt32(bytes[index]) << 8 | UInt32(bytes[index + 1])
            index += 2
        }
        if index < bytes.count { sum += UInt32(bytes[index]) << 8 }
        while sum >> 16 != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
        return ~UInt16(sum & 0xFFFF)
    }

    private static func blockingEcho(_ address: ServerAddress, _ sequence: UInt16, _ timeout: TimeInterval,
                                     _ lateGrace: TimeInterval, _ clock: QualityClock, _ flag: CancelFlag) -> QualityProbeResult {
        var isV6 = false
        var storage = sockaddr_storage()
        var length = socklen_t(0)
        switch address {
        case .ipv4(let bytes):
            guard bytes.count == 4 else { return .lost }
            var sin = sockaddr_in()
            sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            sin.sin_family = sa_family_t(AF_INET)
            withUnsafeMutableBytes(of: &sin.sin_addr) { $0.copyBytes(from: bytes) }
            withUnsafeBytes(of: &sin) { raw in withUnsafeMutableBytes(of: &storage) { $0.copyMemory(from: raw) } }
            length = socklen_t(MemoryLayout<sockaddr_in>.size)
        case .ipv6(let bytes):
            guard bytes.count == 16 else { return .lost }
            isV6 = true
            var sin6 = sockaddr_in6()
            sin6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            sin6.sin6_family = sa_family_t(AF_INET6)
            withUnsafeMutableBytes(of: &sin6.sin6_addr) { $0.copyBytes(from: bytes) }
            withUnsafeBytes(of: &sin6) { raw in withUnsafeMutableBytes(of: &storage) { $0.copyMemory(from: raw) } }
            length = socklen_t(MemoryLayout<sockaddr_in6>.size)
        case .localMachine:
            return .lost
        }
        let descriptor = socket(isV6 ? AF_INET6 : AF_INET, SOCK_DGRAM, isV6 ? IPPROTO_ICMPV6 : IPPROTO_ICMP)
        guard descriptor >= 0 else { return .lost }
        defer { close(descriptor) }
        // Echo request: type 8 (v4) / 128 (v6), code 0, checksum, id, sequence, 32 bytes of payload.
        var packet: [UInt8] = [isV6 ? 128 : 8, 0, 0, 0, 0x50, 0x49, UInt8(sequence >> 8), UInt8(sequence & 0xFF)]
        packet += (0..<32).map { UInt8($0) }
        if !isV6 {
            let sum = checksum(packet)
            packet[2] = UInt8(sum >> 8)
            packet[3] = UInt8(sum & 0xFF)
        }
        let started = clock.now()
        let sent = withUnsafePointer(to: &storage) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(descriptor, packet, packet.count, 0, $0, length) }
        }
        guard sent == packet.count else { return .lost }
        var buffer = [UInt8](repeating: 0, count: 1500)
        let deadline = started + timeout + lateGrace
        while !flag.isCancelled {
            let now = clock.now()
            if now >= deadline { break }
            var poller = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let slice = Int32(Swift.min(50, Swift.max(1, (deadline - now) * 1000)))
            guard poll(&poller, 1, slice) > 0 else { continue }
            let received = recv(descriptor, &buffer, buffer.count, 0)
            guard received > 0 else { continue }
            // IPv4 datagrams arrive with their IP header; ICMPv6 ones without.
            let offset = isV6 ? 0 : Int(buffer[0] & 0x0F) * 4
            guard received >= offset + 8, buffer[offset] == (isV6 ? 129 : 0),
                  UInt16(buffer[offset + 6]) << 8 | UInt16(buffer[offset + 7]) == sequence else { continue }
            let rtt = (clock.now() - started) * 1000
            return rtt <= timeout * 1000 ? .reply(rtt) : .late(rtt)
        }
        return .lost
    }
}

/// Default gateway and its interface (`route -n get default`; fakes in tests).
struct GatewayInfo: Sendable, Equatable {
    var address: ServerAddress
    var interface: String
}

protocol DefaultGatewayProviding: Sendable {
    func defaultGateway() async -> GatewayInfo?
}

struct UnavailableGatewayProvider: DefaultGatewayProviding {
    init() {}
    func defaultGateway() async -> GatewayInfo? { nil }
}

struct SystemGatewayProvider: DefaultGatewayProviding {
    init() {}

    func defaultGateway() async -> GatewayInfo? {
        guard let output = try? await SystemProcess.run(["/sbin/route", "-n", "get", "default"], timeout: 3,
                                                       includeStandardError: false), output.status == 0 else { return nil }
        return Self.parse(output.output)
    }

    /// `gateway: 192.0.2.1` and `interface: en0` of the `route` output.
    static func parse(_ text: String) -> GatewayInfo? {
        var gateway: ServerAddress?
        var interface: String?
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            if parts[0] == "gateway" { gateway = ServerAddress.parse(parts[1]) }
            if parts[0] == "interface" { interface = parts[1] }
        }
        guard let gateway, gateway != .localMachine, let interface else { return nil }
        return GatewayInfo(address: gateway, interface: interface)
    }
}

/// Wi-Fi / Ethernet / VPN of an interface name.
protocol InterfaceKindProviding: Sendable {
    func kind(of interface: String) -> QualityInterfaceKind
}

struct SystemInterfaceKindProvider: InterfaceKindProviding {
    init() {}

    func kind(of interface: String) -> QualityInterfaceKind {
        if InterfaceInventory.isTunnel(interface) { return .vpn }
        if interface.hasPrefix("en") {
            // The Wi-Fi interface is the one `networksetup` / System Configuration types as IEEE 802.11.
            return Self.wifiInterfaces.contains(interface) ? .wifi : .ethernet
        }
        return .other
    }

    private static let wifiInterfaces: Set<String> = {
        guard let list = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return [] }
        return Set(list.compactMap { item in
            guard SCNetworkInterfaceGetInterfaceType(item) as String? == (kSCNetworkInterfaceTypeIEEE80211 as String) else { return nil }
            return SCNetworkInterfaceGetBSDName(item) as String?
        })
    }()
}

struct UnavailableInterfaceKindProvider: InterfaceKindProviding {
    init() {}
    func kind(of interface: String) -> QualityInterfaceKind { .other }
}

// MARK: - The test

/// §86.3 what to measure.
struct QualityTestRequest: Sendable {
    enum GatewayState: Sendable, Equatable {
        case address(ServerAddress)
        /// "VPN tunnel — local network not measured".
        case vpn
        case unavailable
    }

    var host: String
    var port: Int
    var address: ServerAddress
    var gateway: GatewayState
    var interface: QualityInterfaceKind
    var durationSeconds: Int
    var includeICMP: Bool
    var serverID: UUID?
    /// Seconds between two probes of a layer: 0.5 (2 Hz) for the §86 test, 1 (1 Hz) for the §88 live comparison.
    var interval: TimeInterval = QualityTestRunner.interval

    static let durations = [15, 30, 60]
    static let defaultDuration = 30
}

/// One finished probe, for the live chart and the progress bar.
struct QualityProgress: Sendable, Equatable {
    var layer: QualityLayer
    var index: Int
    var result: QualityProbeResult
    var elapsed: TimeInterval
}

/// A finished test (the stored fields plus the per-probe series of the live chart).
struct QualityTestResult: Sendable, Equatable {
    var record: QualityRecord
    var a2sSeries: [QualityProbeResult]
    var gatewayState: QualityTestRequest.GatewayState
}

enum QualityTestOutcome: Sendable, Equatable {
    case completed(QualityTestResult)
    case cancelled
}

/// §86.3 the schedule: for each layer one probe every 500 ms (2 Hz) for the chosen time, a 1000 ms timeout, then up to
/// two more seconds to see late replies. The layers run side by side; all attempts of a layer are independent tasks.
struct QualityTestRunner: Sendable {
    static let interval: TimeInterval = 0.5
    static let timeout: TimeInterval = 1.0
    static let lateGrace: TimeInterval = 2.0

    let icmp: any ICMPEchoing
    let a2s: any A2SProbing
    let clock: QualityClock
    let now: @Sendable () -> Date

    init(icmp: any ICMPEchoing = UnavailableQualityProbes(), a2s: any A2SProbing = UnavailableQualityProbes(),
         clock: QualityClock = .system, now: @escaping @Sendable () -> Date = { Date() }) {
        self.icmp = icmp
        self.a2s = a2s
        self.clock = clock
        self.now = now
    }

    func run(_ request: QualityTestRequest, progress: @escaping @Sendable (QualityProgress) -> Void = { _ in }) async -> QualityTestOutcome {
        let count = Swift.max(1, Int((Double(request.durationSeconds) / request.interval).rounded()))
        var layers: [QualityLayer] = []
        if request.includeICMP, case .address = request.gateway { layers.append(.gateway) }
        if request.includeICMP { layers.append(.icmp) }
        layers.append(.a2s)
        let start = clock.now()
        let endpoint = (request.address == .localMachine) ? nil : UDPEndpoint(address: request.address, port: UInt16(clamping: request.port))
        var series: [QualityLayer: [QualityProbeResult]] = [:]
        await withTaskGroup(of: (QualityLayer, [QualityProbeResult]).self) { group in
            for layer in layers {
                group.addTask {
                    (layer, await self.runLayer(layer, count: count, start: start, request: request, endpoint: endpoint,
                                                progress: progress))
                }
            }
            for await (layer, results) in group { series[layer] = results }
        }
        guard !Task.isCancelled else { return .cancelled }
        let a2sResults = series[.a2s] ?? []
        let a2sStats = QualityMath.stats(a2sResults)
        let gatewayStats = series[.gateway].map(QualityMath.stats)
        let icmpStats = series[.icmp].map(QualityMath.stats)
        let verdict = QualityEvaluator.verdict(a2s: a2sStats)
        let hint = verdict == .unmeasurable ? nil : QualityEvaluator.hint(gateway: gatewayStats, icmp: icmpStats, a2s: a2sStats)
        let record = QualityRecord(ts: now(), serverID: request.serverID, host: request.host, port: request.port,
                                   durationSec: request.durationSeconds, iface: request.interface.rawValue,
                                   layers: QualityLayers(gateway: gatewayStats, icmp: icmpStats, a2s: a2sStats),
                                   verdict: verdict, hint: hint)
        return .completed(QualityTestResult(record: record, a2sSeries: a2sResults, gatewayState: request.gateway))
    }

    private func runLayer(_ layer: QualityLayer, count: Int, start: TimeInterval, request: QualityTestRequest,
                          endpoint: UDPEndpoint?, progress: @escaping @Sendable (QualityProgress) -> Void) async -> [QualityProbeResult] {
        let gatewayAddress: ServerAddress? = { if case .address(let value) = request.gateway { return value }; return nil }()
        var results = [QualityProbeResult](repeating: .lost, count: count)
        await withTaskGroup(of: (Int, QualityProbeResult).self) { group in
            for index in 0..<count {
                let due = start + Double(index) * request.interval
                let wait = due - clock.now()
                if wait > 0 { await clock.sleep(wait) }
                guard !Task.isCancelled else { break }
                group.addTask {
                    let result: QualityProbeResult
                    switch layer {
                    case .gateway:
                        if let gatewayAddress {
                            result = await icmp.echo(to: gatewayAddress, sequence: UInt16(truncatingIfNeeded: index),
                                                     timeout: Self.timeout, lateGrace: Self.lateGrace)
                        } else {
                            result = .lost
                        }
                    case .icmp:
                        result = await icmp.echo(to: request.address, sequence: UInt16(truncatingIfNeeded: index),
                                                 timeout: Self.timeout, lateGrace: Self.lateGrace)
                    case .a2s:
                        if let endpoint { result = await a2s.probe(endpoint, timeout: Self.timeout, lateGrace: Self.lateGrace) } else { result = .lost }
                    }
                    return (index, result)
                }
            }
            for await (index, result) in group {
                results[index] = result
                progress(QualityProgress(layer: layer, index: index, result: result, elapsed: clock.now() - start))
            }
        }
        return results
    }
}

// MARK: - Stored record (§86.7)

struct QualityLayers: Codable, Sendable, Equatable {
    var gateway: LayerStats?
    var icmp: LayerStats?
    var a2s: LayerStats
}

/// `quality.jsonl` line: `{ts, serverID, host, port, durationSec, iface, layers:{gateway,icmp,a2s:{…}}, verdict, hint}`.
struct QualityRecord: Codable, Sendable, Equatable {
    var ts: Date
    var serverID: UUID?
    var host: String
    var port: Int
    var durationSec: Int
    var iface: String
    var layers: QualityLayers
    var verdict: QualityVerdict
    var hint: QualityHint?

    var interfaceKind: QualityInterfaceKind { QualityInterfaceKind(rawValue: iface) ?? .other }

    /// `Good · 0% loss · 4 ms jitter` (the menu bar line and the recent list).
    var summary: String {
        let loss = Self.format(layers.a2s.lossPct)
        guard let jitter = layers.a2s.jitter else {
            return L10n.format(.qualitySummaryNoJitter, verdict.title, loss)
        }
        return L10n.format(.qualitySummary, verdict.title, loss, Self.format(jitter))
    }

    static func format(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%.1f", value)
    }
}

/// `quality.jsonl`: per server at most 50 results and nothing older than 90 days (§86.7). A write error is thrown
/// (the caller shows it).
struct QualityStore: Sendable {
    static let perServerLimit = 50
    static let maxAge: TimeInterval = 90 * 24 * 60 * 60

    let fileURL: URL

    func load() -> [QualityRecord] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = HistoryCoding.makeDecoder()
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(QualityRecord.self, from: Data($0)) }
    }

    /// The newest results of a server, newest first.
    func recent(serverID: UUID?, host: String, port: Int, limit: Int = 5) -> [QualityRecord] {
        Array(load().filter { Self.matches($0, serverID: serverID, host: host, port: port) }.sorted { $0.ts > $1.ts }.prefix(limit))
    }

    func append(_ record: QualityRecord, now: Date) throws {
        var records = load()
        records.append(record)
        records = Self.pruned(records, now: now)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = HistoryCoding.makeEncoder()
        var data = Data()
        for item in records {
            data.append(try encoder.encode(item))
            data.append(UInt8(ascii: "\n"))
        }
        try data.write(to: fileURL, options: .atomic)
    }

    static func matches(_ record: QualityRecord, serverID: UUID?, host: String, port: Int) -> Bool {
        if let serverID, record.serverID == serverID { return true }
        return record.host == host && record.port == port
    }

    /// 90 days and 50 per server (newest kept); the file order (oldest first) is kept.
    static func pruned(_ records: [QualityRecord], now: Date) -> [QualityRecord] {
        let fresh = records.filter { now.timeIntervalSince($0.ts) <= maxAge }
        var keptPerServer: [String: Int] = [:]
        var keep = Set<Int>()
        for (index, record) in fresh.enumerated().sorted(by: { $0.element.ts > $1.element.ts }) {
            let key = record.serverID?.uuidString ?? "\(record.host):\(record.port)"
            keptPerServer[key, default: 0] += 1
            if keptPerServer[key]! <= perServerLimit { keep.insert(index) }
        }
        return fresh.enumerated().filter { keep.contains($0.offset) }.map(\.element)
    }
}

// MARK: - Rules of §86.3: one test per server, a 60 s cooldown, at most four at once

enum QualityDenial: Sendable, Equatable {
    case alreadyRunning
    case cooldown(remaining: Int)
    case tooManyRunning
}

struct QualityTestGate: Sendable, Equatable {
    static let cooldown: TimeInterval = 60
    static let maxConcurrent = 4

    private var running: Set<String> = []
    private var finishedAt: [String: Date] = [:]

    init() {}

    var runningCount: Int { running.count }

    /// Reserves the server for a test, or says why not.
    mutating func begin(_ key: String, now: Date) -> QualityDenial? {
        if running.contains(key) { return .alreadyRunning }
        if let finished = finishedAt[key], now.timeIntervalSince(finished) < Self.cooldown {
            return .cooldown(remaining: Int((Self.cooldown - now.timeIntervalSince(finished)).rounded(.up)))
        }
        if running.count >= Self.maxConcurrent { return .tooManyRunning }
        running.insert(key)
        return nil
    }

    /// A finished or cancelled test: the cooldown starts.
    mutating func end(_ key: String, now: Date) {
        running.remove(key)
        finishedAt[key] = now
    }

    static func key(host: String, port: Int) -> String { ServerIdentityMemory.key(host: host, port: port) }
}
