import Foundation

// MARK: - §91.6 config sets

enum CfgSetEntryKind: String, Codable, Sendable, Equatable {
    case bind, cvar

    var entryKind: CfgEntryKind { self == .bind ? .bind : .cvar }
}

struct CfgSetEntry: Codable, Sendable, Equatable, Hashable {
    var kind: CfgSetEntryKind
    var key: String
    var value: String

    var id: String { "\(kind.rawValue) \(key.lowercased())" }

    /// The file this entry is written to (§91.6 table).
    var target: CfgFile { CfgTargetTable.target(kind: kind.entryKind, key: key) }

    var forbidden: CfgForbidden.Reason? { CfgForbidden.check(kind: kind.entryKind, key: key, value: value) }
}

/// A named subset of keys (cvars and binds), not a whole file.
struct CfgSet: Codable, Sendable, Equatable, Identifiable {
    static let maxEntries = 1000
    static let maxNameLength = 60

    var id: UUID
    var name: String
    var entries: [CfgSetEntry]
    /// §91.6 profiles that use this set (a profile belongs to at most one set).
    var linkedProfileIDs: [UUID]

    init(id: UUID = UUID(), name: String, entries: [CfgSetEntry], linkedProfileIDs: [UUID] = []) {
        self.id = id
        self.name = name
        self.entries = entries
        self.linkedProfileIDs = linkedProfileIDs
    }

    var isValid: Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.count <= Self.maxNameLength && !entries.isEmpty && entries.count <= Self.maxEntries
            && entries.allSatisfy { $0.forbidden == nil }
    }
}

enum CfgSetError: Error, Sendable, Equatable {
    case invalidName
    case empty
    case tooMany
    case forbidden(CfgSetEntry, CfgForbidden.Reason)
    case notFound

    var text: String {
        switch self {
        case .invalidName: return L10n.text(.cfgSetsName)
        case .empty: return L10n.text(.cfgSetsEmpty)
        case .tooMany: return L10n.format(.cfgSetsEntries, String(CfgSet.maxEntries))
        case .forbidden(let entry, let reason): return L10n.format(.cfgErrorForbidden, "\(entry.key): \(reason.text)")
        case .notFound: return L10n.text(.cfgSetsEmpty)
        }
    }
}

enum CfgSetBuilder {
    struct Built: Sendable, Equatable {
        var entries: [CfgSetEntry]
        /// What the forbidden list kept out.
        var rejected: [(entry: CfgSetEntry, reason: CfgForbidden.Reason)]

        static func == (lhs: Built, rhs: Built) -> Bool {
            lhs.entries == rhs.entries && lhs.rejected.map(\.entry) == rhs.rejected.map(\.entry)
        }
    }

    /// The bind and cvar lines of `files` whose ids (`bind mouse1`, `cvar sensitivity`) are chosen (`nil` = all); the last
    /// line of a key wins; forbidden ones are left out and reported.
    static func entries(from files: [CfgFile: [UInt8]], ids: Set<String>? = nil) -> Built {
        var byID: [String: CfgSetEntry] = [:]
        var order: [String] = []
        for file in CfgFile.allCases {
            for entry in CfgParser.entries(of: files[file] ?? []) where entry.kind == .bind || entry.kind == .cvar {
                if let ids, !ids.contains(entry.id) { continue }
                let item = CfgSetEntry(kind: entry.kind == .bind ? .bind : .cvar, key: entry.key, value: entry.value)
                if byID[item.id] == nil { order.append(item.id) }
                byID[item.id] = item
            }
        }
        var built = Built(entries: [], rejected: [])
        for id in order {
            guard let item = byID[id] else { continue }
            if let reason = item.forbidden { built.rejected.append((item, reason)) } else { built.entries.append(item) }
        }
        return built
    }

    static func make(name: String, entries: [CfgSetEntry], id: UUID = UUID()) -> Result<CfgSet, CfgSetError> {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= CfgSet.maxNameLength else { return .failure(.invalidName) }
        guard !entries.isEmpty else { return .failure(.empty) }
        guard entries.count <= CfgSet.maxEntries else { return .failure(.tooMany) }
        for entry in entries { if let reason = entry.forbidden { return .failure(.forbidden(entry, reason)) } }
        return .success(CfgSet(id: id, name: trimmed, entries: entries))
    }
}

enum CfgSetPlanner {
    /// §91.6 merge: per entry, in its target file, an existing line changes and a missing one is appended; no other line is
    /// touched. A forbidden entry (a set read from a damaged or hand-edited file) stops the whole apply.
    static func plan(_ set: CfgSet, current: [CfgFile: [UInt8]]) -> Result<CfgWritePlan, CfgSetError> {
        for entry in set.entries { if let reason = entry.forbidden { return .failure(.forbidden(entry, reason)) } }
        var files = current
        for entry in set.entries {
            let target = entry.target
            files[target] = CfgEditor.merge(kind: entry.kind.entryKind, key: entry.key, value: entry.value, into: files[target] ?? [])
        }
        return .success(CfgWritePlan(originals: current, files: files))
    }
}

