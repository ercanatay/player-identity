import Foundation

// MARK: - §91 config files: parsing, groups, forbidden content, target files, editing, diff

/// The only files §91 / §92 may write (§91.2): in the gamedir, by exactly these names. Nothing else is writable.
enum CfgFile: String, CaseIterable, Codable, Sendable, Equatable {
    case config
    case userconfig
    case autoexec

    var fileName: String { "\(rawValue).cfg" }

    static func named(_ name: String) -> CfgFile? { allCases.first { $0.fileName == name } }
}

enum CfgEntryKind: String, Codable, Sendable, Equatable {
    case bind, unbind, cvar, alias, exec
}

/// One recognised line: `bind`, `unbind`, a cvar assignment, `alias` or `exec`.
struct CfgEntry: Sendable, Equatable {
    var kind: CfgEntryKind
    /// As written in the file (`MOUSE1`, `Sensitivity`).
    var key: String
    var value: String
    /// 0-based line index in the file.
    var line: Int
    /// The line's bytes without its line ending.
    var raw: [UInt8]

    /// Case-insensitive identity (`bind mouse1`, `cvar sensitivity`).
    var id: String { "\(kind.rawValue) \(key.lowercased())" }
}

enum CfgLineClass: Sendable, Equatable {
    case entry(CfgEntryKind, key: String, value: String)
    case comment
    case blank
    /// Anything else (commands, several commands on a line, odd text): never touched.
    case other
}

enum CfgParser {
    struct Token: Equatable {
        var text: String
        var quoted: Bool
    }

    /// Commands that are not cvar assignments.
    static let knownCommands: Set<String> = [
        "echo", "say", "say_team", "connect", "retry", "reconnect", "quit", "exit", "kill", "disconnect", "writecfg",
        "motd_write", "cl_filterstuffcmd", "map", "changelevel", "toggle", "incrementvar", "wait", "clear", "stop", "record",
        "play", "playdemo", "timedemo", "volume_up", "mp3", "cd", "unalias", "cmdlist", "cvarlist", "find", "help",
    ]

    private static let bom: [UInt8] = [0xEF, 0xBB, 0xBF]

    /// Splits a line into arguments; `nil` when an unquoted `;` chains several commands. Reading stops at `//`.
    static func tokenize(_ text: String) -> [Token]? {
        var tokens: [Token] = []
        let chars = Array(text)
        var index = 0
        while index < chars.count {
            let char = chars[index]
            if char == " " || char == "\t" || char == "\u{0B}" || char == "\u{0C}" { index += 1; continue }
            if char == "/", index + 1 < chars.count, chars[index + 1] == "/" { break }
            if char == ";" { return nil }
            if char == "\"" {
                var end = index + 1
                while end < chars.count, chars[end] != "\"" { end += 1 }
                tokens.append(Token(text: String(chars[(index + 1)..<end]), quoted: true))
                index = min(end + 1, chars.count)
                continue
            }
            var end = index
            while end < chars.count, !" \t\u{0B}\u{0C}".contains(chars[end]), chars[end] != ";" { end += 1 }
            if end < chars.count, chars[end] == ";" { return nil }
            tokens.append(Token(text: String(chars[index..<end]), quoted: false))
            index = end
        }
        return tokens
    }

    static func classify(_ body: [UInt8]) -> CfgLineClass {
        var bytes = body[...]
        if bytes.starts(with: bom) { bytes = bytes.dropFirst(3) }
        let text = ServerInfoParser.decode(bytes)
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return .blank }
        if trimmed.hasPrefix("//") { return .comment }
        guard let tokens = tokenize(text), let first = tokens.first, !first.quoted else { return .other }
        let name = first.text.lowercased()
        switch name {
        case "bind":
            guard tokens.count >= 3 else { return .other }
            return .entry(.bind, key: tokens[1].text, value: tokens[2].text)
        case "unbind":
            guard tokens.count >= 2 else { return .other }
            return .entry(.unbind, key: tokens[1].text, value: "")
        case "alias":
            guard tokens.count >= 2 else { return .other }
            return .entry(.alias, key: tokens[1].text, value: tokens.count >= 3 ? tokens[2].text : "")
        case "exec":
            guard tokens.count >= 2 else { return .other }
            return .entry(.exec, key: tokens[1].text, value: tokens[1].text)
        default:
            guard !knownCommands.contains(name), tokens.count >= 2 else { return .other }
            return .entry(.cvar, key: first.text, value: tokens[1].text)
        }
    }

    static func entries(of bytes: [UInt8]) -> [CfgEntry] {
        var result: [CfgEntry] = []
        for (index, line) in ConfigEditor.split(bytes).enumerated() {
            if case .entry(let kind, let key, let value) = classify(line.body) {
                result.append(CfgEntry(kind: kind, key: key, value: value, line: index, raw: line.body))
            }
        }
        return result
    }

    /// The state the engine ends up with: the last line of each key wins.
    static func effective(_ bytes: [UInt8]) -> [String: CfgEntry] {
        var map: [String: CfgEntry] = [:]
        for entry in entries(of: bytes) { map[entry.id] = entry }
        return map
    }
}

