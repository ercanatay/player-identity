import Foundation

// MARK: - §82 live server list: manual and automatic refresh

/// §82.4 the interval choices and the schedule of the automatic refresh. One source for the window timer and the menu
/// bar timer.
enum AutoRefreshSchedule {
    static let allowedMinutes = [1, 2, 5, 10, 15, 30, 60]
    static let defaultMinutes = 15

    /// An allowed value; anything else falls back to the default.
    static func normalized(_ minutes: Int?) -> Int {
        guard let minutes, allowedMinutes.contains(minutes) else { return defaultMinutes }
        return minutes
    }

    static func interval(minutes: Int) -> TimeInterval { TimeInterval(normalized(minutes)) * 60 }

    /// Seconds until the next refresh; `nil` while the timer is off. `0` = due now (never refreshed, the interval has
    /// passed, or the clock moved back).
    static func delay(lastRefresh: Date?, now: Date, enabled: Bool, seconds: TimeInterval) -> TimeInterval? {
        guard enabled else { return nil }
        guard let lastRefresh, lastRefresh <= now else { return 0 }
        return max(0, seconds - now.timeIntervalSince(lastRefresh))
    }
}

/// §82.4 growing wait after failed rounds: 30 s → 60 → 120 …, at most 10 minutes; a success returns to the interval.
enum AutoRefreshBackoff {
    static let first: TimeInterval = 30
    static let cap: TimeInterval = 10 * 60

    static func delay(consecutiveFailures: Int) -> TimeInterval? {
        guard consecutiveFailures > 0 else { return nil }
        return min(first * pow(2, Double(min(consecutiveFailures, 16) - 1)), cap)
    }
}

/// §82.5 etiquette of the automatic rounds: a server known to be offline is skipped for one round, and a server that
/// failed three times in a row is not asked for 15 minutes.
struct AutoRefreshPolicy: Sendable, Equatable {
    static let failuresBeforePause = 3
    static let pause: TimeInterval = 15 * 60

    private struct State: Sendable, Equatable {
        var failures = 0
        var skippedOffline = false
        var pausedUntil: Date?
    }

    private var states: [UUID: State] = [:]

    init() {}

    /// The servers an automatic round asks (the order of `servers` is kept). Updates the skip bookkeeping.
    mutating func selection(for servers: [ServerEntry], now: Date) -> [UUID] {
        var chosen: [UUID] = []
        for entry in servers {
            var state = states[entry.id] ?? State()
            defer { states[entry.id] = state }
            if let until = state.pausedUntil, until > now { continue }
            state.pausedUntil = nil
            if entry.banCheck?.status == .unreachable, !state.skippedOffline {
                state.skippedOffline = true           // known offline: this round is skipped
                continue
            }
            state.skippedOffline = false
            chosen.append(entry.id)
        }
        return chosen
    }

    /// The result of a request: an answer clears the failures, a silence counts; three in a row pause the server.
    mutating func record(id: UUID, answered: Bool, now: Date) {
        var state = states[id] ?? State()
        if answered {
            state = State()
        } else {
            state.failures += 1
            if state.failures >= Self.failuresBeforePause {
                state.failures = 0
                state.pausedUntil = now.addingTimeInterval(Self.pause)
            }
        }
        states[id] = state
    }

    func isPaused(_ id: UUID, now: Date) -> Bool {
        (states[id]?.pausedUntil).map { $0 > now } ?? false
    }

    mutating func forget(_ id: UUID) { states[id] = nil }
}

/// §82.5 how many A2S checks run at once and the small random pause before each one.
struct BanCheckPacing: Sendable {
    static let limit = 4
    static let maxJitter: TimeInterval = 0.25

    var limit: Int
    var jitter: @Sendable () async -> Void

    /// Production: at most 4 at once, 0–250 ms before each request.
    static let live = BanCheckPacing(limit: BanCheckPacing.limit) {
        try? await Task.sleep(nanoseconds: UInt64.random(in: 0...UInt64(BanCheckPacing.maxJitter * 1_000_000_000)))
    }

    /// Tests and the default of other callers: same limit, no pause.
    static let immediate = BanCheckPacing(limit: BanCheckPacing.limit) {}
}

extension TimeText {
    /// "2 min. ago" in the shown language; `—` without a date.
    static func relative(_ date: Date?, now: Date, locale: Locale = L10n.textLocale) -> String {
        guard let date else { return "—" }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: now)
    }
}
