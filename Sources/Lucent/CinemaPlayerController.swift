import AppKit
import AVFoundation
import Combine
import CoreMedia
import Foundation
import LucentCore
import SwiftUI

@MainActor
final class CinemaPlayerController: ObservableObject {
    @Published var player: AVPlayer?
    @Published var preferredRate: Float = 1.0
    @Published var activeRate: Float = 1.0
    @Published var currentURL: URL?
    @Published var playlistURLs: [URL] = []
    @Published var episodeFilter: String = ""
    @Published var autoPlayNext: Bool = true
    @Published var isLoading: Bool = false
    @Published var errorReason: String?
    @Published var metadata: VideoStreamMetadata?
    @Published var showHUD: Bool = true
    @Published var showEpisodeDrawer: Bool = false
    @Published var showShortcutPopover: Bool = false
    @Published var osdMessage: String?
    @Published var resumeBannerSeconds: Double?
    @Published var audioTracks: [CinemaMediaTrackOption] = []
    @Published var selectedAudioOptionIndex: Int?
    @Published var subtitleTracks: [CinemaMediaTrackOption] = []
    @Published var selectedSubtitleOptionIndex: Int? = -1

    @Published var isHoveringTopHUD: Bool = false
    var playbackSession: VideoPlaybackSessionHandle?
    var loadTask: Task<Void, Never>?
    var siblingScanTask: Task<Void, Never>?
    var loadingDelayTask: Task<Void, Never>?
    var hudHideTask: Task<Void, Never>?
    var osdHideTask: Task<Void, Never>?
    var resumeBannerTask: Task<Void, Never>?
    var endObserver: NSObjectProtocol?
    var playerCancellables = Set<AnyCancellable>()
    var timeObserverToken: Any?
    weak var observedPlayer: AVPlayer?
    var audibleGroup: AVMediaSelectionGroup?
    var legibleGroup: AVMediaSelectionGroup?
    var streamBaseOffset: Double = 0
    var knownMediaDuration: Double = 0
    var pendingNativeResumeSeconds: Double?
    private var targetSeekBaseTime: Double?
    private var lastSeekTimestamp: TimeInterval = 0
    var onTitleChange: ((String) -> Void)?

    var isNonUnitSpeed: Bool {
        PlayerRateHelper.isNonUnit(activeRate) || PlayerRateHelper.isNonUnit(preferredRate)
    }

    var effectiveDisplayRate: Float {
        PlayerRateHelper.isNonUnit(activeRate) ? activeRate : preferredRate
    }

    func configureAndLoad(initialURL: URL, providedSiblings: [URL], startCompact: Bool = false) {
        let canonical = initialURL.standardizedFileURL
        let targetKind: PreviewMediaKind = MediaClassifier.classify(url: canonical, isDirectory: false) == .audio ? .audio : .video
        let cleanSiblings = providedSiblings.map(\.standardizedFileURL)
        if cleanSiblings.count > 1 {
            playlistURLs = cleanSiblings.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            showEpisodeDrawer = !startCompact && playlistURLs.count > 1
        } else {
            playlistURLs = [canonical]
            showEpisodeDrawer = false
            siblingScanTask?.cancel()
            siblingScanTask = Task { [weak self] in
                let scanned = await Task.detached(priority: .utility) {
                    MediaClassifier.siblingMediaURLs(around: canonical, matching: [targetKind])
                }.value
                guard !Task.isCancelled, let self, scanned.count > 1 else { return }
                self.playlistURLs = scanned.map(\.standardizedFileURL)
            }
        }
        load(url: canonical)
    }

    var filteredPlaylist: [(index: Int, url: URL)] {
        let needle = episodeFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        return playlistURLs.enumerated().compactMap { idx, url in
            (!needle.isEmpty && !url.lastPathComponent.localizedStandardContains(needle)) ? nil : (idx, url)
        }
    }