// MARK: - cfg-sets.json

/// `cfg-sets.json`: `{schemaVersion: 1, sets: [...]}`. Sets that are damaged or hold something forbidden are not loaded.
struct CfgSetStore: Sendable {
    let fileURL: URL

    private struct Document: Codable {
        var schemaVersion: Int
        var sets: [CfgSet]
    }

    func load() -> [CfgSet] {
        guard let data = try? Data(contentsOf: fileURL),
              let document = try? HistoryCoding.makeDecoder().decode(Document.self, from: data), document.schemaVersion == 1 else { return [] }
        return document.sets.filter(\.isValid)
    }

    func save(_ sets: [CfgSet]) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try HistoryCoding.makeEncoder(pretty: true).encode(Document(schemaVersion: 1, sets: sets)).write(to: fileURL, options: .atomic)
    }

    static func isValidDocument(_ data: Data) -> Bool {
        (try? HistoryCoding.makeDecoder().decode(Document.self, from: data)).map { $0.schemaVersion == 1 } ?? false
    }
}

// MARK: - .picfgset

/// `.picfgset`: `{schemaVersion: 1, name, entries: [{kind, key, value}]}` (§91.6).
enum CfgSetShare {
    static let fileExtension = "picfgset"
    static let maxBytes = 1024 * 1024

    private struct Document: Codable {
        var schemaVersion: Int
        var name: String
        var entries: [CfgSetEntry]
    }

    enum ImportError: Error, Sendable, Equatable {
        case tooLarge, notASet, unsupportedSchema(Int), invalidName, nothingAllowed

        var text: String {
            switch self {
            case .tooLarge, .notASet, .unsupportedSchema, .invalidName: return L10n.text(.cfgErrorNotASet)
            case .nothingAllowed: return L10n.text(.cfgSetsEmpty)
            }
        }
    }

    struct Preview: Sendable, Equatable {
        var name: String
        var accepted: [CfgSetEntry]
        var rejected: [(entry: CfgSetEntry, reason: CfgForbidden.Reason)]

        static func == (lhs: Preview, rhs: Preview) -> Bool {
            lhs.name == rhs.name && lhs.accepted == rhs.accepted && lhs.rejected.map(\.entry) == rhs.rejected.map(\.entry)
        }
    }

    static func export(_ set: CfgSet) throws -> Data {
        try HistoryCoding.makeEncoder(pretty: true).encode(Document(schemaVersion: 1, name: set.name, entries: set.entries))
    }

    /// The preview of an import: what would be kept and what the forbidden list leaves out. Nothing is stored.
    static func preview(_ data: Data) -> Result<Preview, ImportError> {
        guard data.count <= maxBytes else { return .failure(.tooLarge) }
        struct Header: Decodable { let schemaVersion: Int }
        guard let header = try? JSONDecoder().decode(Header.self, from: data) else { return .failure(.notASet) }
        guard header.schemaVersion == 1 else { return .failure(.unsupportedSchema(header.schemaVersion)) }
        guard let document = try? JSONDecoder().decode(Document.self, from: data) else { return .failure(.notASet) }
        let name = document.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= CfgSet.maxNameLength else { return .failure(.invalidName) }
        var preview = Preview(name: name, accepted: [], rejected: [])
        var seen = Set<String>()
        for entry in document.entries.prefix(CfgSet.maxEntries) {
            if let reason = entry.forbidden {
                preview.rejected.append((entry, reason))
            } else if seen.insert(entry.id).inserted {
                preview.accepted.append(entry)
            }
        }
        return preview.accepted.isEmpty ? .failure(.nothingAllowed) : .success(preview)
    }
}

// MARK: - Sync (§91.8)

/// Keeps a profile in at most one set: `profileID` is taken out of every set and put into `set` (`nil` = unlinked).
enum CfgSetLinks {
    static func link(_ profileID: UUID, to setID: UUID?, in sets: [CfgSet]) -> [CfgSet] {
        sets.map { set in
            var copy = set
            copy.linkedProfileIDs.removeAll { $0 == profileID }
            if copy.id == setID { copy.linkedProfileIDs.append(profileID) }
            return copy
        }
    }

    static func set(for profileID: UUID, in sets: [CfgSet]) -> CfgSet? {
        sets.first { $0.linkedProfileIDs.contains(profileID) }
    }
}
