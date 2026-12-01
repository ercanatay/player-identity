import Foundation

/// Quit confirmation policy (§8). A quit caused by an update relaunch never asks "Quit without saving?":
/// the pre-install snapshot was already taken with the user's consent, so no data is at risk.
@MainActor
enum TerminationPolicy {
    private(set) static var terminatingForUpdate = false

    static func needsConfirmation(hasUnsavedChanges: Bool) -> Bool {
        hasUnsavedChanges && !terminatingForUpdate
    }

    /// Marks the quit as update-driven, then runs `terminate` (NSApp.terminate in the app).
    static func terminateForUpdate(_ terminate: () -> Void) {
        terminatingForUpdate = true
        terminate()
    }

    static func resetForTesting() { terminatingForUpdate = false }

    /// §89.3 what closing the last window does.
    enum LastWindowDecision: Equatable {
        case quit
        case stayRunning
        /// No menu bar icon and a wait is running: ask whether the app stays open in the background.
        case askAboutWaits
    }

    static func lastWindowDecision(menuBarVisible: Bool, activeWaits: Int) -> LastWindowDecision {
        if menuBarVisible { return .stayRunning }
        return activeWaits > 0 ? .askAboutWaits : .quit
    }

    /// §89.3 quitting with a running wait asks first (not again when the user just chose to quit).
    static func needsWaitConfirmation(activeWaits: Int, alreadyConfirmed: Bool) -> Bool {
        activeWaits > 0 && !alreadyConfirmed && !terminatingForUpdate
    }

    /// §30: the app quits with its last window, except in menu bar mode.
    static func quitsAfterLastWindowClosed(menuBarEnabled: Bool) -> Bool {
        !menuBarEnabled
    }
}
