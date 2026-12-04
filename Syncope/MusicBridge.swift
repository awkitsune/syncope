import AppKit
import Carbon
import Foundation

enum PlaybackState: Equatable, Sendable {
    case stopped
    case playing
    case paused
}

enum RepeatMode: Equatable, Sendable {
    case off
    case all
    case one
}

struct NowPlayingSnapshot: Equatable, Sendable {
    var state: PlaybackState
    var title: String
    var artist: String
    var album: String
    var isFavorited: Bool
    var canFavorite: Bool

    static let idle = NowPlayingSnapshot(
        state: .stopped,
        title: "",
        artist: "",
        album: "",
        isFavorited: false,
        canFavorite: false
    )

    var isActive: Bool {
        state != .stopped && !title.isEmpty
    }

    var copyableTrackText: String {
        artist.isEmpty ? title : "\(artist) – \(title)"
    }

    var menuSubtitle: String {
        switch (artist.isEmpty, album.isEmpty) {
        case (false, false):
            return "\(artist) — \(album)"
        case (false, true):
            return artist
        case (true, false):
            return album
        case (true, true):
            return ""
        }
    }
}

struct MenuPlaybackState: Equatable, Sendable {
    var shuffleEnabled: Bool
    var repeatMode: RepeatMode
    var soundVolume: Int
}

@MainActor
final class MusicBridge {
    nonisolated static let musicBundleID = "com.apple.Music"

    var onUpdate: ((NowPlayingSnapshot) -> Void)?
    private(set) var snapshot: NowPlayingSnapshot = .idle
    private(set) var cachedMenuState: MenuPlaybackState?

    var isMusicAppRunning: Bool {
        isMusicRunning
    }

    private let ipcQueue = DispatchQueue(label: "space.azihran.syncope.ae-ipc", qos: .userInitiated)
    private var distributedObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?
    private var launchObserver: NSObjectProtocol?
    private var requestGeneration: UInt64 = 0
    private var menuStateGeneration: UInt64 = 0
    private var isVolumeSendInFlight = false
    private var pendingVolume: Int?

    func start() {
        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.Music.playerInfo"),
            object: nil,
            queue: nil
        ) { [weak self] notification in
            let parsed = Self.parsePlayerInfo(notification.userInfo)
            Task { @MainActor [weak self] in
                self?.handleDistributedUpdate(parsed)
            }
        }

