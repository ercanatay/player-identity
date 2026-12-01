import CryptoKit
import Foundation

// MARK: - §91.3 snapshots

enum CfgSnapshotReason: String, Codable, Sendable, Equatable {
    case manual, preWrite, changeDetected, preRestore

    var title: String {
        switch self {
        case .manual: return L10n.text(.cfgReasonManual)
        case .preWrite: return L10n.text(.cfgReasonPreWrite)
        case .changeDetected: return L10n.text(.cfgReasonChangeDetected)
        case .preRestore: return L10n.text(.cfgReasonPreRestore)
        }
    }

    /// Pruning order (§91.3): `changeDetected` goes first, `manual` last.
    var pruneRank: Int {
        switch self {
        case .changeDetected: return 0
        case .preWrite, .preRestore: return 1
        case .manual: return 2
        }
    }
}

struct CfgSnapshotFile: Codable, Sendable, Equatable {
    var name: String
    var sha256: String
    var size: Int
}

/// `manifest.json` of a snapshot (§91.3).
struct CfgSnapshotManifest: Codable, Sendable, Equatable {
    var createdAt: Date
    var reason: CfgSnapshotReason
    var files: [CfgSnapshotFile]
}

struct CfgSnapshotInfo: Identifiable, Sendable, Equatable {
    /// The folder name, `YYYYMMDD-HHMMSS` (a `-2` … suffix when two were made in one second).
    var id: String
    var manifest: CfgSnapshotManifest

    var createdAt: Date { manifest.createdAt }
    var reason: CfgSnapshotReason { manifest.reason }
}

enum CfgStoreError: Error, Sendable, Equatable {
    case noFiles
    case notFound
    case corrupt(String)
}

/// `cfg-snapshots/<profileID>/<gamedir>/<YYYYMMDD-HHMMSS>/` with the copies of the three files and `manifest.json`.
struct CfgSnapshotStore: Sendable {
    static let maxPerGamedir = 30
    static let manifestName = "manifest.json"
    static let knownName = "known.json"

    let root: URL
    let profile: String
    let gamedir: String
    var now: @Sendable () -> Date = { Date() }
    var timeZone: TimeZone = .current

    init(root: URL, profile: String, gamedir: String, now: @escaping @Sendable () -> Date = { Date() }, timeZone: TimeZone = .current) {
        self.root = root
        self.profile = profile
        self.gamedir = gamedir
        self.now = now
        self.timeZone = timeZone
    }

    var directory: URL {
        root.appendingPathComponent(profile, isDirectory: true).appendingPathComponent(gamedir, isDirectory: true)
    }

    static func sha256(_ bytes: [UInt8]) -> String {
        SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
    }

    /// The files of a gamedir as they are now (only the three; missing ones are absent).
    static func readCurrent(gamedir: URL) -> [CfgFile: [UInt8]] {
        var result: [CfgFile: [UInt8]] = [:]
        for file in CfgFile.allCases {
            let url = gamedir.appendingPathComponent(file.fileName, isDirectory: false)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue,
                  let data = try? Data(contentsOf: url) else { continue }
            result[file] = Array(data)
        }
        return result
    }