    func load(url: URL, requestedOffset: Double? = nil, ignoreSavedProgress: Bool = false) {
        PreviewPlaybackRegistry.shared.pauseAll()
        if currentURL != nil, currentURL?.standardizedFileURL != url.standardizedFileURL {
            checkpointProgress(flushImmediately: true)
        }
        loadTask?.cancel(); loadingDelayTask?.cancel()
        dismissResumeBanner()
        stopPlayerOnly(); cleanupSession()
        let canonicalURL = url.standardizedFileURL
        currentURL = canonicalURL; isLoading = false; errorReason = nil; metadata = nil
        audioTracks = []; subtitleTracks = []; selectedAudioOptionIndex = nil; selectedSubtitleOptionIndex = -1
        audibleGroup = nil; legibleGroup = nil
        targetSeekBaseTime = nil; activeRate = preferredRate; showHUD = true
        onTitleChange?(canonicalURL.lastPathComponent)

        let savedResume = ignoreSavedProgress ? nil : PlaybackProgressStore.shared.resumableSeconds(for: canonicalURL)
        let explicitOffset = max(0, requestedOffset ?? 0)
        let isNative = VideoPlaybackCompat.isNativeAVFoundationContainer(canonicalURL)
        let streamStartOffset = isNative ? 0 : (requestedOffset != nil ? explicitOffset : (savedResume ?? 0))
        pendingNativeResumeSeconds = isNative ? (requestedOffset != nil ? explicitOffset : savedResume) : nil
        streamBaseOffset = streamStartOffset
        knownMediaDuration = 0

        loadingDelayTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, let self, self.player == nil, self.errorReason == nil else { return }
            self.isLoading = true
        }

