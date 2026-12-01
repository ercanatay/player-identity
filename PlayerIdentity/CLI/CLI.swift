import Foundation

// §34 `playeridentityctl`: argument parsing, commands and output. The tool is for terminals and scripts, so its
// texts are English and not localized; JSON output has stable field names (`schemaVersion: 1`). Standard input is
// only read for the y/N answers of `update --install`, `restore` and `servers remove`, and only when it is a terminal
// (§51, §52). Files it writes: the update files (`update --install`, see CLIUpdate.swift), one §39 sample in
// `metrics.jsonl` after `ban` (`--no-metrics` turns it off) and, for the §52 data commands (CLIData.swift), the
// backup / diagnostics ZIP, the restored data files and the edited record (`servers add/remove`); §67.1 `diagnose`
// adds one `history.jsonl` line and `report` writes the Markdown report (CLIDiagnose.swift). Never game files.

/// Exit codes (§34).
enum CLIExit {
    static let ok: Int32 = 0
    static let usage: Int32 = 1
    static let network: Int32 = 2
    static let banned: Int32 = 3
    /// §91.8 a command that writes game files was refused because the game is running.
    static let gameRunning: Int32 = 5
}

struct CLIResult: Sendable, Equatable {
    var exitCode: Int32
    var stdout: String
    var stderr: String
}

/// Everything the commands touch; tests pass fakes (no network, temp home).
struct CLIContext: Sendable {
    static let snapshotEnvironmentKey = "PLAYERIDENTITYCTL_SNAPSHOT"
    static let jsonSchemaVersion = 1

    var version: String
    var build: String
    var paths: AppPaths
    var environment: [String: String]
    var fileSystem: any FileSystemReading
    var resolver: any ServerAddressResolver
    var udpTransport: any UDPTransport
    var now: @Sendable () -> Date
    // §51 `update`: the release feed, the running executable (to find the enclosing app), the installer's effects
    // and the y/N prompt. Tests pass fakes; `.none` prompt = no terminal.
    var updateHTTP: any HTTPClient = URLSessionHTTPClient()
    var executableURL: URL?
    var updateDownloader: any UpdateDownloading = URLSessionUpdateDownloader()
    var updateFileManager: any UpdateFileManaging = LocalUpdateFileManager()
    var updateRunner: any UpdateCommandRunning = ProcessUpdateCommandRunner()
    var prompt: CLIPrompt = .none
    /// §52 `diagnostics`: UserDefaults domain of the app (update state in the package); tests pass their own suite.
    var defaultsSuite: String = UpdateInstaller.bundleID
    /// §67.1 `diagnose`: the default route goes through a VPN tunnel (§37; read-only, nothing is sent). Tests pass a
    /// fixed value.
    var vpnActive: @Sendable () -> Bool = { InterfaceReporter().report().isVPNActive }
    /// §73.7 `diagnose --macos-identity`: read-only probe of the engine bundle and identity files, the engine process
    /// check (tri-state), the timestamp clock and the monotonic clock of the 3-second scan limit. Tests pass fakes.
    var fileProbe: any ReadOnlyFileProbing = LocalFileProbe()
    var gameProcessDetector: any GameProcessDetecting = SystemGameProcessDetector()
    var clock: @Sendable () -> Date = { Date() }
    var monotonicClock: MonotonicClock = .system
    /// §74 `engine …`: the installer of one environment (real GitHub/tar/codesign by default; tests pass fakes), the
    /// file operations of the engine backup inventory and the Mac's architecture.
    var engineInstallerFactory: EngineInstallerFactory = { EngineInstaller.live(environment: $0) }
    var engineFileOperations: any EngineFileOperating = LocalEngineFileOperations()
    var engineArchitecture: EngineArchitecture = .current()
    /// §76.7 `join`: the game app, the allowlisted launcher and the read-only broker probes (tests pass fakes).
    var gameAppLocator = GameAppLocator()
    var gameLaunchRunner: any GameLaunchRunning = ProcessGameLaunchRunner()
    var steamBrokerEnvironment: any SteamBrokerEnvironment = SystemSteamBrokerEnvironment()
    /// §80/§81 `servers add` / `refresh-country` / `gt`: the GameTracker lookup (tests pass a fake; no real network).
    var gameTrackerFetcher: any GameTrackerFetching = UnavailableGameTrackerFetcher()
    /// §86.8 `quality`: probes, gateway and interface kind (tests pass fakes; no real network).
    var qualityRunner = QualityTestRunner()
    var qualityGateway: any DefaultGatewayProviding = UnavailableGatewayProvider()
    var qualityKinds: any InterfaceKindProviding = UnavailableInterfaceKindProvider()
    var qualityInterfaces = InterfaceReporter()
    /// §87.6 `route`: the traceroute process and the ASN lookup (tests pass fakes; no process, no DNS).
    var routeRunner = RouteTestRunner()
    /// §89.6 `wait`: the A2S_INFO query and the pause between two queries (tests pass fakes; no network, no waiting).
    var slotWaitQuery: (any SlotWaitQuerying)?
    var waitSleep: @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64(Swift.max(0, $0) * 1_000_000_000)) }

    /// `profile.json` read by `status` (and for the identity/name defaults); `PLAYERIDENTITYCTL_SNAPSHOT` overrides it.
    var snapshotURL: URL {
        if let path = environment[Self.snapshotEnvironmentKey], !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: false)
        }
        return paths.snapshotFile
    }

    /// `metrics.jsonl` next to the record (follows `PLAYERIDENTITYCTL_SNAPSHOT`).
    var metricsURL: URL {
        snapshotURL.deletingLastPathComponent().appendingPathComponent("metrics.jsonl", isDirectory: false)
    }

    /// `map-rules.json` next to the record (follows `PLAYERIDENTITYCTL_SNAPSHOT`).
    var mapRulesURL: URL {
        snapshotURL.deletingLastPathComponent().appendingPathComponent("map-rules.json", isDirectory: false)
    }

    static func live(bundle: Bundle = .main,
                     environment: [String: String] = ProcessInfo.processInfo.environment) -> CLIContext {
        CLIContext(version: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
                   build: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0",
                   paths: AppPaths(),
                   environment: environment,
                   fileSystem: LocalFileSystem(),
                   resolver: SystemAddressResolver(),
                   udpTransport: BSDUDPTransport(),
                   now: { Date() },
                   executableURL: bundle.executableURL,
                   prompt: .terminal,
                   gameTrackerFetcher: GameTrackerFetcher(),
                   qualityRunner: QualityTestRunner(icmp: SystemICMPEcho(), a2s: UDPA2SProbe()),
                   qualityGateway: SystemGatewayProvider(), qualityKinds: SystemInterfaceKindProvider(),
                   routeRunner: RouteTestRunner(traceroute: SystemTracerouteRunner(), asn: CymruASNLookup()))
    }
}

// MARK: - Parsing

