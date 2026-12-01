import Foundation
import PlayerIdentityShared

// MARK: - §95.3 Files: the sync folder is read, never written
//
// The companion touches two places: the user's sync folder (iCloud Drive), which it only *reads*, and its own
// containers (preferences, the widget cache in the App Group), which it writes. Every file access goes through
// `CompanionFileSystem` so the tests can prove that not a single write call reaches the sync folder (§95.7-1).

protocol CompanionFileSystem: Sendable {
    /// `nil` when the file does not exist.
    func read(_ url: URL) throws -> Data?
    /// Atomic write (temporary file + rename). Only ever called for the companion's own containers.
    func write(_ data: Data, to url: URL) throws
}

/// The real file system. A read in a cloud folder is coordinated (`NSFileCoordinator`), and a file that is not downloaded
/// yet is requested from iCloud first — neither writes anything into the folder.
struct LocalCompanionFileSystem: CompanionFileSystem {
    init() {}

    func read(_ url: URL) throws -> Data? {
        let manager = FileManager.default
        if manager.isUbiquitousItem(at: url) { try? manager.startDownloadingUbiquitousItem(at: url) }
        var coordinatorError: NSError?
        var result: Result<Data?, any Error> = .success(nil)
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinatorError) { readURL in
            guard manager.fileExists(atPath: readURL.path) else {
                result = .success(nil)
                return
            }
            result = Result { try Data(contentsOf: readURL) }
        }
        if let coordinatorError {
            if coordinatorError.domain == NSCocoaErrorDomain, coordinatorError.code == NSFileReadNoSuchFileError { return nil }
            throw coordinatorError
        }
        return try result.get()
    }

    func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}

/// Security-scoped bookmark of the folder the user picked (`UIDocumentPickerViewController`).
protocol FolderAccess: Sendable {
    func bookmark(for folder: URL) throws -> Data
    /// The folder and whether the bookmark is stale (should be re-created).
    func resolve(_ bookmark: Data) throws -> (url: URL, isStale: Bool)
    /// `true` when access was granted and must be balanced with `stopAccessing`.
    func startAccessing(_ folder: URL) -> Bool
    func stopAccessing(_ folder: URL)
}

struct SecurityScopedFolderAccess: FolderAccess {
    init() {}

    func bookmark(for folder: URL) throws -> Data {
        try folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    func resolve(_ bookmark: Data) throws -> (url: URL, isStale: Bool) {
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        return (url, stale)
    }

    func startAccessing(_ folder: URL) -> Bool { folder.startAccessingSecurityScopedResource() }

    func stopAccessing(_ folder: URL) { folder.stopAccessingSecurityScopedResource() }
}

/// The companion's own preferences (the bookmark and the notification baseline). Never the sync folder.
protocol CompanionPreferences: Sendable {
    func data(forKey key: String) -> Data?
    func set(_ data: Data?, forKey key: String)
}

struct UserDefaultsPreferences: CompanionPreferences, @unchecked Sendable {
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func data(forKey key: String) -> Data? { defaults.data(forKey: key) }

    func set(_ data: Data?, forKey key: String) {
        if let data { defaults.set(data, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
}

enum CompanionPreferenceKey {
    static let folderBookmark = "companion.folderBookmark"
    static let watchState = "companion.watchState"
}

// MARK: - Reading status-snapshot.json

enum SnapshotLoad: Sendable, Equatable {
    /// No folder chosen yet: the setup guide.
    case needsFolder
    /// The bookmark no longer resolves or the folder can't be opened.
    case folderUnavailable
    /// The folder has no `status-snapshot.json` (the Mac's sync folder is elsewhere, or the Mac never wrote it).
    case noSnapshot
    /// Damaged JSON or another schema version.
    case unreadable
    case loaded(StatusSnapshot)

    var snapshot: StatusSnapshot? {
        if case .loaded(let snapshot) = self { return snapshot }
        return nil
    }
}

/// Opens the bookmarked folder, reads `status-snapshot.json` and closes it again. Read only.
struct SnapshotReader: Sendable {
    var files: any CompanionFileSystem
    var folders: any FolderAccess

    struct Outcome: Sendable, Equatable {
        var load: SnapshotLoad
        /// A fresh bookmark when the old one was stale (saved in the companion's preferences, not in the folder).
        var renewedBookmark: Data?
    }

    static func snapshotURL(in folder: URL) -> URL {
        folder.appendingPathComponent(StatusSnapshot.fileName, isDirectory: false)
    }

    func read(bookmark: Data?) -> Outcome {
        guard let bookmark else { return Outcome(load: .needsFolder) }
        guard let resolved = try? folders.resolve(bookmark) else { return Outcome(load: .folderUnavailable) }
        let folder = resolved.url
        let granted = folders.startAccessing(folder)
        defer { if granted { folders.stopAccessing(folder) } }
        let renewed = resolved.isStale ? try? folders.bookmark(for: folder) : nil
        let data: Data?
        do {
            data = try files.read(Self.snapshotURL(in: folder))
        } catch {
            return Outcome(load: .folderUnavailable, renewedBookmark: renewed)
        }
        guard let data else { return Outcome(load: .noSnapshot, renewedBookmark: renewed) }
        return Outcome(load: Self.decode(data), renewedBookmark: renewed)
    }

    static func decode(_ data: Data) -> SnapshotLoad {
        guard let snapshot = try? StatusSnapshot.decode(data), snapshot.schemaVersion == StatusSnapshot.currentSchemaVersion else {
            return .unreadable
        }
        return .loaded(snapshot)
    }
}

// MARK: - §95.5 Widget cache (the companion's App Group container)

/// The widget can't open the security-scoped folder itself, so the app keeps a copy of the last good snapshot in its
/// own App Group container. This is the companion's container, not the sync folder.
struct CompanionWidgetCache: Sendable {
    static let appGroup = "group.tr.ercanatay.playeridentity.companion"
    static let fileName = "widget-status.json"

    /// `nil` when the App Group container is not available (e.g. an unsigned build).
    var fileURL: URL?
    var files: any CompanionFileSystem

    static func defaultURL() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent(fileName, isDirectory: false)
    }

    func store(_ snapshot: StatusSnapshot) {
        guard let fileURL, let data = try? snapshot.encoded() else { return }
        try? files.write(data, to: fileURL)
    }

    func load() -> StatusSnapshot? {
        guard let fileURL, let data = try? files.read(fileURL) else { return nil }
        return SnapshotReader.decode(data).snapshot
    }
}
