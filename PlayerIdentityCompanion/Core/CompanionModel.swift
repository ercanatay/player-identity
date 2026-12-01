import Foundation
import Observation
import PlayerIdentityShared

/// Everything the companion reaches outside itself, behind protocols (§96: fakes in the tests).
struct CompanionDependencies: Sendable {
    var files: any CompanionFileSystem
    var folders: any FolderAccess
    var preferences: any CompanionPreferences
    /// The only network use of the app: A2S_INFO when the user presses "Live query" (§95.6).
    var query: ServerQuery
    var widgetCacheURL: URL?
    var reloadWidgets: @Sendable () -> Void
    var now: @Sendable () -> Date

    static func live(reloadWidgets: @escaping @Sendable () -> Void = {}) -> CompanionDependencies {
        CompanionDependencies(files: LocalCompanionFileSystem(), folders: SecurityScopedFolderAccess(),
                              preferences: UserDefaultsPreferences(), query: ServerQuery(),
                              widgetCacheURL: CompanionWidgetCache.defaultURL(), reloadWidgets: reloadWidgets, now: { Date() })
    }
}

/// The state of one "Live query" (phone → server, A2S_INFO only).
enum LiveQueryState: Sendable, Equatable {
    case running
    case done(LiveServerInfo)
    case failed(ServerQueryFailure)
}

/// The companion's state: the last snapshot read from the sync folder (read only), the live query results and the
/// background-refresh baseline. There is no ban check anywhere in it, and nothing here writes into the sync folder.
@MainActor
@Observable
final class CompanionModel {
    private let deps: CompanionDependencies

    /// Result of the last read.
    private(set) var load: SnapshotLoad = .needsFolder
    /// The last good snapshot (kept on screen when a later read fails).
    private(set) var snapshot: StatusSnapshot?
    private(set) var lastReadAt: Date?
    private(set) var isLoading = false
    /// Phone-side A2S_INFO results; they never change the Mac's decision.
    private(set) var liveQueries: [UUID: LiveQueryState] = [:]

    init(deps: CompanionDependencies) {
        self.deps = deps
        if let cached = widgetCache.load() { snapshot = cached }
    }

    private var widgetCache: CompanionWidgetCache { CompanionWidgetCache(fileURL: deps.widgetCacheURL, files: deps.files) }
    private var reader: SnapshotReader { SnapshotReader(files: deps.files, folders: deps.folders) }

    var hasFolder: Bool { deps.preferences.data(forKey: CompanionPreferenceKey.folderBookmark) != nil }

    /// A problem with the folder / file to show above the data (or instead of it).
    var problemKey: CompanionL10nKey? {
        switch load {
        case .loaded, .needsFolder: return nil
        case .folderUnavailable: return .setupFolderGone
        case .noSnapshot: return .setupNoFile
        case .unreadable: return .setupUnreadable
        }
    }

    func staleBanner(now: Date) -> String? {
        snapshot.flatMap { SnapshotFreshness.banner(writtenAt: $0.writtenAt, now: now) }
    }

    func server(_ id: UUID) -> StatusSnapshot.Server? { snapshot?.servers.first { $0.id == id } }

    var ownerServers: [StatusSnapshot.Server] { snapshot?.servers.filter(\.owner) ?? [] }

    func incidents(for serverID: UUID) -> [StatusSnapshot.Incident] {
        (snapshot?.ownerIncidents ?? []).filter { $0.serverID == serverID }.sorted { $0.start > $1.start }
    }

    // MARK: Folder

    /// The folder picked in `UIDocumentPickerViewController`: its bookmark goes into the companion's preferences.
    func chooseFolder(_ url: URL) async {
        let folders = deps.folders
        let granted = folders.startAccessing(url)
        let bookmark = try? folders.bookmark(for: url)
        if granted { folders.stopAccessing(url) }
        guard let bookmark else {
            load = .folderUnavailable
            return
        }
        deps.preferences.set(bookmark, forKey: CompanionPreferenceKey.folderBookmark)
        deps.preferences.set(nil, forKey: CompanionPreferenceKey.watchState)     // a new folder starts a new baseline
        snapshot = nil
        liveQueries = [:]
        await reload()
    }

    // MARK: Reading

    /// Pull to refresh / app start: reads the file again. The notification baseline moves silently (what is on screen
    /// is not notified again later).
    func reload() async {
        _ = await read(notify: false)
    }

    /// `BGAppRefreshTask`: reads the file and returns the local notifications for what changed since the last read.
    func backgroundRefresh() async -> [CompanionNotification] {
        await read(notify: true)
    }

    private func read(notify: Bool) async -> [CompanionNotification] {
        isLoading = true
        defer { isLoading = false }
        let bookmark = deps.preferences.data(forKey: CompanionPreferenceKey.folderBookmark)
        let reader = reader
        let outcome = await Task.detached { reader.read(bookmark: bookmark) }.value
        if let renewed = outcome.renewedBookmark { deps.preferences.set(renewed, forKey: CompanionPreferenceKey.folderBookmark) }
        load = outcome.load
        lastReadAt = deps.now()
        guard let fresh = outcome.load.snapshot else { return [] }
        let changed = fresh != snapshot
        snapshot = fresh
        if changed {
            widgetCache.store(fresh)
            deps.reloadWidgets()
        }
        let previous = deps.preferences.data(forKey: CompanionPreferenceKey.watchState)
            .flatMap { try? JSONDecoder().decode(CompanionWatchState.self, from: $0) }
        let (events, state) = ChangeDetector.diff(previous: previous, snapshot: fresh)
        if let data = try? JSONEncoder().encode(state) { deps.preferences.set(data, forKey: CompanionPreferenceKey.watchState) }
        return notify ? events.map(CompanionNotification.init) : []
    }

    // MARK: Live query (§95.4)

    /// Phone → server A2S_INFO for the server's address from the snapshot. One at a time per server; the result is shown
    /// next to the Mac's data ("measured from this phone") and never replaces the Mac's decision.
    func liveQuery(_ serverID: UUID) async {
        guard let server = server(serverID), liveQueries[serverID] != .running else { return }
        liveQueries[serverID] = .running
        let query = deps.query
        let result = await query.info(host: server.host, port: server.port)
        switch result {
        case .success(let info): liveQueries[serverID] = .done(info)
        case .failure(let failure): liveQueries[serverID] = .failed(failure)
        }
    }
}