        let wsCenter = NSWorkspace.shared.notificationCenter
        terminateObserver = wsCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            let bundleID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            guard bundleID == Self.musicBundleID else { return }
            Task { @MainActor [weak self] in
                self?.cachedMenuState = nil
                self?.pendingVolume = nil
                self?.applySnapshot(.idle)
            }
        }

        launchObserver = wsCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            let bundleID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            guard bundleID == Self.musicBundleID else { return }
            Task { @MainActor [weak self] in
                self?.warmAutomationPermissionIfRunning()
            }
        }

        refreshInitialStateIfRunning()
    }

    func stop() {
        if let distributedObserver {
            DistributedNotificationCenter.default().removeObserver(distributedObserver)
            self.distributedObserver = nil
        }
        let wsCenter = NSWorkspace.shared.notificationCenter
        if let terminateObserver {
            wsCenter.removeObserver(terminateObserver)
            self.terminateObserver = nil
        }
        if let launchObserver {
            wsCenter.removeObserver(launchObserver)
            self.launchObserver = nil
        }
    }

    // MARK: - Controls

    func togglePlayPause() {
        sendCommand(Self.cmdPlayPause)
    }

    func nextTrack() {
        sendCommand(Self.cmdNextTrack)
    }

    func previousTrack() {
        sendCommand(Self.cmdBackTrack)
    }

    func toggleFavorite() {
        guard snapshot.state != .stopped, snapshot.canFavorite else { return }
        let targetValue = !snapshot.isFavorited

        // Optimistic UI flip
        var optimistic = snapshot
        optimistic.isFavorited = targetValue
        applySnapshot(optimistic)

        requestGeneration &+= 1
        let gen = requestGeneration

        ipcQueue.async { [weak self] in
            let ok = Self.setTrackFavorited(targetValue)
            let confirmed: (Bool, Bool)? = ok ? (targetValue, true) : Self.readTrackFavorited()
            Task { @MainActor [weak self] in
                guard let self, self.requestGeneration == gen, self.snapshot.state != .stopped else { return }
                var updated = self.snapshot
                if let confirmed {
                    updated.isFavorited = confirmed.0
                    updated.canFavorite = confirmed.1
                } else {
                    updated.isFavorited = false
                    updated.canFavorite = false
                }
                self.applySnapshot(updated)
            }
        }
    }

    func dislikeAndSkip() {
        guard snapshot.isActive, snapshot.canFavorite else { return }
        ipcQueue.async {
            guard Self.ensureAutomationPermission(promptIfNeeded: true) else { return }
            _ = Self.setTrackDisliked(true)
            Self.dispatchHookCommand(Self.cmdNextTrack)
        }
    }

    func fetchMenuPlaybackState(completion: @escaping @MainActor (MenuPlaybackState?) -> Void) {
        menuStateGeneration &+= 1
        let gen = menuStateGeneration

        guard isMusicRunning else {
            cachedMenuState = nil
            completion(nil)
            return
        }

        ipcQueue.async { [weak self] in
            guard Self.ensureAutomationPermission(promptIfNeeded: false) else {
                Task { @MainActor [weak self] in
                    guard let self, self.menuStateGeneration == gen else { return }
                    completion(nil)
                }
                return
            }
            let fetched = Self.readMenuPlaybackState()
            Task { @MainActor [weak self] in
                guard let self, self.menuStateGeneration == gen else { return }
                self.cachedMenuState = fetched
                completion(fetched)
            }
        }
    }

    func setShuffleEnabled(_ enabled: Bool) {
        guard isMusicRunning else { return }
        cachedMenuState?.shuffleEnabled = enabled
        ipcQueue.async {
            guard Self.ensureAutomationPermission(promptIfNeeded: true) else { return }
            _ = Self.setProperty(Self.propShuffleEnabled, value: NSAppleEventDescriptor(boolean: enabled))
        }
    }

    func setRepeatMode(_ mode: RepeatMode) {
        guard isMusicRunning else { return }
        cachedMenuState?.repeatMode = mode
        let enumCode = Self.enumCode(for: mode)
        ipcQueue.async {
            guard Self.ensureAutomationPermission(promptIfNeeded: true) else { return }
            _ = Self.setProperty(Self.propSongRepeat, value: NSAppleEventDescriptor(enumCode: enumCode))
        }
    }

    func setSoundVolume(_ volume: Int) {
        guard isMusicRunning else { return }
        let clamped = max(0, min(100, volume))
        cachedMenuState?.soundVolume = clamped

        if isVolumeSendInFlight {
            pendingVolume = clamped
            return
        }

        isVolumeSendInFlight = true
        ipcQueue.async { [weak self] in
            if Self.ensureAutomationPermission(promptIfNeeded: true) {
                _ = Self.setProperty(Self.propSoundVolume, value: NSAppleEventDescriptor(int32: Int32(clamped)))
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isVolumeSendInFlight = false
                if let queued = self.pendingVolume {
                    self.pendingVolume = nil
                    if queued != clamped {
                        self.setSoundVolume(queued)
                    }
                }
            }
        }
    }

    func activateMusicApp() {
        let musicURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.musicBundleID)
            ?? URL(fileURLWithPath: "/System/Applications/Music.app")
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: musicURL, configuration: config, completionHandler: nil)
    }

    // MARK: - State Sync

    private var isMusicRunning: Bool {
        NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == Self.musicBundleID && !$0.isTerminated
        }
    }

    private func warmAutomationPermissionIfRunning() {
        guard isMusicRunning else { return }
        ipcQueue.async {
            _ = Self.ensureAutomationPermission(promptIfNeeded: true)
        }
    }

    private func refreshInitialStateIfRunning() {
        guard isMusicRunning else {
            applySnapshot(.idle)
            return
        }

        requestGeneration &+= 1
        let gen = requestGeneration

        ipcQueue.async { [weak self] in
            guard Self.ensureAutomationPermission(promptIfNeeded: true) else { return }
            let fetched = Self.fetchFullSnapshot()
            Task { @MainActor [weak self] in
                guard let self, self.requestGeneration == gen else { return }
                self.applySnapshot(fetched)
            }
        }
    }

    private func handleDistributedUpdate(_ parsed: ParsedNotification) {
        requestGeneration &+= 1
        let gen = requestGeneration

        guard parsed.state != .stopped else {
            applySnapshot(.idle)
            return
        }

        var immediate = NowPlayingSnapshot(
            state: parsed.state,
            title: parsed.title,
            artist: parsed.artist,
            album: parsed.album,
            isFavorited: parsed.favoritedHint ?? snapshot.isFavorited,
            canFavorite: parsed.favoritedHint != nil ? true : snapshot.canFavorite
        )
        if parsed.title != snapshot.title, parsed.favoritedHint == nil {
            immediate.isFavorited = false
        }
        if !immediate.title.isEmpty {
            applySnapshot(immediate)
        }

        let immediateSnapshot = immediate
        let needsTitleFallback = immediateSnapshot.title.isEmpty
        let needsMetadataFallback = !parsed.isStream && immediateSnapshot.artist.isEmpty && immediateSnapshot.album.isEmpty
        ipcQueue.async { [weak self] in
            guard Self.ensureAutomationPermission(promptIfNeeded: true) else { return }
            let fav = Self.readTrackFavorited()
            let fallbackTitle = needsTitleFallback ? Self.readCurrentTitle() : nil
            let fallbackMeta = (needsTitleFallback || needsMetadataFallback) ? Self.readCurrentArtistAndAlbum() : nil

            Task { @MainActor [weak self] in
                guard let self, self.requestGeneration == gen else { return }
                let resolvedTitle = immediateSnapshot.title.isEmpty ? (fallbackTitle ?? "") : immediateSnapshot.title
                guard !resolvedTitle.isEmpty else {
                    self.applySnapshot(.idle)
                    return
                }
                let updated = NowPlayingSnapshot(
                    state: parsed.state,
                    title: resolvedTitle,
                    artist: immediateSnapshot.artist.isEmpty ? (fallbackMeta?.0 ?? "") : immediateSnapshot.artist,
                    album: immediateSnapshot.album.isEmpty ? (fallbackMeta?.1 ?? "") : immediateSnapshot.album,
                    isFavorited: fav?.0 ?? immediateSnapshot.isFavorited,
                    canFavorite: fav?.1 ?? false
                )
                self.applySnapshot(updated)
            }
        }
    }

    private func applySnapshot(_ next: NowPlayingSnapshot) {
        guard next != snapshot else { return }
        snapshot = next
        onUpdate?(next)
    }

    private func sendCommand(_ commandID: AEEventID) {
        let running = isMusicRunning
        ipcQueue.async {
            if running {
                _ = Self.ensureAutomationPermission(promptIfNeeded: true)
            }
            Self.dispatchHookCommand(commandID)
        }
    }
}