// MARK: Secrets

enum CfgMask {
    static let mask = "••••"
    static let secretKeys: Set<String> = ["rcon_password"]

    static func isSecret(_ key: String) -> Bool { secretKeys.contains(key.lowercased()) }

    /// What the interface, a diff or an export shows for a value.
    static func display(key: String, value: String) -> String { isSecret(key) ? mask : value }

    /// A raw line with the secret value hidden.
    static func displayLine(_ text: String) -> String {
        guard case .entry(.cvar, let key, _) = CfgParser.classify(Array(text.utf8)), isSecret(key) else { return text }
        return "\(key) \"\(mask)\""
    }
}

// MARK: Groups (§91.4)

enum CfgGroup: Int, CaseIterable, Sendable, Equatable {
    case bindings, network, display, sound, input, other

    var title: String {
        switch self {
        case .bindings: return L10n.text(.cfgGroupBindings)
        case .network: return L10n.text(.cfgGroupNetwork)
        case .display: return L10n.text(.cfgGroupDisplay)
        case .sound: return L10n.text(.cfgGroupSound)
        case .input: return L10n.text(.cfgGroupInput)
        case .other: return L10n.text(.cfgGroupOther)
        }
    }

    /// The one cvar → group table (§91.4); a cvar that is not in it is "Other".
    static let exact: [String: CfgGroup] = {
        var table: [String: CfgGroup] = [:]
        for name in ["cl_updaterate", "cl_cmdrate", "rate", "cl_lw", "cl_lc", "cl_interp", "ex_interp", "cl_dlmax",
                     "cl_download_ingame", "cl_allowdownload", "cl_allowupload", "cl_nodelta", "cl_nopred", "cl_resend",
                     "cl_timeout", "cl_rate", "cl_predict", "cl_smoothtime", "sv_maxrate", "net_graph", "net_scale"] { table[name] = .network }
        for name in ["fullscreen", "fps_max", "fps_override", "gamma", "brightness", "texgamma", "lightgamma", "viewsize",
                     "fov", "default_fov", "cl_showfps", "cl_crosshair_size", "cl_crosshair_color", "cl_crosshair_translucent",
                     "hud_draw", "hud_scale", "hud_fastswitch", "scr_conspeed", "con_color", "r_decals", "width", "height"] { table[name] = .display }
        for name in ["volume", "bgmvolume", "mp3volume", "suitvolume", "hisound", "room_type", "mixahead", "ambient_level",
                     "ambient_fade", "bgm_buffer"] { table[name] = .sound }
        for name in ["sensitivity", "freelook", "lookspring", "lookstrafe", "cl_backspeed", "cl_forwardspeed", "cl_sidespeed",
                     "cl_mousegrab", "joystick", "cl_upspeed", "cl_yawspeed", "cl_pitchspeed", "cl_anglespeed_kb"] { table[name] = .input }
        return table
    }()

    static let prefixes: [(String, CfgGroup)] = [
        ("net_", .network), ("vid_", .display), ("gl_", .display), ("r_", .display), ("sw_", .display), ("window_", .display),
        ("scr_", .display), ("hud_", .display), ("s_", .sound), ("snd_", .sound), ("m_", .input), ("joy_", .input),
        ("in_", .input), ("touch_", .input), ("cl_mouse", .input),
    ]

    static func group(for kind: CfgEntryKind, key: String) -> CfgGroup {
        switch kind {
        case .bind, .unbind: return .bindings
        case .alias, .exec: return .other
        case .cvar:
            let name = key.lowercased()
            if let group = exact[name] { return group }
            return prefixes.first { name.hasPrefix($0.0) }?.1 ?? .other
        }
    }
}

// MARK: Forbidden content (§91.6)

enum CfgForbidden {
    enum Reason: Sendable, Equatable {
        case command(String)
        case chained(String)
        case execOutside
        case invalid