enum CLICommand: Sendable, Equatable {
    case help
    case version(json: Bool)
    case cid(host: String, rawID: UInt64?, json: Bool)
    case ban(host: String, port: Int, cid: String?, json: Bool, timeout: TimeInterval, recordMetrics: Bool = true)
    case status(json: Bool)
    case update(CLIUpdateOptions)
    // §52 data commands (CLIData.swift).
    case backup(out: String?, json: Bool)
    case restore(path: String, yes: Bool, json: Bool)
    case serversList(json: Bool)
    case serversAdd(entry: String, label: String?, group: String?, watch: Bool, json: Bool, noCountry: Bool = false)
    /// §80 `servers refresh-country <host:port|index> [--all]`; with `--all` there is no target.
    case serversRefreshCountry(target: String?, all: Bool, json: Bool)
    /// §81 `servers gt <host:port|index> [--refresh] [--json]`.
    case serversGameTracker(target: String, refresh: Bool, json: Bool)
    /// §82.7 `servers refresh [--all|--watched] [--json]`: the light refresh (A2S_INFO + ban check) of the saved servers.
    case serversRefresh(watchedOnly: Bool, json: Bool)
    /// §86.8 `quality <host[:port]> [--duration 15|30|60] [--no-icmp] [--json]` (CLIQuality.swift).
    case quality(host: String, port: Int, duration: Int, includeICMP: Bool, json: Bool)
    /// §94.8 `owner status | incidents [--days N] | export --format csv|json|html --out <path>` (CLIOwner.swift).
    case owner(OwnerCLICommand, json: Bool)
    /// §93.6 `report <host[:port]> [--source ban|diagnose|quality|route|all] [--format discord|text] [--lang en|app] [--full-ip]`
    /// (CLIDiscord.swift): prints the report; the CLI never sends a webhook.
    case discordReport(target: String, options: DiscordReportOptions)
    /// §91.8 `cfg snapshot | list | diff <a> [<b>] | restore <id> [--keys k1,k2] --yes | sets list | sets apply <name> --yes`
    /// (CLICfg.swift).
    case cfg(CfgCommand, json: Bool)
    /// §90.6 `maprules list | add (--server <host[:port]> | --all-watched) --maps a,b [--min-players N] [--min-free-slots N] |
    /// remove <id>` (CLIMapRules.swift).
    case mapRules(MapRulesCommand, json: Bool)
    /// §89.6 `wait <host[:port]> [--slots 1..4] [--timeout 15m|30m|1h|2h] [--interval 5..30] [--count-bots] [--json]`
    /// (CLIWait.swift): blocks until a slot is free (exit 0), the time is up (3) or the server is silent (4).
    case wait(host: String, port: Int, settings: SlotWaitSettings, json: Bool)
    /// §87.6 `route <host[:port]> [--rounds 1..5] [--asn] [--json]` (CLIRoute.swift).
    case route(host: String, rounds: Int, asn: Bool, json: Bool)
    /// §82.7 `servers auto-refresh [on|off] [--minutes N]`: reads or writes the setting in the saved record.
    case serversAutoRefresh(enable: Bool?, minutes: Int?, json: Bool)
    case serversRemove(target: String, yes: Bool, json: Bool)
    case diagnostics(out: String?, json: Bool)
    // §67.1 diagnosis commands (CLIDiagnose.swift).
    /// `confirm` = §75.10 AC-75.R1 `--confirm`: send the GoldSrc 48 legacy probe (a `goldsrc48` server only).
    case diagnose(target: String, timeout: TimeInterval, json: Bool, failOnBan: Bool, confirm: Bool = false)
    case trend(target: String, window: DiagnosisTrendWindow, json: Bool)
    case report(target: String, window: DiagnosisTrendWindow, unmasked: Bool, out: String?)
    // §73.7 macOS unique identity health (CLIMacIdentity.swift).
    case diagnoseMacIdentity(json: Bool)
    // §74 "Install Compatible Engine" (CLIEngine.swift).
    case engineStatus(json: Bool)
    case engineInstall(yes: Bool, json: Bool)
    case engineBackups(json: Bool)
    case engineBackupsDelete(confirm: String, json: Bool)
    // §76.7 `join --server <host:port> [--identity standard|steam-auth]` (CLIJoin.swift).
    case join(host: String, port: Int, identity: JoinIdentity, yes: Bool, json: Bool)
}

struct CLIUsageError: Error, Sendable, Equatable {
    let message: String
}

enum CLIParser {
    static let defaultTimeout: TimeInterval = BanChecker.stepTimeout
    static let maxTimeout: TimeInterval = 30

    static func parse(_ arguments: [String]) -> Result<CLICommand, CLIUsageError> {
        var positionals: [String] = []
        var options: [String: String] = [:]
        var flags: Set<String> = []
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            index += 1
            if argument == "--" {
                positionals += arguments[index...]
                break
            }
            guard argument.hasPrefix("-"), argument.count > 1, !isNegativeNumber(argument) else {
                positionals.append(argument)
                continue
            }
            var name = argument
            var inlineValue: String?
            if let equals = argument.firstIndex(of: "=") {
                name = String(argument[..<equals])
                inlineValue = String(argument[argument.index(after: equals)...])
            }
            // §75.10: `diagnose … --confirm` is a flag (it takes no value); elsewhere `--confirm <code>` keeps its value.
            if name == "--confirm", positionals.first == "diagnose" {
                guard inlineValue == nil else { return .failure(CLIUsageError(message: "--confirm takes no value for diagnose")) }
                guard !flags.contains("--confirm") else { return .failure(CLIUsageError(message: "--confirm given twice")) }
                flags.insert("--confirm")
                continue
            }
            switch name {
            case "--json", "--version", "--help", "-h", "--no-metrics", "--check", "--install", "--yes", "--watch",
                 "--fail-on-ban", "--unmasked", "--macos-identity", "--no-country", "--all", "--refresh", "--watched",  "--no-icmp", "--asn", "--count-bots", "--all-watched", "--full-ip", "--hide-address":
                guard inlineValue == nil else { return .failure(CLIUsageError(message: "\(name) takes no value")) }
                flags.insert(name == "-h" ? "--help" : name)
            case "--raw-id", "--cid", "--timeout", "--app", "--out", "--label", "--group", "--days", "--confirm", "--server",
                 "--identity", "--minutes", "--duration", "--rounds", "--slots", "--interval", "--maps", "--min-players",
                 "--min-free-slots", "--keys", "--source", "--format", "--lang":
                guard options[name] == nil else { return .failure(CLIUsageError(message: "\(name) given twice")) }
                if let inlineValue {
                    options[name] = inlineValue
                } else {
                    guard index < arguments.count else { return .failure(CLIUsageError(message: "\(name) needs a value")) }
                    options[name] = arguments[index]
                    index += 1
                }
            default:
                return .failure(CLIUsageError(message: "unknown option \(name)"))
            }
        }

        let json = flags.contains("--json")
        if flags.contains("--help") || positionals.first == "help" { return .success(.help) }
        guard let command = positionals.first else {
            if flags.contains("--version") { return .success(.version(json: json)) }
            return .failure(CLIUsageError(message: "missing command"))
        }
        if flags.contains("--version") { return .failure(CLIUsageError(message: "--version takes no command")) }
        if flags.contains("--no-metrics"), command != "ban" {
            return .failure(CLIUsageError(message: "--no-metrics is only valid for ban"))
        }
        if command != "update", let flag = ["--check", "--install"].first(where: flags.contains) {
            return .failure(CLIUsageError(message: "\(flag) is only valid for update"))
        }
        if flags.contains("--yes"), !["update", "restore", "servers", "engine", "join", "cfg"].contains(command) {
            return .failure(CLIUsageError(message: "--yes is only valid for update, restore, servers remove, "
                                          + "engine install-compatible and join"))
        }
        if flags.contains("--hide-address"), command != "owner" {
            return .failure(CLIUsageError(message: "--hide-address is only valid for owner export"))
        }
        if flags.contains("--full-ip"), command != "report" {
            return .failure(CLIUsageError(message: "--full-ip is only valid for report"))
        }
        if flags.contains("--all-watched"), command != "maprules" {
            return .failure(CLIUsageError(message: "--all-watched is only valid for maprules add"))
        }
        if flags.contains("--count-bots"), command != "wait" {
            return .failure(CLIUsageError(message: "--count-bots is only valid for wait"))
        }
        if flags.contains("--asn"), command != "route" {
            return .failure(CLIUsageError(message: "--asn is only valid for route"))
        }
        if flags.contains("--no-icmp"), command != "quality" {
            return .failure(CLIUsageError(message: "--no-icmp is only valid for quality"))
        }
        if let flag = ["--no-country", "--all", "--refresh", "--watched"].first(where: flags.contains), command != "servers" {
            return .failure(CLIUsageError(message: "\(flag) is only valid for servers"))
        }
        if flags.contains("--watch"), command != "servers" {
            return .failure(CLIUsageError(message: "--watch is only valid for servers add"))
        }
        if flags.contains("--fail-on-ban"), command != "diagnose" {
            return .failure(CLIUsageError(message: "--fail-on-ban is only valid for diagnose"))
        }
        if flags.contains("--macos-identity"), command != "diagnose" {
            return .failure(CLIUsageError(message: "--macos-identity is only valid for diagnose"))
        }
        if flags.contains("--unmasked"), command != "report" {
            return .failure(CLIUsageError(message: "--unmasked is only valid for report"))
        }
        let rest = Array(positionals.dropFirst())
        func allow(_ allowed: Set<String>) -> CLIUsageError? {
            options.keys.first { !allowed.contains($0) }.map { CLIUsageError(message: "\($0) is not valid for \(command)") }
        }