// MARK: - Notification Parsing & Raw AppleEvents (Nonisolated)

extension MusicBridge {
    fileprivate struct ParsedNotification: Sendable {
        var state: PlaybackState
        var title: String
        var artist: String
        var album: String
        var isStream: Bool
        var favoritedHint: Bool?
    }

    nonisolated fileprivate static let suiteHook: AEEventClass = 0x686F6F6B // 'hook'
    nonisolated fileprivate static let cmdPlayPause: AEEventID = 0x506C5073 // 'PlPs'
    nonisolated fileprivate static let cmdNextTrack: AEEventID = 0x4E657874 // 'Next'
    nonisolated fileprivate static let cmdBackTrack: AEEventID = 0x4261636B // 'Back'

    nonisolated private static let suiteCore: AEEventClass = 0x636F7265 // 'core'
    nonisolated private static let eventGetData: AEEventID = 0x67657464 // 'getd'
    nonisolated private static let eventSetData: AEEventID = 0x73657464 // 'setd'

    nonisolated private static let typeProp: DescType = 0x70726F70 // 'prop'
    nonisolated private static let typeObjSpec: DescType = 0x6F626A20 // 'obj '
    nonisolated private static let kwDesiredClass: AEKeyword = 0x77616E74 // 'want'
    nonisolated private static let kwContainer: AEKeyword = 0x66726F6D // 'from'
    nonisolated private static let kwKeyForm: AEKeyword = 0x666F726D // 'form'
    nonisolated private static let kwKeyData: AEKeyword = 0x73656C64 // 'seld'

