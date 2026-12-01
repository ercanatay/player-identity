import Foundation

// §91.8 `playeridentityctl cfg snapshot|list|diff <a> [<b>]|restore <id> [--keys k1,k2] --yes|sets list|sets apply <name> --yes`.
// Only config.cfg, userconfig.cfg and autoexec.cfg of the record's game folder are ever written, and only by `restore` /
// `sets apply` with `--yes` (without it they print the preview). Exit codes: 0 done / preview, 1 usage, 2 nothing found or
// not written, 5 the game is running. `rcon_password` is shown as ••••.

enum CfgCommand: Sendable, Equatable {
    case snapshot
    case list
    case diff(a: String, b: String?)
    case restore(id: String, keys: [String]?, yes: Bool)
    case setsList
    case setsApply(name: String, yes: Bool)
    /// §92.7 `cfg check [--server host:port]`: reads only.
    case check(server: CLIHostPortValue?)
}

extension CLIParser {
    static func parseCfg(_ rest: [String], options: [String: String], flags: Set<String>, json: Bool) -> Result<CLICommand, CLIUsageError> {
        guard let sub = rest.first else { return .failure(CLIUsageError(message: "cfg needs snapshot, list, diff, restore or sets")) }
        let yes = flags.contains("--yes")
        func check(allowKeys: Bool, allowYes: Bool, allowServer: Bool = false) -> CLIUsageError? {
            if let bad = options.keys.first(where: { !(allowKeys && $0 == "--keys") && !(allowServer && $0 == "--server") }) {
                return CLIUsageError(message: "\(bad) is not valid for cfg \(sub)")
            }
            if yes, !allowYes { return CLIUsageError(message: "--yes is not valid for cfg \(sub)") }
            return nil
        }
        switch sub {
        case "snapshot", "list":
            if let error = check(allowKeys: false, allowYes: false) { return .failure(error) }
            guard rest.count == 1 else { return .failure(CLIUsageError(message: "cfg \(sub) takes no arguments")) }
            return .success(.cfg(sub == "snapshot" ? .snapshot : .list, json: json))
        case "check":
            if let error = check(allowKeys: false, allowYes: false, allowServer: true) { return .failure(error) }
            guard rest.count == 1 else { return .failure(CLIUsageError(message: "cfg check takes only --server")) }
            var server: CLIHostPortValue?
            if let text = options["--server"] {
                guard let target = CLIHostPort.parse(text) else { return .failure(CLIUsageError(message: "invalid --server: \(text)")) }
                server = CLIHostPortValue(host: target.host, port: target.port)
            }
            return .success(.cfg(.check(server: server), json: json))
        case "diff":
            if let error = check(allowKeys: false, allowYes: false) { return .failure(error) }
            guard (2...3).contains(rest.count) else { return .failure(CLIUsageError(message: "cfg diff needs <a> [<b>]")) }
            return .success(.cfg(.diff(a: rest[1], b: rest.count == 3 ? rest[2] : nil), json: json))
        case "restore":
            if let error = check(allowKeys: true, allowYes: true) { return .failure(error) }
            guard rest.count == 2 else { return .failure(CLIUsageError(message: "cfg restore needs one <id>")) }
            let keys = options["--keys"].map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
            if let keys, keys.isEmpty { return .failure(CLIUsageError(message: "--keys needs at least one key")) }
            return .success(.cfg(.restore(id: rest[1], keys: keys, yes: yes), json: json))
        case "sets":
            if let error = check(allowKeys: false, allowYes: true) { return .failure(error) }
            switch rest.dropFirst().first {
            case "list":
                guard rest.count == 2, !yes else { return .failure(CLIUsageError(message: "cfg sets list takes no arguments")) }
                return .success(.cfg(.setsList, json: json))
            case "apply":
                guard rest.count == 3 else { return .failure(CLIUsageError(message: "cfg sets apply needs one <name>")) }
                return .success(.cfg(.setsApply(name: rest[2], yes: yes), json: json))
            default:
                return .failure(CLIUsageError(message: "cfg sets needs list or apply"))
            }
        default:
            return .failure(CLIUsageError(message: "cfg needs snapshot, list, diff, restore or sets"))
        }
    }
}

