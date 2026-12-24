import AppKit
import Observation
import SwiftUI

/// Borderless and non-activating, like Spotlight: it can take keystrokes without pulling
/// your current app to the background.
private final class DockPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Acts on the first click while another app is active, like the macOS Dock, instead of
/// spending it on the panel. Clicks on what SwiftUI draws (icons, buttons) leave the panel
/// unkeyed, so your app keeps the keyboard; AppKit text fields inside still key it.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { false }
}

extension NSWindow.CollectionBehavior {
    /// On every desktop, full-screen apps' included, and left where it is when you switch.
    static let everyDesktop: Self = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
}

extension NSWindow {
    /// Orders the window in on the desktop you're looking at. macOS can pin an `.everyDesktop`
    /// window to just one desktop (seen with a full-screen app's), and ordering it out and in
    /// again doesn't undo that, so the Dock came up where you couldn't see it until a relaunch.
    /// Ordering it in as "move to active space" does. Every desktop comes back a turn later:
    /// restoring it straight away undoes the move.
    func orderFrontOnActiveDesktop() {
        guard !isOnActiveSpace else { return orderFrontRegardless() }
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        orderFrontRegardless()
        DispatchQueue.main.async { [weak self] in self?.collectionBehavior = .everyDesktop }
    }
}

/// Places the Dock and, like the macOS Dock, keeps it on one display at a time: pushing the
/// pointer against the bottom edge of another display moves it there. With auto-hide on it
/// slides in at the bottom edge and slides out when the pointer leaves.
@MainActor
final class DockPanelController {
    private let panel = DockPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private let model: DockModel
    private let shelf: AppShelf
    private let preferences: Preferences
    private var autohide: Bool { preferences.autoHide }
    private var size = CGSize.zero
    private var shown = true {
        didSet {
            if shown != oldValue { shelf.setPollingPaused(!shown) }
        }
    }
    /// Cached display list + highest bottom edge, refreshed on `didChangeScreenParametersNotification`,
    /// so global mouse-move events don't query `NSScreen.screens` at 120Hz+.
    private var cachedScreens: [NSScreen] = NSScreen.screens
    private var maxBottomEdge: CGFloat = NSScreen.screens.map(\.frame.minY).max() ?? 0
    private var screen: NSScreen {
        didSet { model.screenWidth = screen.frame.width }
    }
    /// Revealed because something arrived; stays up until the pointer has been over it.
    private var sticky = false
    private var hideTimer: Timer?
    private var unstick: DispatchWorkItem?
    private var shrinkTimer: Timer?
    private var monitors: [Any] = []
    /// Where DockView last laid out each icon, in the panel, top-left origin.
    private var places: [String: CGRect] = [:]
    private let stack = DownloadsStack()
    /// Keeps an auto-hidden Dock up.
    private var holding: Bool { model.holdsOpen || stack.isShown }

