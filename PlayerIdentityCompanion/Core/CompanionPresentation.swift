import Foundation
import PlayerIdentityShared

// MARK: - §95.4 How the Mac's decisions read on the phone
//
// The phone only *shows* the Mac's decisions; it never makes one (§95.1).

/// The groups of the Mac's `BanStatus` raw values (same groups as the Mac's `BanStatus.level`).
enum VerdictGroup: String, Sendable, Equatable, CaseIterable, Codable {
    case banned
    case clear
    case unreachable
    case unknown
    case notChecked

    init(verdict: String?) {
        switch verdict {
        case nil: self = .notChecked
        case "ipBanned", "cidBanned", "goldSrcBanned": self = .banned
        case "cidOk", "cidNotApplicable": self = .clear
        case "unreachable": self = .unreachable
        default: self = .unknown        // ipOk, cidUnknown, unknown, goldSrcUnverified, a value of a newer Mac
        }
    }

    /// A decision the phone notifies about when it changes (banned ↔ no block); the others are not decisions.
    var isDefinite: Bool { self == .banned || self == .clear }

    var textKey: CompanionL10nKey {
        switch self {
        case .banned: return .verdictBanned
        case .clear: return .verdictClear
        case .unreachable: return .verdictUnreachable
        case .unknown: return .verdictUnknown
        case .notChecked: return .verdictNotChecked
        }
    }

    var text: String { CompanionL10n.text(textKey) }

    var symbolName: String {
        switch self {
        case .banned: return "xmark.octagon.fill"
        case .clear: return "checkmark.circle.fill"
        case .unreachable, .unknown: return "exclamationmark.triangle.fill"
        case .notChecked: return "questionmark.circle"
        }
    }
}

extension StatusSnapshot.Server {
    var verdictGroup: VerdictGroup { VerdictGroup(verdict: verdict) }

    /// "5/16", or `nil` when the Mac did not see the numbers (never "0/0", §85.2-4).
    var playersText: String? {
        guard let players, let maxPlayers else { return nil }
        return "\(players)/\(maxPlayers)"
    }
}

extension StatusSnapshot.Wait {
    /// Free slots seen by the Mac's last query (`nil` when unknown).
    var freeSlots: Int? {
        guard let players, let maxPlayers else { return nil }
        return max(0, maxPlayers - players)
    }

    /// The Mac's last reading leaves at least `needSlots` free.
    var slotOpen: Bool { (freeSlots ?? 0) >= max(1, needSlots) }
}

enum QualityText {
    static func verdict(_ raw: String) -> String {
        switch raw {
        case "good": return CompanionL10n.text(.qualityGood)
        case "fair": return CompanionL10n.text(.qualityFair)
        case "poor": return CompanionL10n.text(.qualityPoor)
        default: return CompanionL10n.text(.qualityUnmeasurable)
        }
    }

    /// "1.5%" / "%1,5" (the language's percent style).
    static func loss(_ percent: Double) -> String {
        let formatter = NumberFormatter()
        formatter.locale = CompanionL10n.locale
        formatter.numberStyle = .percent
        formatter.minimumFractionDigits = 1
        formatter.maximumFractionDigits = 1
        return formatter.string(from: NSNumber(value: percent / 100)) ?? String(format: "%.1f%%", percent)
    }

    /// "4 ms", or "could not be measured" when the Mac had too few samples.
    static func jitter(_ value: Double?) -> String {
        guard let value else { return CompanionL10n.text(.qualityUnmeasurable) }
        return String(format: "%.0f ms", locale: CompanionL10n.locale, value)
    }
}

/// `9f3a1c7e…d7b8` (first 8 and last 4 characters, like the Mac widget); short values stay as they are.
func companionShortCID(_ cid: String) -> String {
    let trimmed = cid.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count > 12 else { return trimmed }
    return String(trimmed.prefix(8)) + "\u{2026}" + String(trimmed.suffix(4))
}

/// "On the Mac 12 min. ago", or "Not checked yet".
func macAgo(_ date: Date?, now: Date) -> String {
    guard let date else { return CompanionL10n.text(.verdictNotChecked) }
    return CompanionL10n.format(.serversMacAgo, CompanionL10n.relative(date, now: now))
}

extension StatusSnapshot.Server {
    /// "5/16 · de_dust2" (only what the Mac saw), or `nil`.
    var detailsLine: String? {
        let parts = [playersText, map].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }
}

// MARK: - §95.4 Freshness strip

enum SnapshotFreshness {
    /// Data older than this (seconds) gets the strip: "Last data from the Mac 3 hr. ago — the Mac may be off or asleep."
    static let staleAfter: TimeInterval = 60 * 60

    /// Strictly older than one hour. A `writtenAt` in the future (clock skew) is fresh.
    static func isStale(writtenAt: Date, now: Date) -> Bool {
        now.timeIntervalSince(writtenAt) > staleAfter
    }

    /// The strip text, or `nil` while the data is fresh.
    static func banner(writtenAt: Date, now: Date) -> String? {
        guard isStale(writtenAt: writtenAt, now: now) else { return nil }
        return CompanionL10n.format(.staleBanner, CompanionL10n.relative(writtenAt, now: now))
    }
}
