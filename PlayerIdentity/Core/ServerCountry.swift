import Foundation

// MARK: - §80/§81 GameTracker (country + server information, one request)

/// What the GameTracker server page told: the two-letter country code and the §81 information. Either may be `nil`.
struct GameTrackerPage: Sendable, Equatable {
    var country: String?
    var info: GameTrackerInfo?
}

/// §81.1 the stored GameTracker facts of one server. Nothing else (no player names, no SteamID, no IP) is kept.
struct GameTrackerInfo: Codable, Sendable, Equatable {
    var rank: Int?
    var percentile: Int?
    /// `2 minutes 9 seconds ago` and the approximate time it stands for (page time of the lookup minus that age).
    var lastScannedText: String?
    var lastScannedAt: Date?
    var players: Int?
    var maxPlayers: Int?
    var bots: Int?
    var monthlyAverage: Int?
    var serverManager: String?
    var clanName: String?
    var clanURL: URL?
    /// 160×120 map image of the page (`nil` = none / `nomap`: the panel shows a placeholder).
    var mapImageURL: URL?
    var pageURL: URL

    init(pageURL: URL, rank: Int? = nil, percentile: Int? = nil, lastScannedText: String? = nil,
         lastScannedAt: Date? = nil, players: Int? = nil, maxPlayers: Int? = nil, bots: Int? = nil,
         monthlyAverage: Int? = nil, serverManager: String? = nil, clanName: String? = nil, clanURL: URL? = nil,
         mapImageURL: URL? = nil) {
        self.pageURL = pageURL
        self.rank = rank
        self.percentile = percentile
        self.lastScannedText = lastScannedText
        self.lastScannedAt = lastScannedAt
        self.players = players
        self.maxPlayers = maxPlayers
        self.bots = bots
        self.monthlyAverage = monthlyAverage
        self.serverManager = serverManager
        self.clanName = clanName
        self.clanURL = clanURL
        self.mapImageURL = mapImageURL
    }

    /// §83.3 the server banner shown when the map image is missing (404 / `nomap`).
    static func bannerURL(host: String, port: Int) -> URL? {
        GameTrackerFetcher.addressComponent(host: host, port: port)
            .flatMap { URL(string: "https://cache.gametracker.com/server_info/\($0)/banner_560x95.png") }
    }

    /// The game folder of the stored map image path (`…/160x120/<game>/<map>.jpg`), used to build the image of the map
    /// the server plays now.
    var gameFolder: String? {
        guard let parts = mapImageURL?.pathComponents, let index = parts.firstIndex(of: "160x120"),
              parts.count == index + 3 else { return nil }
        return parts[index + 1]
    }

    /// `#12` (list badge); `nil` without a rank.
    var rankBadge: String? { rank.map { "#\($0)" } }

    /// `#12 · %97` (detail panel).
    var rankText: String? {
        guard let rank else { return nil }
        return percentile.map { "#\(rank) · %\($0)" } ?? "#\(rank)"
    }

    /// `9/32`.
    var playersText: String? {
        guard let players else { return nil }
        return maxPlayers.map { "\(players)/\($0)" } ?? String(players)
    }

