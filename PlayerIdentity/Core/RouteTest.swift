import Foundation

// MARK: - §87 route test (traceroute)

/// One probe of a `traceroute` line: who answered and how fast; `*` = no answer.
struct TracerouteProbe: Sendable, Equatable {
    var address: String?
    var rtt: Double?
}

/// One line of `traceroute` output: a TTL and its three probes.
struct TracerouteHop: Sendable, Equatable {
    var ttl: Int
    var probes: [TracerouteProbe]
}

/// §87.2 reads the (not localized, `LC_ALL=C`) output of `traceroute -n` / `traceroute6 -n`. Defensive: anything that is
/// not a hop line (header, errors) is skipped, a cut-off last line still gives its probes.
enum TracerouteParser {
    static func parse(_ text: String) -> [TracerouteHop] {
        var hops: [TracerouteHop] = []
        for line in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard let first = tokens.first, let ttl = Int(first), (1...255).contains(ttl) else { continue }
            var probes: [TracerouteProbe] = []
            var current: String?
            var index = 1
            while index < tokens.count {
                let token = tokens[index]
                if token == "*" {
                    probes.append(TracerouteProbe(address: nil, rtt: nil))
                    index += 1
                } else if index + 1 < tokens.count, tokens[index + 1] == "ms", let rtt = Double(token) {
                    probes.append(TracerouteProbe(address: current, rtt: rtt))
                    index += 2
                } else if ServerAddress.parse(token) != nil, token.contains(".") || token.contains(":") {
                    current = token
                    index += 1
                } else {
                    index += 1                  // `!H`, `!N` and other annotations
                }
            }
            guard !probes.isEmpty else { continue }
            hops.append(TracerouteHop(ttl: ttl, probes: probes))
        }
        return hops
    }
}

extension TracerouteParser {
    /// §87.8 after the last answering stop: how many complete lines in a row had no answer at all.
    static let silentTailLimit = 5

    /// `true` once the output (complete lines only) shows a stop that answered and then `silentTailLimit` silent stops.
    static func hasSilentTail(_ text: String) -> Bool {
        guard let end = text.lastIndex(of: "\n") else { return false }
        let hops = parse(String(text[...end]))
        var silent = 0
        var answered = false
        for hop in hops {
            if hop.probes.contains(where: { $0.rtt != nil }) { answered = true; silent = 0 } else { silent += 1 }
        }
        return answered && silent >= silentTailLimit
    }
}

/// §87.3 what a stop is.
enum RouteHopClass: String, Codable, Sendable, Equatable {
    case gateway, local, cgnat, `public`, silent

    var title: String {
        switch self {
        case .gateway: return L10n.text(.routeClassGateway)
        case .local: return L10n.text(.routeClassLocal)
        case .cgnat: return L10n.text(.routeClassCgnat)
        case .public: return L10n.text(.routeClassPublic)
        case .silent: return L10n.text(.routeClassSilent)
        }
    }

    /// An address that is not public: masked when the result is shared (§87.5).
    var isPrivateUse: Bool { self == .gateway || self == .local || self == .cgnat }
}

/// One stop over all rounds (stored in `routes.jsonl`).
struct RouteHop: Codable, Sendable, Equatable {
    var n: Int
    var addr: String?
    var asn: String?
    var sent: Int
    var recv: Int
    var min: Double?
    var median: Double?
    var max: Double?
    var cls: RouteHopClass

    var lossPct: Double { sent == 0 ? 0 : Double(sent - recv) / Double(sent) * 100 }
}

enum RouteVerdict: String, Codable, Sendable, Equatable {
    case ok, persistentLoss, latencyJump

    /// CLI exit codes (§87.6): 0 nothing found, 12 a persistent loss or delay jump.
    var exitCode: Int32 { self == .ok ? 0 : 12 }
}

/// `routes.jsonl` line: `{ts, serverID, target, rounds, hops:[{n, addr, asn?, sent, recv, min, median, max, cls}], verdict}`.
struct RouteRecord: Codable, Sendable, Equatable {
    var ts: Date
    var serverID: UUID?
    var target: String
    var rounds: Int
    var hops: [RouteHop]
    var verdict: RouteVerdict
}