    static func digests(_ files: [CfgFile: [UInt8]]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: files.map { ($0.key.fileName, sha256($0.value)) })
    }

    private func folderName(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    @discardableResult
    func create(reason: CfgSnapshotReason, files: [CfgFile: [UInt8]]) throws -> CfgSnapshotInfo {
        guard !files.isEmpty else { throw CfgStoreError.noFiles }
        let date = now()
        let base = folderName(for: date)
        var id = base
        var counter = 2
        while FileManager.default.fileExists(atPath: directory.appendingPathComponent(id).path) {
            id = "\(base)-\(counter)"
            counter += 1
        }
        let folder = directory.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var records: [CfgSnapshotFile] = []
        for file in CfgFile.allCases {
            guard let bytes = files[file] else { continue }
            try Data(bytes).write(to: folder.appendingPathComponent(file.fileName, isDirectory: false), options: .atomic)
            records.append(CfgSnapshotFile(name: file.fileName, sha256: Self.sha256(bytes), size: bytes.count))
        }
        let manifest = CfgSnapshotManifest(createdAt: date, reason: reason, files: records)
        try HistoryCoding.makeEncoder(pretty: true).encode(manifest).write(
            to: folder.appendingPathComponent(Self.manifestName, isDirectory: false), options: .atomic)
        try? markKnown(Self.digests(files))
        try? prune()
        return CfgSnapshotInfo(id: id, manifest: manifest)
    }

    /// Newest first.
    func list() -> [CfgSnapshotInfo] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let decoder = HistoryCoding.makeDecoder()
        return names.compactMap { name -> CfgSnapshotInfo? in
            let url = directory.appendingPathComponent(name, isDirectory: true).appendingPathComponent(Self.manifestName)
            guard let data = try? Data(contentsOf: url), let manifest = try? decoder.decode(CfgSnapshotManifest.self, from: data) else { return nil }
            return CfgSnapshotInfo(id: name, manifest: manifest)
        }.sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
    }

    /// The files of a snapshot, each checked against its checksum (a damaged one is an error, never half used).
    func read(_ id: String) throws -> [CfgFile: [UInt8]] {
        guard let info = list().first(where: { $0.id == id }) else { throw CfgStoreError.notFound }
        var result: [CfgFile: [UInt8]] = [:]
        for record in info.manifest.files {
            guard let file = CfgFile.named(record.name) else { throw CfgStoreError.corrupt(record.name) }
            let url = directory.appendingPathComponent(id, isDirectory: true).appendingPathComponent(record.name)
            guard let data = try? Data(contentsOf: url), Self.sha256(Array(data)) == record.sha256 else { throw CfgStoreError.corrupt(record.name) }
            result[file] = Array(data)
        }
        return result
    }

    /// §91.3 keeps 30 per gamedir: the oldest `changeDetected` goes first, then the others by age, `manual` last.
    func prune(keeping limit: Int = CfgSnapshotStore.maxPerGamedir) throws {
        let all = list()
        guard all.count > limit else { return }
        let order = all.sorted { ($0.reason.pruneRank, $0.createdAt, $0.id) < ($1.reason.pruneRank, $1.createdAt, $1.id) }
        for info in order.prefix(all.count - limit) {
            try FileManager.default.removeItem(at: directory.appendingPathComponent(info.id, isDirectory: true))
        }
    }

    // MARK: change detection

    private struct Known: Codable { var digests: [String: String] }

    func markKnown(_ digests: [String: String]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try HistoryCoding.makeEncoder().encode(Known(digests: digests)).write(
            to: directory.appendingPathComponent(Self.knownName, isDirectory: false), options: .atomic)
    }

    /// The checksums the app last saw (its own snapshots and writes), or the newest snapshot's.
    func knownDigests() -> [String: String]? {
        if let data = try? Data(contentsOf: directory.appendingPathComponent(Self.knownName)),
           let known = try? HistoryCoding.makeDecoder().decode(Known.self, from: data) { return known.digests }
        return list().first.map { Dictionary(uniqueKeysWithValues: $0.manifest.files.map { ($0.name, $0.sha256) }) }
    }

    /// §91.3 "change detected": at launch and on Refresh, when the files differ from what the app last saw — at most one
    /// such snapshot per local day. Without any earlier state the first look counts as a change.
    @discardableResult
    func snapshotIfChanged(gamedir url: URL) -> CfgSnapshotInfo? {
        let current = Self.readCurrent(gamedir: url)
        guard !current.isEmpty else { return nil }
        let digests = Self.digests(current)
        if let known = knownDigests(), known == digests { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = now()
        if list().contains(where: { $0.reason == .changeDetected && calendar.isDate($0.createdAt, inSameDayAs: today) }) {
            return nil
        }
        return try? create(reason: .changeDetected, files: current)
    }

    // MARK: full backup bundle (§91.8)

    private struct BundleFile: Codable { var path: String; var data: Data }
    private struct Bundle: Codable { var schemaVersion: Int; var files: [BundleFile] }

    static let maxBundleBytes = 64 * 1024 * 1024

    /// Every file of `cfg-snapshots/` as one JSON document (the full backup carries it as one entry).
    static func bundle(root: URL) -> Data? {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { return nil }
        var files: [BundleFile] = []
        var total = 0
        let prefix = root.standardizedFileURL.path + "/"
        for case let url as URL in enumerator {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                  let data = try? Data(contentsOf: url) else { continue }
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(prefix) else { continue }
            total += data.count
            guard total <= maxBundleBytes else { return nil }
            files.append(BundleFile(path: String(path.dropFirst(prefix.count)), data: data))
        }
        guard !files.isEmpty else { return nil }
        files.sort { $0.path < $1.path }
        return try? HistoryCoding.makeEncoder().encode(Bundle(schemaVersion: 1, files: files))
    }

    private static func isAcceptedPath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\\") }) else { return false }
        let allowedNames = Set(CfgFile.allCases.map(\.fileName) + [manifestName, knownName])
        guard let last = parts.last, allowedNames.contains(last) else { return false }
        return last == knownName ? parts.count == 3 : parts.count == 4          // profile/gamedir[/id]/name
    }

    /// Whether `data` is a bundle this version can unpack.
    static func isValidBundle(_ data: Data) -> Bool {
        guard let bundle = try? HistoryCoding.makeDecoder().decode(Bundle.self, from: data), bundle.schemaVersion == 1 else { return false }
        return bundle.files.allSatisfy { isAcceptedPath($0.path) }
    }

    /// Writes the bundle's files under `root` (which must not hold anything else that matters: a restore moves the old
    /// folder aside first).
    static func unpack(_ data: Data, into root: URL) throws {
        guard let bundle = try? HistoryCoding.makeDecoder().decode(Bundle.self, from: data), bundle.schemaVersion == 1,
              bundle.files.allSatisfy({ isAcceptedPath($0.path) }) else { throw CfgStoreError.corrupt("cfg-snapshots") }
        for file in bundle.files {
            let url = root.appendingPathComponent(file.path, isDirectory: false)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.data.write(to: url, options: .atomic)
        }
        if bundle.files.isEmpty { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
    }
}

