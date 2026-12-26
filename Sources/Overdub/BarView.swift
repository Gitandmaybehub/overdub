import AppKit
import QuartzCore

/// The capsule itself: a live waveform, a state dot, and the words as they
/// arrive. Drawn with layers so it stays smooth while the user keeps typing.
@MainActor
final class BarView: NSView {

    enum Mode { case listening, thinking, placed }

    // Teal is the house accent.
    private static let teal = NSColor(srgbRed: 0.122, green: 0.902, blue: 0.949, alpha: 1)
    private static let amber = NSColor(srgbRed: 0.984, green: 0.749, blue: 0.141, alpha: 1)
    private static let green = NSColor(srgbRed: 0.30, green: 0.85, blue: 0.55, alpha: 1)

    private let blur = NSVisualEffectView()
    private let label = NSTextField(labelWithString: "")
    /// The waveform lives in its own view above the blur. Adding the layers
    /// straight to the root layer puts them behind the blur, which paints last.
    private let wave = NSView()
    private var bars: [CALayer] = []
    private let barCount = 5

    /// Smoothed level. The raw peak is jumpy, so it is eased toward the target.
    private var target: CGFloat = 0
    private var shown: CGFloat = 0
    private var timer: Timer?
    private var phase: CGFloat = 0
    /// A caption can arrive before the view is in a window, and grow() needs
    /// one. Size it as soon as there is.
    private var pendingGrow = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if pendingGrow, window != nil {
            pendingGrow = false
            grow()
        }
    }

    var level: CGFloat {
        get { target }
        set { target = min(1, max(0, newValue)) }
    }

    var mode: Mode = .listening {
        didSet { recolor() }
    }

    var caption: String = "" {
        didSet {
            let t = caption.trimmingCharacters(in: .whitespacesAndNewlines)
            label.stringValue = t.isEmpty ? "Listening" : t
            label.textColor = t.isEmpty
                ? NSColor.secondaryLabelColor
                : NSColor.labelColor
            grow()
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = frame.height / 2
        layer?.masksToBounds = true

        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = frame.height / 2
        blur.layer?.masksToBounds = true
        blur.autoresizingMask = [.width, .height]
        blur.frame = bounds
        addSubview(blur)

        // A hairline ring keeps the capsule readable on a light background.
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor

        wave.wantsLayer = true
        wave.frame = NSRect(x: 14, y: 0, width: 44, height: frame.height)
        addSubview(wave)
        for i in 0..<barCount {
            let l = CALayer()
            l.backgroundColor = Self.teal.cgColor
            l.cornerRadius = 1.75
            l.frame = CGRect(x: CGFloat(i) * 8, y: 18, width: 3.5, height: 4)
            wave.layer?.addSublayer(l)
            bars.append(l)
        }

        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingHead
        label.maximumNumberOfLines = 1
        label.stringValue = "Listening"
        label.alignment = .left
        label.frame = NSRect(x: 66, y: 11, width: frame.width - 78, height: 17)
        label.autoresizingMask = [.width]
        addSubview(label)

        // Clear until appear() fades it in, so the full capsule never flashes
        // before the fade, and appear() can tell a new view from a shown one.
        alphaValue = 0
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - animation

    func appear() {
        // A reused panel is already on screen. Resetting alpha to zero here
        // would blink it out before fading it back in.
        guard alphaValue < 0.99 else {
            startTicking()
            return
        }
        alphaValue = 0
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = 0.18
            c.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }, completionHandler: { [weak self] in
            // The window opened with a clear capsule, so its shadow was
            // measured from nothing. Measure it again now that it shows.
            MainActor.assumeIsolated { self?.window?.invalidateShadow() }
        })
        // A transform set inside NSAnimationContext jumps instead of easing,
        // because the layer is not the animator proxy. Animate the layer.
        // AppKit owns this layer's geometry, so the anchor is left alone and
        // the scale is centred through the transform instead.
        if let l = layer {
            let pop = CABasicAnimation(keyPath: "transform")
            let mid = CGPoint(x: bounds.midX, y: bounds.midY)
            var from = CATransform3DMakeTranslation(mid.x, mid.y, 0)
            from = CATransform3DScale(from, 0.88, 0.88, 1)
            from = CATransform3DTranslate(from, -mid.x, -mid.y, 0)
            pop.fromValue = NSValue(caTransform3D: from)
            pop.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            pop.duration = 0.18
            pop.timingFunction = CAMediaTimingFunction(name: .easeOut)
            l.add(pop, forKey: "pop")
        }
        startTicking()
    }

    /// One timer, however many times this is called. appear() runs again on a
    /// reused panel, and a second 60fps timer would never be stopped.
    private func startTicking() {
        guard timer == nil else { return }
        let t = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer = t
        RunLoop.main.add(t, forMode: .common)
    }

    func vanish(_ done: @escaping () -> Void) {
        timer?.invalidate()
        timer = nil
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = 0.14
            c.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animator().alphaValue = 0
        }, completionHandler: done)
    }

    /// Dictation restarted during the fade: snap back to full and keep going.
    func cancelVanish() {
        // Setting alphaValue only changes the model value. The fade added by
        // runAnimationGroup is still attached and keeps driving opacity to
        // zero, so the capsule disappears anyway. Remove it first.
        layer?.removeAnimation(forKey: "opacity")
        layer?.removeAllAnimations()
        alphaValue = 1
        layer?.opacity = 1
        startTicking()
    }

    /// A view that outlives its panel would otherwise keep a 60fps timer and
    /// a strong run loop reference alive.
    deinit {
        MainActor.assumeIsolated { timer?.invalidate() }
    }

    /// One frame: ease the level, then shape the bars around it.
    private func tick() {
        shown += (target - shown) * 0.28
        phase += 0.22

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            let wave = sin(phase + CGFloat(i) * 0.7)
            let idle: CGFloat = mode == .thinking ? 0.35 : 0.12
            let amount = mode == .thinking ? idle : max(idle, shown)
            let h = 4 + amount * 18 * (0.65 + 0.35 * wave)
            var f = bar.frame
            f.size.height = max(3, h)
            f.origin.y = frame.height / 2 - f.size.height / 2
            bar.frame = f
        }
        CATransaction.commit()
    }

    private func recolor() {
        let c: NSColor
        switch mode {
        case .listening: c = Self.teal
        case .thinking: c = Self.amber
        case .placed: c = Self.green
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.2)
        bars.forEach { $0.backgroundColor = c.cgColor }
        CATransaction.commit()
    }

    /// Widens the capsule to fit the words, up to a sane maximum.
    private func grow() {
        guard let win = window else {
            pendingGrow = true          // no window yet, size it when there is
            return
        }
        let text = label.stringValue as NSString
        let w = text.size(withAttributes: [.font: label.font as Any]).width
        let want = min(460, max(210, w + 86))
        guard abs(want - frame.width) > 6 else { return }

        var f = win.frame
        f.size.width = want
        win.setFrame(f, display: true, animate: false)
        setFrameSize(NSSize(width: want, height: frame.height))
        label.frame = NSRect(x: 66, y: 11, width: want - 78, height: 17)
    }
}