enum RouteClassifier {
    /// 10/8, 172.16/12, 192.168/16 and link-local 169.254/16 → local network; 100.64/10 → carrier (CGNAT); IPv6 ULA
    /// (`fc00::/7`) and link-local (`fe80::/10`) → local network; anything else is public.
    static func classify(ttl: Int, address: String?) -> RouteHopClass {
        guard let address, let parsed = ServerAddress.parse(address) else { return ttl == 1 ? .gateway : .silent }
        if ttl == 1 { return .gateway }
        switch parsed {
        case .ipv4(let b) where b.count == 4:
            if b[0] == 10 || (b[0] == 172 && (16...31).contains(b[1])) || (b[0] == 192 && b[1] == 168) || (b[0] == 169 && b[1] == 254) {
                return .local
            }
            if b[0] == 100, (64...127).contains(b[1]) { return .cgnat }
            return .public
        case .ipv6(let b) where b.count == 16:
            if b[0] & 0xFE == 0xFC || (b[0] == 0xFE && b[1] & 0xC0 == 0x80) { return .local }
            return .public
        default:
            return .public
        }
    }
}

enum RouteAggregator {
    /// All rounds merged per stop: the most frequent answering address, sent / received counts and min / median / max.
    static func aggregate(rounds: [[TracerouteHop]]) -> [RouteHop] {
        var byTTL: [Int: [TracerouteProbe]] = [:]
        for round in rounds {
            for hop in round { byTTL[hop.ttl, default: []].append(contentsOf: hop.probes) }
        }
        return byTTL.keys.sorted().map { ttl in
            let probes = byTTL[ttl] ?? []
            let answered = probes.filter { $0.rtt != nil }
            let rtts = answered.compactMap(\.rtt).sorted()
            let counts = Dictionary(grouping: answered.compactMap(\.address), by: { $0 }).mapValues(\.count)
            let address = counts.max { lhs, rhs in lhs.value != rhs.value ? lhs.value < rhs.value : lhs.key > rhs.key }?.key
            return RouteHop(n: ttl, addr: address, asn: nil, sent: probes.count, recv: answered.count, min: rtts.first,
                            median: QualityMath.median(rtts), max: rtts.last,
                            cls: RouteClassifier.classify(ttl: ttl, address: address))
        }
    }
}

// MARK: - §87.4 reading the route

enum RouteHopState: Sendable, Equatable {
    case normal
    /// Gray: the stop does not answer queries (rate limit) but traffic passes.
    case rateLimited
    /// Red: loss starts here and continues to the target.
    case loss
    /// Orange: the delay jumps here and stays.
    case jump
    /// Gray: a delay jump at the last answering stop; no later stop confirms it (§87.8).
    case unverified
}

/// The one sentence of the diagnosis (the view builds the text).
enum RouteHint: Sendable, Equatable {
    case loss(hop: Int)
    case jump(hop: Int, asnChange: String?)
    case ok

    var verdict: RouteVerdict {
        switch self {
        case .loss: return .persistentLoss
        case .jump: return .latencyJump
        case .ok: return .ok
        }
    }
}

struct RouteAnalysis: Sendable, Equatable {
    var states: [Int: RouteHopState]
    var hint: RouteHint
    /// N ≤ 2: the problem is at the first or second stop → "your local network or modem".
    var pointsToLocalNetwork: Bool
    var destinationReached: Bool
    /// The target did not answer (also when the route ends in silent stops): "common for game servers".
    var destinationSilent: Bool

    var verdict: RouteVerdict { hint.verdict }

