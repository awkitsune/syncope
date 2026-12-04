import AppKit

enum TitleDisplayFormat: String, CaseIterable {
    case titleOnly
    case titleAndArtist
    case artistAndTitle

    var menuTitle: String {
        switch self {
        case .titleOnly: return "Title Only"
        case .titleAndArtist: return "Title – Artist"
        case .artistAndTitle: return "Artist – Title"
        }
    }

    func format(title: String, artist: String) -> String {
        guard !artist.isEmpty else { return title }
        switch self {
        case .titleOnly:
            return title
        case .titleAndArtist:
            return "\(title) – \(artist)"
        case .artistAndTitle:
            return "\(artist) – \(title)"
        }
    }
}

enum BarWidthPreset: Int, CaseIterable {
    case compact = 100
    case standard = 140
    case wide = 200

    var maxDisplayWidth: CGFloat {
        CGFloat(rawValue)
    }

    var menuTitle: String {
        switch self {
        case .compact: return "Compact (100 pt)"
        case .standard: return "Default (140 pt)"
        case .wide: return "Wide (200 pt)"
        }
    }
}

struct AppearancePreferences: Equatable {
    private static let titleFormatKey = "space.azihran.syncope.titleFormat"
    private static let widthPresetKey = "space.azihran.syncope.widthPreset"
    private static let showFavoriteKey = "space.azihran.syncope.showFavoriteButton"
    private static let showSkipKey = "space.azihran.syncope.showSkipButtons"

    var titleFormat: TitleDisplayFormat = .titleOnly
    var widthPreset: BarWidthPreset = .standard
    var showFavoriteButton: Bool = true
    var showSkipButtons: Bool = true

    static func load(from defaults: UserDefaults = .standard) -> AppearancePreferences {
        var prefs = AppearancePreferences()
        if let rawFormat = defaults.string(forKey: titleFormatKey),
           let format = TitleDisplayFormat(rawValue: rawFormat) {
            prefs.titleFormat = format
        }
        let rawWidth = defaults.integer(forKey: widthPresetKey)
        if let preset = BarWidthPreset(rawValue: rawWidth) {
            prefs.widthPreset = preset
        }
        if defaults.object(forKey: showFavoriteKey) != nil {
            prefs.showFavoriteButton = defaults.bool(forKey: showFavoriteKey)
        }
        if defaults.object(forKey: showSkipKey) != nil {
            prefs.showSkipButtons = defaults.bool(forKey: showSkipKey)
        }
        return prefs
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(titleFormat.rawValue, forKey: Self.titleFormatKey)
        defaults.set(widthPreset.rawValue, forKey: Self.widthPresetKey)
        defaults.set(showFavoriteButton, forKey: Self.showFavoriteKey)
        defaults.set(showSkipButtons, forKey: Self.showSkipKey)
    }
}