        switch command {
        case "cid":
            if let error = allow(["--raw-id"]) { return .failure(error) }
            guard rest.count == 1 else { return .failure(CLIUsageError(message: "cid needs exactly one <ip>")) }
            guard HostValidator.classify(rest[0]) != nil else {
                return .failure(CLIUsageError(message: "invalid address: \(rest[0])"))
            }
            var rawID: UInt64?
            if let text = options["--raw-id"] {
                guard let value = parseRawID(text) else {
                    return .failure(CLIUsageError(message: "--raw-id must be 1 to 16 hex digits"))
                }
                rawID = value
            }
            return .success(.cid(host: HostValidator.normalized(rest[0]), rawID: rawID, json: json))

        case "ban":
            if let error = allow(["--cid", "--timeout"]) { return .failure(error) }
            guard rest.count == 1 else { return .failure(CLIUsageError(message: "ban needs exactly one <host:port>")) }
            guard let target = CLIHostPort.parse(rest[0]) else {
                return .failure(CLIUsageError(message: "invalid <host:port>: \(rest[0])"))
            }
            var cid: String?
            if let text = options["--cid"] {
                guard let value = parseCID(text) else { return .failure(CLIUsageError(message: "--cid must be 32 hex digits")) }
                cid = value
            }
            var timeout = defaultTimeout
            if let text = options["--timeout"] {
                guard let value = TimeInterval(text), value.isFinite, value > 0, value <= maxTimeout else {
                    return .failure(CLIUsageError(message: "--timeout must be a number of seconds between 0 and 30"))
                }
                timeout = value
            }
            return .success(.ban(host: target.host, port: target.port, cid: cid, json: json, timeout: timeout,
                                 recordMetrics: !flags.contains("--no-metrics")))

        case "status":
            if let error = allow([]) { return .failure(error) }
            guard rest.isEmpty else { return .failure(CLIUsageError(message: "status takes no arguments")) }
            return .success(.status(json: json))

        case "update":
            if let error = allow(["--app"]) { return .failure(error) }
            guard rest.isEmpty else { return .failure(CLIUsageError(message: "update takes no arguments")) }
            let check = flags.contains("--check")
            let install = flags.contains("--install")
            guard check != install else { return .failure(CLIUsageError(message: "update needs --check or --install")) }
            if check {
                if flags.contains("--yes") { return .failure(CLIUsageError(message: "--yes is only valid with --install")) }
                if options["--app"] != nil { return .failure(CLIUsageError(message: "--app is only valid with --install")) }
                return .success(.update(CLIUpdateOptions(mode: .check, json: json)))
            }
            var app: String?
            if let path = options["--app"] {
                guard !path.trimmingCharacters(in: .whitespaces).isEmpty else {
                    return .failure(CLIUsageError(message: "--app needs a path"))
                }
                app = path
            }
            return .success(.update(CLIUpdateOptions(mode: .install, json: json, yes: flags.contains("--yes"), app: app)))

        case "backup", "diagnostics":
            if let error = allow(["--out"]) { return .failure(error) }
            guard rest.isEmpty else { return .failure(CLIUsageError(message: "\(command) takes no arguments")) }
            var out: String?
            if let path = options["--out"] {
                guard !path.trimmingCharacters(in: .whitespaces).isEmpty else {
                    return .failure(CLIUsageError(message: "--out needs a path"))
                }
                out = path
            }
            return .success(command == "backup" ? .backup(out: out, json: json) : .diagnostics(out: out, json: json))

        case "restore":
            if let error = allow([]) { return .failure(error) }
            guard rest.count == 1, !rest[0].trimmingCharacters(in: .whitespaces).isEmpty else {
                return .failure(CLIUsageError(message: "restore needs exactly one <zip>"))
            }
            return .success(.restore(path: rest[0], yes: flags.contains("--yes"), json: json))

        case "servers":
            return parseServers(Array(rest), options: options, flags: flags, json: json)

        case "diagnose", "trend", "report":
            return parseDiagnosis(command, rest, options: options, flags: flags, json: json)

        case "engine":
            return parseEngine(rest, options: options, flags: flags, json: json)

        case "route":
            if let error = allow(["--rounds"]) { return .failure(error) }
            guard rest.count == 1, let target = CLIHostPort.parse(rest[0]) else {
                return .failure(CLIUsageError(message: "route needs exactly one <host[:port]>"))
            }
            var rounds = RouteTestRequest.defaultRounds
            if let text = options["--rounds"] {
                guard let value = Int(text), RouteTestRequest.roundChoices.contains(value) else {
                    return .failure(CLIUsageError(message: "--rounds must be 1 to 5"))
                }
                rounds = value
            }
            return .success(.route(host: target.host, rounds: rounds, asn: flags.contains("--asn"), json: json))

        case "owner":
            return parseOwner(Array(rest), options: options, flags: flags, json: json)

        case "cfg":
            return parseCfg(Array(rest), options: options, flags: flags, json: json)

        case "maprules":
            return parseMapRules(Array(rest), options: options, flags: flags, json: json)

        case "wait":
            if let error = allow(["--slots", "--timeout", "--interval"]) { return .failure(error) }
            guard rest.count == 1, let target = CLIHostPort.parse(rest[0]) else {
                return .failure(CLIUsageError(message: "wait needs exactly one <host[:port]>"))
            }
            var settings = SlotWaitSettings()
            if let text = options["--slots"] {
                guard let value = Int(text), SlotWaitSettings.slotRange.contains(value) else {
                    return .failure(CLIUsageError(message: "--slots must be 1 to 4"))
                }
                settings.slots = value
            }
            if let text = options["--timeout"] {
                guard let value = SlotWaitTimeout(cliName: text) else {
                    return .failure(CLIUsageError(message: "--timeout must be 15m, 30m, 1h or 2h"))
                }
                settings.timeout = value
            }
            if let text = options["--interval"] {
                guard let value = Int(text), SlotWaitSettings.intervalRange.contains(value) else {
                    return .failure(CLIUsageError(message: "--interval must be 5 to 30"))
                }
                settings.interval = value
            }
            settings.countBots = flags.contains("--count-bots")
            return .success(.wait(host: target.host, port: target.port, settings: settings, json: json))

        case "quality":
            if let error = allow(["--duration"]) { return .failure(error) }
            guard rest.count == 1, let target = CLIHostPort.parse(rest[0]) else {
                return .failure(CLIUsageError(message: "quality needs exactly one <host[:port]>"))
            }
            var duration = QualityTestRequest.defaultDuration
            if let text = options["--duration"] {
                guard let value = Int(text), QualityTestRequest.durations.contains(value) else {
                    return .failure(CLIUsageError(message: "--duration must be 15, 30 or 60"))
                }
                duration = value
            }
            return .success(.quality(host: target.host, port: target.port, duration: duration,
                                     includeICMP: !flags.contains("--no-icmp"), json: json))

        case "join":
            if let error = allow(["--server", "--identity"]) { return .failure(error) }
            guard rest.isEmpty else { return .failure(CLIUsageError(message: "join takes no arguments (use --server)")) }
            guard let text = options["--server"], let target = CLIHostPort.parse(text) else {
                return .failure(CLIUsageError(message: options["--server"].map { "invalid --server: \($0)" }
                                              ?? "join needs --server <host:port>"))
            }
            var identity = JoinIdentity.standard
            if let name = options["--identity"] {
                guard let parsed = JoinIdentity(cliName: name) else {
                    return .failure(CLIUsageError(message: "--identity must be standard or steam-auth"))
                }
                identity = parsed
            }
            return .success(.join(host: target.host, port: target.port, identity: identity, yes: flags.contains("--yes"),
                                  json: json))

        default:
            return .failure(CLIUsageError(message: "unknown command \(command)"))
        }
    }

    /// `servers list | add <host:port> [--label] [--group] [--watch] | remove <host:port|index> [--yes]`.
    private static func parseServers(_ rest: [String], options: [String: String], flags: Set<String>,
                                     json: Bool) -> Result<CLICommand, CLIUsageError> {
        guard let action = rest.first else {
            return .failure(CLIUsageError(message: "servers needs list, add, remove, refresh, auto-refresh, refresh-country or gt"))
        }
        let arguments = Array(rest.dropFirst())
        func allow(_ allowed: Set<String>) -> CLIUsageError? {
            options.keys.first { !allowed.contains($0) }
                .map { CLIUsageError(message: "\($0) is not valid for servers \(action)") }
        }
        let yes = flags.contains("--yes")
        let watch = flags.contains("--watch")
        let noCountry = flags.contains("--no-country")
        let all = flags.contains("--all")
        let refresh = flags.contains("--refresh")
        if refresh, action != "gt" { return .failure(CLIUsageError(message: "--refresh is only valid for servers gt")) }
        if noCountry, action != "add" { return .failure(CLIUsageError(message: "--no-country is only valid for servers add")) }
        if all, !["refresh-country", "refresh"].contains(action) {
            return .failure(CLIUsageError(message: "--all is only valid for servers refresh-country and servers refresh"))
        }
        if flags.contains("--watched"), action != "refresh" {
            return .failure(CLIUsageError(message: "--watched is only valid for servers refresh"))
        }
        switch action {
        case "list":
            if let error = allow([]) { return .failure(error) }
            if yes || watch { return .failure(CLIUsageError(message: "servers list takes no --yes or --watch")) }
            guard arguments.isEmpty else { return .failure(CLIUsageError(message: "servers list takes no arguments")) }
            return .success(.serversList(json: json))
        case "add":
            if let error = allow(["--label", "--group"]) { return .failure(error) }
            if yes { return .failure(CLIUsageError(message: "--yes is only valid for servers remove")) }
            guard arguments.count == 1, !arguments[0].trimmingCharacters(in: .whitespaces).isEmpty else {
                return .failure(CLIUsageError(message: "servers add needs exactly one <host:port>"))
            }
            func value(_ name: String) -> String? {
                options[name].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
            }
            return .success(.serversAdd(entry: arguments[0], label: value("--label"), group: value("--group"), watch: watch,
                                        json: json, noCountry: noCountry))
        case "refresh":
            if let error = allow([]) { return .failure(error) }
            if yes || watch { return .failure(CLIUsageError(message: "servers refresh takes no --yes or --watch")) }
            guard arguments.isEmpty else { return .failure(CLIUsageError(message: "servers refresh takes no arguments")) }
            if all, flags.contains("--watched") {
                return .failure(CLIUsageError(message: "use either --all or --watched"))
            }
            return .success(.serversRefresh(watchedOnly: flags.contains("--watched"), json: json))
        case "auto-refresh":
            if let error = allow(["--minutes"]) { return .failure(error) }
            if yes || watch { return .failure(CLIUsageError(message: "servers auto-refresh takes no --yes or --watch")) }
            var enable: Bool?
            if let word = arguments.first {
                guard arguments.count == 1, ["on", "off"].contains(word) else {
                    return .failure(CLIUsageError(message: "servers auto-refresh takes on or off"))
                }
                enable = word == "on"
            }
            var minutes: Int?
            if let text = options["--minutes"] {
                guard let value = Int(text), AutoRefreshSchedule.allowedMinutes.contains(value) else {
                    return .failure(CLIUsageError(message: "--minutes must be one of "
                        + AutoRefreshSchedule.allowedMinutes.map(String.init).joined(separator: ", ")))
                }
                minutes = value
            }
            return .success(.serversAutoRefresh(enable: enable, minutes: minutes, json: json))
        case "gt":
            if let error = allow([]) { return .failure(error) }
            if yes || watch { return .failure(CLIUsageError(message: "servers gt takes no --yes or --watch")) }
            guard arguments.count == 1, !arguments[0].trimmingCharacters(in: .whitespaces).isEmpty else {
                return .failure(CLIUsageError(message: "servers gt needs exactly one <host:port|index>"))
            }
            return .success(.serversGameTracker(target: arguments[0], refresh: refresh, json: json))
        case "refresh-country":
            if let error = allow([]) { return .failure(error) }
            if yes || watch { return .failure(CLIUsageError(message: "servers refresh-country takes no --yes or --watch")) }
            if all {
                guard arguments.isEmpty else {
                    return .failure(CLIUsageError(message: "servers refresh-country --all takes no <host:port|index>"))
                }
                return .success(.serversRefreshCountry(target: nil, all: true, json: json))
            }
            guard arguments.count == 1, !arguments[0].trimmingCharacters(in: .whitespaces).isEmpty else {
                return .failure(CLIUsageError(message: "servers refresh-country needs exactly one <host:port|index> or --all"))
            }
            return .success(.serversRefreshCountry(target: arguments[0], all: false, json: json))
        case "remove":
            if let error = allow([]) { return .failure(error) }
            if watch { return .failure(CLIUsageError(message: "--watch is only valid for servers add")) }
            guard arguments.count == 1, !arguments[0].trimmingCharacters(in: .whitespaces).isEmpty else {
                return .failure(CLIUsageError(message: "servers remove needs exactly one <host:port|index>"))
            }
            return .success(.serversRemove(target: arguments[0], yes: yes, json: json))
        default:
            return .failure(CLIUsageError(message: "unknown servers action \(action) (list, add, remove, refresh, auto-refresh, refresh-country or gt)"))
        }
    }

    /// §74 `engine status | install-compatible [--yes] | backups | backups delete --confirm <code>`.
    private static func parseEngine(_ rest: [String], options: [String: String], flags: Set<String>,
                                    json: Bool) -> Result<CLICommand, CLIUsageError> {
        guard let action = rest.first else {
            return .failure(CLIUsageError(message: "engine needs status, install-compatible or backups"))
        }
        let arguments = Array(rest.dropFirst())
        let yes = flags.contains("--yes")
        let confirm = options["--confirm"]
        if let name = options.keys.first(where: { $0 != "--confirm" }) {
            return .failure(CLIUsageError(message: "\(name) is not valid for engine \(action)"))
        }
        if yes, action != "install-compatible" {
            return .failure(CLIUsageError(message: "--yes is only valid for engine install-compatible"))
        }
        switch action {
        case "status", "install-compatible":
            guard arguments.isEmpty else { return .failure(CLIUsageError(message: "engine \(action) takes no arguments")) }
            if confirm != nil { return .failure(CLIUsageError(message: "--confirm is only valid for engine backups delete")) }
            return .success(action == "status" ? .engineStatus(json: json) : .engineInstall(yes: yes, json: json))
        case "backups":
            if arguments.isEmpty {
                if confirm != nil {
                    return .failure(CLIUsageError(message: "--confirm is only valid for engine backups delete"))
                }
                return .success(.engineBackups(json: json))
            }
            guard arguments == ["delete"] else {
                return .failure(CLIUsageError(message: "engine backups takes no arguments or delete --confirm <code>"))
            }
            guard let code = confirm?.trimmingCharacters(in: .whitespaces), !code.isEmpty else {
                return .failure(CLIUsageError(message: "engine backups delete needs --confirm <code> (from engine backups)"))
            }
            return .success(.engineBackupsDelete(confirm: code, json: json))
        default:
            return .failure(CLIUsageError(message: "unknown engine action \(action) (status, install-compatible or backups)"))
        }
    }

    /// §67.1 `diagnose <host:port|index> [--timeout] [--json] [--fail-on-ban]`,
    /// `trend <host:port|index> [--days] [--json]`, `report <host:port|index> [--days] [--unmasked] [--out <path>|-]`.
    private static func parseDiagnosis(_ command: String, _ rest: [String], options: [String: String], flags: Set<String>,
                                       json: Bool) -> Result<CLICommand, CLIUsageError> {
        if command == "diagnose", flags.contains("--macos-identity") {
            if flags.contains("--confirm") {
                return .failure(CLIUsageError(message: "--confirm is not valid with --macos-identity"))
            }
            if let name = options.keys.first {
                return .failure(CLIUsageError(message: "\(name) is not valid for diagnose --macos-identity"))
            }
            if flags.contains("--fail-on-ban") {
                return .failure(CLIUsageError(message: "--fail-on-ban is not valid with --macos-identity"))
            }
            guard rest.isEmpty else {
                return .failure(CLIUsageError(message: "diagnose --macos-identity takes no <host:port|index>"))
            }
            return .success(.diagnoseMacIdentity(json: json))
        }
        // §93.6 `report <host[:port]> [--source …] [--format …] [--lang …] [--full-ip]` prints the Discord-ready report; a plain
        // `report` (or one with `--days` / `--out` / `--unmasked`) stays the §67 diagnosis report.
        if command == "report", options.keys.contains(where: { ["--source", "--format", "--lang"].contains($0) }) || flags.contains("--full-ip") {
            if let name = options.keys.first(where: { !["--source", "--format", "--lang"].contains($0) }) {
                return .failure(CLIUsageError(message: "\(name) is not valid for the Discord report"))
            }
            if flags.contains("--unmasked") { return .failure(CLIUsageError(message: "use --full-ip for the Discord report")) }
            if json { return .failure(CLIUsageError(message: "--json is not valid for report")) }
            guard rest.count == 1, !rest[0].trimmingCharacters(in: .whitespaces).isEmpty else {
                return .failure(CLIUsageError(message: "report needs exactly one <host[:port]>"))
            }
            let target = rest[0].trimmingCharacters(in: .whitespaces)
            guard CLIServerTarget.isIndex(target) || CLIHostPort.parse(target) != nil else {
                return .failure(CLIUsageError(message: "invalid <host[:port]>: \(rest[0])"))
            }
            var report = DiscordReportOptions()
            if let text = options["--source"] {
                guard let value = ReportSource(rawValue: text) else { return .failure(CLIUsageError(message: "--source must be ban, diagnose, quality, route or all")) }
                report.source = value
            }
            if let text = options["--format"] {
                guard let value = ReportFormat(rawValue: text) else { return .failure(CLIUsageError(message: "--format must be discord or text")) }
                report.format = value
            }
            if let text = options["--lang"] {
                guard let value = ReportLanguage(rawValue: text) else { return .failure(CLIUsageError(message: "--lang must be en or app")) }
                report.language = value
            }
            report.fullIP = flags.contains("--full-ip")
            return .success(.discordReport(target: target, options: report))
        }
        let allowed: Set<String> = command == "diagnose" ? ["--timeout"] : command == "trend" ? ["--days"] : ["--days", "--out"]
        if let name = options.keys.first(where: { !allowed.contains($0) }) {
            return .failure(CLIUsageError(message: "\(name) is not valid for \(command)"))
        }
        if command == "report", json { return .failure(CLIUsageError(message: "--json is not valid for report")) }
        guard rest.count == 1, !rest[0].trimmingCharacters(in: .whitespaces).isEmpty else {
            return .failure(CLIUsageError(message: "\(command) needs exactly one <host:port|index>"))
        }
        let target = rest[0].trimmingCharacters(in: .whitespaces)
        guard CLIServerTarget.isIndex(target) || CLIHostPort.parse(target) != nil else {
            return .failure(CLIUsageError(message: "invalid <host:port|index>: \(rest[0])"))
        }
        var window = DiagnosisTrendWindow.default
        if let text = options["--days"] {
            guard let value = CLIDays.parse(text) else { return .failure(CLIUsageError(message: "--days must be 7, 30 or all")) }
            window = value
        }
        switch command {
        case "diagnose":
            var timeout = ConnectionDiagnoser.stepTimeout
            if let text = options["--timeout"] {
                guard let value = TimeInterval(text), value.isFinite, value > 0, value <= maxTimeout else {
                    return .failure(CLIUsageError(message: "--timeout must be a number of seconds between 0 and 30"))
                }
                timeout = value
            }
            return .success(.diagnose(target: target, timeout: timeout, json: json, failOnBan: flags.contains("--fail-on-ban"),
                                      confirm: flags.contains("--confirm")))
        case "trend":
            return .success(.trend(target: target, window: window, json: json))
        default:
            var out: String?
            if let path = options["--out"] {
                guard !path.trimmingCharacters(in: .whitespaces).isEmpty else {
                    return .failure(CLIUsageError(message: "--out needs a path or -"))
                }
                out = path
            }
            return .success(.report(target: target, window: window, unmasked: flags.contains("--unmasked"), out: out))
        }
    }

    /// 1–16 hex digits, optional `0x`.
    static func parseRawID(_ text: String) -> UInt64? {
        var digits = text.trimmingCharacters(in: .whitespaces)
        if digits.lowercased().hasPrefix("0x") { digits = String(digits.dropFirst(2)) }
        guard (1...16).contains(digits.count), digits.allSatisfy(\.isHexDigit) else { return nil }
        return UInt64(digits, radix: 16)
    }

    /// 32 hex digits → lowercase.
    static func parseCID(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespaces)
        guard value.count == 32, value.allSatisfy(\.isHexDigit) else { return nil }
        return value.lowercased()
    }

    private static func isNegativeNumber(_ text: String) -> Bool {
        Double(text) != nil
    }
}