    /// The diagnosis sentence with the optional additions of §87.4.
    var diagnosis: String {
        var text: String
        switch hint {
        case .loss(let hop): text = L10n.format(.routeHintLoss, String(hop))
        case .jump(let hop, let change):
            text = L10n.format(.routeHintJump, String(hop)) + " " + L10n.text(.routeHintJumpOcean)
            if let change { text += " " + change }
        case .ok: text = L10n.text(.routeHintOk)
        }
        if pointsToLocalNetwork, hint != .ok { text += " " + L10n.text(.routeHintLocalTail) }
        return text
    }
}

enum RouteAnalyzer {
    static let lossThreshold = 5.0
    static let jumpMilliseconds = 40.0

    /// §87.4 in this order: the silent tail (the target and what follows it) is set aside; a loss that starts at one stop
    /// and holds to the end is red; a loss on single stops is gray; a delay jump that stays is orange.
    static func analyze(_ hops: [RouteHop], target: String?) -> RouteAnalysis {
        let sorted = hops.sorted { $0.n < $1.n }
        var states = Dictionary(uniqueKeysWithValues: sorted.map { ($0.n, RouteHopState.normal) })
        let targetText = target.flatMap(ServerAddress.parse)?.text
        let destinationReached = sorted.last.map { $0.recv > 0 && targetText != nil && $0.addr.flatMap(ServerAddress.parse)?.text == targetText } ?? false
        // The silent tail never counts as loss: an unanswering target is common.
        var counted = sorted
        while let last = counted.last, last.recv == 0 { counted.removeLast() }
        let destinationSilent = !destinationReached

        // Persistent loss: from some stop on, every stop loses ≥ 5 %.
        var lossIndex: Int?
        for index in counted.indices.reversed() {
            if counted[index].lossPct >= lossThreshold { lossIndex = index } else { break }
        }
        for hop in counted where hop.lossPct >= lossThreshold {
            if let lossIndex, hop.n >= counted[lossIndex].n { continue }
            states[hop.n] = .rateLimited                           // loss on this stop only (or before the real loss)
        }
        // Silent stops in the middle are rate limits as well.
        for hop in sorted where hop.recv == 0 && hop.n < (counted.last?.n ?? 0) { states[hop.n] = .rateLimited }
        if let lossIndex { states[counted[lossIndex].n] = .loss }

        // Delay jump: ≥ 40 ms over the stop before and kept on every later stop.
        var jumpHop: Int?
        var asnChange: String?
        let withMedian = counted.filter { $0.median != nil }
        var unverifiedHop: Int?
        for index in withMedian.indices.dropFirst() {
            let previous = withMedian[index - 1].median!
            guard withMedian[index].median! - previous >= jumpMilliseconds else { continue }
            // §87.8 a later answering stop (the target included) must be high as well; none → "not verifiable".
            let later = withMedian[(index + 1)...]
            guard !later.isEmpty else {
                if jumpHop == nil, unverifiedHop == nil { unverifiedHop = withMedian[index].n }
                break
            }
            guard later.allSatisfy({ $0.median! >= previous + jumpMilliseconds }) else { continue }
            jumpHop = withMedian[index].n
            if let before = withMedian[index - 1].asn, let after = withMedian[index].asn, before != after {
                asnChange = L10n.format(.routeHintAsnChange, before, after)
            }
            break
        }
        if let unverifiedHop, jumpHop == nil { states[unverifiedHop] = .unverified }
        let hint: RouteHint
        if let lossIndex {
            hint = .loss(hop: counted[lossIndex].n)
        } else if let jumpHop {
            hint = .jump(hop: jumpHop, asnChange: asnChange)
            if states[jumpHop] == .normal || states[jumpHop] == nil { states[jumpHop] = .jump }
        } else {
            hint = .ok
        }
        let hopNumber: Int? = { switch hint { case .loss(let n), .jump(let n, _): return n; case .ok: return nil } }()
        return RouteAnalysis(states: states, hint: hint, pointsToLocalNetwork: (hopNumber ?? 99) <= 2,
                             destinationReached: destinationReached, destinationSilent: destinationSilent)
    }
}

// MARK: - Running it