        var text: String {
            switch self {
            case .command(let word): return L10n.format(.cfgForbiddenCommand, word)
            case .chained(let word): return L10n.format(.cfgForbiddenChained, word)
            case .execOutside: return L10n.text(.cfgForbiddenExec)
            case .invalid: return L10n.text(.cfgForbiddenInvalid)
            }
        }
    }

    /// §91.6: never in a set, rejected when imported.
    static let commands: Set<String> = ["rcon_password", "connect", "retry", "reconnect", "quit", "exit", "kill", "disconnect",
                                        "writecfg", "motd_write", "cl_filterstuffcmd"]

    /// A key (cvar name or bind key) the file format can carry: printable ASCII, no space, quote or `;`.
    static func isValidKey(_ key: String) -> Bool {
        !key.isEmpty && key.count <= 64 && key.unicodeScalars.allSatisfy { $0.value > 0x20 && $0.value < 0x7F && $0 != "\"" && $0 != ";" }
    }

    /// A value that can sit between quotes on one line.
    static func isValidValue(_ value: String) -> Bool {
        value.utf8.count <= 512 && value.unicodeScalars.allSatisfy { $0 != "\"" && $0.value >= 0x20 && $0.value != 0x7F }
    }

    /// An `exec` path that stays inside the gamedir: relative, no `..`, no drive, no home.
    static func isSafeExecPath(_ path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty && !trimmed.hasPrefix("/") && !trimmed.hasPrefix("~") && !trimmed.contains("..")
            && !trimmed.contains("\\") && !trimmed.contains(":")
    }

    /// `nil` when `bind` / `cvar` + key + value may go into a set.
    static func check(kind: CfgEntryKind, key: String, value: String) -> Reason? {
        guard kind == .bind || kind == .cvar, isValidKey(key), isValidValue(value) else { return .invalid }
        if commands.contains(key.lowercased()) { return .command(key.lowercased()) }
        for (index, segment) in value.split(separator: ";", omittingEmptySubsequences: false).enumerated() {
            let words = segment.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard let first = words.first?.lowercased() else { continue }
            if commands.contains(first) { return index == 0 ? .command(first) : .chained(first) }
            if first == "exec", !(words.count >= 2 && isSafeExecPath(words[1])) { return .execOutside }
        }
        return nil
    }
}

// MARK: Target files (§91.6)

/// Which file a set entry is written to. Bind lines and **archived** cvars (the engine saves them into `config.cfg` on
/// exit) go to `config.cfg`; any other cvar goes to `userconfig.cfg`, because the engine rewrites `config.cfg` on exit and
/// would drop an unarchived value written there. This is the single place of the table.
enum CfgTargetTable {
    static let archivedCvars: Set<String> = [
        "name", "model", "topcolor", "bottomcolor", "sensitivity", "m_filter", "m_pitch", "m_yaw", "m_forward", "m_side",
        "volume", "bgmvolume", "mp3volume", "suitvolume", "hisound", "gamma", "brightness", "texgamma", "lightgamma",
        "fullscreen", "fps_max", "viewsize", "default_fov", "fov", "hud_fastswitch", "hud_draw", "hud_scale", "cl_updaterate",
        "cl_cmdrate", "cl_cmdbackup", "rate", "cl_lw", "cl_lc", "ex_interp", "cl_interp", "cl_dlmax", "cl_download_ingame", "cl_allowdownload",
        "cl_allowupload", "cl_nodelta", "lookstrafe", "lookspring", "freelook", "cl_backspeed", "cl_forwardspeed",
        "cl_sidespeed", "cl_mousegrab", "joystick", "r_decals", "con_color",
    ]
    static let archivedPrefixes = ["m_", "joy_", "touch_", "gl_", "vid_", "s_", "cl_crosshair"]

    static func isArchived(_ cvar: String) -> Bool {
        let name = cvar.lowercased()
        return archivedCvars.contains(name) || archivedPrefixes.contains { name.hasPrefix($0) }
    }

    static func target(kind: CfgEntryKind, key: String) -> CfgFile {
        switch kind {
        case .bind, .unbind: return .config
        case .cvar: return isArchived(key) ? .config : .userconfig
        case .alias, .exec: return .userconfig
        }
    }
}

// MARK: Line editing

/// Edits recognised lines only; every other byte stays as it is.
enum CfgEditor {
    private static func ending(_ lines: [ConfigEditor.Line]) -> [UInt8] { ConfigEditor.dominantEnding(lines) }