// MARK: - §91.2 / §91.5 writing

enum CfgWriteError: Error, Sendable, Equatable {
    case gameRunning
    /// A path other than `config.cfg` / `userconfig.cfg` / `autoexec.cfg` in the gamedir.
    case notAllowed
    /// The backup before the change could not be made: nothing was written.
    case snapshotFailed
    /// The files are not what the preview was made from.
    case changedSincePreview
    case writeFailed(String)
    case nothingToChange

    var text: String {
        switch self {
        case .gameRunning: return L10n.text(.cfgErrorGameRunning)
        case .notAllowed: return L10n.text(.cfgErrorNotAllowed)
        case .snapshotFailed: return L10n.text(.cfgErrorSnapshotFailed)
        case .changedSincePreview: return L10n.text(.cfgErrorChanged)
        case .writeFailed(let detail): return L10n.format(.cfgErrorWriteFailed, detail)
        case .nothingToChange: return L10n.text(.cfgErrorNothing)
        }
    }
}

/// New contents of config files, made from what the files were (`originals`); nothing is written until `commit`.
struct CfgWritePlan: Sendable, Equatable {
    var originals: [CfgFile: [UInt8]]
    var files: [CfgFile: [UInt8]]

    var changedFiles: [CfgFile] { CfgFile.allCases.filter { files[$0] != nil && files[$0] != originals[$0] } }

    /// Semantic differences the plan makes (what the preview shows).
    var changes: [CfgEntryChange] {
        var after = originals
        for (file, bytes) in files { after[file] = bytes }
        return CfgDiff.semantic(old: originals, new: after)
    }
}

struct CfgWriteOutcome: Sendable, Equatable {
    var changedFiles: [CfgFile]
    /// The snapshot taken before the write (`nil` when there was nothing to back up).
    var snapshot: CfgSnapshotInfo?
}

/// The only code that writes game config files. Every write: the game is not running → a snapshot (`preWrite` /
/// `preRestore`) → the `<file>.appbak` copy → an atomic replace. Only the three allowed names in the gamedir.
struct CfgWriter: Sendable {
    static let backupSuffix = ".appbak"

    let detector: any GameProcessDetecting
    let snapshots: CfgSnapshotStore

    /// §91.2: only these three files, directly inside the gamedir.
    static func isAllowed(_ url: URL, gamedir: URL) -> Bool {
        let target = url.standardizedFileURL
        guard CfgFile.named(target.lastPathComponent) != nil else { return false }
        return target.deletingLastPathComponent().standardizedFileURL.path == gamedir.standardizedFileURL.path
            && !url.pathComponents.contains("..")
    }

