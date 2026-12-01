import Foundation

/// What `QualityTestService.prepare` can refuse.
enum QualityPrepareError: Error, Sendable, Equatable {
    case invalidHost
    case unresolved
}

/// Builds a §86 test request (address, gateway, interface kind) and runs it. One place for the app and the CLI.
struct QualityTestService: Sendable {
    let resolver: any ServerAddressResolver
    let gateway: any DefaultGatewayProviding
    let kinds: any InterfaceKindProviding
    let interfaces: InterfaceReporter
    let runner: QualityTestRunner

    init(resolver: any ServerAddressResolver = SystemAddressResolver(),
         gateway: any DefaultGatewayProviding = SystemGatewayProvider(),
         kinds: any InterfaceKindProviding = SystemInterfaceKindProvider(),
         interfaces: InterfaceReporter = InterfaceReporter(),
         runner: QualityTestRunner = QualityTestRunner(icmp: SystemICMPEcho(), a2s: UDPA2SProbe())) {
        self.resolver = resolver
        self.gateway = gateway
        self.kinds = kinds
        self.interfaces = interfaces
        self.runner = runner
    }

    func prepare(host: String, port: Int, durationSeconds: Int, includeICMP: Bool,
                 serverID: UUID?, interval: TimeInterval = QualityTestRunner.interval) async -> Result<QualityTestRequest, QualityPrepareError> {
        guard HostValidator.isValidPort(port), let classified = HostValidator.classify(host) else { return .failure(.invalidHost) }
        let address: ServerAddress
        switch classified {
        case .address(let literal):
            address = literal
        case .hostname(let name):
            guard let all = try? await resolver.addresses(for: name), let picked = AddressPreference.pick(all) else {
                return .failure(.unresolved)
            }
            address = picked
        }
        guard address != .localMachine else { return .failure(.invalidHost) }
        let report = interfaces.report()
        let duration = QualityTestRequest.durations.contains(durationSeconds) ? durationSeconds : QualityTestRequest.defaultDuration
        var state: QualityTestRequest.GatewayState = .unavailable
        var kind = QualityInterfaceKind.other
        if report.isVPNActive {
            state = .vpn
            kind = .vpn
        } else {
            let info = await gateway.defaultGateway()
            if let info { state = .address(info.address) }
            if let name = info?.interface ?? report.egressInterface { kind = kinds.kind(of: name) }
        }
        return .success(QualityTestRequest(host: host, port: port, address: address, gateway: state, interface: kind,
                                           durationSeconds: duration, includeICMP: includeICMP, serverID: serverID,
                                           interval: interval))
    }

    func run(_ request: QualityTestRequest, progress: @escaping @Sendable (QualityProgress) -> Void = { _ in }) async -> QualityTestOutcome {
        await runner.run(request, progress: progress)
    }
}

/// The text of a finished test for the clipboard (§86.6 "Copy"): verdict, the three layers, the sentence. No address of
/// the player and no identity is in it.
enum QualityReportText {
    static func text(_ record: QualityRecord, serverLabel: String, gatewayState: QualityTestRequest.GatewayState?) -> String {
        var lines = ["\(L10n.text(.qualityTitle)) — \(serverLabel)", record.summary,
                     "\(record.interfaceKind.title) · \(record.durationSec) s"]
        for layer in QualityLayer.allCases {
            lines.append("\(layerTitle(layer)): \(layerLine(record, layer, gatewayState))")
        }
        if let hint = record.hint { lines.append(hint.text(wifi: record.interfaceKind == .wifi)) }
        if record.verdict == .unmeasurable { lines.append(L10n.text(.qualityServerSilent)) }
        return lines.joined(separator: "\n")
    }

    static func layerTitle(_ layer: QualityLayer) -> String {
        switch layer {
        case .gateway: return L10n.text(.qualityLayerGateway)
        case .icmp: return L10n.text(.qualityLayerIcmp)
        case .a2s: return L10n.text(.qualityLayerA2s)
        }
    }

    /// `0% loss · median 42 ms · p95 51 ms · jitter 4 ms`, or why the layer has no values.
    static func layerLine(_ record: QualityRecord, _ layer: QualityLayer, _ gatewayState: QualityTestRequest.GatewayState?) -> String {
        let stats: LayerStats?
        switch layer {
        case .gateway: stats = record.layers.gateway
        case .icmp: stats = record.layers.icmp
        case .a2s: stats = record.layers.a2s
        }
        guard let stats else {
            if layer == .gateway, record.interfaceKind == .vpn || gatewayState == .vpn { return L10n.text(.qualityVpnGateway) }
            return L10n.text(.qualityNotMeasured)
        }
        if stats.noReply { return layer == .a2s ? L10n.text(.qualityServerSilent) : L10n.text(.qualityNoReply) }
        let loss = "\(QualityRecord.format(stats.lossPct))%"
        let median = stats.median.map { "\(QualityRecord.format($0)) ms" } ?? "—"
        let p95 = stats.p95.map { "\(QualityRecord.format($0)) ms" } ?? "—"
        let jitter = stats.jitter.map { "\(QualityRecord.format($0)) ms" } ?? L10n.text(.qualityJitterUnmeasured)
        return "\(loss) · \(L10n.text(.qualityColMedian)) \(median) · p95 \(p95) · \(L10n.text(.qualityColJitter)) \(jitter)"
    }

    /// `Good · 0% loss · 4 ms jitter` of the VoiceOver chart summary.
    static func chartSummary(_ series: [QualityProbeResult], _ stats: LayerStats) -> String {
        L10n.format(.qualityA11yChart, String(series.count), QualityRecord.format(stats.lossPct),
                    stats.median.map(QualityRecord.format) ?? "—")
    }
}

enum ServerAddressResolution {
    /// A literal address, or the first IPv4 (else IPv6) address of a host name; `nil` = invalid or not resolvable.
    static func resolve(host: String, resolver: any ServerAddressResolver) async -> ServerAddress? {
        guard let classified = HostValidator.classify(host) else { return nil }
        switch classified {
        case .address(let literal): return literal == .localMachine ? nil : literal
        case .hostname(let name):
            guard let all = try? await resolver.addresses(for: name) else { return nil }
            return AddressPreference.pick(all)
        }
    }
}
