import AppKit

/// A soft tinted progress bar with centered tabular percentage text, crisp
/// leading-edge indicator, and optional two-level seeding ratio overlay.
final class ProgressCellView: NSTableCellView {
    /// Width (pt) of the cell above which we show one decimal place (e.g. "99.9%").
    private static let preciseThreshold: CGFloat = 52

    private let bar = BarView()
    private let label = NSTextField(labelWithString: "")
    private(set) var fraction: Double = 0
    private var currentPrecise: Bool?

    static let reuseIdentifier = NSUserInterfaceItemIdentifier("ProgressCell")

    var fillColor: NSColor { bar.fillColor }
    var ratioProgress: Double? { bar.ratioProgress }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        bar.translatesAutoresizingMaskIntoConstraints = false

        label.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        label.alignment = .center
        label.textColor = .labelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        textField = label

        addSubview(bar)
        addSubview(label)

        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            bar.topAnchor.constraint(equalTo: topAnchor, constant: 2.5),
            bar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2.5),
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            guard backgroundStyle != oldValue else { return }
            applyEmphasis()
        }
    }

    func configure(fraction: Double, color: NSColor = .controlAccentColor, ratioProgress: Double? = nil) {
        let clamped = min(max(fraction, 0), 1)
        let clampedRatio = ratioProgress.map { min(max($0, 0), 1) }
        self.fraction = clamped
        bar.fraction = clamped
        bar.fillColor = color
        bar.ratioProgress = clampedRatio
        currentPrecise = nil      // force re-render on reuse
        applyLabel()
        applyEmphasis()
        bar.needsDisplay = true
        // So VoiceOver reads the bar itself as a progress indicator, not just the
        // adjacent percentage text field.
        bar.setAccessibilityRole(.progressIndicator)
        let downloadText = Formatters.percent(clamped, precise: false)
        if let clampedRatio, clamped >= 1 {
            let ratioText = Formatters.percent(clampedRatio, precise: false)
            bar.setAccessibilityValue(String(
                localized: "\(downloadText), seeding ratio \(ratioText)",
                comment: "VoiceOver value for a completed torrent's progress bar showing progress toward its seed ratio limit"
            ))
        } else {
            bar.setAccessibilityValue(downloadText)
        }
    }

    override func layout() {
        super.layout()
        applyLabel()
    }

    private func applyEmphasis() {
        let emphasized = backgroundStyle == .emphasized
        bar.isEmphasized = emphasized
        label.textColor = emphasized ? .alternateSelectedControlTextColor : .labelColor
        bar.needsDisplay = true
    }

    private func applyLabel() {
        let precise = bounds.width >= Self.preciseThreshold
        guard currentPrecise != precise else { return }
        currentPrecise = precise
        label.stringValue = Formatters.percent(fraction, precise: precise)
    }

    /// Soft tinted glass track + state-colored translucent fill with leading edge hairline.
    private final class BarView: NSView {
        private static let cornerRadius: CGFloat = 4.5
        private static let borderWidth: CGFloat = 0.75

        var fraction: Double = 0
        var fillColor: NSColor = .controlAccentColor
        var ratioProgress: Double?
        var isEmphasized = false

        override var wantsUpdateLayer: Bool { false }

        override func isAccessibilityElement() -> Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            guard bounds.width > 0, bounds.height > 0 else { return }
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let radius = min(Self.cornerRadius, bounds.height / 2)
            let trackPath = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)

            let trackBg: NSColor = isEmphasized
                ? NSColor.white.withAlphaComponent(0.14)
                : (isDark ? NSColor.white.withAlphaComponent(0.06) : NSColor.black.withAlphaComponent(0.045))
            trackBg.setFill()
            trackPath.fill()

            let tint = isEmphasized ? NSColor.white : fillColor

            if fraction > 0 {
                NSGraphicsContext.saveGraphicsState()
                trackPath.addClip()

                if let ratioProgress, fraction >= 1 {
                    // Two-level seeding fill: soft 100% base + richer seed-ratio progress.
                    tint.withAlphaComponent(isEmphasized ? 0.18 : (isDark ? 0.20 : 0.14)).setFill()
                    bounds.fill()

                    if ratioProgress > 0 {
                        let ratioWidth = bounds.width * CGFloat(ratioProgress)
                        let ratioRect = NSRect(x: bounds.minX, y: bounds.minY, width: ratioWidth, height: bounds.height)
                        tint.withAlphaComponent(isEmphasized ? 0.34 : (isDark ? 0.38 : 0.28)).setFill()
                        ratioRect.fill()

                        if ratioRect.maxX < bounds.maxX - 1 {
                            tint.withAlphaComponent(0.75).setFill()
                            NSRect(x: ratioRect.maxX - 1, y: bounds.minY, width: 1, height: bounds.height).fill()
                        }
                    }
                } else {
                    let fillWidth = bounds.width * CGFloat(fraction)
                    let fillRect = NSRect(x: bounds.minX, y: bounds.minY, width: fillWidth, height: bounds.height)
                    let topColor = tint.withAlphaComponent(isEmphasized ? 0.28 : (isDark ? 0.32 : 0.23))
                    let bottomColor = tint.withAlphaComponent(isEmphasized ? 0.20 : (isDark ? 0.24 : 0.16))
                    NSGradient(starting: topColor, ending: bottomColor)?.draw(in: fillRect, angle: -90)

                    if fillRect.maxX < bounds.maxX - 1 {
                        tint.withAlphaComponent(0.65).setFill()
                        NSRect(x: fillRect.maxX - 1.2, y: bounds.minY, width: 1.2, height: bounds.height).fill()
                    }
                }
                NSGraphicsContext.restoreGraphicsState()
            }

            let borderColor: NSColor
            if fraction >= 1 {
                borderColor = tint.withAlphaComponent(isEmphasized ? 0.45 : (isDark ? 0.36 : 0.32))
            } else {
                borderColor = isEmphasized
                    ? NSColor.white.withAlphaComponent(0.32)
                    : (isDark ? NSColor.white.withAlphaComponent(0.13) : NSColor.black.withAlphaComponent(0.10))
            }
            let inset = Self.borderWidth / 2
            let borderPath = NSBezierPath(
                roundedRect: bounds.insetBy(dx: inset, dy: inset),
                xRadius: max(0, radius - inset),
                yRadius: max(0, radius - inset)
            )
            borderPath.lineWidth = Self.borderWidth
            borderColor.setStroke()
            borderPath.stroke()
        }
    }
}
