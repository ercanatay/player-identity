import Foundation

// MARK: - §92 config health check

/// §92.2 the only settings the check knows: network and performance. Nothing that gives a visual advantage (brightness /
/// gamma tricks, model or map visibility) is, or may be, added here.
enum CfgHealthKey: String, CaseIterable, Sendable, Equatable {
    case rate
    case clUpdaterate = "cl_updaterate"
    case clCmdrate = "cl_cmdrate"
    case exInterp = "ex_interp"
    case clCmdbackup = "cl_cmdbackup"
    case fpsMax = "fps_max"
    case clDlmax = "cl_dlmax"

    /// The white list (§92.8-4): a rule exists for exactly these names.
    static let whitelist: Set<String> = Set(allCases.map(\.rawValue))

    /// What the engine uses when neither file sets the cvar (GoldSrc / Xash3D defaults).
    var engineDefault: Double {
        switch self {
        case .rate: return 3500
        case .clUpdaterate: return 20
        case .clCmdrate: return 30
        case .exInterp: return 0.1
        case .clCmdbackup: return 2
        case .fpsMax: return 72
        case .clDlmax: return 128
        }
    }
}

enum CfgHealthSeverity: Int, Sendable, Equatable, Comparable {
    case info, suggestion, warning

    static func < (lhs: CfgHealthSeverity, rhs: CfgHealthSeverity) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
        switch self {
        case .info: return L10n.text(.cfghealthSeverityInfo)
        case .suggestion: return L10n.text(.cfghealthSeveritySuggestion)
        case .warning: return L10n.text(.cfghealthSeverityWarning)
        }
    }
}

enum CfgValueSource: Sendable, Equatable {
    case userconfig, config, engineDefault

    var title: String {
        switch self {
        case .userconfig: return CfgFile.userconfig.fileName
        case .config: return CfgFile.config.fileName
        case .engineDefault: return L10n.text(.cfghealthValueDefault)
        }
    }
}

/// §92.3 the effective values: `userconfig.cfg` > `config.cfg` > the engine default (§15).
struct CfgHealthValues: Sendable, Equatable {
    struct Entry: Sendable, Equatable {
        var value: Double
        var source: CfgValueSource
    }

    var entries: [CfgHealthKey: Entry]

    subscript(key: CfgHealthKey) -> Entry { entries[key] ?? Entry(value: key.engineDefault, source: .engineDefault) }

    static func read(_ files: [CfgFile: [UInt8]]) -> CfgHealthValues {
        var entries: [CfgHealthKey: Entry] = [:]
        let user = CfgParser.effective(files[.userconfig] ?? [])
        let config = CfgParser.effective(files[.config] ?? [])
        for key in CfgHealthKey.allCases {
            let id = "cvar \(key.rawValue)"
            if let value = user[id].flatMap({ Double($0.value) }) {
                entries[key] = Entry(value: value, source: .userconfig)
            } else if let value = config[id].flatMap({ Double($0.value) }) {
                entries[key] = Entry(value: value, source: .config)
            } else {
                entries[key] = Entry(value: key.engineDefault, source: .engineDefault)
            }
        }
        return CfgHealthValues(entries: entries)
    }
}

/// §92.3 the limits an A2S_RULES reply reports (`0` or a negative number = no limit).
struct CfgServerLimits: Sendable, Equatable {
    var maxRate: Double?
    var minRate: Double?
    var maxUpdateRate: Double?
    var minUpdateRate: Double?

    init(maxRate: Double? = nil, minRate: Double? = nil, maxUpdateRate: Double? = nil, minUpdateRate: Double? = nil) {
        self.maxRate = maxRate
        self.minRate = minRate
        self.maxUpdateRate = maxUpdateRate
        self.minUpdateRate = minUpdateRate
    }

    /// `nil` when the reply names none of the four cvars.
    init?(rules: ServerRulesResult) {
        func number(_ name: String) -> Double? { rules.value(name).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) } }
        self.init(maxRate: number("sv_maxrate"), minRate: number("sv_minrate"),
                  maxUpdateRate: number("sv_maxupdaterate"), minUpdateRate: number("sv_minupdaterate"))
        if maxRate == nil, minRate == nil, maxUpdateRate == nil, minUpdateRate == nil { return nil }
    }

    /// The effective ceiling: a limit of 0 or less means the server sets none.
    var rateCeiling: Double? { maxRate.flatMap { $0 > 0 ? $0 : nil } }
    var updateRateCeiling: Double? { maxUpdateRate.flatMap { $0 > 0 ? $0 : nil } }

    var summary: String {
        [("sv_maxrate", maxRate), ("sv_minrate", minRate), ("sv_maxupdaterate", maxUpdateRate), ("sv_minupdaterate", minUpdateRate)]
            .compactMap { name, value in value.map { "\(name) \(CfgHealth.format($0))" } }.joined(separator: ", ")
    }
}