    /// Adds a line at the end (the missing final line ending is added first).
    static func append(body: [UInt8], to bytes: [UInt8]) -> [UInt8] {
        let lines = ConfigEditor.split(bytes)
        var output = bytes
        let dominant = ending(lines)
        if let last = lines.last, last.ending.isEmpty { output += dominant }
        return output + body + dominant
    }

    static func generated(kind: CfgEntryKind, key: String, value: String) -> [UInt8] {
        switch kind {
        case .bind: return Array("bind \"\(key)\" \"\(value)\"".utf8)
        case .unbind: return Array("unbind \"\(key)\"".utf8)
        case .alias: return Array("alias \"\(key)\" \"\(value)\"".utf8)
        case .exec: return Array("exec \(key)".utf8)
        case .cvar: return Array("\(key) \"\(value)\"".utf8)
        }
    }

    /// §91.6 merge: a line of the key changes its value, a missing key is appended; nothing else is touched.
    static func merge(kind: CfgEntryKind, key: String, value: String, into bytes: [UInt8]) -> [UInt8] {
        var lines = ConfigEditor.split(bytes)
        let id = "\(kind.rawValue) \(key.lowercased())"
        var found = false
        for index in lines.indices {
            guard case .entry(let lineKind, let lineKey, let lineValue) = CfgParser.classify(lines[index].body),
                  "\(lineKind.rawValue) \(lineKey.lowercased())" == id else { continue }
            found = true
            guard lineValue != value else { continue }                      // already so: the line stays as it is
            switch kind {
            case .cvar:
                if let range = ConfigEditor.valueRange(in: lines[index].body, key: lineKey) {
                    lines[index].body.replaceSubrange(range, with: [0x22] + Array(value.utf8) + [0x22])
                }
            default:
                lines[index].body = generated(kind: kind, key: lineKey, value: value)
            }
        }
        return found ? ConfigEditor.join(lines) : append(body: generated(kind: kind, key: key, value: value), to: bytes)
    }

    /// Restoring one key from a snapshot: the last line of the key takes the snapshot's line; a missing key gets it
    /// appended.
    static func setLine(id: String, to raw: [UInt8], in bytes: [UInt8]) -> [UInt8] {
        var lines = ConfigEditor.split(bytes)
        let match = lines.indices.last { index in
            if case .entry(let kind, let key, _) = CfgParser.classify(lines[index].body) { return "\(kind.rawValue) \(key.lowercased())" == id }
            return false
        }
        guard let match else { return append(body: raw, to: bytes) }
        lines[match].body = raw
        return ConfigEditor.join(lines)
    }

    /// Restoring a key that did not exist in the snapshot: its lines are commented out (`// `), never deleted.
    static func commentOut(id: String, in bytes: [UInt8]) -> [UInt8] {
        var lines = ConfigEditor.split(bytes)
        for index in lines.indices {
            if case .entry(let kind, let key, _) = CfgParser.classify(lines[index].body), "\(kind.rawValue) \(key.lowercased())" == id {
                lines[index].body = Array("// ".utf8) + lines[index].body
            }
        }
        return ConfigEditor.join(lines)
    }
}

// MARK: Diff (§91.4)

enum CfgChangeKind: String, Sendable, Equatable {
    case added, changed, removed

    var title: String {
        switch self {
        case .added: return L10n.text(.cfgChangeAdded)
        case .changed: return L10n.text(.cfgChangeChanged)
        case .removed: return L10n.text(.cfgChangeRemoved)
        }
    }
}

/// One difference between two states of a file, by key.
struct CfgEntryChange: Identifiable, Sendable, Equatable {
    var file: CfgFile
    var entryKind: CfgEntryKind
    var key: String
    var group: CfgGroup
    var kind: CfgChangeKind
    var old: String?
    var new: String?
    /// The new side's line (for restoring the key from this side).
    var newRaw: [UInt8]?

    var entryID: String { "\(entryKind.rawValue) \(key.lowercased())" }
    var id: String { "\(file.rawValue)|\(entryID)" }

    /// Value text with secrets hidden.
    var shownOld: String? { old.map { CfgMask.display(key: key, value: $0) } }
    var shownNew: String? { new.map { CfgMask.display(key: key, value: $0) } }
}

struct CfgRawLine: Sendable, Equatable {
    enum Kind: Sendable, Equatable { case same, added, removed }
    var kind: Kind
    var oldNumber: Int?
    var newNumber: Int?
    var text: String
}