extension CLIRunner {
    static func cfg(_ command: CfgCommand, json: Bool, context: CLIContext) async -> CLIResult {
        guard let snapshot = SnapshotStore(fileURL: context.snapshotURL).load().snapshot, !snapshot.gamedir.isEmpty else {
            return failure("noRecord", "no saved record with a game folder (run the app once)", command: "cfg", json: json, code: CLIExit.network)
        }
        let dataRoot = snapshot.dataRoot.isEmpty ? context.paths.defaultDataRoot : URL(fileURLWithPath: snapshot.dataRoot, isDirectory: true)
        let gamedir = dataRoot.appendingPathComponent(snapshot.gamedir, isDirectory: true)
        let home = context.snapshotURL.deletingLastPathComponent()
        let profile = (snapshot.activeProfileID ?? snapshot.profiles?.first?.id)?.uuidString ?? "default"
        let store = CfgSnapshotStore(root: home.appendingPathComponent("cfg-snapshots", isDirectory: true), profile: profile,
                                     gamedir: snapshot.gamedir, now: context.now)
        let setStore = CfgSetStore(fileURL: home.appendingPathComponent("cfg-sets.json", isDirectory: false))
        let writer = CfgWriter(detector: context.gameProcessDetector, snapshots: store)

        func files(_ reference: String) -> [CfgFile: [UInt8]]? {
            if reference == "current" { return CfgSnapshotStore.readCurrent(gamedir: gamedir) }
            if reference == "latest", let newest = store.list().first { return try? store.read(newest.id) }
            return try? store.read(reference)
        }
        func changeObject(_ change: CfgEntryChange, newKey: Bool = true) -> [String: Any] {
            var value: [String: Any] = ["file": change.file.fileName, "group": "\(change.group)", "kind": change.kind.rawValue,
                                        "type": change.entryKind.rawValue, "key": change.key]
            value["old"] = change.shownOld ?? NSNull()
            value["new"] = change.shownNew ?? NSNull()
            return value
        }
        func changeLine(_ change: CfgEntryChange) -> String {
            let symbol = change.kind == .added ? "+" : change.kind == .removed ? "-" : "~"
            return "\(symbol) [\(change.file.fileName)] \(change.entryKind.rawValue) \(change.key): \(change.shownOld ?? "—") → \(change.shownNew ?? "—")"
        }
        func snapshotObject(_ info: CfgSnapshotInfo) -> [String: Any] {
            ["id": info.id, "createdAt": iso(info.createdAt), "reason": info.reason.rawValue, "files": info.manifest.files.map(\.name)]
        }

        switch command {
        case .snapshot:
            do {
                let info = try store.create(reason: .manual, files: CfgSnapshotStore.readCurrent(gamedir: gamedir))
                if json { return CLIResult(exitCode: 0, stdout: CLIJSON.string(["schemaVersion": CLIContext.jsonSchemaVersion, "command": "cfg", "snapshot": snapshotObject(info)]), stderr: "") }
                return CLIResult(exitCode: 0, stdout: "Backup created: \(info.id)\n", stderr: "")
            } catch CfgStoreError.noFiles {
                return failure("noFiles", "there are no config files to back up", command: "cfg", json: json)
            } catch {
                return failure("snapshotFailed", "the backup could not be written", command: "cfg", json: json)
            }
        case .list:
            let list = store.list()
            if json { return CLIResult(exitCode: 0, stdout: CLIJSON.string(["schemaVersion": CLIContext.jsonSchemaVersion, "command": "cfg", "snapshots": list.map(snapshotObject)]), stderr: "") }
            guard !list.isEmpty else { return CLIResult(exitCode: 0, stdout: "No config backups.\n", stderr: "") }
            return CLIResult(exitCode: 0, stdout: list.map { "\($0.id)  \($0.reason.rawValue)  \($0.manifest.files.map(\.name).joined(separator: ","))" }.joined(separator: "\n") + "\n", stderr: "")
        case .diff(let a, let b):
            guard let old = files(a) else { return failure("notFound", "no such backup: \(a)", command: "cfg", json: json) }
            guard let new = files(b ?? "current") else { return failure("notFound", "no such backup: \(b ?? "current")", command: "cfg", json: json) }
            let changes = CfgDiff.semantic(old: old, new: new)
            if json { return CLIResult(exitCode: 0, stdout: CLIJSON.string(["schemaVersion": CLIContext.jsonSchemaVersion, "command": "cfg", "changes": changes.map { changeObject($0) }]), stderr: "") }
            return CLIResult(exitCode: 0, stdout: changes.isEmpty ? "No differences.\n" : changes.map(changeLine).joined(separator: "\n") + "\n", stderr: "")
        case .restore(let id, let keys, let yes):
            guard let snapshotFiles = files(id), id != "current" else { return failure("notFound", "no such backup: \(id)", command: "cfg", json: json) }
            let current = CfgSnapshotStore.readCurrent(gamedir: gamedir)
            var plan = CfgRestorePlanner.all(snapshot: snapshotFiles, current: current)
            if let keys {
                let wanted = Set(keys.map { $0.lowercased() })
                let diff = CfgDiff.semantic(old: current, new: snapshotFiles)
                let chosen = Set(diff.filter { wanted.contains($0.key.lowercased()) }.map(\.id))
                let unknown = wanted.subtracting(Set(diff.map { $0.key.lowercased() }))
                if !unknown.isEmpty { return failure("notFound", "no difference for: \(unknown.sorted().joined(separator: ", "))", command: "cfg", json: json) }
                plan = CfgRestorePlanner.keys(chosen, snapshot: snapshotFiles, current: current)
            }
            let changes = plan.changes
            guard yes else {
                if json { return CLIResult(exitCode: 0, stdout: CLIJSON.string(["schemaVersion": CLIContext.jsonSchemaVersion, "command": "cfg", "preview": true, "changes": changes.map { changeObject($0) }]), stderr: "") }
                return CLIResult(exitCode: 0, stdout: (changes.isEmpty ? "Nothing would change.\n" : changes.map(changeLine).joined(separator: "\n") + "\n") + "Preview only: add --yes to write.\n", stderr: "")
            }
            return write(plan, changes: changes, reason: .preRestore, gamedir: gamedir, writer: writer, json: json, label: "restored", context: context,
                         historyURL: home.appendingPathComponent("history.jsonl", isDirectory: false))
        case .check(let server):
            var status = CfgHealthServerStatus.notRequested
            var quality: CfgHealthQuality?
            let records = QualityStore(fileURL: home.appendingPathComponent("quality.jsonl", isDirectory: false)).load()
            if let server {
                if let address = await ServerAddressResolution.resolve(host: server.host, resolver: context.resolver), HostValidator.isValidPort(server.port) {
                    status = await CfgHealthService.serverStatus(endpoint: UDPEndpoint(address: address, port: UInt16(server.port)),
                                                                 transport: context.udpTransport, now: context.now)
                } else {
                    status = .failed
                }
                quality = records.filter { $0.host.lowercased() == server.host.lowercased() && $0.port == server.port }.max { $0.ts < $1.ts }
                    .map { CfgHealthQuality(lossPct: $0.layers.a2s.lossPct, jitter: $0.layers.a2s.jitter) }
            } else {
                quality = records.max { $0.ts < $1.ts }.map { CfgHealthQuality(lossPct: $0.layers.a2s.lossPct, jitter: $0.layers.a2s.jitter) }
            }
            let report = CfgHealthService.report(files: CfgSnapshotStore.readCurrent(gamedir: gamedir), server: status, quality: quality)
            let code: Int32 = report.hasRecommendations ? 13 : 0
            let failedNote = "server rules could not be read; general values were used"
            if json {
                var object: [String: Any] = ["schemaVersion": CLIContext.jsonSchemaVersion, "command": "cfg", "recommendations": report.recommendations.map { r -> [String: Any] in
                    ["key": r.key.rawValue, "severity": "\(r.severity)", "current": r.current, "currentSource": "\(r.currentSource)",
                     "recommended": r.recommended, "source": r.source == .serverRule ? "serverRule" : "general"]
                }]
                switch report.server {
                case .notRequested: object["server"] = "general"
                case .failed: object["server"] = "unreadable"; object["note"] = failedNote
                case .read(let limits): object["server"] = "read"; if let limits { object["limits"] = limits.summary }
                }
                if let quality { object["lastLossPct"] = quality.lossPct }
                return CLIResult(exitCode: code, stdout: CLIJSON.string(object), stderr: "")
            }
            var lines: [String] = ["These are suggestions; the server's rules come first. Some tournament servers require certain values."]
            if report.server == .failed { lines.append("Note: \(failedNote).") }
            if case .read(let limits?) = report.server { lines.append("Server limits: \(limits.summary)") }
            if report.recommendations.isEmpty { lines.append("No suggestions: the network settings look fine.") }
            for r in report.recommendations {
                lines.append("[\(r.severity)] \(r.key.rawValue): \(CfgHealth.format(r.current)) → \(r.recommendedText) (\(r.source == .serverRule ? "server rule" : "general"))")
            }
            return CLIResult(exitCode: code, stdout: lines.joined(separator: "\n") + "\n", stderr: "")
        case .setsList:
            let sets = setStore.load()
            if json {
                let objects = sets.map { ["id": $0.id.uuidString, "name": $0.name, "entries": $0.entries.count] as [String: Any] }
                return CLIResult(exitCode: 0, stdout: CLIJSON.string(["schemaVersion": CLIContext.jsonSchemaVersion, "command": "cfg", "sets": objects]), stderr: "")
            }
            return CLIResult(exitCode: 0, stdout: sets.isEmpty ? "No config sets.\n" : sets.map { "\($0.name)  (\($0.entries.count) settings)" }.joined(separator: "\n") + "\n", stderr: "")
        case .setsApply(let name, let yes):
            let matches = setStore.load().filter { $0.name.lowercased() == name.lowercased() }
            guard matches.count == 1, let set = matches.first else {
                return failure(matches.isEmpty ? "notFound" : "ambiguous", matches.isEmpty ? "no such set: \(name)" : "more than one set is named \(name)", command: "cfg", json: json)
            }
            let current = CfgSnapshotStore.readCurrent(gamedir: gamedir)
            let plan: CfgWritePlan
            switch CfgSetPlanner.plan(set, current: current) {
            case .success(let value): plan = value
            case .failure(let error): return failure("forbidden", error.text, command: "cfg", json: json, code: CLIExit.usage)
            }
            let changes = plan.changes
            guard yes else {
                if json { return CLIResult(exitCode: 0, stdout: CLIJSON.string(["schemaVersion": CLIContext.jsonSchemaVersion, "command": "cfg", "preview": true, "changes": changes.map { changeObject($0) }]), stderr: "") }
                return CLIResult(exitCode: 0, stdout: (changes.isEmpty ? "Nothing would change.\n" : changes.map(changeLine).joined(separator: "\n") + "\n") + "Preview only: add --yes to write.\n", stderr: "")
            }
            return write(plan, changes: changes, reason: .preWrite, gamedir: gamedir, writer: writer, json: json, label: "applied", context: context, historyURL: nil)
        }
    }

