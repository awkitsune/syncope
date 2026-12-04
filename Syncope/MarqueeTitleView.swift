import AppKit
import QuartzCore

@MainActor
final class MarqueeTitleView: NSView {
    private static let loopGap: CGFloat = 32
    private static let scrollSpeed: CGFloat = 32 // points per second
    private static let holdDuration: CFTimeInterval = 2.0
    private static let pausedTextOpacity: Float = 0.65
    private static let scrollAnimationKey = "space.azihran.syncope.marquee.scroll"
    private static let maskAnimationKey = "space.azihran.syncope.marquee.mask"

    private let titleFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    private let trackLayer = CALayer()
    private let primaryLayer = CATextLayer()
    private let secondaryLayer = CATextLayer()
    private let edgeFadeMask = CAGradientLayer()

    private(set) var maxDisplayWidth: CGFloat = 140
    private(set) var text: String = ""
    private(set) var preferredWidth: CGFloat = 0
    private var measuredTextSize: CGSize = .zero
    private var isScrolling = false
    private var isPlaybackPaused = false
    private var isDisplayAsleep = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        wantsLayer = true
        layer?.masksToBounds = true

        trackLayer.masksToBounds = false
        trackLayer.actions = [
            "bounds": NSNull(),
            "position": NSNull(),
            "frame": NSNull(),
            "transform": NSNull()
        ]
        layer?.addSublayer(trackLayer)

        configureTextLayer(primaryLayer)
        configureTextLayer(secondaryLayer)
        secondaryLayer.isHidden = true

        trackLayer.addSublayer(primaryLayer)
        trackLayer.addSublayer(secondaryLayer)

        edgeFadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        edgeFadeMask.endPoint = CGPoint(x: 1, y: 0.5)
        edgeFadeMask.locations = [0.0, 0.06, 0.94, 1.0]
        edgeFadeMask.actions = [
            "bounds": NSNull(),
            "position": NSNull(),
            "frame": NSNull(),
            "colors": NSNull()
        ]
        updateTextColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateTextColors()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateBackingScale()
        updateTextColors()
        reconfigureAnimation()
    }

    func setTitle(_ newTitle: String) {
        guard newTitle != text else { return }
        text = newTitle

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        primaryLayer.string = newTitle
        secondaryLayer.string = newTitle

        if newTitle.isEmpty {
            measuredTextSize = .zero
            preferredWidth = 0
        } else {
            let rawSize = (newTitle as NSString).size(withAttributes: [.font: titleFont])
            measuredTextSize = CGSize(width: ceil(rawSize.width), height: ceil(rawSize.height))
            preferredWidth = min(measuredTextSize.width, maxDisplayWidth)
        }

        isScrolling = measuredTextSize.width > maxDisplayWidth
        secondaryLayer.isHidden = !isScrolling
        CATransaction.commit()

        needsLayout = true
        reconfigureAnimation()
    }

    func setMaxDisplayWidth(_ width: CGFloat) {
        guard width != maxDisplayWidth else { return }
        maxDisplayWidth = width

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        preferredWidth = text.isEmpty ? 0 : min(measuredTextSize.width, maxDisplayWidth)
        isScrolling = measuredTextSize.width > maxDisplayWidth
        secondaryLayer.isHidden = !isScrolling
        CATransaction.commit()

        needsLayout = true
        reconfigureAnimation()
    }

    func setPlaybackPaused(_ paused: Bool) {
        guard paused != isPlaybackPaused else { return }
        isPlaybackPaused = paused

        let opacity: Float = paused ? Self.pausedTextOpacity : 1.0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        primaryLayer.opacity = opacity
        secondaryLayer.opacity = opacity
        CATransaction.commit()

        reconfigureAnimation()
    }

    func setDisplayAsleep(_ asleep: Bool) {
        guard asleep != isDisplayAsleep else { return }
        isDisplayAsleep = asleep
        reconfigureAnimation()
    }

    override func layout() {
        super.layout()
        updateBackingScale()

        let h = bounds.height
        let textHeight = measuredTextSize.height > 0 ? measuredTextSize.height : ceil(titleFont.ascender - titleFont.descender)
        let y = floor((h - textHeight) * 0.5)
        let labelWidth = measuredTextSize.width + 2

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        if isScrolling {
            let totalTrackWidth = measuredTextSize.width * 2 + Self.loopGap
            trackLayer.frame = CGRect(x: 0, y: 0, width: totalTrackWidth, height: h)
            primaryLayer.frame = CGRect(x: 0, y: y, width: labelWidth, height: textHeight)
            secondaryLayer.frame = CGRect(
                x: measuredTextSize.width + Self.loopGap,
                y: y,
                width: labelWidth,
                height: textHeight
            )

            edgeFadeMask.frame = bounds
            layer?.mask = edgeFadeMask
        } else {
            trackLayer.frame = bounds
            primaryLayer.frame = CGRect(x: 0, y: y, width: labelWidth, height: textHeight)
            layer?.mask = nil
        }

        CATransaction.commit()
    }

    private func reconfigureAnimation() {
        trackLayer.removeAnimation(forKey: Self.scrollAnimationKey)
        edgeFadeMask.removeAnimation(forKey: Self.maskAnimationKey)

        let opaque = NSColor.black.cgColor
        let clear = NSColor.clear.cgColor
        let holdColors = [opaque, opaque, opaque, clear]

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackLayer.transform = CATransform3DIdentity
        if isScrolling {
            edgeFadeMask.colors = holdColors
        }
        CATransaction.commit()

        guard isScrolling,
              window != nil,
              !isPlaybackPaused,
              !isDisplayAsleep,
              measuredTextSize.width > maxDisplayWidth else {
            return
        }

        let distance = measuredTextSize.width + Self.loopGap
        let moveDuration = CFTimeInterval(distance / Self.scrollSpeed)
        let totalDuration = Self.holdDuration + moveDuration
        let holdFraction = Self.holdDuration / totalDuration
        let fadeRamp = min(0.25, moveDuration * 0.2) / totalDuration

        let scrollColors = [clear, opaque, opaque, clear]

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edgeFadeMask.colors = holdColors

        let scrollAnim = CAKeyframeAnimation(keyPath: "transform.translation.x")
        scrollAnim.values = [0.0, 0.0, -Double(distance)]
        scrollAnim.keyTimes = [
            0.0,
            NSNumber(value: holdFraction),
            1.0
        ]
        scrollAnim.timingFunctions = [
            CAMediaTimingFunction(name: .linear),
            CAMediaTimingFunction(name: .linear)
        ]
        scrollAnim.duration = totalDuration
        scrollAnim.repeatCount = .infinity
        scrollAnim.isRemovedOnCompletion = false

        let maskAnim = CAKeyframeAnimation(keyPath: "colors")
        maskAnim.values = [holdColors, holdColors, scrollColors, scrollColors, holdColors]
        maskAnim.keyTimes = [
            0.0,
            NSNumber(value: holdFraction),
            NSNumber(value: holdFraction + fadeRamp),
            NSNumber(value: 1.0 - fadeRamp),
            1.0
        ]
        maskAnim.duration = totalDuration
        maskAnim.repeatCount = .infinity
        maskAnim.isRemovedOnCompletion = false

        let startTime = CACurrentMediaTime()
        scrollAnim.beginTime = startTime
        maskAnim.beginTime = startTime

        trackLayer.add(scrollAnim, forKey: Self.scrollAnimationKey)
        edgeFadeMask.add(maskAnim, forKey: Self.maskAnimationKey)
        CATransaction.commit()
    }

    private func configureTextLayer(_ textLayer: CATextLayer) {
        textLayer.font = titleFont
        textLayer.fontSize = titleFont.pointSize
        textLayer.alignmentMode = .left
        textLayer.truncationMode = .none
        textLayer.isWrapped = false
        textLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        textLayer.actions = [
            "bounds": NSNull(),
            "position": NSNull(),
            "frame": NSNull(),
            "string": NSNull(),
            "foregroundColor": NSNull(),
            "hidden": NSNull(),
            "opacity": NSNull()
        ]
    }

    private func updateBackingScale() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        primaryLayer.contentsScale = scale
        secondaryLayer.contentsScale = scale
    }

    private func updateTextColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let color = NSColor.labelColor.cgColor
            primaryLayer.foregroundColor = color
            secondaryLayer.foregroundColor = color
        }
    }
}
