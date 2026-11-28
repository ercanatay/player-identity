import AppKit
import SwiftUI

/// A floating panel that never takes focus (§84.6): not key, not main, not activating.
final class HoverPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// §84.6 the AppKit side of the hover previews: one non-activating panel with shadow and border, SwiftUI content in
/// an `NSHostingView`, positioned by `HoverPreviewGeometry`. It closes on Escape, a click or scroll outside it, a menu
/// or sheet opening, a closing window and the app becoming inactive (reported through `onDismissRequest`).
@MainActor
final class HoverPanelPresenter: HoverPreviewPresenting {
    var onCardMouseChange: ((Bool) -> Void)?
    /// Asks the controller to close everything (Escape, menu, sheet, window, inactive app, click, scroll).
    var onDismissRequest: (() -> Void)?
    /// The SwiftUI content of a preview (set by the model, which the views need).
    var contentProvider: ((HoverPreviewKind) -> AnyView)?

    private var panel: HoverPanel?
    private var eventMonitor: Any?
    private var observers: [any NSObjectProtocol] = []
    private var poll: Timer?
    private var cardInside = false
    private var hideToken = 0

    init() {
        let center = NotificationCenter.default
        let dismiss: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.onDismissRequest?() }
        }
        observers = [
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main, using: dismiss),
            center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main, using: dismiss),
            center.addObserver(forName: NSWindow.willBeginSheetNotification, object: nil, queue: .main, using: dismiss),
            center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main, using: dismiss),
        ]
    }

    func show(_ kind: HoverPreviewKind, mouse: CGPoint) {
        guard let content = contentProvider?(kind) else { return }
        removePanel()
        let host = NSHostingView(rootView: content.accessibilityHidden(true))
        let size = host.fittingSize
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let frame = HoverPreviewGeometry.frame(size: size, mouse: mouse, screen: screen?.visibleFrame
                                               ?? CGRect(origin: .zero, size: CGSize(width: 1440, height: 900)))
        let panel = HoverPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                               defer: false)
        panel.contentView = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        // The map preview is pure picture (the pointer passes through); the card has buttons and a link.
        panel.ignoresMouseEvents = !kind.isCard
        panel.setFrame(frame, display: false)
        panel.orderFrontRegardless()
        self.panel = panel
        installMonitor()
        if kind.isCard { startPolling() }
    }

    func hide(animated: Bool) {
        stopPolling()
        removeMonitor()
        guard let panel else { return }
        self.panel = nil
        hideToken += 1
        let token = hideToken
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = HoverPreviewMetrics.fade
                panel.animator().alphaValue = 0
            }, completionHandler: {
                MainActor.assumeIsolated { if self.hideToken == token || self.panel == nil { panel.orderOut(nil) } }
            })
        } else {
            panel.orderOut(nil)
        }
    }

    private func removePanel() {
        stopPolling()
        removeMonitor()
        panel?.orderOut(nil)
        panel = nil
    }

    /// Escape closes (and is consumed); a click or scroll outside the panel closes too (a click inside the card goes to
    /// its buttons).
    private func installMonitor() {
        removeMonitor()
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                                                                    .scrollWheel]) { [weak self] event in
            guard let self, let panel = self.panel else { return event }
            if event.type == .keyDown {
                guard event.keyCode == 53 else { return event }           // Escape
                self.onDismissRequest?()
                return nil
            }
            if event.window === panel { return event }
            self.onDismissRequest?()
            return event
        }
    }

    private func removeMonitor() {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
    }

    /// The card is not key and ignores tracking areas of an inactive window, so the pointer is polled while it is open.
    private func startPolling() {
        stopPolling()
        cardInside = false
        poll = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel else { return }
                let inside = panel.frame.contains(NSEvent.mouseLocation)
                if inside != self.cardInside {
                    self.cardInside = inside
                    self.onCardMouseChange?(inside)
                }
            }
        }
    }

    private func stopPolling() {
        poll?.invalidate()
        poll = nil
        cardInside = false
    }
}