    private static func write(_ plan: CfgWritePlan, changes: [CfgEntryChange], reason: CfgSnapshotReason, gamedir: URL, writer: CfgWriter,
                              json: Bool, label: String, context: CLIContext, historyURL: URL?) -> CLIResult {
        do {
            let outcome = try writer.commit(plan, gamedir: gamedir, reason: reason)
            if let historyURL {
                let entry = HistoryEntry(ts: context.now(), kind: .cfgRestored, new: String(changes.count),
                                         note: outcome.changedFiles.map(\.fileName).joined(separator: "+"))
                try? HistoryStore(fileURL: historyURL).append([entry])
            }
            if json {
                var object: [String: Any] = ["schemaVersion": CLIContext.jsonSchemaVersion, "command": "cfg", label: changes.count,
                                             "files": outcome.changedFiles.map(\.fileName)]
                if let backup = outcome.snapshot { object["backup"] = backup.id }
                return CLIResult(exitCode: 0, stdout: CLIJSON.string(object), stderr: "")
            }
            return CLIResult(exitCode: 0, stdout: "\(changes.count) settings \(label) (\(outcome.changedFiles.map(\.fileName).joined(separator: ", "))); backup \(outcome.snapshot?.id ?? "-")\n", stderr: "")
        } catch CfgWriteError.gameRunning {
            return failure("gameRunning", "the game is running: nothing was written", command: "cfg", json: json, code: CLIExit.gameRunning)
        } catch CfgWriteError.nothingToChange {
            return CLIResult(exitCode: 0, stdout: json ? CLIJSON.string(["schemaVersion": CLIContext.jsonSchemaVersion, "command": "cfg", label: 0]) : "Nothing to change.\n", stderr: "")
        } catch let error as CfgWriteError {
            return failure("writeFailed", "\(error)", command: "cfg", json: json)
        } catch {
            return failure("writeFailed", error.localizedDescription, command: "cfg", json: json)
        }
    }
}