/// `host:port`, `[ipv6]:port`, or a bare host / IPv6 address (port 27015).
enum CLIHostPort {
    static func parse(_ text: String) -> (host: String, port: Int)? {
        let value = text.trimmingCharacters(in: .whitespaces)
        var host = value
        var portText: String?
        if value.hasPrefix("[") {
            guard let close = value.firstIndex(of: "]") else { return nil }
            host = String(value[value.index(after: value.startIndex)..<close])
            let rest = value[value.index(after: close)...]
            if !rest.isEmpty {
                guard rest.hasPrefix(":") else { return nil }
                portText = String(rest.dropFirst())
            }
            guard case .address(.ipv6)? = HostValidator.classify(host) else { return nil }
        } else if value.filter({ $0 == ":" }).count == 1, let colon = value.firstIndex(of: ":") {
            host = String(value[..<colon])
            portText = String(value[value.index(after: colon)...])
        }
        var port = ServerEntry.defaultPort
        if let portText {
            guard !portText.isEmpty, portText.allSatisfy(\.isASCII), portText.allSatisfy(\.isNumber),
                  let parsed = Int(portText), HostValidator.isValidPort(parsed) else { return nil }
            port = parsed
        }
        guard HostValidator.classify(host) != nil else { return nil }
        return (HostValidator.normalized(host), port)
    }
}