    nonisolated private static let propPlayerState: DescType = 0x70506C53 // 'pPlS'
    nonisolated private static let propCurrentTrack: DescType = 0x7054726B // 'pTrk'
    nonisolated private static let propStreamTitle: DescType = 0x70537454 // 'pStT'
    nonisolated private static let propName: DescType = 0x706E616D // 'pnam'
    nonisolated private static let propArtist: DescType = 0x70417274 // 'pArt'
    nonisolated private static let propAlbum: DescType = 0x70416C62 // 'pAlb'
    nonisolated private static let propFavorited: DescType = 0x704C6F76 // 'pLov'
    nonisolated private static let propDisliked: DescType = 0x70486174 // 'pHat'
    nonisolated fileprivate static let propShuffleEnabled: DescType = 0x70536845 // 'pShE'
    nonisolated fileprivate static let propSongRepeat: DescType = 0x70527074 // 'pRpt'
    nonisolated fileprivate static let propSoundVolume: DescType = 0x70566F6C // 'pVol'

    nonisolated private static let enumPlaying: DescType = 0x6B505350 // 'kPSP'
    nonisolated private static let enumPaused: DescType = 0x6B505370 // 'kPSp'
    nonisolated private static let enumFastForward: DescType = 0x6B505346 // 'kPSF'
    nonisolated private static let enumRewind: DescType = 0x6B505352 // 'kPSR'

    nonisolated private static let enumRepeatOff: DescType = 0x6B52704F // 'kRpO'
    nonisolated private static let enumRepeatOne: DescType = 0x6B527031 // 'kRp1'
    nonisolated private static let enumRepeatAll: DescType = 0x6B416C6C // 'kAll'

    nonisolated fileprivate static func enumCode(for mode: RepeatMode) -> DescType {
        switch mode {
        case .off: return enumRepeatOff
        case .all: return enumRepeatAll
        case .one: return enumRepeatOne
        }
    }

    nonisolated private static func repeatMode(for enumCode: DescType) -> RepeatMode {
        switch enumCode {
        case enumRepeatAll: return .all
        case enumRepeatOne: return .one
        default: return .off
        }
    }