@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    private let bridge: MusicBridge
    private let contextMenu: NSMenu
    var onMenuWillOpen: (() -> Void)?
    private(set) var preferences: AppearancePreferences

    private let statusItem: NSStatusItem
    private let contentView: PlayerBarContentView
    private var isExpanded = false
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?

    init(
        bridge: MusicBridge,
        contextMenu: NSMenu,
        preferences: AppearancePreferences = .load()
    ) {
        self.bridge = bridge
        self.contextMenu = contextMenu
        self.preferences = preferences

        let bar = NSStatusBar.system
        self.statusItem = bar.statusItem(withLength: NSStatusItem.variableLength)
        self.contentView = PlayerBarContentView(
            frame: NSRect(x: 0, y: 0, width: 28, height: bar.thickness)
        )
        super.init()

        contextMenu.delegate = self
        setupStatusItem()
        bindBridge()
        bindDisplaySleepNotifications()
        apply(snapshot: bridge.snapshot, forceSync: true)
    }

    func stop() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        if let sleepObserver {
            wsCenter.removeObserver(sleepObserver)
            self.sleepObserver = nil
        }
        if let wakeObserver {
            wsCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    func updatePreferences(_ next: AppearancePreferences) {
        guard next != preferences else { return }
        preferences = next
        next.save()
        apply(snapshot: bridge.snapshot, forceSync: true)
    }

    private func setupStatusItem() {
        guard let button = statusItem.button else { return }
        button.title = ""
        button.image = Self.templateSymbol("music.quarternote.3", pointSize: 13, weight: .semibold)
        button.imagePosition = .imageOnly
        button.setAccessibilityLabel("Syncope Now Playing")
        button.target = self
        button.action = #selector(handleStatusButtonAction(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])

        contentView.frame = button.bounds
        contentView.autoresizingMask = [.width, .height]
        contentView.isHidden = true
        button.addSubview(contentView)
    }

    private func bindBridge() {
        bridge.onUpdate = { [weak self] snapshot in
            self?.apply(snapshot: snapshot, forceSync: false)
        }
    }

    private func bindDisplaySleepNotifications() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        sleepObserver = wsCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.contentView.setDisplayAsleep(true)
            }
        }
        wakeObserver = wsCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.contentView.setDisplayAsleep(false)
            }
        }
    }

    private func apply(snapshot: NowPlayingSnapshot, forceSync: Bool) {
        let active = snapshot.isActive

        if !active {
            if isExpanded || forceSync {
                isExpanded = false
                contentView.isHidden = true
                contentView.setPlaybackPaused(false)
                contentView.setTitle("")
                statusItem.length = NSStatusItem.variableLength
                statusItem.button?.image = Self.templateSymbol("music.quarternote.3", pointSize: 13, weight: .semibold)
            }
            return
        }

        isExpanded = true
        statusItem.button?.image = nil
        contentView.isHidden = false
        contentView.updateAppearance(
            maxTitleWidth: preferences.widthPreset.maxDisplayWidth,
            showFavorite: preferences.showFavoriteButton,
            showSkipButtons: preferences.showSkipButtons
        )
        contentView.updateControls(
            isPlaying: snapshot.state == .playing,
            isFavorited: snapshot.isFavorited,
            canFavorite: snapshot.canFavorite
        )
        contentView.setPlaybackPaused(snapshot.state == .paused)

        let displayTitle = preferences.titleFormat.format(
            title: snapshot.title,
            artist: snapshot.artist
        )
        let requiredWidth = contentView.setTitle(displayTitle)
        if statusItem.length != requiredWidth {
            statusItem.length = requiredWidth
        }

        let barHeight = statusItem.button?.bounds.height ?? NSStatusBar.system.thickness
        contentView.frame = NSRect(
            x: 0,
            y: 0,
            width: requiredWidth,
            height: barHeight > 0 ? barHeight : NSStatusBar.system.thickness
        )
        contentView.layoutSubtreeIfNeeded()
    }

    @objc private func handleStatusButtonAction(_ sender: NSStatusBarButton) {
        if let event = NSApp.currentEvent,
           event.type == .rightMouseUp
            || event.type == .rightMouseDown
            || event.modifierFlags.contains(.control) {
            presentContextMenu()
            return
        }

        guard isExpanded else {
            bridge.activateMusicApp()
            return
        }

        let target: PlayerBarContentView.HitTarget
        if let window = sender.window {
            let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
            let localPoint = contentView.convert(windowPoint, from: nil)
            target = contentView.hitTarget(atX: localPoint.x)
        } else {
            target = .track
        }

        switch target {
        case .track:
            bridge.activateMusicApp()
        case .favorite:
            guard bridge.snapshot.canFavorite else { return }
            bridge.toggleFavorite()
        case .previous:
            bridge.previousTrack()
        case .playPause:
            bridge.togglePlayPause()
        case .next:
            bridge.nextTrack()
        }
    }

    private func presentContextMenu() {
        onMenuWillOpen?()
        contextMenu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    func menuWillOpen(_ menu: NSMenu) {}

    fileprivate static func templateSymbol(
        _ name: String,
        pointSize: CGFloat,
        weight: NSFont.Weight
    ) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        img?.isTemplate = true
        return img
    }
}

// MARK: - Unified Passthrough Player View ([ ♫ Title ] [ ★ ] [ ◀◀ ] [ ❚❚/▶ ] [ ▶▶ ])

@MainActor
private final class PlayerBarContentView: NSView {
    enum HitTarget {
        case track
        case favorite
        case previous
        case playPause
        case next
    }

    private let noteImageView = NSImageView()
    private let marqueeView = MarqueeTitleView(frame: .zero)
    private let starImageView = NSImageView()
    private let prevImageView = NSImageView()
    private let playPauseImageView = NSImageView()
    private let nextImageView = NSImageView()

    private let leadingPad: CGFloat = 6
    private let noteIconWidth: CGFloat = 16
    private let iconToTitleGap: CGFloat = 5
    private let titleToControlsGap: CGFloat = 8
    private let controlWidth: CGFloat = 22
    private let controlGap: CGFloat = 2
    private let trailingPad: CGFloat = 4