// MARK: - Running

enum CLIRunner {
    static let usage = """
    usage: playeridentityctl <command> [options]

    commands:
      cid <ip> [--raw-id <hex>] [--json]                     CID for a server address
      ban <host:port> [--cid <hex>] [--json] [--timeout 4] [--no-metrics]
                                                             ban check of one server; an answering
                                                             server adds a sample to metrics.jsonl
      status [--json]                                        summary of the saved record
      update --check [--json]                                is a newer stable release on GitHub?
      update --install [--yes] [--app <path>] [--json]       download, verify and replace the app
                                                             (default: the app containing this tool);
                                                             asks y/N unless --yes; does not relaunch it
      backup [--out <path>] [--json]                         full data backup (ZIP); default
                                                             ~/Documents/playeridentity-backup-<time>.zip
      restore <zip> [--yes] [--json]                         validate a backup, back up the current data
                                                             (backups/pre-restore-*.zip), then restore it
      servers list [--json]                                  servers of the saved record (with index)
      servers add <host:port> [--label <text>] [--group <name>] [--watch] [--no-country] [--json]
                                                             add a server to the saved record; its country is
                                                             looked up at gametracker.com unless --no-country
      servers remove <host:port|index> [--yes] [--json]      remove a server from the saved record
      quality <host[:port]> [--duration 15|30|60] [--no-icmp] [--json]
                                                             connection quality test: loss, jitter and delay of the
                                                             local network (gateway ICMP), the path (server ICMP)
                                                             and the server (A2S_INFO), 2 probes per second per
                                                             layer; exit 0 good, 10 fair, 11 poor, 3 not measurable
      report <host[:port]> [--source ban|diagnose|quality|route|all] [--format discord|text] [--lang en|app] [--full-ip]
                                                             prints a short, redacted report for the server admin
                                                             (Discord Markdown or plain text, split at 2000 characters;
                                                             public IP masked unless --full-ip); never sends anything.
                                                             With --source/--format/--lang/--full-ip this is the Discord
                                                             report; without them `report` is the diagnosis report above
      owner status [--server <host[:port]|index>] [--json]   uptime (24 h, 7 d, 30 d, 90 d) of the servers marked "My server"
      owner incidents [--days N] [--server …] [--json]       outages of the last N days (default 30)
      owner export --format csv|json|html --out <path> [--server …] [--hide-address]
                                                             csv: 5-minute summaries; json: uptime, outages, summaries;
                                                             html: status.html + status.json (one file, no external
                                                             requests; <path> is a folder or ends in .html). Reads the
                                                             owner files only; owner mode itself runs in the app (menu bar mode)
      cfg snapshot | list | diff <a> [<b>] | restore <id> [--keys k1,k2] --yes | sets list | sets apply <name> --yes [--json]
                                                             config.cfg / userconfig.cfg / autoexec.cfg backups, diffs,
                                                             restore and config sets; without --yes a write command only
                                                             previews; exit 5 while the game runs; rcon_password is
                                                             always shown as ••••
      cfg check [--server host:port] [--json]
                                                             config health check (rate, cl_updaterate, cl_cmdrate,
                                                             ex_interp, cl_cmdbackup, fps_max, cl_dlmax); reads only;
                                                             exit 0 no suggestion, 13 suggestions
      maprules list [--json]
      maprules add (--server <host[:port]> | --all-watched) --maps <a,b,de_*> [--min-players 0..64] [--min-free-slots 0..4] [--json]
      maprules remove <id> [--json]
                                                             map rules (map-rules.json): which maps notify you, per
                                                             watched server or for all watched servers; the running
                                                             app picks the file up at its next check
      wait <host[:port]> [--slots 1..4] [--timeout 15m|30m|1h|2h] [--interval 5..30] [--count-bots] [--json]
                                                             waits for a free slot on a full server (A2S_INFO every
                                                             10 s); exit 0 a slot is free, 3 time is up, 4 the server
                                                             does not answer. It never starts the game.
      route <host[:port]> [--rounds 1..5] [--asn] [--json]
                                                             route test: where along the way delay or loss starts
                                                             (traceroute -n, 3 rounds, 120 s at most); --asn asks
                                                             Team Cymru's DNS for the network owner of public stops;
                                                             exit 0 no problem, 12 persistent loss or delay jump,
                                                             3 traceroute could not be run
      servers refresh [--all|--watched] [--json]             light refresh now: players, map and ping (A2S_INFO)
                                                             and the ban check of the saved servers
      servers auto-refresh [on|off] [--minutes N]            read or set the app's auto refresh (minutes: 1, 2,
                                                             5, 10, 15, 30, 60); the open app uses it next round
      servers gt <host:port|index> [--refresh] [--json]      GameTracker facts (rank, last scan, players, bots,
                                                             monthly average, server manager, clan); cached
                                                             7 days, --refresh asks again
      servers refresh-country <host:port|index> [--json]     look up the country again (ignores the cache);
      servers refresh-country --all [--json]                 --all: every server; lookup setting must be on
      diagnostics [--out <path>] [--json]                    redacted diagnostics ZIP; default
                                                             ~/Documents/PlayerIdentity-diagnostics-<time>.zip
      diagnose <host:port|index> [--timeout 5] [--json] [--fail-on-ban] [--confirm]
                                                             connection diagnosis (DNS, A2S_INFO,
                                                             getchallenge, connect 49, engine log);
                                                             --timeout per step (total 4x); adds a
                                                             line to history.jsonl; on a GoldSrc 48
                                                             server the CID is not used and the
                                                             GoldSrc connect 48 probe is sent only
                                                             with --confirm
      diagnose --macos-identity [--json]                     macOS hardware identity health: static
                                                             hardware-identity indicators of the engine,
                                                             is the raw identity zero (read-only;
                                                             uniqueness not verified; raw ID and full
                                                             CID never printed)
      engine status [--json]                                 compatible engine install: is it offered,
                                                             engine process state, backups (offline)
      engine install-compatible [--yes] [--json]             install the official Xash3D-FWGS build over
                                                             an unsupported engine (backup + atomic swap +
                                                             rollback); asks y/N with the CID warning,
                                                             without a terminal needs --yes; the CID may
                                                             change; never opens the engine
      engine backups [--json]                                engine backups (newest 3 kept) and the code
                                                             to delete the older ones
      engine backups delete --confirm <code> [--json]        delete the older engine backups
      trend <host:port|index> [--days 7|30|all] [--json]     diagnosis trend from the history
      report <host:port|index> [--days 7|30|all] [--unmasked] [--out <path>|-]
                                                             Markdown report of the last diagnosis
                                                             (CID and IP masked unless --unmasked;
                                                             engine log read now); default
                                                             ~/Documents/playeridentity-diagnose-<host>-<time>.md,
                                                             --out - prints it
      join --server <host:port> [--identity standard|steam-auth] [--yes] [--json]
                                                             open the game and connect; steam-auth uses a
                                                             running local Steam broker (set its path in
                                                             Settings), asks y/N about reporting your
                                                             SteamID unless --yes, never starts the broker
      --version                                              print the version

    exit codes: 0 ok, 1 usage error, 2 network or resolution error, 3 banned
      update: 0 up to date or installed, 1 usage error or not confirmed, 2 network, download or
              verification error, 3 no update to install, 4 update available (--check)
      backup, restore, servers, diagnostics: 0 ok, 1 usage error or not confirmed, 2 validation or
              write error, 3 not found (no data, no record, no such server, already added)
      diagnose, trend, report: 0 ok (a ban verdict too), 1 usage error, 2 network, validation or write
              error, 3 not found (no such index, no record for an index, no diagnosis to report),
              4 ban verdict with diagnose --fail-on-ban
      diagnose --macos-identity: 0 supported, 1 unsupported (or usage error), 2 unknown (also a rejected
              engine override, even when the default engine passes), 3 unexpected error
      engine install-compatible: 0 installed (identity verification pending), 1 usage error or no --yes
              without a terminal, 2 failed (nothing changed, engine running, or rollbackIncomplete: critical),
              3 cancelled, declined or rolled back, 4 not offered (not unsupported, Intel Mac)
      engine status, engine backups: 0 ok, 1 usage error, 2 read or delete error (also a partial deletion)
      join: 0 launched, 1 usage error, broker not configured or not confirmed, 2 launch, resolution or broker error
    restore and servers remove ask y/N on a terminal; without one they need --yes.
    servers add/remove edit profile.json (a copy is kept as profile.json.appbak-<time>); a running app
    keeps its own list until it is reopened.
    environment: PLAYERIDENTITYCTL_SNAPSHOT=<path> reads another profile.json (status, servers,
      diagnose, trend, report; history.jsonl next to it); PLAYERIDENTITYCTL_ENGINE_APP=<path> checks
      another Xash3D .app with diagnose --macos-identity (default /Applications/Xash3D-FWGS.app);
      PLAYERIDENTITYCTL_IDENTITY_HOME=<folder> reads the .xash_id files of another folder (calibration)

    """

