import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let bridge = MusicBridge()
    private var statusBarController: StatusBarController?

    // Track section
    private let trackHeaderView = TrackHeaderMenuView()
    private var trackHeaderItem: NSMenuItem?
    private var copyTrackItem: NSMenuItem?
    private var dislikeAndSkipItem: NSMenuItem?
    private var trackSeparator: NSMenuItem?

    // Idle section
    private var openMusicItem: NSMenuItem?
    private var idleSeparator: NSMenuItem?

    // Playback section
    private var shuffleItem: NSMenuItem?
    private var repeatItem: NSMenuItem?
    private var repeatOffItem: NSMenuItem?
    private var repeatAllItem: NSMenuItem?
    private var repeatOneItem: NSMenuItem?
    private var playbackSeparator: NSMenuItem?
    private var volumeHeaderItem: NSMenuItem?
    private let volumeSliderView = VolumeSliderMenuView()
    private var volumeSliderItem: NSMenuItem?
    private var volumeSeparator: NSMenuItem?

    // Appearance section
    private var titleFormatItems: [TitleDisplayFormat: NSMenuItem] = [:]
    private var widthPresetItems: [BarWidthPreset: NSMenuItem] = [:]
    private var showFavoriteItem: NSMenuItem?
    private var showSkipItem: NSMenuItem?

    // App section
    private var launchAtLoginItem: NSMenuItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = buildContextMenu()
        let controller = StatusBarController(bridge: bridge, contextMenu: menu)
        controller.onMenuWillOpen = { [weak self] in
            self?.refreshMenuBeforeOpen()
        }
        statusBarController = controller
        bridge.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        statusBarController?.stop()
        bridge.stop()
    }

    // MARK: - Menu Construction

    private func buildContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        // Track header & actions
        let headerItem = NSMenuItem()
        headerItem.view = trackHeaderView
        menu.addItem(headerItem)
        self.trackHeaderItem = headerItem

        let copyItem = NSMenuItem(
            title: "Copy Track Info",
            action: #selector(copyTrackInfo),
            keyEquivalent: ""
        )
        copyItem.target = self
        menu.addItem(copyItem)
        self.copyTrackItem = copyItem

        let dislikeItem = NSMenuItem(
            title: "Dislike & Skip",
            action: #selector(dislikeAndSkip),
            keyEquivalent: ""
        )
        dislikeItem.target = self
        menu.addItem(dislikeItem)
        self.dislikeAndSkipItem = dislikeItem

        let trackSep = NSMenuItem.separator()
        menu.addItem(trackSep)
        self.trackSeparator = trackSep

        // Idle fallback
        let openItem = NSMenuItem(
            title: "Open Music",
            action: #selector(openMusicApp),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)
        self.openMusicItem = openItem

        let idleSep = NSMenuItem.separator()
        menu.addItem(idleSep)
        self.idleSeparator = idleSep

        // Playback controls (Shuffle / Repeat / Music Volume)
        let shuffle = NSMenuItem(
            title: "Shuffle",
            action: #selector(toggleShuffle(_:)),
            keyEquivalent: ""
        )
        shuffle.target = self
        menu.addItem(shuffle)
        self.shuffleItem = shuffle

        let repeatMenu = NSMenu()
        let repOff = NSMenuItem(title: "Off", action: #selector(selectRepeatOff), keyEquivalent: "")
        repOff.target = self
        let repAll = NSMenuItem(title: "All", action: #selector(selectRepeatAll), keyEquivalent: "")
        repAll.target = self
        let repOne = NSMenuItem(title: "One", action: #selector(selectRepeatOne), keyEquivalent: "")
        repOne.target = self
        repeatMenu.addItem(repOff)
        repeatMenu.addItem(repAll)
        repeatMenu.addItem(repOne)
        self.repeatOffItem = repOff
        self.repeatAllItem = repAll
        self.repeatOneItem = repOne

        let repeatRoot = NSMenuItem(title: "Repeat", action: nil, keyEquivalent: "")
        repeatRoot.submenu = repeatMenu
        menu.addItem(repeatRoot)
        self.repeatItem = repeatRoot

        let playSep = NSMenuItem.separator()
        menu.addItem(playSep)
        self.playbackSeparator = playSep

        let volHeader = NSMenuItem.sectionHeader(title: "Music Volume")
        menu.addItem(volHeader)
        self.volumeHeaderItem = volHeader

        volumeSliderView.onVolumeChanged = { [weak self] volume in
            self?.bridge.setSoundVolume(volume)
        }
        let volItem = NSMenuItem()
        volItem.view = volumeSliderView
        menu.addItem(volItem)
        self.volumeSliderItem = volItem

        let volSep = NSMenuItem.separator()
        menu.addItem(volSep)
        self.volumeSeparator = volSep

        // Appearance submenu
        let appearanceRoot = NSMenuItem(title: "Appearance", action: nil, keyEquivalent: "")
        appearanceRoot.submenu = buildAppearanceSubmenu()
        menu.addItem(appearanceRoot)

        // Launch at Login
        let loginItem = NSMenuItem(
            title: "Launch at Login",
            action: #selector(toggleLaunchAtLogin(_:)),
            keyEquivalent: ""
        )
        loginItem.target = self
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(loginItem)
        self.launchAtLoginItem = loginItem

        menu.addItem(.separator())

        // Quit
        let quitItem = NSMenuItem(
            title: "Quit Syncope",
            action: #selector(quitApp),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    private func buildAppearanceSubmenu() -> NSMenu {
        let submenu = NSMenu()
        submenu.autoenablesItems = false

        submenu.addItem(NSMenuItem.sectionHeader(title: "Display"))
        for format in TitleDisplayFormat.allCases {
            let item = NSMenuItem(
                title: format.menuTitle,
                action: #selector(selectTitleFormat(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = format.rawValue
            submenu.addItem(item)
            titleFormatItems[format] = item
        }

        submenu.addItem(.separator())
        submenu.addItem(NSMenuItem.sectionHeader(title: "Max Width"))
        for preset in BarWidthPreset.allCases {
            let item = NSMenuItem(
                title: preset.menuTitle,
                action: #selector(selectWidthPreset(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.tag = preset.rawValue
            submenu.addItem(item)
            widthPresetItems[preset] = item
        }

        submenu.addItem(.separator())
        submenu.addItem(NSMenuItem.sectionHeader(title: "Controls"))

        let favItem = NSMenuItem(
            title: "Favorite Button",
            action: #selector(toggleShowFavorite),
            keyEquivalent: ""
        )
        favItem.target = self
        submenu.addItem(favItem)
        self.showFavoriteItem = favItem

        let skipItem = NSMenuItem(
            title: "Skip Buttons",
            action: #selector(toggleShowSkipButtons),
            keyEquivalent: ""
        )
        skipItem.target = self
        submenu.addItem(skipItem)
        self.showSkipItem = skipItem

        return submenu
    }

    // MARK: - Lazy Menu Sync

    private func refreshMenuBeforeOpen() {
        let snapshot = bridge.snapshot
        let isActive = snapshot.isActive
        let isMusicRunning = bridge.isMusicAppRunning

        // Track vs Idle header
        trackHeaderView.update(title: snapshot.title, subtitle: snapshot.menuSubtitle)
        trackHeaderItem?.isHidden = !isActive
        copyTrackItem?.isHidden = !isActive
        dislikeAndSkipItem?.isHidden = !isActive || !snapshot.canFavorite
        trackSeparator?.isHidden = !isActive

        openMusicItem?.isHidden = isActive
        idleSeparator?.isHidden = isActive

        // Playback controls & volume (visible whenever Music.app is running)
        shuffleItem?.isHidden = !isMusicRunning
        repeatItem?.isHidden = !isMusicRunning
        playbackSeparator?.isHidden = !isMusicRunning
        volumeHeaderItem?.isHidden = !isMusicRunning
        volumeSliderItem?.isHidden = !isMusicRunning
        volumeSeparator?.isHidden = !isMusicRunning

        if isMusicRunning {
            applyMenuPlaybackState(bridge.cachedMenuState)
            bridge.fetchMenuPlaybackState { [weak self] state in
                self?.applyMenuPlaybackState(state)
            }
        }

        // Appearance checkmarks
        if let prefs = statusBarController?.preferences {
            for (format, item) in titleFormatItems {
                item.state = prefs.titleFormat == format ? .on : .off
            }
            for (preset, item) in widthPresetItems {
                item.state = prefs.widthPreset == preset ? .on : .off
            }
            showFavoriteItem?.state = prefs.showFavoriteButton ? .on : .off
            showSkipItem?.state = prefs.showSkipButtons ? .on : .off
        }

        launchAtLoginItem?.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    private func applyMenuPlaybackState(_ state: MenuPlaybackState?) {
        guard let state else {
            shuffleItem?.isEnabled = false
            shuffleItem?.state = .off
            repeatItem?.isEnabled = false
            volumeSliderView.setEnabled(false)
            return
        }

        shuffleItem?.isEnabled = true
        shuffleItem?.state = state.shuffleEnabled ? .on : .off

        repeatItem?.isEnabled = true
        repeatOffItem?.state = state.repeatMode == .off ? .on : .off
        repeatAllItem?.state = state.repeatMode == .all ? .on : .off
        repeatOneItem?.state = state.repeatMode == .one ? .on : .off

        volumeSliderView.setEnabled(true)
        volumeSliderView.setVolume(state.soundVolume)
    }

    // MARK: - Actions

    @objc private func openMusicApp() {
        bridge.activateMusicApp()
    }

    @objc private func copyTrackInfo() {
        let text = bridge.snapshot.copyableTrackText
        guard !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    @objc private func dislikeAndSkip() {
        bridge.dislikeAndSkip()
    }

    @objc private func toggleShuffle(_ sender: NSMenuItem) {
        let next = sender.state != .on
        sender.state = next ? .on : .off
        bridge.setShuffleEnabled(next)
    }

    @objc private func selectRepeatOff() {
        bridge.setRepeatMode(.off)
    }

    @objc private func selectRepeatAll() {
        bridge.setRepeatMode(.all)
    }

    @objc private func selectRepeatOne() {
        bridge.setRepeatMode(.one)
    }

    @objc private func selectTitleFormat(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let format = TitleDisplayFormat(rawValue: raw),
              var prefs = statusBarController?.preferences else {
            return
        }
        prefs.titleFormat = format
        statusBarController?.updatePreferences(prefs)
    }

    @objc private func selectWidthPreset(_ sender: NSMenuItem) {
        guard let preset = BarWidthPreset(rawValue: sender.tag),
              var prefs = statusBarController?.preferences else {
            return
        }
        prefs.widthPreset = preset
        statusBarController?.updatePreferences(prefs)
    }

    @objc private func toggleShowFavorite() {
        guard var prefs = statusBarController?.preferences else { return }
        prefs.showFavoriteButton.toggle()
        statusBarController?.updatePreferences(prefs)
    }

    @objc private func toggleShowSkipButtons() {
        guard var prefs = statusBarController?.preferences else { return }
        prefs.showSkipButtons.toggle()
        statusBarController?.updatePreferences(prefs)
    }

    @objc private func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            NSSound.beep()
        }
        sender.state = service.status == .enabled ? .on : .off
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}

// MARK: - Track Header Menu View

@MainActor
private final class TrackHeaderMenuView: NSView {
    private static let menuWidth: CGFloat = 240
    private static let horizontalInset: CGFloat = 14

    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private var hasSubtitle = false

    override init(frame frameRect: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.menuWidth, height: 38))

        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.cell?.usesSingleLineMode = true

        subtitleLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.cell?.usesSingleLineMode = true

        addSubview(titleLabel)
        addSubview(subtitleLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(title: String, subtitle: String) {
        titleLabel.stringValue = title
        subtitleLabel.stringValue = subtitle
        hasSubtitle = !subtitle.isEmpty
        subtitleLabel.isHidden = !hasSubtitle

        let targetHeight: CGFloat = hasSubtitle ? 40 : 24
        if frame.size.height != targetHeight {
            frame = NSRect(x: 0, y: 0, width: Self.menuWidth, height: targetHeight)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let contentWidth = max(0, bounds.width - Self.horizontalInset * 2)
        if hasSubtitle {
            titleLabel.frame = NSRect(x: Self.horizontalInset, y: 19, width: contentWidth, height: 17)
            subtitleLabel.frame = NSRect(x: Self.horizontalInset, y: 4, width: contentWidth, height: 14)
        } else {
            titleLabel.frame = NSRect(x: Self.horizontalInset, y: 4, width: contentWidth, height: 17)
        }
    }
}

// MARK: - Native Music Volume Slider Menu View

@MainActor
private final class VolumeSliderMenuView: NSView {
    private static let menuWidth: CGFloat = 240
    private static let menuHeight: CGFloat = 26
    private static let horizontalInset: CGFloat = 14
    private static let iconWidth: CGFloat = 14
    private static let iconGap: CGFloat = 6

    var onVolumeChanged: ((Int) -> Void)?

    private let minIconView = NSImageView()
    private let maxIconView = NSImageView()
    private let slider = NSSlider(value: 100, minValue: 0, maxValue: 100, target: nil, action: nil)
    private var isTrackingDrag = false

    override init(frame frameRect: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.menuWidth, height: Self.menuHeight))

        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        minIconView.image = NSImage(systemSymbolName: "speaker.fill", accessibilityDescription: "Minimum Volume")?
            .withSymbolConfiguration(symbolConfig)
        minIconView.contentTintColor = .secondaryLabelColor
        minIconView.imageAlignment = .alignCenter

        maxIconView.image = NSImage(systemSymbolName: "speaker.wave.3.fill", accessibilityDescription: "Maximum Volume")?
            .withSymbolConfiguration(symbolConfig)
        maxIconView.contentTintColor = .secondaryLabelColor
        maxIconView.imageAlignment = .alignCenter

        slider.controlSize = .small
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(sliderChanged(_:))

        addSubview(minIconView)
        addSubview(slider)
        addSubview(maxIconView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setEnabled(_ enabled: Bool) {
        slider.isEnabled = enabled
        let alpha: CGFloat = enabled ? 1.0 : 0.45
        minIconView.alphaValue = alpha
        maxIconView.alphaValue = alpha
    }

    func setVolume(_ volume: Int) {
        guard !isTrackingDrag else { return }
        slider.integerValue = max(0, min(100, volume))
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let leftX = Self.horizontalInset
        let rightX = bounds.width - Self.horizontalInset - Self.iconWidth

        minIconView.frame = NSRect(x: leftX, y: 0, width: Self.iconWidth, height: h)
        maxIconView.frame = NSRect(x: rightX, y: 0, width: Self.iconWidth, height: h)

        let sliderX = leftX + Self.iconWidth + Self.iconGap
        let sliderWidth = max(0, rightX - Self.iconGap - sliderX)
        let sliderHeight: CGFloat = 18
        let sliderY = floor((h - sliderHeight) * 0.5)
        slider.frame = NSRect(x: sliderX, y: sliderY, width: sliderWidth, height: sliderHeight)
    }

    @objc private func sliderChanged(_ sender: NSSlider) {
        if let event = NSApp.currentEvent {
            switch event.type {
            case .leftMouseDown, .leftMouseDragged:
                isTrackingDrag = true
            default:
                isTrackingDrag = false
            }
        } else {
            isTrackingDrag = false
        }
        onVolumeChanged?(sender.integerValue)
    }
}