    func commit(_ plan: CfgWritePlan, gamedir: URL, reason: CfgSnapshotReason = .preWrite) throws -> CfgWriteOutcome {
        if detector.isGameRunning() { throw CfgWriteError.gameRunning }                // every write path is refused first
        let changed = plan.changedFiles
        guard !changed.isEmpty else { throw CfgWriteError.nothingToChange }
        let current = CfgSnapshotStore.readCurrent(gamedir: gamedir)
        guard current == plan.originals else { throw CfgWriteError.changedSincePreview }
        var snapshot: CfgSnapshotInfo?
        if !current.isEmpty {
            do { snapshot = try snapshots.create(reason: reason, files: current) } catch { throw CfgWriteError.snapshotFailed }
        }
        var written: [CfgFile] = []
        do {
            for file in changed {
                if detector.isGameRunning() { throw CfgWriteError.gameRunning }
                try Self.write(plan.files[file] ?? [], file: file, gamedir: gamedir, original: current[file])
                written.append(file)
            }
        } catch {
            for file in written.reversed() { try? Self.restoreOriginal(file, gamedir: gamedir, original: current[file]) }   // best effort
            if let error = error as? CfgWriteError { throw error }
            throw CfgWriteError.writeFailed(error.localizedDescription)
        }
        try? snapshots.markKnown(CfgSnapshotStore.digests(CfgSnapshotStore.readCurrent(gamedir: gamedir)))
        return CfgWriteOutcome(changedFiles: changed, snapshot: snapshot)
    }

    /// The single low-level write: the allowlist, the `.appbak` copy, a temporary file and a replace.
    static func write(_ bytes: [UInt8], file: CfgFile, gamedir: URL, original: [UInt8]?) throws {
        let url = gamedir.appendingPathComponent(file.fileName, isDirectory: false)
        try write(bytes, to: url, gamedir: gamedir, original: original)
    }

    static func write(_ bytes: [UInt8], to url: URL, gamedir: URL, original: [UInt8]?) throws {
        guard isAllowed(url, gamedir: gamedir) else { throw CfgWriteError.notAllowed }
        let fileManager = FileManager.default
        let directory = url.deletingLastPathComponent()
        if let original {
            try Data(original).write(to: directory.appendingPathComponent(url.lastPathComponent + backupSuffix), options: .atomic)
        }
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp", isDirectory: false)
        try Data(bytes).write(to: temporary)
        do {
            if fileManager.fileExists(atPath: url.path) {
                _ = try fileManager.replaceItemAt(url, withItemAt: temporary)
            } else {
                try fileManager.moveItem(at: temporary, to: url)
            }
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
    }

    private static func restoreOriginal(_ file: CfgFile, gamedir: URL, original: [UInt8]?) throws {
        let url = gamedir.appendingPathComponent(file.fileName, isDirectory: false)
        if let original { try write(original, to: url, gamedir: gamedir, original: nil) } else { try FileManager.default.removeItem(at: url) }
    }
}

// MARK: - §91.5 restore

enum CfgRestorePlanner {
    /// Whole files: each file of the snapshot replaces the current one (files the snapshot lacks stay).
    static func all(snapshot: [CfgFile: [UInt8]], current: [CfgFile: [UInt8]]) -> CfgWritePlan {
        var files = current
        for (file, bytes) in snapshot { files[file] = bytes }
        return CfgWritePlan(originals: current, files: files)
    }

    /// Chosen keys only (`CfgEntryChange.id` values of the semantic diff snapshot → current): a changed or removed key
    /// takes the snapshot's line, a key added since the snapshot is commented out. Everything else stays byte for byte.
    static func keys(_ ids: Set<String>, snapshot: [CfgFile: [UInt8]], current: [CfgFile: [UInt8]]) -> CfgWritePlan {
        var files = current
        // The diff the user saw: current → snapshot.
        for change in CfgDiff.semantic(old: current, new: snapshot) where ids.contains(change.id) {
            let bytes = files[change.file] ?? []
            switch change.kind {
            case .changed, .added:
                if let raw = change.newRaw { files[change.file] = CfgEditor.setLine(id: change.entryID, to: raw, in: bytes) }
            case .removed:
                files[change.file] = CfgEditor.commentOut(id: change.entryID, in: bytes)
            }
        }
        return CfgWritePlan(originals: current, files: files)
    }
}