    init(model: DockModel, shelf: AppShelf, preferences: Preferences, openSettings: @escaping () -> Void) {
        self.model = model
        self.shelf = shelf
        self.preferences = preferences
        screen = Self.screen(at: NSEvent.mouseLocation, in: cachedScreens) ?? NSScreen.main ?? cachedScreens[0]
        model.screenWidth = screen.frame.width
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        // No fixed appearance: the glass and its colours follow Light and Dark mode, as the macOS Dock does.
        // Clicking an app icon shouldn't take keyboard focus; only the text fields need it.
        panel.becomesKeyOnlyIfNeeded = true
        // Without this AppKit never sends mouse-moved events to the panel while it isn't key.
        panel.acceptsMouseMovedEvents = true
        panel.collectionBehavior = .everyDesktop

        let hosting = FirstClickHostingView(rootView: DockView(model: model, shelf: shelf, openSettings: openSettings) { [weak self] in
            self?.openStack()
        } placed: { [weak self] id, frame in
            self?.places[id] = frame
        } resize: { [weak self] size in
            self?.resize(to: size)
        })
        panel.contentView = hosting
        stack.onChange = { [weak self] open in
            shelf.stackOpen = open
            if !open { self?.pointerMoved() }
        }
        size = hosting.fittingSize
        shown = !autohide
        shelf.setPollingPaused(!shown)
        panel.alphaValue = shown ? 1 : 0
        panel.setFrame(frame(shown: shown), display: true)
        passClicksThrough()

        model.onNeedsKey = { [weak self] in self?.focusPanel() }
        // The sheet's "Open …" row: the same apps and places as the bar, opened as a click would.
        model.apps = { shelf.apps + shelf.places }
        model.onOpenApp = { [weak self] app in
            if app.id == "downloads" { self?.openStack() } else { shelf.open(app) }
        }
        model.onFinish = { [weak self] in self?.yieldFocus() }
        model.onOpenSettings = openSettings
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.model.lostFocus()
                self?.pointerMoved()
            }
        }
        // Displays plugged in or out, or rearranged: never leave the Dock on one that's gone.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
        // A Dock that's up follows you to another desktop, even one macOS pinned it away from.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.shown else { return }
                self.panel.orderFrontOnActiveDesktop()
            }
        }
        watchAttention()
        watchAutoHide()
    }

    func show() {
        if shown { panel.orderFrontRegardless() }
        // Global monitors for mouse movement need no Accessibility permission (key events would).
        let moved: (NSEvent) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.pointerMoved() } }
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: moved) as Any,
            NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { moved($0); return $0 } as Any,
            // Clicks in other apps put the current answer away, like a popover.
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.model.clickedAway() }
            } as Any,
        ]
    }

    /// ⌥Space. Opens on the display the pointer is on.
    func focus() {
        if let here = Self.screen(at: NSEvent.mouseLocation, in: cachedScreens), !Self.same(here, screen) { place(on: here) }
        model.hotKey()
    }

    private func focusPanel() {
        reveal()
        panel.orderFrontOnActiveDesktop()
        panel.makeKey()
    }

    private func yieldFocus() {
        panel.makeFirstResponder(nil)
        if autohide, !pointerIsOver, !holding {
            hide()
        } else {
            dropKey()
        }
    }

    /// The frontmost app never stopped being active, so the panel only has to stop being key.
    /// Ordering out is what clears key status.
    private func dropKey() {
        guard panel.isKeyWindow else { return }
        panel.orderOut(nil)
        if shown { panel.orderFrontRegardless() }
    }

    // MARK: Displays and auto-hide

    /// The Dock's window, for screenshots.
    var window: NSWindow { panel }
    /// The Downloads fan is open, for screenshots.
    var stackShown: Bool { stack.isShown }

    /// What SwiftUI draws: centred in the full-width panel, sitting on its bottom edge.
    var contentFrame: CGRect {
        CGRect(x: panel.frame.midX - size.width / 2, y: panel.frame.minY, width: size.width, height: size.height)
    }

    private var pointerIsOver: Bool { isPointerOver(NSEvent.mouseLocation) }

    private func isPointerOver(_ pointer: CGPoint) -> Bool {
        shown && contentFrame.insetBy(dx: -6, dy: -6).contains(pointer)
    }

    /// The panel is wider than the Dock, so the empty sides let clicks fall through to the
    /// windows behind it. Guarded so unchanged values don't send WindowServer IPC on every move.
    private func passClicksThrough(pointer: CGPoint = NSEvent.mouseLocation) {
        let ignore = !isPointerOver(pointer)
        if panel.ignoresMouseEvents != ignore { panel.ignoresMouseEvents = ignore }
    }

    /// The display under `point`. Bottom edges count as inside, top edges don't, so a pointer on
    /// the line between two stacked displays belongs to the upper one.
    private static func screen(at point: CGPoint, in screens: [NSScreen]) -> NSScreen? {
        screens.first { $0.frame.minX <= point.x && point.x < $0.frame.maxX && $0.frame.minY <= point.y && point.y < $0.frame.maxY }
    }

    /// NSScreen objects are replaced when displays change, so compare by display ID.
    private static func same(_ a: NSScreen, _ b: NSScreen) -> Bool {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return (a.deviceDescription[key] as? NSNumber) == (b.deviceDescription[key] as? NSNumber)
    }

    private func screensChanged() {
        cachedScreens = NSScreen.screens
        maxBottomEdge = cachedScreens.map(\.frame.minY).max() ?? 0
        if !cachedScreens.contains(where: { Self.same($0, screen) }) {
            screen = Self.screen(at: NSEvent.mouseLocation, in: cachedScreens) ?? NSScreen.main ?? cachedScreens[0]
        } else if let current = cachedScreens.first(where: { Self.same($0, screen) }) {
            screen = current
        }
        panel.setFrame(frame(shown: shown), display: true)
    }

    /// Where an icon (by app id) or the box ("capture") is on screen.
    func screenFrame(of id: String) -> CGRect? {
        places[id].map { CGRect(x: panel.frame.minX + $0.minX, y: panel.frame.maxY - $0.maxY, width: $0.width, height: $0.height) }
    }

    private func openStack() {
        guard let tile = screenFrame(of: "downloads") else { return }
        stack.toggle(tile: tile, room: screen.visibleFrame.maxY - tile.maxY, cachedFiles: shelf.cachedDownloads)
    }

    /// Moves the Dock to another display, hidden, ready to come up from that display's edge.
    private func place(on newScreen: NSScreen) {
        stack.close()
        hideTimer?.invalidate()
        panel.orderOut(nil)
        screen = newScreen
        shown = false
        panel.alphaValue = 0
        panel.setFrame(frame(shown: false), display: false)
    }

    private func pointerMoved() {
        let pointer = NSEvent.mouseLocation
        let over = isPointerOver(pointer)
        let ignore = !over
        if panel.ignoresMouseEvents != ignore { panel.ignoresMouseEvents = ignore }
        if over { sticky = false }

        // Fast-path: only scan displays when the pointer is near a bottom edge.
        if pointer.y <= maxBottomEdge + 1,
           let edge = Self.screen(at: pointer, in: cachedScreens),
           pointer.y <= edge.frame.minY + 1,
           abs(pointer.x - edge.frame.midX) <= size.width / 2 + 40 {
            if !Self.same(edge, screen) { place(on: edge) }
            reveal()
            return
        }
        guard autohide else { return }
        if shown, !over, !sticky, !holding {
            scheduleHide()
        } else {
            hideTimer?.invalidate()
        }
    }

    private func scheduleHide() {
        guard hideTimer?.isValid != true else { return }
        hideTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.pointerIsOver, !self.sticky, !self.holding else { return }
                self.hide()
            }
        }
    }

    private func reveal(sticky: Bool = false) {
        if sticky {
            self.sticky = true
            // Like an app bouncing in the Dock: it gets your attention, then gives up. A newer
            // request starts the ten seconds again, so an older one can't cut it short.
            unstick?.cancel()
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    self?.sticky = false
                    self?.pointerMoved()
                }
            }
            unstick = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: work)
        }
        hideTimer?.invalidate()
        guard !shown else { return }
        shown = true
        panel.orderFrontOnActiveDesktop()
        slide()
    }

    private func hide() {
        hideTimer?.invalidate()
        guard autohide, shown else { return }
        shown = false
        // ⌥Space during the slide reveals it again; only order out if it really ended hidden.
        // Ordering out also drops key status, so keystrokes go back to your app.
        slide { [weak self] in if self?.shown == false { self?.panel.orderOut(nil) } }
    }

    /// Under Reduce Motion it only fades, in place.
    private func slide(then completion: (() -> Void)? = nil) {
        let fadeOnly = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let showing = shown
        if fadeOnly, showing { panel.setFrame(frame(shown: true), display: true) }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.28
            context.timingFunction = CAMediaTimingFunction(name: showing ? .easeOut : .easeIn)
            if !fadeOnly { panel.animator().setFrame(frame(shown: showing), display: true) }
            panel.animator().alphaValue = showing ? 1 : 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                if fadeOnly, let self, !self.shown { self.panel.setFrame(self.frame(shown: false), display: false) }
                completion?()
            }
        }
    }

    private func watchAutoHide() {
        withObservationTracking { _ = preferences.autoHide } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                // Auto-hide sits on the display's edge, otherwise above the system Dock, so a
                // Dock that's already up moves; `reveal()` does nothing for one that's shown.
                if self.shown { self.panel.setFrame(self.frame(shown: true), display: true) }
                if self.autohide {
                    self.pointerMoved()
                } else {
                    self.reveal()
                }
                self.watchAutoHide()
            }
        }
    }

    private func watchAttention() {
        withObservationTracking { _ = model.attention } onChange: { [weak self] in
            Task { @MainActor in
                self?.reveal(sticky: true)
                self?.watchAttention()
            }
        }
    }

    // MARK: Placement

    /// The panel spans the display's width, so the bar widening (hovering or typing in the box)
    /// never moves the window under a spring that's still running. Only its height follows the
    /// content: it grows at once but shrinks only once the content's spring has settled, since
    /// a window shrinking straight away would clip the glass of a sheet or bubble closing.
    private func resize(to newSize: CGSize) {
        guard newSize.width > 0 else { return }
        shrinkTimer?.invalidate()
        let grown = CGSize(width: max(size.width, newSize.width), height: max(size.height, newSize.height))
        if grown != size {
            size = grown
            if panel.frame.height != size.height { panel.setFrame(frame(shown: shown), display: true) }
            passClicksThrough()
        }
        guard grown != newSize else { return }
        shrinkTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.size = newSize
                if self.panel.frame.height != newSize.height { self.panel.setFrame(self.frame(shown: self.shown), display: true) }
                self.passClicksThrough()
            }
        }
    }

    private func frame(shown: Bool) -> CGRect {
        let bottom = autohide ? screen.frame.minY : screen.visibleFrame.minY
        let up = CGRect(x: screen.frame.minX, y: bottom, width: screen.frame.width, height: size.height)
        if shown { return up }
        // Hidden is just below the display's edge, unless another display is arranged below
        // this one: there the Dock would show up on it, so it only dips and fades out.
        let below = up.offsetBy(dx: 0, dy: screen.frame.minY - up.maxY - 2)
        let blocked = cachedScreens.contains { !Self.same($0, screen) && $0.frame.intersects(below) }
        return blocked ? up.offsetBy(dx: 0, dy: -16) : below
    }
}
