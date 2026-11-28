import CoreGraphics
import Foundation

// MARK: - §84 hover previews (map and GameTracker card)

/// What a hover preview shows: the big map image of a server, or its GameTracker card.
enum HoverPreviewKind: Sendable, Equatable {
    case map(serverID: UUID)
    case serverCard(serverID: UUID)

    var serverID: UUID {
        switch self {
        case .map(let id), .serverCard(let id): return id
        }
    }

    var isCard: Bool {
        if case .serverCard = self { return true }
        return false
    }
}

/// Fixed numbers of §84.
enum HoverPreviewMetrics {
    /// §84.5 how long the pointer rests before a preview opens.
    static let delay: TimeInterval = 1.0
    /// §84.3 fade-out when the pointer leaves (no animation with Reduce Motion).
    static let fade: TimeInterval = 0.15
    /// §84.4 time to move from the name into the card before it closes.
    static let cardGrace: TimeInterval = 0.25
    /// §84.3 the panel never sits under the pointer: offset to the right and below.
    static let cursorOffset: CGFloat = 8
    /// §84.2 / §84.3 thumbnail and big preview (the source is 160×120, shown at 2×).
    static let thumbnail = CGSize(width: 34, height: 24)
    static let mapPreview = CGSize(width: 320, height: 240)
    static let thumbnailCornerRadius: CGFloat = 4
}

/// §84.6 where the panel goes (AppKit screen coordinates, origin bottom left): right of and below the pointer with an
/// 8 pt offset; on the other side when it would leave the screen; always inside the screen and never under the pointer.
enum HoverPreviewGeometry {
    static func frame(size: CGSize, mouse: CGPoint, screen: CGRect,
                      offset: CGFloat = HoverPreviewMetrics.cursorOffset) -> CGRect {
        var x = mouse.x + offset
        if x + size.width > screen.maxX { x = mouse.x - offset - size.width }          // not enough room right: open left
        var y = mouse.y - offset - size.height
        if y < screen.minY { y = mouse.y + offset }                                    // not enough room below: open above
        // A panel larger than the room is pushed back inside (it may then overlap the pointer only on tiny screens).
        x = min(max(x, screen.minX), max(screen.minX, screen.maxX - size.width))
        y = min(max(y, screen.minY), max(screen.minY, screen.maxY - size.height))
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }
}

/// The window side of the previews (an AppKit panel in the app, a fake in tests).
@MainActor
protocol HoverPreviewPresenting: AnyObject {
    /// Opens (or replaces) the one panel for `kind` next to `mouse` (screen coordinates).
    func show(_ kind: HoverPreviewKind, mouse: CGPoint)
    /// Closes the panel; `animated` = the 150 ms fade (the presenter skips it with Reduce Motion).
    func hide(animated: Bool)
    /// Called with `true` / `false` when the pointer enters / leaves the card (the card is interactive).
    var onCardMouseChange: ((Bool) -> Void)? { get set }
}

/// Default when nothing is injected (tests, UI tests): there is no window.
@MainActor
final class NoopHoverPreviewPresenter: HoverPreviewPresenting {
    var onCardMouseChange: ((Bool) -> Void)?
    init() {}
    func show(_ kind: HoverPreviewKind, mouse: CGPoint) {}
    func hide(animated: Bool) {}
}

/// §84.5 the timing and single-panel rules, free of any window: 1 s of rest opens a preview, leaving cancels a pending
/// one, only one preview exists, a map preview closes at once, a card stays while the pointer is inside it, and
/// everything closes on Escape, a menu or sheet, a closing window or an inactive app (`closeAll`). With the switch
/// off nothing opens.
@MainActor
final class HoverPreviewController {
    private(set) var showing: HoverPreviewKind?
    private let enabled: () -> Bool
    private let sleeper: any Sleeping
    private let presenter: any HoverPreviewPresenting
    private let mouse: () -> CGPoint
    private var pending: Task<Void, Never>?
    private var pendingKind: HoverPreviewKind?
    private var closing: Task<Void, Never>?
    private var cardHasMouse = false

    init(enabled: @escaping () -> Bool, sleeper: any Sleeping, presenter: any HoverPreviewPresenting,
         mouse: @escaping () -> CGPoint) {
        self.enabled = enabled
        self.sleeper = sleeper
        self.presenter = presenter
        self.mouse = mouse
        presenter.onCardMouseChange = { [weak self] inside in self?.cardMouse(inside: inside) }
    }

    /// The pointer came onto the map cell (`.map`) or the server name (`.serverCard`).
    func hoverBegan(_ kind: HoverPreviewKind) {
        guard enabled() else { return }
        if showing == kind {
            closing?.cancel()
            return
        }
        pending?.cancel()
        pendingKind = kind
        let sleeper = self.sleeper
        pending = Task { [weak self] in
            try? await sleeper.sleep(seconds: HoverPreviewMetrics.delay)
            guard !Task.isCancelled, let self, self.enabled(), self.pendingKind == kind else { return }
            self.pending = nil
            self.pendingKind = nil
            self.present(kind)
        }
    }

    /// The pointer left the cell: a pending preview is cancelled; a map preview closes at once, a card after a short
    /// grace so the pointer can move into it.
    func hoverEnded(_ kind: HoverPreviewKind) {
        if pendingKind == kind {
            pending?.cancel()
            pending = nil
            pendingKind = nil
        }
        guard showing == kind else { return }
        if kind.isCard {
            scheduleClose(after: HoverPreviewMetrics.cardGrace)
        } else {
            close(animated: true)
        }
    }

    /// The pointer entered / left the card itself: inside it stays; leaving closes it.
    func cardMouse(inside: Bool) {
        cardHasMouse = inside
        guard showing?.isCard == true else { return }
        if inside {
            closing?.cancel()
        } else {
            scheduleClose(after: 0.1)
        }
    }

    /// Escape, a menu or sheet opening, scrolling, a click, a closing window, the app becoming inactive.
    func closeAll() {
        pending?.cancel()
        pending = nil
        pendingKind = nil
        close(animated: false)
    }

    private func present(_ kind: HoverPreviewKind) {
        closing?.cancel()
        cardHasMouse = false
        presenter.show(kind, mouse: mouse())
        showing = kind
    }

    private func scheduleClose(after seconds: TimeInterval) {
        closing?.cancel()
        let sleeper = self.sleeper
        closing = Task { [weak self] in
            try? await sleeper.sleep(seconds: seconds)
            guard !Task.isCancelled, let self, !self.cardHasMouse else { return }
            self.close(animated: true)
        }
    }

    private func close(animated: Bool) {
        closing?.cancel()
        closing = nil
        guard showing != nil else { return }
        showing = nil
        cardHasMouse = false
        presenter.hide(animated: animated)
    }
}