enum CfgDiff {
    /// By key and file: changed / added / removed, grouped and sorted for display. Missing files count as empty.
    static func semantic(old: [CfgFile: [UInt8]], new: [CfgFile: [UInt8]]) -> [CfgEntryChange] {
        var changes: [CfgEntryChange] = []
        for file in CfgFile.allCases {
            let before = CfgParser.effective(old[file] ?? [])
            let after = CfgParser.effective(new[file] ?? [])
            for (id, entry) in after {
                guard let previous = before[id] else {
                    changes.append(change(file, entry, .added, old: nil, new: entry.value, raw: entry.raw))
                    continue
                }
                if previous.value != entry.value { changes.append(change(file, entry, .changed, old: previous.value, new: entry.value, raw: entry.raw)) }
            }
            for (id, entry) in before where after[id] == nil {
                changes.append(change(file, entry, .removed, old: entry.value, new: nil, raw: nil))
            }
        }
        return changes.sorted { ($0.group.rawValue, $0.file.rawValue, $0.key.lowercased(), $0.entryKind.rawValue)
            < ($1.group.rawValue, $1.file.rawValue, $1.key.lowercased(), $1.entryKind.rawValue) }
    }

    private static func change(_ file: CfgFile, _ entry: CfgEntry, _ kind: CfgChangeKind, old: String?, new: String?, raw: [UInt8]?) -> CfgEntryChange {
        CfgEntryChange(file: file, entryKind: entry.kind, key: entry.key, group: CfgGroup.group(for: entry.kind, key: entry.key),
                       kind: kind, old: old, new: new, newRaw: raw)
    }

    /// Line diff (shared start and end trimmed, then a longest-common-subsequence of what is left). Secrets are hidden.
    static func raw(old: [UInt8], new: [UInt8], context: Int = 2) -> [CfgRawLine] {
        let a = ConfigEditor.split(old).map { ServerInfoParser.decode($0.body) }
        let b = ConfigEditor.split(new).map { ServerInfoParser.decode($0.body) }
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        let midA = Array(a[prefix..<(a.count - suffix)])
        let midB = Array(b[prefix..<(b.count - suffix)])
        var ops: [CfgRawLine] = []
        for index in 0..<prefix { ops.append(CfgRawLine(kind: .same, oldNumber: index + 1, newNumber: index + 1, text: CfgMask.displayLine(a[index]))) }
        ops += middle(midA, midB, oldStart: prefix, newStart: prefix)
        for offset in 0..<suffix {
            let oi = a.count - suffix + offset, ni = b.count - suffix + offset
            ops.append(CfgRawLine(kind: .same, oldNumber: oi + 1, newNumber: ni + 1, text: CfgMask.displayLine(a[oi])))
        }
        return collapse(ops, context: context)
    }

    private static func middle(_ a: [String], _ b: [String], oldStart: Int, newStart: Int) -> [CfgRawLine] {
        func removed(_ i: Int) -> CfgRawLine { CfgRawLine(kind: .removed, oldNumber: oldStart + i + 1, newNumber: nil, text: CfgMask.displayLine(a[i])) }
        func added(_ j: Int) -> CfgRawLine { CfgRawLine(kind: .added, oldNumber: nil, newNumber: newStart + j + 1, text: CfgMask.displayLine(b[j])) }
        guard !a.isEmpty || !b.isEmpty else { return [] }
        guard a.count * b.count <= 4_000_000 else { return a.indices.map(removed) + b.indices.map(added) }
        var table = [[Int32]](repeating: [Int32](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var result: [CfgRawLine] = []
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, a[i] == b[j] {
                result.append(CfgRawLine(kind: .same, oldNumber: oldStart + i + 1, newNumber: newStart + j + 1, text: CfgMask.displayLine(a[i])))
                i += 1; j += 1
            } else if j < b.count, i == a.count || table[i][j + 1] >= table[i + 1][j] {
                result.append(added(j)); j += 1
            } else {
                result.append(removed(i)); i += 1
            }
        }
        return result
    }

    /// Keeps changed lines and `context` lines around them.
    private static func collapse(_ lines: [CfgRawLine], context: Int) -> [CfgRawLine] {
        var keep = [Bool](repeating: false, count: lines.count)
        for (index, line) in lines.enumerated() where line.kind != .same {
            for near in max(0, index - context)...min(lines.count - 1, index + context) { keep[near] = true }
        }
        return lines.enumerated().filter { keep[$0.offset] }.map(\.element)
    }
}