/// What the last §86 test said (`nil` = never tested).
struct CfgHealthQuality: Sendable, Equatable {
    var lossPct: Double
    var jitter: Double?
}

enum CfgHealthReason: Sendable, Equatable {
    case rate, rateServer(Double), updaterateLow, updaterateHigh(Double), cmdrateLow, cmdrateHigh, interp, fpsMax
    case cmdbackup(lossPct: Double), dlmax

    var text: String {
        switch self {
        case .rate: return L10n.text(.cfghealthReasonRate)
        case .rateServer(let limit): return L10n.format(.cfghealthReasonRateServer, CfgHealth.format(limit))
        case .updaterateLow: return L10n.text(.cfghealthReasonUpdaterateLow)
        case .updaterateHigh(let limit): return L10n.format(.cfghealthReasonUpdaterateHigh, CfgHealth.format(limit))
        case .cmdrateLow: return L10n.text(.cfghealthReasonCmdrateLow)
        case .cmdrateHigh: return L10n.text(.cfghealthReasonCmdrateHigh)
        case .interp: return L10n.text(.cfghealthReasonInterp)
        case .fpsMax: return L10n.text(.cfghealthReasonFpsMax)
        case .cmdbackup(let loss): return L10n.format(.cfghealthReasonCmdbackup, "\(CfgHealth.format(loss))%")
        case .dlmax: return L10n.text(.cfghealthReasonDlmax)
        }
    }
}

enum CfgHealthSource: Sendable, Equatable {
    case serverRule, general

    var title: String { self == .serverRule ? L10n.text(.cfghealthSourceServer) : L10n.text(.cfghealthSourceGeneral) }
}

struct CfgRecommendation: Identifiable, Sendable, Equatable {
    var key: CfgHealthKey
    var severity: CfgHealthSeverity
    var current: Double
    var currentSource: CfgValueSource
    var recommended: Double
    var reason: CfgHealthReason
    /// "server rule" when the recommended value comes from the server's own limit, else "general".
    var source: CfgHealthSource

    var id: String { key.rawValue }
    var recommendedText: String { CfgHealth.format(recommended) }
}

enum CfgHealth {
    /// The fixed header of the page (§92.4).
    static var warningHeader: String { L10n.text(.cfghealthHeader) }

    static func format(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%g", (value * 1000).rounded() / 1000)
    }

    /// §92.4 the rule table. Server limits are optional; without them the general values are used.
    static func evaluate(values: CfgHealthValues, limits: CfgServerLimits?, quality: CfgHealthQuality?) -> [CfgRecommendation] {
        var result: [CfgRecommendation] = []
        func add(_ key: CfgHealthKey, _ severity: CfgHealthSeverity, _ recommended: Double, _ reason: CfgHealthReason,
                 _ source: CfgHealthSource = .general) {
            let entry = values[key]
            guard abs(entry.value - recommended) > 0.000_001 else { return }
            result.append(CfgRecommendation(key: key, severity: severity, current: entry.value, currentSource: entry.source,
                                            recommended: recommended, reason: reason, source: source))
        }
        let updaterate = values[.clUpdaterate].value
        let cmdrate = values[.clCmdrate].value

        // rate < 20000 → 25000, or the server's lower sv_maxrate
        let rate = values[.rate].value
        if rate < 20_000 {
            if let ceiling = limits?.rateCeiling, ceiling < 25_000 {
                if ceiling > rate { add(.rate, rate < 10_000 ? .warning : .suggestion, ceiling, .rateServer(ceiling), .serverRule) }
            } else {
                add(.rate, rate < 10_000 ? .warning : .suggestion, 25_000, .rate)
            }
        }

        // cl_updaterate < 30 or above sv_maxupdaterate → the server's ceiling (generally 60–101)
        let ceiling = limits?.updateRateCeiling
        if let ceiling, updaterate > ceiling {
            add(.clUpdaterate, .suggestion, ceiling, .updaterateHigh(ceiling), .serverRule)
        } else if updaterate < 30 {
            let target = ceiling ?? 60
            if target > updaterate { add(.clUpdaterate, updaterate < 20 ? .warning : .suggestion, target, .updaterateLow, ceiling == nil ? .general : .serverRule) }
        }

        // cl_cmdrate < cl_updaterate or > 105 → cl_updaterate, at most 105
        if cmdrate > 105 {
            add(.clCmdrate, .warning, min(updaterate, 105), .cmdrateHigh)
        } else if cmdrate < updaterate {
            add(.clCmdrate, .suggestion, min(updaterate, 105), .cmdrateLow)
        }

        // ex_interp ≥ 0.1 with cl_updaterate ≥ 30 → 0.01
        if values[.exInterp].value >= 0.1, updaterate >= 30 { add(.exInterp, .suggestion, 0.01, .interp) }

        // fps_max < cl_cmdrate → at least cl_cmdrate, 100 is the standard (0 = unlimited: no rule)
        let fps = values[.fpsMax].value
        if fps > 0, fps < cmdrate { add(.fpsMax, fps < 60 ? .warning : .suggestion, max(100, cmdrate), .fpsMax) }

        // cl_cmdbackup < 4 with A2S loss ≥ 2 % in the last test → 4–6
        if let quality, quality.lossPct >= 2, values[.clCmdbackup].value < 4 {
            add(.clCmdbackup, quality.lossPct >= 5 ? .warning : .suggestion, quality.lossPct >= 5 ? 6 : 4, .cmdbackup(lossPct: quality.lossPct))
        }

        // cl_dlmax < 512 → 1024
        if values[.clDlmax].value < 512 { add(.clDlmax, .info, 1024, .dlmax) }
        return result
    }
}