    static func run(arguments: [String], context: CLIContext) async -> CLIResult {
        let command: CLICommand
        switch CLIParser.parse(arguments) {
        case .success(let parsed): command = parsed
        case .failure(let error):
            return CLIResult(exitCode: CLIExit.usage, stdout: "", stderr: "playeridentityctl: \(error.message)\n\n" + usage)
        }
        switch command {
        case .help:
            return CLIResult(exitCode: CLIExit.ok, stdout: usage, stderr: "")
        case .version(let json):
            if json {
                return success(json: ["schemaVersion": CLIContext.jsonSchemaVersion, "command": "version",
                                      "version": context.version, "build": context.build])
            }
            return CLIResult(exitCode: CLIExit.ok, stdout: "playeridentityctl \(context.version) (\(context.build))\n", stderr: "")
        case .cid(let host, let rawID, let json):
            return await cid(host: host, rawID: rawID, json: json, context: context)
        case .ban(let host, let port, let cid, let json, let timeout, let recordMetrics):
            return await ban(host: host, port: port, cid: cid, json: json, timeout: timeout, recordMetrics: recordMetrics,
                             context: context)
        case .status(let json):
            return status(json: json, context: context)
        case .update(let options):
            return await update(options, context: context)
        case .backup(let out, let json):
            return backup(out: out, json: json, context: context)
        case .restore(let path, let yes, let json):
            return restore(path: path, yes: yes, json: json, context: context)
        case .serversList(let json):
            return serversList(json: json, context: context)
        case .serversAdd(let entry, let label, let group, let watch, let json, let noCountry):
            return await serversAdd(entry: entry, label: label, group: group, watch: watch, json: json,
                                    noCountry: noCountry, context: context)
        case .owner(let command, let json):
            return await owner(command, json: json, context: context)
        case .discordReport(let target, let options):
            return await discordReport(target: target, options: options, context: context)
        case .cfg(let command, let json):
            return await cfg(command, json: json, context: context)
        case .mapRules(let command, let json):
            return mapRules(command, json: json, context: context)
        case .wait(let host, let port, let settings, let json):
            return await wait(host: host, port: port, settings: settings, json: json, context: context)
        case .route(let host, let rounds, let asn, let json):
            return await route(host: host, rounds: rounds, asn: asn, json: json, context: context)
        case .quality(let host, let port, let duration, let includeICMP, let json):
            return await quality(host: host, port: port, duration: duration, includeICMP: includeICMP, json: json,
                                 context: context)
        case .serversRefresh(let watchedOnly, let json):
            return await serversRefresh(watchedOnly: watchedOnly, json: json, context: context)
        case .serversAutoRefresh(let enable, let minutes, let json):
            return serversAutoRefresh(enable: enable, minutes: minutes, json: json, context: context)
        case .serversGameTracker(let target, let refresh, let json):
            return await serversGameTracker(target: target, refresh: refresh, json: json, context: context)
        case .serversRefreshCountry(let target, let all, let json):
            return await serversRefreshCountry(target: target, all: all, json: json, context: context)
        case .serversRemove(let target, let yes, let json):
            return serversRemove(target: target, yes: yes, json: json, context: context)
        case .diagnostics(let out, let json):
            return diagnostics(out: out, json: json, context: context)
        case .diagnose(let target, let timeout, let json, let failOnBan, let confirm):
            return await diagnose(target: target, timeout: timeout, json: json, failOnBan: failOnBan, confirm: confirm,
                                  context: context)
        case .trend(let target, let window, let json):
            return await trend(target: target, window: window, json: json, context: context)
        case .report(let target, let window, let unmasked, let out):
            return await report(target: target, window: window, unmasked: unmasked, out: out, context: context)
        case .diagnoseMacIdentity(let json):
            return await diagnoseMacIdentity(json: json, context: context)
        case .engineStatus(let json):
            return await engineStatus(json: json, context: context)
        case .engineInstall(let yes, let json):
            return await engineInstallCompatible(yes: yes, json: json, context: context)
        case .engineBackups(let json):
            return engineBackups(json: json, context: context)
        case .engineBackupsDelete(let code, let json):
            return engineBackupsDelete(confirm: code, json: json, context: context)
        case .join(let host, let port, let identity, let yes, let json):
            return await join(host: host, port: port, identity: identity, yes: yes, json: json, context: context)
        }
    }