struct TracerouteOutput: Sendable, Equatable {
    var text: String
    var status: Int32
    /// The process was stopped at the time limit; `text` is what it had printed.
    var timedOut: Bool
    /// §87.8 the process was ended because the route had gone silent (no time limit).
    var endedEarly: Bool = false
}

/// Runs one `traceroute` (a child process in the app; a scripted fake in tests). `nil` = it could not be started.
protocol TracerouteRunning: Sendable {
    func run(_ argv: [String], timeout: TimeInterval, stopWhen: @escaping @Sendable (String) -> Bool) async -> TracerouteOutput?
}

struct UnavailableTracerouteRunner: TracerouteRunning {
    init() {}
    func run(_ argv: [String], timeout: TimeInterval, stopWhen: @escaping @Sendable (String) -> Bool) async -> TracerouteOutput? { nil }
}

/// The network owner of a public address (Team Cymru DNS TXT); only asked when the setting is on.
protocol RouteASNLooking: Sendable {
    func ownerName(of address: String) async -> String?
}

struct UnavailableASNLookup: RouteASNLooking {
    init() {}
    func ownerName(of address: String) async -> String? { nil }
}

/// Real `traceroute` as a `Process` with `LC_ALL=C`; partial output survives the time limit.
struct SystemTracerouteRunner: TracerouteRunning {
    init() {}

    func run(_ argv: [String], timeout: TimeInterval, stopWhen: @escaping @Sendable (String) -> Bool) async -> TracerouteOutput? {
        let handle = ProcessHandle()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: Self.blocking(argv, timeout, handle, stopWhen))
                }
            }
        } onCancel: { handle.stop() }
    }

    private final class ProcessHandle: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var stopped = false
        func set(_ value: Process) -> Bool { lock.withLock { process = value; return !stopped } }
        func stop() {
            let target = lock.withLock { () -> Process? in stopped = true; return process }
            if let target, target.isRunning { target.terminate() }
        }
        var wasStopped: Bool { lock.withLock { stopped } }
    }

    private final class EarlyFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }

    private final class Buffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func append(_ chunk: Data) { lock.withLock { data.append(chunk) } }
        var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
    }

    private static func blocking(_ argv: [String], _ timeout: TimeInterval, _ handle: ProcessHandle,
                                 _ stopWhen: @escaping @Sendable (String) -> Bool) -> TracerouteOutput? {
        guard let executable = argv.first else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = Array(argv.dropFirst())
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "C"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let buffer = Buffer()
        let early = EarlyFlag()
        pipe.fileHandleForReading.readabilityHandler = { [unowned process] file in
            buffer.append(file.availableData)
            if !early.isSet, stopWhen(buffer.text) {
                early.set()
                if process.isRunning { process.terminate() }
            }
        }
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch { return nil }
        guard handle.set(process) else {
            process.terminate()
            return TracerouteOutput(text: "", status: -1, timedOut: false)
        }
        var timedOut = false
        if finished.wait(timeout: .now() + max(0.1, timeout)) == .timedOut {
            timedOut = true
            process.terminate()
            _ = finished.wait(timeout: .now() + 2)
        }
        pipe.fileHandleForReading.readabilityHandler = nil
        if let rest = try? pipe.fileHandleForReading.readToEnd() { buffer.append(rest) }
        return TracerouteOutput(text: buffer.text, status: process.isRunning ? -1 : process.terminationStatus, timedOut: timedOut,
                                endedEarly: early.isSet && !timedOut)
    }
}

/// Team Cymru `origin.asn.cymru.com` / `AS<n>.asn.cymru.com` TXT answers read with `dig` (IPv4 only).
struct CymruASNLookup: RouteASNLooking {
    init() {}

    func ownerName(of address: String) async -> String? {
        guard case .ipv4(let bytes)? = ServerAddress.parse(address), bytes.count == 4 else { return nil }
        let reversed = bytes.reversed().map(String.init).joined(separator: ".")
        guard let origin = await txt("\(reversed).origin.asn.cymru.com"),
              let number = origin.split(separator: "|").first?.split(separator: " ").first.map(String.init),
              number.allSatisfy(\.isNumber) else { return nil }
        let name = await txt("AS\(number).asn.cymru.com")?.split(separator: "|").last.map { $0.trimmingCharacters(in: .whitespaces) }
        return "AS\(number)" + (name.map { " " + $0 } ?? "")
    }