    private var controlsStartX: CGFloat = 0
    private var visibleControls: [HitTarget] = [.favorite, .previous, .playPause, .next]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        noteImageView.imageScaling = .scaleProportionallyDown
        noteImageView.image = StatusBarController.templateSymbol(
            "music.quarternote.3",
            pointSize: 13,
            weight: .semibold
        )

        for iconView in [starImageView, prevImageView, playPauseImageView, nextImageView] {
            iconView.imageScaling = .scaleNone
            iconView.imageAlignment = .alignCenter
        }

        starImageView.image = StatusBarController.templateSymbol("star", pointSize: 12.5, weight: .semibold)
        prevImageView.image = StatusBarController.templateSymbol("backward.fill", pointSize: 12, weight: .semibold)
        playPauseImageView.image = StatusBarController.templateSymbol("play.fill", pointSize: 12.5, weight: .semibold)
        nextImageView.image = StatusBarController.templateSymbol("forward.fill", pointSize: 12, weight: .semibold)

        addSubview(noteImageView)
        addSubview(marqueeView)
        addSubview(starImageView)
        addSubview(prevImageView)
        addSubview(playPauseImageView)
        addSubview(nextImageView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // Pass all clicks straight through to the owning NSStatusBarButton
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func updateAppearance(
        maxTitleWidth: CGFloat,
        showFavorite: Bool,
        showSkipButtons: Bool
    ) {
        marqueeView.setMaxDisplayWidth(maxTitleWidth)
        starImageView.isHidden = !showFavorite
        prevImageView.isHidden = !showSkipButtons
        nextImageView.isHidden = !showSkipButtons

        var controls: [HitTarget] = []
        if showFavorite {
            controls.append(.favorite)
        }
        if showSkipButtons {
            controls.append(.previous)
        }
        controls.append(.playPause)
        if showSkipButtons {
            controls.append(.next)
        }
        visibleControls = controls
        needsLayout = true
    }

    func updateControls(isPlaying: Bool, isFavorited: Bool, canFavorite: Bool) {
        let starSymbol = isFavorited ? "star.fill" : "star"
        starImageView.image = StatusBarController.templateSymbol(starSymbol, pointSize: 12.5, weight: .semibold)
        starImageView.alphaValue = canFavorite ? 1.0 : 0.35

        let transportSymbol = isPlaying ? "pause.fill" : "play.fill"
        playPauseImageView.image = StatusBarController.templateSymbol(transportSymbol, pointSize: 12.5, weight: .semibold)
    }

    func setPlaybackPaused(_ paused: Bool) {
        noteImageView.alphaValue = paused ? 0.65 : 1.0
        marqueeView.setPlaybackPaused(paused)
    }

    func setDisplayAsleep(_ asleep: Bool) {
        marqueeView.setDisplayAsleep(asleep)
    }

    @discardableResult
    func setTitle(_ title: String) -> CGFloat {
        marqueeView.setTitle(title)
        needsLayout = true
        let count = CGFloat(visibleControls.count)
        let controlsTotalWidth = count * controlWidth + max(0, count - 1) * controlGap
        let trackWidth = leadingPad + noteIconWidth + iconToTitleGap + marqueeView.preferredWidth
        controlsStartX = trackWidth + titleToControlsGap
        return ceil(controlsStartX + controlsTotalWidth + trailingPad)
    }

    func hitTarget(atX x: CGFloat) -> HitTarget {
        let controlBoundary = controlsStartX - titleToControlsGap * 0.35
        if x < controlBoundary {
            return .track
        }
        let step = controlWidth + controlGap
        let index = Int(floor((x - controlsStartX + controlGap * 0.5) / step))
        let clamped = max(0, min(visibleControls.count - 1, index))
        return visibleControls[clamped]
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        var x = leadingPad

        noteImageView.frame = NSRect(x: x, y: 0, width: noteIconWidth, height: h)
        x += noteIconWidth + iconToTitleGap

        marqueeView.frame = NSRect(x: x, y: 0, width: marqueeView.preferredWidth, height: h)
        x += marqueeView.preferredWidth + titleToControlsGap
        controlsStartX = x

        for control in visibleControls {
            let controlView: NSImageView
            switch control {
            case .favorite:
                controlView = starImageView
            case .previous:
                controlView = prevImageView
            case .playPause:
                controlView = playPauseImageView
            case .next:
                controlView = nextImageView
            case .track:
                continue
            }
            controlView.frame = NSRect(x: x, y: 0, width: controlWidth, height: h)
            x += controlWidth + controlGap
        }
    }
}