// MARK: Applying (§92.5)

enum CfgHealthPlanner {
    /// The plan of applying suggestions through the §91 write path (nothing is written here): each cvar is changed where
    /// it takes effect — `userconfig.cfg` when it is set there, else `config.cfg` when it is set there, else the
    /// §91 target table (archived cvars → `config.cfg`).
    static func plan(_ recommendations: [CfgRecommendation], files: [CfgFile: [UInt8]]) -> CfgWritePlan {
        var out = files
        for recommendation in recommendations where CfgHealthKey.whitelist.contains(recommendation.key.rawValue) {
            let id = "cvar \(recommendation.key.rawValue)"
            let target: CfgFile
            if CfgParser.effective(out[.userconfig] ?? [])[id] != nil {
                target = .userconfig
            } else if CfgParser.effective(out[.config] ?? [])[id] != nil {
                target = .config
            } else {
                target = CfgTargetTable.target(kind: .cvar, key: recommendation.key.rawValue)
            }
            out[target] = CfgEditor.merge(kind: .cvar, key: recommendation.key.rawValue, value: recommendation.recommendedText,
                                          into: out[target] ?? [])
        }
        return CfgWritePlan(originals: files, files: out)
    }
}

// MARK: Hidden suggestions (§92.5)

/// "Hide this suggestion": by key and by profile, kept in the preferences.
struct CfgHealthHidden {
    let defaults: UserDefaults

    private func storageKey(_ profile: UUID) -> String { "cfgHealthHidden.\(profile.uuidString)" }

    func hidden(profile: UUID) -> Set<String> {
        Set(defaults.stringArray(forKey: storageKey(profile)) ?? []).intersection(CfgHealthKey.whitelist)
    }

    func hide(_ key: CfgHealthKey, profile: UUID) {
        defaults.set(Array(hidden(profile: profile).union([key.rawValue])).sorted(), forKey: storageKey(profile))
    }

    func unhideAll(profile: UUID) { defaults.removeObject(forKey: storageKey(profile)) }
}

// MARK: Report

enum CfgHealthServerStatus: Sendable, Equatable {
    /// "General": no server was asked.
    case notRequested
    /// The rules were read (the limits may be `nil` when the server reports none of the four cvars).
    case read(CfgServerLimits?)
    /// A2S_RULES failed: the general values were used.
    case failed
}

struct CfgHealthReport: Sendable, Equatable {
    var recommendations: [CfgRecommendation]
    var hiddenCount: Int
    var server: CfgHealthServerStatus
    var quality: CfgHealthQuality?
    var values: CfgHealthValues

    /// `false` for anything but a clean result (the CLI's exit code 13).
    var hasRecommendations: Bool { !recommendations.isEmpty }
}

enum CfgHealthService {
    /// Reads the rules of one server on a fresh socket; any failure is `.failed` (and the general values apply).
    static func serverStatus(endpoint: UDPEndpoint, transport: any UDPTransport, now: @escaping @Sendable () -> Date) async -> CfgHealthServerStatus {
        guard let session = try? transport.makeSession(to: endpoint) else { return .failed }
        defer { session.close() }
        let querier = ServerQuerier(transport: transport, now: now)
        guard let result = try? await querier.rules(session, until: now().addingTimeInterval(ServerQuerier.attemptTimeout * 4)),
              case .success(let rules) = result, !rules.rules.isEmpty else { return .failed }      // an empty / broken reply tells nothing
        return .read(CfgServerLimits(rules: rules))
    }

    static func report(files: [CfgFile: [UInt8]], server: CfgHealthServerStatus, quality: CfgHealthQuality?, hidden: Set<String> = []) -> CfgHealthReport {
        var limits: CfgServerLimits?
        if case .read(let value) = server { limits = value }
        let values = CfgHealthValues.read(files)
        let all = CfgHealth.evaluate(values: values, limits: limits, quality: quality)
        let shown = all.filter { !hidden.contains($0.key.rawValue) }
        return CfgHealthReport(recommendations: shown, hiddenCount: all.count - shown.count, server: server, quality: quality, values: values)
    }
}