    private func txt(_ name: String) async -> String? {
        guard let output = try? await SystemProcess.run(["/usr/bin/dig", "+short", "+time=2", "+tries=1", "TXT", name], timeout: 6,
                                                       includeStandardError: false), output.status == 0 else { return nil }
        let line = output.output.split(separator: "\n").first.map(String.init) ?? ""
        let text = line.trimmingCharacters(in: CharacterSet(charactersIn: "\" \t\r"))
        return text.isEmpty ? nil : text
    }
}

struct RouteTestRequest: Sendable {
    var host: String
    var address: ServerAddress
    var rounds: Int
    var showASN: Bool
    var serverID: UUID?

    static let roundChoices = Array(1...5)
    static let defaultRounds = 3
    /// §87.2 the whole test never runs longer than this.
    static let timeLimit: TimeInterval = 120
}

struct RouteTestResult: Sendable, Equatable {
    var record: RouteRecord
    var completedRounds: Int
    var timeLimited: Bool
    var analysis: RouteAnalysis
}

enum RouteTestOutcome: Sendable, Equatable {
    case completed(RouteTestResult)
    /// `traceroute` could not be run (or printed nothing readable).
    case failed
    case cancelled
}

struct RouteTestRunner: Sendable {
    let traceroute: any TracerouteRunning
    let asn: any RouteASNLooking
    let clock: QualityClock
    let now: @Sendable () -> Date

    init(traceroute: any TracerouteRunning = UnavailableTracerouteRunner(), asn: any RouteASNLooking = UnavailableASNLookup(),
         clock: QualityClock = .system, now: @escaping @Sendable () -> Date = { Date() }) {
        self.traceroute = traceroute
        self.asn = asn
        self.clock = clock
        self.now = now
    }

    /// `/usr/sbin/traceroute -n -q 3 -w 1 -m 30 <ip>` (`traceroute6` for IPv6), one process per round, rounds one after
    /// the other, 120 s in all; a round cut off by the limit still contributes what it printed.
    static func arguments(for address: ServerAddress) -> [String]? {
        guard let text = address.text, address != .localMachine else { return nil }
        let isV6: Bool = { if case .ipv6 = address { return true }; return false }()
        return [isV6 ? "/usr/sbin/traceroute6" : "/usr/sbin/traceroute", "-n", "-q", "3", "-w", "1", "-m", "30", text]
    }

    func run(_ request: RouteTestRequest, progress: @escaping @Sendable (Int) -> Void = { _ in }) async -> RouteTestOutcome {
        guard let argv = Self.arguments(for: request.address), let target = request.address.text else { return .failed }
        let rounds = Swift.min(Swift.max(request.rounds, 1), 5)
        let start = clock.now()
        var parsed: [[TracerouteHop]] = []
        var timeLimited = false
        for round in 1...rounds {
            guard !Task.isCancelled else { return .cancelled }
            let remaining = RouteTestRequest.timeLimit - (clock.now() - start)
            if remaining <= 0 { timeLimited = true; break }
            progress(round)
            guard let output = await traceroute.run(argv, timeout: remaining, stopWhen: TracerouteParser.hasSilentTail) else {
                if parsed.isEmpty { return Task.isCancelled ? .cancelled : .failed }
                break
            }
            guard !Task.isCancelled else { return .cancelled }
            let hops = TracerouteParser.parse(output.text)
            if !hops.isEmpty { parsed.append(hops) }
            if output.timedOut {
                timeLimited = true
                break
            }
            if hops.isEmpty, parsed.isEmpty { return .failed }
        }
        guard !parsed.isEmpty else { return .failed }
        var hops = RouteAggregator.aggregate(rounds: parsed)
        if request.showASN {
            var names: [String: String?] = [:]
            for index in hops.indices where hops[index].cls == .public {
                guard let address = hops[index].addr else { continue }
                if names[address] == nil { names[address] = .some(await asn.ownerName(of: address)) }
                hops[index].asn = names[address] ?? nil
            }
        }
        let analysis = RouteAnalyzer.analyze(hops, target: target)
        let record = RouteRecord(ts: now(), serverID: request.serverID, target: target, rounds: parsed.count, hops: hops,
                                 verdict: analysis.verdict)
        return .completed(RouteTestResult(record: record, completedRounds: parsed.count, timeLimited: timeLimited, analysis: analysis))
    }
}

