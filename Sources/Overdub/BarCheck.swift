import AppKit

/// Shows the speech bar with fake level and captions so it can be seen and
/// screenshotted without talking. Run: Overdub --barcheck
@MainActor
enum BarCheck {
    private static var bar: SpeechBar?
    private static var step = 0
    private static var timer: Timer?

    static func run() {
        NSApp.setActivationPolicy(.accessory)

        // --edges proves the defects the reviewer found: the capsule flips
        // above the pointer near the bottom, and a fast hide then show leaves
        // one panel, not two.
        if CommandLine.arguments.contains("--edges") {
            edges()
            return
        }
        let b = SpeechBar()
        bar = b
        // --pin X,Y holds the bar still for screenshots.
        if let i = CommandLine.arguments.firstIndex(of: "--pin"),
           i + 1 < CommandLine.arguments.count {
            let parts = CommandLine.arguments[i + 1].split(separator: ",").compactMap { Double($0) }
            if parts.count == 2 { b.pinned = NSPoint(x: parts[0], y: parts[1]) }
        }
        b.show()
        b.state(.listening)

        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated {
                step += 1
                b.level(Float(abs(sin(Double(step) * 0.13))) * 0.9)
                switch step {
                case 20: b.caption("donut")
                case 45: b.caption("I want a donut really badly")
                case 80: b.state(.thinking)
                case 95: b.state(.placed); b.caption("donut")
                case 120:
                    b.hide()
                    timer?.invalidate()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(0) }
                default: break
                }
            }
        }
    }

    private static func panelCount() -> Int {
        let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let l = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]]
        else { return 0 }
        let me = ProcessInfo.processInfo.processIdentifier
        // Any window above the normal layer counts. Pinning this to a
        // specific level made the check fail when the level changed.
        return l.filter {
            ($0[kCGWindowOwnerPID as String] as? Int32) == me
                && (($0[kCGWindowLayer as String] as? Int) ?? 0) > 0
        }.count
    }

    private static func edges() {
        let b = SpeechBar()
        var fails = 0

        // A new capsule fades and pops in. The guard in appear() once took
        // every new view for one already on screen, so it never did.
        b.show()
        let pops = b.animationKeysForTest.contains("pop")
        if !pops { fails += 1 }
        print("\(pops ? "ok  " : "FAIL") a new bar animates in (found \(b.animationKeysForTest))")

        // Does cancelVanish actually stop the fade, or does the running
        // animation keep pulling opacity to zero?
        b.hide()                       // fade begins
        b.show()                       // cancel it
        let anims = b.animationKeysForTest
        let clean = anims.isEmpty
        if !clean { fails += 1 }
        print("\(clean ? "ok  " : "FAIL") cancelled fade leaves no running animation (found \(anims))")
        b.hide()

        // A wider caption must extend to the right, not drag the capsule off
        // the point it was placed at. Placed mid screen, where there is room
        // on the right, so no edge flip is expected and the left edge holds.
        // The old version of this check asserted a fixed left edge without
        // pinning the point, so caption() re-read the live pointer and it
        // passed or failed on where the mouse happened to be sitting.
        b.show()
        let mid = NSPoint(x: (NSScreen.main?.frame.midX ?? 600) - 300, y: 600)
        b.place(near: mid)
        b.caption("short")
        let leftBefore = b.frameForTest?.minX ?? -1
        b.caption("a much longer caption that forces the capsule to widen a lot")
        let leftAfter = b.frameForTest?.minX ?? -2
        let steady = abs(leftBefore - leftAfter) < 1
        if !steady { fails += 1 }
        print("\(steady ? "ok  " : "FAIL") capsule grows to the right from a steady left edge (\(Int(leftBefore)) -> \(Int(leftAfter)))")
        b.hide()

        // 1. Bottom edge: the bar must sit ABOVE the pointer, not under it.
        guard let screen = NSScreen.main else { exit(1) }
        let low = NSPoint(x: screen.frame.midX, y: screen.visibleFrame.minY + 4)
        b.show()
        b.place(near: low)
        let barY = b.frameForTest?.minY ?? -1
        let above = barY > low.y
        if !above { fails += 1 }
        print("\(above ? "ok  " : "FAIL") bottom edge flips above pointer (bar y \(Int(barY)) vs pointer y \(Int(low.y)))")

        // 2. Long caption must stay on screen after the capsule grows.
        let right = NSPoint(x: screen.frame.maxX - 30, y: screen.frame.midY)
        b.place(near: right)
        b.caption("a very long sentence that makes this capsule grow much wider than it started")
        let f = b.frameForTest ?? .zero
        let inside = f.maxX <= screen.visibleFrame.maxX
        if !inside { fails += 1 }
        print("\(inside ? "ok  " : "FAIL") wide caption stays on screen (bar maxX \(Int(f.maxX)) vs screen \(Int(screen.visibleFrame.maxX)))")

        // 3. hide then immediate show must leave exactly one panel.
        // The window server updates on its own clock, so let it settle first.
        b.hide()
        b.show()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            let n = panelCount()
            let one = n == 1
            if !one { fails += 1 }
            print("\(one ? "ok  " : "FAIL") restart during fade leaves one bar (found \(n))")

            // And the bar must still be alive after that restart, not a ghost.
            let live = b.frameForTest != nil
            if !live { fails += 1 }
            print("\(live ? "ok  " : "FAIL") bar survives the restart")

            b.hide()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                let after = panelCount()
                let gone = after == 0
                if !gone { fails += 1 }
                print("\(gone ? "ok  " : "FAIL") final hide removes it (found \(after))")
                exit(fails == 0 ? 0 : 1)
            }
        }
    }
}