    // MARK: cid

    private static func cid(host: String, rawID: UInt64?, json: Bool, context: CLIContext) async -> CLIResult {
        let identity = rawID.map { (value: $0, source: "argument") }
            ?? localRawID(context: context).map { (value: $0, source: "identityFile") }
        guard let identity else {
            return failure("identityMissing", "no identity file found (~/.config/.xash_id); pass --raw-id <hex>",
                           command: "cid", json: json)
        }
        let address: ServerAddress
        switch await resolve(host, context: context) {
        case .success(let resolved): address = resolved
        case .failure(let error): return resolutionFailure(error, host: host, command: "cid", json: json)
        }
        let cid = CIDCalculator.cid(rawID: identity.value, address: address)
        guard json else { return CLIResult(exitCode: CLIExit.ok, stdout: cid + "\n", stderr: "") }
        return success(json: ["schemaVersion": CLIContext.jsonSchemaVersion, "command": "cid", "host": host,
                              "address": address.text ?? host, "rawID": HexID.format(identity.value),
                              "rawIDSource": identity.source, "cid": cid])
    }

    // MARK: ban

    private static func ban(host: String, port: Int, cid: String?, json: Bool, timeout: TimeInterval,
                            recordMetrics: Bool, context: CLIContext) async -> CLIResult {
        let address: ServerAddress
        switch await resolve(host, context: context) {
        case .success(let resolved): address = resolved
        case .failure(let error): return resolutionFailure(error, host: host, command: "ban", json: json)
        }
        let snapshot = SnapshotStore(fileURL: context.snapshotURL).load().snapshot
        let name = snapshot.map(\.displayName).flatMap { $0.isEmpty ? nil : $0 } ?? "player"
        // §75.3: the saved server's decided protocol; a known GoldSrc 48 server never gets a CID computed.
        let normalized = HostValidator.normalized(host)
        let knownProtocol = snapshot?.servers.first { HostValidator.normalized($0.host) == normalized && $0.port == port }
            .map(StatusEvaluator.protocolOf) ?? .unknown
        var request = BanCheckRequest(serverID: UUID(), host: host, port: port,
                                      endpoint: UDPEndpoint(address: address, port: UInt16(port)),
                                      cid: knownProtocol == .goldsrc48 ? nil : cid, name: name)
        request.knownProtocol = knownProtocol
        // The raw identity is only read here; the CID is derived in the check only if its A2S reply proves Source 49.
        if cid == nil { request.rawID = localRawID(context: context) }
        let checker = BanChecker(transport: context.udpTransport, now: context.now, stepTimeout: timeout)
        let check: BanCheck
        do {
            check = try await checker.check(request)
        } catch {
            return failure("cancelled", "ban check cancelled", command: "ban", json: json, code: CLIExit.network)
        }
        if recordMetrics { recordSample(check, host: host, port: port, snapshot: snapshot, context: context) }
        let banned = check.status == .ipBanned || check.status == .cidBanned || check.status == .goldSrcBanned
        let exitCode = banned ? CLIExit.banned : check.status == .unreachable ? CLIExit.network : CLIExit.ok
        let target = endpointText(address: address, host: host, port: port)
        // §75.3: the CID exists only for a proven Source 49 server (the one step (c) sent); otherwise `null`.
        var serverProtocol = check.info?.serverProtocol ?? .unknown
        if serverProtocol == .unknown { serverProtocol = StatusEvaluator.protocolOf(ServerEntry(label: "", host: host,
                                                                                                banCheck: check)) }
        if serverProtocol == .unknown { serverProtocol = knownProtocol }
        // Printed only when the real-CID packet was answered (the capability probe never carries it).
        let usedCID = serverProtocol == .source49 && [.cidOk, .cidBanned].contains(check.status) ? request.sourceCID : nil
        if json {
            var object: [String: Any] = [
                "schemaVersion": CLIContext.jsonSchemaVersion, "command": "ban", "host": host, "port": port,
                "address": address.text ?? host, "cid": usedCID ?? NSNull(), "status": check.status.rawValue,
                "protocol": serverProtocol.rawValue,
                "cidApplicable": serverProtocol.cidApplicable.map { $0 as Any } ?? NSNull(),
                // §75.13: a GoldSrc 48 server (decided now or known) can never read as "not banned" (`null`).
                // §75.3 (v5.4.6): an undecided CID check (`cidUnknown`) is not "not banned" either.
                "banned": (serverProtocol == .goldsrc48 || check.status == .cidUnknown) && !banned ? NSNull() : banned as Any,
                "detail": check.detail,
                "checkedAt": iso(check.checkedAt),
                "server": NSNull(),
            ]
            if let info = check.info, !info.isEmpty {
                object["server"] = ["name": info.name ?? NSNull(), "map": info.map ?? NSNull(),
                                    "players": info.players ?? NSNull(), "maxPlayers": info.maxPlayers ?? NSNull(),
                                    "pingMillis": info.pingMillis ?? NSNull()] as [String: Any]
            }
            return CLIResult(exitCode: exitCode, stdout: CLIJSON.string(object), stderr: "")
        }
        var lines = ["\(target) \(check.status.rawValue)", "detail: \(check.detail)"]
        if usedCID == nil {
            lines.append(serverProtocol == .goldsrc48 ? "cid: none (GoldSrc 48 server: the CID is not used)"
                                                      : "cid: none (IP check only)")
        }
        if let info = check.info, !info.isEmpty {
            var parts = [info.name, info.map].compactMap { $0 }
            if let players = info.players { parts.append("\(players)/\(info.maxPlayers.map(String.init) ?? "?")") }
            if let ping = info.pingMillis { parts.append("\(ping) ms") }
            lines.append("server: " + parts.joined(separator: " · "))
        }
        return CLIResult(exitCode: exitCode, stdout: lines.joined(separator: "\n") + "\n", stderr: "")
    }

