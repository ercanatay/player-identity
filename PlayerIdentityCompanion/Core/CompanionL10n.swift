import Foundation

/// §95.6 texts of the companion's own catalog. The bundle is the app's (or the widget's) main bundle; tests pass another one
/// with `CompanionL10n.$bundle.withValue(…)`. A key missing from the active language falls back to English.
enum CompanionL10n {
    @TaskLocal static var bundle: Bundle?

    private static let missingMarker = "\u{1}"

    private static var activeBundle: Bundle { bundle ?? .main }

    /// The language the texts are shown in (the first localization of the bundle the system picked; for an `.lproj`
    /// bundle given by a test, its folder name).
    static var languageCode: String {
        let bundle = activeBundle
        if bundle.bundleURL.pathExtension == "lproj" { return bundle.bundleURL.deletingPathExtension().lastPathComponent }
        return bundle.preferredLocalizations.first ?? "en"
    }

    static var locale: Locale { Locale(identifier: languageCode) }

    static func text(_ key: CompanionL10nKey) -> String {
        let value = activeBundle.localizedString(forKey: key.rawValue, value: missingMarker, table: nil)
        if value != missingMarker { return value }
        if let english = activeBundle.path(forResource: "en", ofType: "lproj").flatMap(Bundle.init(path:)) {
            return english.localizedString(forKey: key.rawValue, value: key.rawValue, table: nil)
        }
        return key.rawValue
    }

    /// `%@` / `%1$@` placeholders, filled in order.
    static func format(_ key: CompanionL10nKey, _ arguments: String...) -> String {
        String(format: text(key), locale: locale, arguments: arguments.map { $0 as NSString })
    }

    /// "12 min. ago" / "12 dk. önce" in the text language.
    static func relative(_ date: Date, now: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .abbreviated
        formatter.dateTimeStyle = .numeric
        // A Mac clock slightly ahead of the phone's must not read "in 5 sec."
        return formatter.localizedString(for: min(date, now), relativeTo: now)
    }

    /// "14 min" / "1 hr, 5 min" / "14 dk." in the text language.
    static func duration(seconds: Int) -> String {
        let formatter = DateComponentsFormatter()
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        formatter.calendar = calendar
        formatter.unitsStyle = .short
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : (seconds >= 60 ? [.minute] : [.second])
        formatter.maximumUnitCount = 2
        return formatter.string(from: TimeInterval(max(0, seconds))) ?? "\(max(0, seconds)) s"
    }

    /// Short time of day ("14:05").
    static func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    /// Date and time for incident lists.
    static func dateTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}