    /// §81.2 the 160×120 image of an A2S map name; `nomap` / an unusable name → `nil` (placeholder).
    static func mapImageURL(map: String?, game: String? = nil) -> URL? {
        guard let name = map?.trimmingCharacters(in: .whitespaces).lowercased(), !name.isEmpty, name != "nomap",
              name.range(of: #"^[a-z0-9_\-.]{1,64}$"#, options: .regularExpression) != nil else { return nil }
        let folder = game.flatMap { $0.range(of: #"^[a-z0-9_\-]{1,24}$"#, options: .regularExpression) != nil ? $0 + "/" : nil } ?? ""
        return URL(string: "https://image.gametracker.com/images/maps/160x120/\(folder)\(name).jpg")
    }
}

/// Looks up one server's GameTracker page. Never throws: any failure (network, HTTP error, unreadable page) is `nil`.
protocol GameTrackerFetching: Sendable {
    func fetch(host: String, port: Int) async -> GameTrackerPage?
}

/// Default when nothing is injected (tests): no request.
struct UnavailableGameTrackerFetcher: GameTrackerFetching {
    init() {}
    func fetch(host: String, port: Int) async -> GameTrackerPage? { nil }
}

/// At most one GameTracker request at a time (§81.3).
actor GameTrackerGate {
    static let shared = GameTrackerGate()
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }
}

/// GET `https://www.gametracker.com/server_info/<host>:<port>/` (10 s, GET only: no cookie, no body, no credentials).
struct GameTrackerFetcher: GameTrackerFetching {
    static let timeout: TimeInterval = 10

    let http: any HTTPClient
    let now: @Sendable () -> Date
    let gate: GameTrackerGate

    init(http: any HTTPClient = CookielessHTTPClient(), now: @escaping @Sendable () -> Date = { Date() },
         gate: GameTrackerGate = .shared) {
        self.http = http
        self.now = now
        self.gate = gate
    }

    /// `<host>:<port>` as GameTracker writes it in a path: host percent-encoded, an IPv6 address in square brackets.
    static func addressComponent(host: String, port: Int) -> String? {
        let trimmed = host.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, HostValidator.isValidPort(port) else { return nil }
        let encoded: String
        if trimmed.contains(":") {
            encoded = "[" + trimmed + "]"
        } else {
            guard let value = trimmed.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed) else { return nil }
            encoded = value
        }
        return "\(encoded):\(port)"
    }

    static func url(host: String, port: Int) -> URL? {
        addressComponent(host: host, port: port).flatMap { URL(string: "https://www.gametracker.com/server_info/\($0)/") }
    }

    func fetch(host: String, port: Int) async -> GameTrackerPage? {
        guard let url = Self.url(host: host, port: port) else { return nil }
        await gate.acquire()
        defer { Task { await gate.release() } }
        do {
            let result = try await http.get(url, timeout: Self.timeout)
            guard (200..<300).contains(result.statusCode) else { return nil }
            return GameTrackerParser.parse(html: String(decoding: result.data, as: UTF8.self), pageURL: url, now: now())
        } catch {
            return nil
        }
    }
}

/// Label-based, defensive parsing of the (English) server page: a missing field is `nil`, a changed page never traps.
enum GameTrackerParser {
    private static let flagPattern = #"/images/flags/([A-Za-z]{2})\.gif"#

    /// The first flag path of the page, lower-cased; `nil` when the page has none.
    static func country(html: String) -> String? {
        guard let range = html.range(of: flagPattern, options: .regularExpression) else { return nil }
        let code = String(html[range]).dropFirst("/images/flags/".count).prefix(2).lowercased()
        return code.count == 2 ? String(code) : nil
    }