    /// §39: a check that got an A2S answer adds a sample, under the saved server's id (or a stable id for
    /// `host:port`). Writing errors never change the command result.
    static func recordSample(_ check: BanCheck, host: String, port: Int, snapshot: Snapshot?, context: CLIContext) {
        guard check.info != nil else { return }
        let normalized = HostValidator.normalized(host)
        let serverID = snapshot?.servers.first { HostValidator.normalized($0.host) == normalized && $0.port == port }?.id
            ?? MetricSample.stableServerID(host: normalized, port: port)
        _ = try? MetricsStore(fileURL: context.metricsURL).append([MetricSample(check: check, serverID: serverID, host: host)])
    }

    // MARK: status

    private static func status(json: Bool, context: CLIContext) -> CLIResult {
        let url = context.snapshotURL
        let snapshot: Snapshot
        switch SnapshotStore(fileURL: url).load() {
        case .loaded(let value): snapshot = value
        case .missing: return failure("snapshotMissing", "no saved record at \(url.path)", command: "status", json: json)
        case .corrupt: return failure("snapshotCorrupt", "the saved record cannot be read: \(url.path)",
                                      command: "status", json: json)
        case .unsupportedSchema(let version):
            return failure("snapshotUnsupported", "the saved record has schema \(version), this tool reads 1",
                           command: "status", json: json)
        }
        let bannedCount = snapshot.servers.filter {
            [.ipBanned, .cidBanned, .goldSrcBanned].contains($0.banCheck?.status)
        }.count
        let exitCode = bannedCount > 0 ? CLIExit.banned : CLIExit.ok
        if json {
            let servers: [[String: Any]] = snapshot.servers.map { entry in
                var ban: Any = NSNull()
                if let check = entry.banCheck {
                    ban = ["status": check.status.rawValue, "checkedAt": iso(check.checkedAt), "detail": check.detail,
                           "banned": StatusEvaluator.protocolOf(entry) == .goldsrc48 && check.status != .goldSrcBanned
                               ? NSNull() : [.ipBanned, .cidBanned, .goldSrcBanned].contains(check.status) as Any]
                        as [String: Any]
                }
                var appeal: Any = NSNull()
                if let value = entry.appeal {
                    appeal = ["status": value.status.rawValue, "channel": value.channel, "sentAt": iso(value.sentAt),
                              "followUpAt": value.followUpAt.map(iso) ?? NSNull()] as [String: Any]
                }
                // §75.3: a GoldSrc 48 server has no CID (an old saved legacy CID is not printed).
                let serverProtocol = StatusEvaluator.protocolOf(entry)
                let cid: Any = serverProtocol == .goldsrc48 ? NSNull() : entry.cid
                return ["id": entry.id.uuidString, "label": entry.label, "host": entry.host, "port": entry.port,
                        "cid": cid, "protocol": serverProtocol.rawValue,
                        "cidApplicable": serverProtocol.cidApplicable.map { $0 as Any } ?? NSNull(),
                        "group": entry.group ?? NSNull(), "favorite": entry.favorite, "order": entry.order,
                        "lastCheckedAt": entry.lastCheckedAt.map(iso) ?? NSNull(), "ban": ban, "appeal": appeal]
            }
            let object: [String: Any] = [
                "schemaVersion": CLIContext.jsonSchemaVersion, "command": "status", "version": context.version,
                "snapshot": ["path": url.path, "schemaVersion": snapshot.schemaVersion, "savedAt": iso(snapshot.savedAt)]
                    as [String: Any],
                "rawID": snapshot.rawID, "displayName": snapshot.displayName, "model": snapshot.model,
                "gamedir": snapshot.gamedir, "publicIP": snapshot.network.publicIP, "lanIPs": snapshot.network.lanIPs,
                "bannedCount": bannedCount, "servers": servers,
            ]
            return CLIResult(exitCode: exitCode, stdout: CLIJSON.string(object), stderr: "")
        }
        var lines = [
            "playeridentityctl \(context.version)",
            "record:     \(url.path) (saved \(iso(snapshot.savedAt)))",
            "raw ID:     \(snapshot.rawID.isEmpty ? "-" : snapshot.rawID)",
            "name:       \(snapshot.displayName.isEmpty ? "-" : snapshot.displayName)",
            "model:      \(snapshot.model.isEmpty ? "-" : snapshot.model)",
            "public IP:  \(snapshot.network.publicIP.isEmpty ? "-" : snapshot.network.publicIP)",
            "servers:    \(snapshot.servers.count), banned: \(bannedCount)",
        ]
        for entry in snapshot.servers {
            let ban = entry.banCheck.map { "\($0.status.rawValue) (\(iso($0.checkedAt)))" } ?? "not checked"
            let address = entry.host.contains(":") ? "[\(entry.host)]:\(entry.port)" : "\(entry.host):\(entry.port)"
            lines.append("  \(entry.label)  \(address)  ban: \(ban)")
        }
        return CLIResult(exitCode: exitCode, stdout: lines.joined(separator: "\n") + "\n", stderr: "")
    }

    // MARK: Helpers

    /// Raw ID from the identity files (home locations, then the saved gamedir).
    static func localRawID(context: CLIContext) -> UInt64? {
        var gamedir: URL?
        if let snapshot = SnapshotStore(fileURL: context.snapshotURL).load().snapshot, !snapshot.gamedir.isEmpty,
           !snapshot.dataRoot.isEmpty {
            gamedir = URL(fileURLWithPath: snapshot.dataRoot, isDirectory: true)
                .appendingPathComponent(snapshot.gamedir, isDirectory: true)
        }
        let reader = IdentityReader(fileSystem: context.fileSystem, homeDirectory: context.paths.home)
        return try? reader.read(gamedir: gamedir).get().rawID
    }

    static func resolve(_ host: String, context: CLIContext) async -> Result<ServerAddress, ResolutionError> {
        switch HostValidator.classify(host) {
        case .address(let address)?: return .success(address)
        case nil: return .failure(.invalidHostname)
        case .hostname(let name)?:
            do {
                guard let address = AddressPreference.pick(try await context.resolver.addresses(for: name)) else {
                    return .failure(.notFound)
                }
                return .success(address)
            } catch let error as ResolutionError {
                return .failure(error)
            } catch {
                return .failure(.network)
            }
        }
    }

    private static func resolutionFailure(_ error: ResolutionError, host: String, command: String, json: Bool) -> CLIResult {
        switch error {
        case .invalidHostname: return failure("invalidHost", "invalid host: \(host)", command: command, json: json,
                                              code: CLIExit.usage)
        case .notFound: return failure("notFound", "host not found: \(host)", command: command, json: json)
        case .network: return failure("network", "could not resolve \(host) (network error)", command: command, json: json)
        }
    }

    private static func endpointText(address: ServerAddress, host: String, port: Int) -> String {
        if case .ipv6 = address, ServerAddress.parse(host) != nil { return "[\(host)]:\(port)" }
        return "\(host):\(port)"
    }

    static func success(json object: [String: Any]) -> CLIResult {
        CLIResult(exitCode: CLIExit.ok, stdout: CLIJSON.string(object), stderr: "")
    }

    /// Runtime error: JSON on stdout with `--json`, a message on stderr otherwise. Exit 2 unless given.
    static func failure(_ error: String, _ message: String, command: String, json: Bool,
                                code exitCode: Int32 = CLIExit.network) -> CLIResult {
        if json {
            let object: [String: Any] = ["schemaVersion": CLIContext.jsonSchemaVersion, "command": command,
                                         "error": error, "message": message]
            return CLIResult(exitCode: exitCode, stdout: CLIJSON.string(object), stderr: "")
        }
        return CLIResult(exitCode: exitCode, stdout: "", stderr: "playeridentityctl: \(message)\n")
    }

    static func iso(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }
}

enum CLIJSON {
    /// Pretty-printed, sorted keys, unescaped slashes; ends with a newline.
    static func string(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object,
                                                     options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else {
            return "{}\n"
        }
        return String(decoding: data, as: UTF8.self) + "\n"
    }
}