// MARK: - Storage and report

/// `routes.jsonl`: per server at most 20 results and nothing older than 90 days (§87.6).
struct RouteStore: Sendable {
    static let perServerLimit = 20
    static let maxAge: TimeInterval = 90 * 24 * 60 * 60

    let fileURL: URL

    func load() -> [RouteRecord] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = HistoryCoding.makeDecoder()
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(RouteRecord.self, from: Data($0)) }
    }

    func latest(serverID: UUID?, target: String) -> RouteRecord? {
        load().filter { ($0.serverID != nil && $0.serverID == serverID) || $0.target == target }.max { $0.ts < $1.ts }
    }

    func append(_ record: RouteRecord, now: Date) throws {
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

    static func pruned(_ records: [RouteRecord], now: Date) -> [RouteRecord] {
        let fresh = records.filter { now.timeIntervalSince($0.ts) <= maxAge }
        var perServer: [String: Int] = [:]
        var keep = Set<Int>()
        for (index, record) in fresh.enumerated().sorted(by: { $0.element.ts > $1.element.ts }) {
            let key = record.serverID?.uuidString ?? record.target
            perServer[key, default: 0] += 1
            if perServer[key]! <= perServerLimit { keep.insert(index) }
        }
        return fresh.enumerated().filter { keep.contains($0.offset) }.map(\.element)
    }
}

enum RouteReportText {
    /// The text for the clipboard (§87.5): when `maskAddresses` is on (the default) the first two stops and every
    /// private address read "local network"; public addresses stay. Never the player's own address.
    static func text(_ result: RouteTestResult, serverLabel: String, maskAddresses: Bool = true) -> String {
        var lines = ["\(L10n.text(.routeCopyHeader)) — \(serverLabel)",
                     L10n.format(.routeA11y, String(result.record.hops.count),
                                 L10n.text(result.analysis.destinationReached ? .routeA11yReached : .routeA11yNotReached)),
                     result.analysis.diagnosis]
        if result.analysis.destinationSilent { lines.append(L10n.text(.routeDestinationSilent)) }
        if result.timeLimited { lines.append(L10n.text(.routeTimeLimit)) }
        for hop in result.record.hops {
            lines.append(hopLine(hop, maskAddresses: maskAddresses, state: result.analysis.states[hop.n] ?? .normal))
        }
        return lines.joined(separator: "\n")
    }

    static func address(_ hop: RouteHop, maskAddresses: Bool) -> String {
        guard let addr = hop.addr else { return "*" }
        if maskAddresses, hop.n <= 2 || hop.cls.isPrivateUse { return L10n.text(.routeMasked) }
        return addr + (hop.asn.map { " (\($0))" } ?? "")
    }

    static func hopLine(_ hop: RouteHop, maskAddresses: Bool, state: RouteHopState) -> String {
        func ms(_ value: Double?) -> String { value.map { QualityRecord.format($0) } ?? "—" }
        var line = "\(hop.n)  \(address(hop, maskAddresses: maskAddresses))  \(QualityRecord.format(hop.lossPct))% · "
            + "\(ms(hop.min)) / \(ms(hop.median)) / \(ms(hop.max)) ms · \(hop.cls.title)"
        if state == .rateLimited { line += " — " + L10n.text(.routeNoteRateLimit) }
        if state == .unverified { line += " — " + L10n.text(.routeNoteUnverified) }
        return line
    }
}