    /// `nil` when nothing at all could be read; otherwise the country and the information found.
    static func parse(html: String, pageURL: URL, now: Date) -> GameTrackerPage? {
        let country = country(html: html)
        var info = GameTrackerInfo(pageURL: pageURL)
        var found = false

        if let rankText = value(after: "Game Server Rank:", in: html) {
            info.rank = firstInt(in: rankText, pattern: #"(\d+)\s*(?:st|nd|rd|th)"#)
            info.percentile = firstInt(in: rankText, pattern: #"(\d+)\s*(?:st|nd|rd|th)\s+Percentile"#)
        }
        if let scanned = html.range(of: #"Last scanned\s+(.{1,80}?)\s+ago"#, options: .regularExpression) {
            let text = collapse(strip(String(html[scanned])))
            if let age = text.range(of: #"(?<=Last scanned ).*"#, options: .regularExpression) {
                let body = String(text[age])                         // `2 minutes 9 seconds ago`
                info.lastScannedText = body
                if let seconds = ageSeconds(body) { info.lastScannedAt = now.addingTimeInterval(-seconds) }
            }
        }
        if let players = value(after: "Current Players:", in: html) {
            let numbers = ints(in: players)
            info.players = numbers.first
            if numbers.count > 1 { info.maxPlayers = numbers[1] }
        }
        info.bots = value(after: "Current Bots:", in: html).flatMap { ints(in: $0).first }
        info.monthlyAverage = value(after: "Average (past month):", in: html).flatMap { ints(in: $0).first }
        info.serverManager = linkText(after: "Server Manager:", in: html, within: 400)
        if let clanRange = html.range(of: "Clan:") {
            let tail = String(html[clanRange.upperBound...].prefix(1200))
            info.clanName = linkText(after: "", in: tail, within: 400)
            if let urlRange = tail.range(of: "URL:") {
                let urlTail = String(tail[urlRange.upperBound...])
                if let text = linkText(after: "", in: urlTail, within: 400),
                   let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) {
                    info.clanURL = url
                }
            }
        }
        if let image = html.range(of: #"//image\.gametracker\.com/images/maps/160x120/[A-Za-z0-9_\-./]{1,120}\.jpg"#,
                                  options: .regularExpression) {
            let text = "https:" + String(html[image])
            if !text.hasSuffix("/nomap.jpg") { info.mapImageURL = URL(string: text) }
        }
        found = info.rank != nil || info.lastScannedText != nil || info.players != nil || info.bots != nil
            || info.monthlyAverage != nil || info.serverManager != nil || info.clanName != nil || info.mapImageURL != nil
        guard country != nil || found else { return nil }
        return GameTrackerPage(country: country, info: found ? info : nil)
    }

    // MARK: helpers

    /// The page text after a label, up to the next label (`item_color_title`) or 300 characters, tags removed.
    private static func value(after label: String, in html: String) -> String? {
        guard let range = html.range(of: label) else { return nil }
        var tail = String(html[range.upperBound...].prefix(300))
        if let next = tail.range(of: "item_color_title") { tail = String(tail[..<next.lowerBound]) }
        let text = collapse(strip(tail))
        return text.isEmpty ? nil : text
    }

    /// The text of the first link after a label (`""` = from the start), at most `within` characters ahead.
    private static func linkText(after label: String, in html: String, within: Int) -> String? {
        var tail = Substring(html)
        if !label.isEmpty {
            guard let range = html.range(of: label) else { return nil }
            tail = html[range.upperBound...]
        }
        let window = String(tail.prefix(within))
        guard let open = window.range(of: #"<a\b[^>]*>"#, options: .regularExpression),
              let close = window.range(of: "</a>", range: open.upperBound..<window.endIndex) else { return nil }
        let text = collapse(strip(String(window[open.upperBound..<close.lowerBound])))
        return text.isEmpty ? nil : text
    }

    private static func strip(_ html: String) -> String {
        let withoutTags = html.replacingOccurrences(of: #"<[^>]*>"#, with: " ", options: .regularExpression)
        return withoutTags.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#039;", with: "'").replacingOccurrences(of: "&nbsp;", with: " ")
    }

    private static func collapse(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private static func ints(in text: String) -> [Int] {
        var result: [Int] = []
        var rest = Substring(text)
        while let range = rest.range(of: #"\d{1,9}"#, options: .regularExpression) {
            if let value = Int(rest[range]) { result.append(value) }
            rest = rest[range.upperBound...]
        }
        return result
    }

    private static func firstInt(in text: String, pattern: String) -> Int? {
        guard let range = text.range(of: pattern, options: .regularExpression) else { return nil }
        return ints(in: String(text[range])).first
    }

    /// `1 minute 45 seconds ago` → seconds (`nil` when no unit is understood).
    static func ageSeconds(_ text: String) -> TimeInterval? {
        let units: [(String, TimeInterval)] = [("second", 1), ("minute", 60), ("hour", 3600), ("day", 86400),
                                               ("week", 604_800)]
        var total: TimeInterval = 0
        var understood = false
        let words = text.lowercased().split(separator: " ").map(String.init)
        for (index, word) in words.enumerated() where index > 0 {
            guard let count = Double(words[index - 1]) else { continue }
            if let unit = units.first(where: { word.hasPrefix($0.0) }) {
                total += count * unit.1
                understood = true
            }
        }
        return understood ? total : nil
    }
}

/// §81 the lookup switch: one key for the country (§80) and the GameTracker information; the older §80 key migrates.
enum GameTrackerSettings {
    static let key = "gametrackerEnabled"
    static let legacyKey = "countryLookupEnabled"

    /// `true` unless the user switched it off. A value of the old key is moved to the new one once.
    static func isEnabled(_ defaults: UserDefaults) -> Bool {
        if let value = defaults.object(forKey: key) as? Bool { return value }
        if let legacy = defaults.object(forKey: legacyKey) as? Bool {
            defaults.set(legacy, forKey: key)
            defaults.removeObject(forKey: legacyKey)
            return legacy
        }
        return true
    }
}

/// An HTTP GET client that keeps no cookies and no cache.
struct CookielessHTTPClient: HTTPClient {
    init() {}

    func get(_ url: URL, timeout: TimeInterval) async throws -> (data: Data, statusCode: Int) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

enum ServerCountryPolicy {
    /// Automatic flow: no new request within this time after the last successful one.
    static let cacheAge: TimeInterval = 7 * 24 * 60 * 60

    /// `force` (an explicit refresh) ignores the cache; the automatic flow queries when the page was never read
    /// successfully or the last successful read is 7 days old or older.
    static func shouldQuery(_ entry: ServerEntry, now: Date, force: Bool) -> Bool {
        if force { return true }
        guard let checked = [entry.gameTrackerCheckedAt, entry.countryCheckedAt].compactMap({ $0 }).max() else { return true }
        return now.timeIntervalSince(checked) >= cacheAge
    }
}

enum ServerCountryDisplay {
    /// `🇹🇷 TR`; unknown → `—`.
    static func text(_ code: String?) -> String {
        guard let code, code.count == 2, code.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) }) else { return "—" }
        let flag = code.uppercased().unicodeScalars.compactMap { Unicode.Scalar(0x1F1E6 + $0.value - 65) }
        return String(String.UnicodeScalarView(flag)) + " " + code.uppercased()
    }

    /// Sorts rows by country code (unknown last), keeping the existing order for equal codes.
    static func sorted(_ servers: [ServerEntry], ascending: Bool) -> [ServerEntry] {
        ServerListSorting.sorted(servers, by: ServerSort(key: .country, ascending: ascending))
    }
}

// MARK: - §82.9 sortable columns

/// The columns of the server list that sort on a header click (§80.6, §82.9).
enum ServerSortKey: Sendable, Equatable, CaseIterable {
    case country, map, players, ping
}

/// One active sort (session only). `nil` anywhere means the list order.
struct ServerSort: Sendable, Equatable {
    var key: ServerSortKey
    var ascending: Bool
}

enum ServerListSorting {
    /// The click cycle of a header: list order → ascending → descending → list order. Another column starts at
    /// ascending and closes the previous one (only one sort is active).
    static func next(_ current: ServerSort?, tapping key: ServerSortKey) -> ServerSort? {
        guard let current, current.key == key else { return ServerSort(key: key, ascending: true) }
        return current.ascending ? ServerSort(key: key, ascending: false) : nil
    }

    /// The rows in sorted order; rows without a value always come last (whatever the direction) and equal rows keep
    /// the list order. Players sort by the current count, then the maximum.
    static func sorted(_ servers: [ServerEntry], by sort: ServerSort?) -> [ServerEntry] {
        guard let sort else { return servers }
        return servers.enumerated().sorted { lhs, rhs in
            let a = lhs.element, b = rhs.element
            switch sort.key {
            case .country:
                return order(a.country, b.country, ascending: sort.ascending, lhsIndex: lhs.offset, rhsIndex: rhs.offset) { $0 < $1 }
            case .map:
                return order(mapName(a), mapName(b), ascending: sort.ascending, lhsIndex: lhs.offset, rhsIndex: rhs.offset) {
                    $0.compare($1, options: [.caseInsensitive, .numeric]) == .orderedAscending
                } equal: { $0.compare($1, options: [.caseInsensitive, .numeric]) == .orderedSame }
            case .players:
                return order(playerKey(a), playerKey(b), ascending: sort.ascending, lhsIndex: lhs.offset, rhsIndex: rhs.offset) {
                    $0.current != $1.current ? $0.current < $1.current : $0.maximum < $1.maximum
                }
            case .ping:
                return order(a.banCheck?.info?.pingMillis, b.banCheck?.info?.pingMillis, ascending: sort.ascending,
                             lhsIndex: lhs.offset, rhsIndex: rhs.offset) { $0 < $1 }
            }
        }.map(\.element)
    }

    private static func mapName(_ entry: ServerEntry) -> String? {
        guard let map = entry.banCheck?.info?.map?.trimmingCharacters(in: .whitespaces), !map.isEmpty else { return nil }
        return map
    }

    private struct PlayerKey { let current: Int; let maximum: Int }

    private static func playerKey(_ entry: ServerEntry) -> PlayerKey? {
        entry.banCheck?.info?.players.map { PlayerKey(current: $0, maximum: entry.banCheck?.info?.maxPlayers ?? 0) }
    }

    /// Missing values last; otherwise by `less` (reversed when descending); ties keep the list order.
    private static func order<T>(_ lhs: T?, _ rhs: T?, ascending: Bool, lhsIndex: Int, rhsIndex: Int,
                                 less: (T, T) -> Bool, equal: ((T, T) -> Bool)? = nil) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return lhsIndex < rhsIndex
        case (nil, _): return false
        case (_, nil): return true
        case (let a?, let b?):
            let same = equal.map { $0(a, b) } ?? (!less(a, b) && !less(b, a))
            if same { return lhsIndex < rhsIndex }
            return ascending ? less(a, b) : less(b, a)
        }
    }
}

// MARK: - §83.3 map image with the banner as fallback

/// Downloads one image; `nil` for any failure (network, non-2xx, empty body). GET only, no cookies.
protocol GameTrackerImageLoading: Sendable {
    func data(from url: URL) async -> Data?
}

/// Default when nothing is injected (tests): nothing is downloaded.
struct UnavailableGameTrackerImageLoader: GameTrackerImageLoading {
    init() {}
    func data(from url: URL) async -> Data? { nil }
}

struct URLSessionGameTrackerImageLoader: GameTrackerImageLoading {
    let http: any HTTPClient