    nonisolated fileprivate static func parsePlayerInfo(_ userInfo: [AnyHashable: Any]?) -> ParsedNotification {
        guard let userInfo else {
            return ParsedNotification(state: .stopped, title: "", artist: "", album: "", isStream: false, favoritedHint: nil)
        }

        let rawState = (userInfo["Player State"] as? String) ?? ""
        let state: PlaybackState
        switch rawState {
        case "Playing":
            state = .playing
        case "Paused":
            state = .paused
        default:
            state = .stopped
        }

        let streamTitle = (userInfo["Stream Title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trackName = (userInfo["Name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = (userInfo["Artist"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let album = (userInfo["Album"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let title: String
        let isStream: Bool
        if let streamTitle, !streamTitle.isEmpty {
            title = streamTitle
            isStream = true
        } else if let trackName, !trackName.isEmpty {
            title = trackName
            isStream = false
        } else {
            title = ""
            isStream = false
        }

        let favHint = (userInfo["Favorited"] as? Bool) ?? (userInfo["Loved"] as? Bool)
        return ParsedNotification(
            state: state,
            title: title,
            artist: artist,
            album: album,
            isStream: isStream,
            favoritedHint: favHint
        )
    }

    nonisolated fileprivate static func ensureAutomationPermission(promptIfNeeded: Bool) -> Bool {
        let target = NSAppleEventDescriptor(bundleIdentifier: musicBundleID)
        guard let aeDesc = target.aeDesc else { return false }
        let status = AEDeterminePermissionToAutomateTarget(
            aeDesc,
            AEEventClass(typeWildCard),
            AEEventID(typeWildCard),
            promptIfNeeded
        )
        return status == noErr
    }

    nonisolated fileprivate static func dispatchHookCommand(_ commandID: AEEventID) {
        let target = NSAppleEventDescriptor(bundleIdentifier: musicBundleID)
        let event = NSAppleEventDescriptor(
            eventClass: suiteHook,
            eventID: commandID,
            targetDescriptor: target,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        _ = try? event.sendEvent(options: [.noReply], timeout: 2.0)
    }

    nonisolated fileprivate static func fetchFullSnapshot() -> NowPlayingSnapshot {
        guard let stateDesc = getProperty(propPlayerState) else {
            return .idle
        }
        let state: PlaybackState
        switch stateDesc.enumCodeValue {
        case enumPlaying, enumFastForward, enumRewind:
            state = .playing
        case enumPaused:
            state = .paused
        default:
            return .idle
        }

        guard let title = readCurrentTitle(), !title.isEmpty else {
            return .idle
        }
        let meta = readCurrentArtistAndAlbum()
        let fav = readTrackFavorited()
        return NowPlayingSnapshot(
            state: state,
            title: title,
            artist: meta.0,
            album: meta.1,
            isFavorited: fav?.0 ?? false,
            canFavorite: fav?.1 ?? false
        )
    }

    nonisolated fileprivate static func readCurrentTitle() -> String? {
        if let stream = getProperty(propStreamTitle)?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
           !stream.isEmpty {
            return stream
        }
        let trackSpec = propertySpecifier(propCurrentTrack)
        if let name = getProperty(propName, of: trackSpec)?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty {
            return name
        }
        return nil
    }

    nonisolated fileprivate static func readCurrentArtistAndAlbum() -> (String, String) {
        let trackSpec = propertySpecifier(propCurrentTrack)
        let artist = getProperty(propArtist, of: trackSpec)?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let album = getProperty(propAlbum, of: trackSpec)?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (artist, album)
    }

    nonisolated fileprivate static func readMenuPlaybackState() -> MenuPlaybackState? {
        guard let shuffleDesc = getProperty(propShuffleEnabled),
              let repeatDesc = getProperty(propSongRepeat),
              let volumeDesc = getProperty(propSoundVolume) else {
            return nil
        }
        return MenuPlaybackState(
            shuffleEnabled: shuffleDesc.booleanValue,
            repeatMode: repeatMode(for: repeatDesc.enumCodeValue),
            soundVolume: max(0, min(100, Int(volumeDesc.int32Value)))
        )
    }

    /// Returns `(isFavorited, canFavorite)` or `nil` if current track does not support favoriting.
    nonisolated fileprivate static func readTrackFavorited() -> (Bool, Bool)? {
        let trackSpec = propertySpecifier(propCurrentTrack)
        guard let desc = getProperty(propFavorited, of: trackSpec) else {
            return nil
        }
        return (desc.booleanValue, true)
    }

    nonisolated fileprivate static func setTrackFavorited(_ value: Bool) -> Bool {
        let trackSpec = propertySpecifier(propCurrentTrack)
        return setProperty(propFavorited, of: trackSpec, value: NSAppleEventDescriptor(boolean: value))
    }

    nonisolated fileprivate static func setTrackDisliked(_ value: Bool) -> Bool {
        let trackSpec = propertySpecifier(propCurrentTrack)
        return setProperty(propDisliked, of: trackSpec, value: NSAppleEventDescriptor(boolean: value))
    }

    nonisolated fileprivate static func setProperty(
        _ property: DescType,
        of container: NSAppleEventDescriptor = .null(),
        value: NSAppleEventDescriptor
    ) -> Bool {
        let target = NSAppleEventDescriptor(bundleIdentifier: musicBundleID)
        let spec = propertySpecifier(property, of: container)

        let event = NSAppleEventDescriptor(
            eventClass: suiteCore,
            eventID: eventSetData,
            targetDescriptor: target,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(spec, forKeyword: AEKeyword(keyDirectObject))
        event.setParam(value, forKeyword: AEKeyword(keyAEData))

        guard let reply = try? event.sendEvent(options: [.waitForReply], timeout: 2.0) else {
            return false
        }
        if let errDesc = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber)),
           errDesc.int32Value != 0 {
            return false
        }
        return true
    }

    nonisolated private static func getProperty(
        _ property: DescType,
        of container: NSAppleEventDescriptor = .null()
    ) -> NSAppleEventDescriptor? {
        let target = NSAppleEventDescriptor(bundleIdentifier: musicBundleID)
        let spec = propertySpecifier(property, of: container)

        let event = NSAppleEventDescriptor(
            eventClass: suiteCore,
            eventID: eventGetData,
            targetDescriptor: target,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(spec, forKeyword: AEKeyword(keyDirectObject))

        guard let reply = try? event.sendEvent(options: [.waitForReply], timeout: 2.0) else {
            return nil
        }
        if let errDesc = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber)),
           errDesc.int32Value != 0 {
            return nil
        }
        return reply.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))
    }

    nonisolated private static func propertySpecifier(
        _ property: DescType,
        of container: NSAppleEventDescriptor = .null()
    ) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: typeProp), forKeyword: kwDesiredClass)
        record.setDescriptor(container, forKeyword: kwContainer)
        record.setDescriptor(NSAppleEventDescriptor(enumCode: typeProp), forKeyword: kwKeyForm)
        record.setDescriptor(NSAppleEventDescriptor(typeCode: property), forKeyword: kwKeyData)
        return record.coerce(toDescriptorType: typeObjSpec) ?? record
    }
}
