import AppKit

/// A small capsule that floats next to the pointer while dictation is on.
/// It follows the mouse, shows live level from the microphone, and prints
/// the words as they are recognised. It never takes focus, so the text field
/// the user was typing in keeps its caret and selection.
@MainActor
final class SpeechBar {

    private var panel: NSPanel?
    private var view: BarView?
    private var tracker: Any?
    private var localTracker: Any?
    /// True while the fade out is still running. show() reuses the panel
    /// instead of building a second capsule over the one still on screen.
    private var fading = false

    /// Distance from the pointer to the bar, in points.
    private let offset = CGPoint(x: 16, y: -46)

    /// Test only. When set, the bar sits here instead of following the mouse,
    /// so a screenshot does not need the pointer moved out of the user's way.
    var pinned: NSPoint?

    /// Where the capsule was last placed. A caption re-runs the edge rules,
    /// and re-reading the pointer there let a caption snap the bar away from
    /// the point it was placed at. In the app this is the live pointer
    /// either way, because the trackers call move() on every mouse event.
    private var lastPoint: NSPoint?

    func show() {
        // Coming back during the fade: cancel it and reuse the same panel.
        if let p = panel, let v = view {
            if fading {
                fading = false
                v.cancelVanish()
                p.orderFrontRegardless()
                startTracking()
            }
            return
        }

        let v = BarView(frame: NSRect(x: 0, y: 0, width: 210, height: 40))
        view = v

        // .nonactivatingPanel keeps the caret in the user's text field.
        let p = NSPanel(contentRect: v.frame,
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered,
                        defer: false)
        p.contentView = v
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        // Above normal windows and full screen apps, but below the lock and
        // password UI that .screenSaver would cover.
        p.level = .floating
        p.ignoresMouseEvents = true         // never steals a click
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.hidesOnDeactivate = false
        p.animationBehavior = .none
        panel = p

        move(to: NSEvent.mouseLocation)
        p.orderFrontRegardless()
        v.appear()

        startTracking()
    }

    /// A global monitor misses events this app handles itself, which happens
    /// whenever the history panel is key, so a local monitor covers that case.
    private func startTracking() {
        guard tracker == nil else { return }
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        // assumeIsolated traps if the block ever runs off the main actor.
        // A hop costs nothing here and cannot trap.
        tracker = NSEvent.addGlobalMonitorForEvents(matching: moves) { [weak self] _ in
            let p = NSEvent.mouseLocation
            Task { @MainActor in self?.move(to: p) }
        }
        localTracker = NSEvent.addLocalMonitorForEvents(matching: moves) { [weak self] e in
            let p = NSEvent.mouseLocation
            Task { @MainActor in self?.move(to: p) }
            return e
        }
    }

    private func stopTracking() {
        if let t = tracker { NSEvent.removeMonitor(t) }
        if let t = localTracker { NSEvent.removeMonitor(t) }
        tracker = nil
        localTracker = nil
    }

    func hide() {
        guard let p = panel, let v = view, !fading else { return }
        fading = true
        // Tracking keeps running through the fade, so the capsule follows the
        // pointer while it disappears instead of freezing in place.
        v.vanish { [weak self] in
            guard let self, self.fading else { return }   // a new show() won
            self.stopTracking()
            p.orderOut(nil)
            self.panel = nil
            self.view = nil
            self.fading = false
        }
    }

    /// The monitors outlive this object otherwise, and the capsule sticks on
    /// screen. isolated deinit is what lets it touch main actor state at all.
    isolated deinit {
        stopTracking()
        panel?.orderOut(nil)
    }

    /// Live microphone level, 0 to 1. A NaN would survive min and max and
    /// turn every layer frame into NaN, which erases the waveform.
    func level(_ l: Float) {
        guard l.isFinite else { return }
        view?.level = CGFloat(l)
    }

    /// Words heard so far.
    func caption(_ text: String) {
        view?.caption = text
        reposition()                       // a wider capsule can cross the edge
    }

    func state(_ s: BarView.Mode) { view?.mode = s }

    /// Re-runs the edge rules after the capsule changes size.
    private func reposition() { move(to: lastPoint ?? NSEvent.mouseLocation) }

    /// Test hooks: drive the placement rules without moving the real pointer.
    func place(near point: NSPoint) { move(to: point) }
    var frameForTest: NSRect? { panel?.frame }
    var isVisibleForTest: Bool { panel?.isVisible ?? false }
    var animationKeysForTest: [String] { view?.layer?.animationKeys() ?? [] }

    /// Keeps the capsule beside the pointer and on the screen it is on.
    private func move(to point: NSPoint) {
        lastPoint = point
        guard let p = panel else { return }
        if let fixed = pinned {
            p.setFrameOrigin(fixed)
            return
        }
        let size = p.frame.size
        var origin = NSPoint(x: point.x + offset.x, y: point.y + offset.y)

        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        if let vis = screen?.visibleFrame {
            // Flip to the other side of the pointer rather than run off the edge.
            if origin.x + size.width > vis.maxX - 8 {
                origin.x = point.x - size.width - offset.x
            }
            origin.x = max(vis.minX + 8, origin.x)
            // Below the pointer by default. Near the bottom, flip above it,
            // so the capsule never sits on the caret the user is watching.
            if origin.y < vis.minY + 8 {
                origin.y = point.y - offset.y
            }
            origin.y = min(max(vis.minY + 8, origin.y), vis.maxY - size.height - 8)
        }
        p.setFrameOrigin(origin)
    }
}