    init(http: any HTTPClient = CookielessHTTPClient()) { self.http = http }

    func data(from url: URL) async -> Data? {
        guard let result = try? await http.get(url, timeout: GameTrackerFetcher.timeout),
              (200..<300).contains(result.statusCode), !result.data.isEmpty else { return nil }
        return result.data
    }
}

/// What the details panel shows for a server.
enum GameTrackerImage: Sendable, Equatable {
    case map(Data)
    case banner(Data)
}

/// §83.3 the map image, else the server banner, else nothing (the placeholder). Lazy (called by the details panel
/// only) and cached in memory per server, so the same server is not downloaded twice; `forget` drops the entry
/// ("Refresh").
actor GameTrackerImageResolver {
    private let loader: any GameTrackerImageLoading
    private var cache: [String: GameTrackerImage?] = [:]

    init(loader: any GameTrackerImageLoading = UnavailableGameTrackerImageLoader()) {
        self.loader = loader
    }

    func image(host: String, port: Int, mapURL: URL?) async -> GameTrackerImage? {
        let key = (GameTrackerFetcher.addressComponent(host: host, port: port) ?? host) + "|" + (mapURL?.absoluteString ?? "")
        if let cached = cache[key] { return cached }
        var result: GameTrackerImage?
        if let mapURL, let data = await loader.data(from: mapURL) {
            result = .map(data)
        } else if let banner = GameTrackerInfo.bannerURL(host: host, port: port), let data = await loader.data(from: banner) {
            result = .banner(data)
        }
        cache[key] = .some(result)
        return result
    }

    func forget(host: String, port: Int) {
        let prefix = (GameTrackerFetcher.addressComponent(host: host, port: port) ?? host) + "|"
        for key in cache.keys where key.hasPrefix(prefix) { cache[key] = nil }
    }
}

/// §84.2 map images of the list thumbnails and the big preview: lazy, cached in memory per image URL (a map seen by
/// several servers is downloaded once); a failure is remembered too. No banner here.
actor MapImageCache {
    private let loader: any GameTrackerImageLoading
    private var cache: [URL: Data?] = [:]

    init(loader: any GameTrackerImageLoading = UnavailableGameTrackerImageLoader()) { self.loader = loader }

    func data(for url: URL) async -> Data? {
        if let cached = cache[url] { return cached }
        let data = await loader.data(from: url)
        cache[url] = .some(data)
        return data
    }
}