        loadTask = Task { [weak self] in
            let resolved = await VideoPlaybackCompat.preparePlayback(
                for: canonicalURL, allowFFmpegRemux: true, startOffsetSeconds: streamStartOffset
            )
            guard !Task.isCancelled, let self else {
                if case .ready(_, _, let session) = resolved { session?.invalidate() }
                return
            }
            self.loadingDelayTask?.cancel(); self.isLoading = false
            switch resolved {
            case .ready(let item, let meta, let session):
                self.playbackSession = session; self.metadata = meta
                self.streamBaseOffset = meta.streamOffsetSeconds
                self.knownMediaDuration = meta.durationSeconds
                let avPlayer = AVPlayer(playerItem: item)
                avPlayer.automaticallyWaitsToMinimizeStalling = false
                self.applyAudioPreferences(to: avPlayer)
                let launchRate = self.preferredRate > 0 ? self.preferredRate : 1.0
                avPlayer.defaultRate = launchRate
                self.installObservers(for: avPlayer, item: item)
                self.installPeriodicProgressObserver(on: avPlayer)
                self.player = avPlayer
                avPlayer.playImmediately(atRate: launchRate)
                self.activeRate = launchRate
                if !isNative, let resumed = savedResume, requestedOffset == nil, resumed >= PlaybackProgressStore.minimumResumeSeconds {
                    self.showResumeBanner(seconds: resumed)
                }
                self.scheduleHUDHide()
            case .unsupported(let reason):
                self.errorReason = reason
            }
        }
    }

    func handleKeyboardCommand(_ cmd: PlayerKeyboardCommand, window: NSWindow?, onClose: () -> Void) -> Bool {
        switch cmd {
        case .togglePlayPause: togglePlayPause(); return true
        case .seekRelative(let d): seek(by: d); return true
        case .adjustVolume(let d): adjustVolume(by: d); return true
        case .toggleMute: toggleMute(); return true
        case .stepSpeed(let dir): setRate(PlayerRateHelper.steppedRate(from: effectiveDisplayRate, delta: dir)); return true
        case .resetSpeed: resetRate(); return true
        case .frameStep(let f): stepFrame(by: f); return true
        case .toggleFullScreen: window?.toggleFullScreen(nil); return true
        case .stepEpisode(let d):
            guard playlistURLs.count > 1 else { return false }
            stepEpisode(by: d); return true
        case .togglePlaylist:
            guard playlistURLs.count > 1 else { return false }
            toggleEpisodeDrawer(); return true
        case .escape:
            if showShortcutPopover { showShortcutPopover = false; return true }
            if showEpisodeDrawer { toggleEpisodeDrawer(); return true }
            if let window, window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil); return true }
            onClose(); return true
        }
    }

    func togglePlayPause() {
        pokeHUD()
        guard let player else { return }
        if player.timeControlStatus == .playing || player.rate != 0 {
            player.pause()
            checkpointProgress(flushImmediately: true)
            presentOSD(L10n.pick("已暂停", "Paused"))
        } else {
            if let item = player.currentItem, item.duration.isNumeric,
               item.currentTime().seconds >= item.duration.seconds - 0.15 {
                player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            }
            let resume = preferredRate > 0 ? preferredRate : 1.0
            player.defaultRate = resume; activeRate = resume
            player.playImmediately(atRate: resume)
            let suffix = PlayerRateHelper.isNonUnit(resume) ? " · \(PlayerRateHelper.format(resume))" : ""
            presentOSD(L10n.pick("播放\(suffix)", "Play\(suffix)"))
        }
    }

    func seek(by seconds: Double) {
        pokeHUD()
        guard let player else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let base = (now - lastSeekTimestamp < 0.42 ? targetSeekBaseTime : nil) ?? absoluteCurrentSeconds()
        let nextAbsolute = max(0, base + seconds)
        targetSeekBaseTime = nextAbsolute; lastSeekTimestamp = now
        if !canSeekWithinCurrentBuffer(nextAbsolute) {
            reloadLiveStream(atOffset: nextAbsolute)
            return
        }
        let localTarget = max(0, nextAbsolute - streamBaseOffset)
        PlayerRateHelper.seekPreservingState(player: player, targetSeconds: localTarget, preferredRate: preferredRate)
        presentOSD("\(seconds >= 0 ? "+" : "")\(Int(seconds))s")
    }

    func stepFrame(by count: Int) {
        pokeHUD()
        guard let player, let item = player.currentItem else { return }
        if player.rate != 0 { player.pause() }
        if count > 0, item.canStepForward { item.step(byCount: count); presentOSD(L10n.pick("下一帧", "Next Frame")) }
        if count < 0, item.canStepBackward { item.step(byCount: count); presentOSD(L10n.pick("上一帧", "Prev Frame")) }
    }

    func adjustVolume(by delta: Float) {
        pokeHUD()
        guard let player else { return }
        if player.isMuted && delta > 0 { player.isMuted = false }
        let next = min(1.0, max(0.0, player.volume + delta))
        player.volume = next
        PlaybackProgressStore.shared.saveAudioPreferences(volume: next, isMuted: player.isMuted, flushImmediately: false)
        presentOSD(L10n.pick("音量 \(Int((next * 100).rounded()))%", "Volume \(Int((next * 100).rounded()))%"))
    }

    func toggleMute() {
        pokeHUD()
        guard let player else { return }
        player.isMuted.toggle()
        PlaybackProgressStore.shared.saveAudioPreferences(volume: player.volume, isMuted: player.isMuted, flushImmediately: false)
        presentOSD(player.isMuted ? L10n.pick("已静音", "Muted") : L10n.pick("取消静音", "Unmuted"))
    }

    func setRate(_ newValue: Float) {
        preferredRate = newValue; activeRate = newValue; pokeHUD()
        if let player {
            player.defaultRate = newValue
            if player.timeControlStatus == .playing || player.rate != 0 { player.rate = newValue }
        }
        presentOSD(L10n.pick("倍速 \(PlayerRateHelper.format(newValue))", "Speed \(PlayerRateHelper.format(newValue))"))
    }

    func resetRate() {
        preferredRate = 1.0; activeRate = 1.0; pokeHUD()
        if let player {
            player.defaultRate = 1.0
            if player.timeControlStatus == .playing || player.rate != 0 { player.rate = 1.0 }
        }
        presentOSD(L10n.pick("已还原 1.0× 原速", "Restored 1.0× Speed"))
    }

    func stepEpisode(by delta: Int) {
        guard playlistURLs.count > 1, let active = currentURL else { return }
        let idx = playlistURLs.firstIndex(of: active) ?? 0
        load(url: playlistURLs[(idx + delta + playlistURLs.count) % playlistURLs.count])
    }

    func pokeHUD() {
        if !showHUD { withAnimation(.easeOut(duration: 0.16)) { showHUD = true } }
        scheduleHUDHide()
    }

    func handleMouseExitedWindow() {
        guard player?.timeControlStatus == .playing, !isHoveringTopHUD, !showShortcutPopover else { return }
        scheduleHUDHide(after: 0.65)
    }

    func setTopHUDHovered(_ hovered: Bool) {
        isHoveringTopHUD = hovered
        if hovered {
            pokeHUD()
        } else {
            scheduleHUDHide(after: 2.2)
        }
    }

    func toggleEpisodeDrawer() {
        withAnimation(.easeInOut(duration: 0.2)) { showEpisodeDrawer.toggle() }
        pokeHUD()
    }

    func openInExternalPlayer(fallback: URL) {
        checkpointProgress(flushImmediately: true)
        player?.pause()
        AppViewModel.openExternalMedia(currentURL ?? fallback)
    }

    func stop() {
        checkpointProgress(flushImmediately: true)
        siblingScanTask?.cancel(); siblingScanTask = nil
        loadTask?.cancel(); loadTask = nil; loadingDelayTask?.cancel(); loadingDelayTask = nil
        hudHideTask?.cancel(); hudHideTask = nil; osdHideTask?.cancel(); osdHideTask = nil
        resumeBannerTask?.cancel(); resumeBannerTask = nil
        stopPlayerOnly(); cleanupSession()
    }
}
