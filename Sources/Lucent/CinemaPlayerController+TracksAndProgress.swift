import AVFoundation
import CoreMedia
import Foundation
import LucentCore
import SwiftUI

struct CinemaMediaTrackOption: Identifiable, Hashable {
    let id: Int
    let title: String
}

@MainActor
extension CinemaPlayerController {
    func applyAudioPreferences(to avPlayer: AVPlayer) {
        let prefs = PlaybackProgressStore.shared.audioPreferences()
        avPlayer.volume = prefs.volume
        avPlayer.isMuted = prefs.isMuted
    }

    func installPeriodicProgressObserver(on avPlayer: AVPlayer) {
        removePeriodicProgressObserver()
        let interval = CMTime(seconds: 4.0, preferredTimescale: 600)
        observedPlayer = avPlayer
        timeObserverToken = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.checkpointProgress(flushImmediately: false)
            }
        }
    }

    func removePeriodicProgressObserver() {
        if let token = timeObserverToken, let owner = observedPlayer {
            owner.removeTimeObserver(token)
        }
        timeObserverToken = nil
        observedPlayer = nil
    }

    func absoluteCurrentSeconds() -> Double {
        guard let player else { return streamBaseOffset }
        let raw = player.currentTime().seconds
        let local = raw.isFinite ? max(0, raw) : 0
        return streamBaseOffset + local
    }

    func resolvedDurationSeconds() -> Double {
        if knownMediaDuration > 0 { return knownMediaDuration }
        if let dur = player?.currentItem?.duration, dur.isNumeric, dur.seconds.isFinite, dur.seconds > 0 {
            return streamBaseOffset > 0 ? (streamBaseOffset + dur.seconds) : dur.seconds
        }
        return 0
    }

    func checkpointProgress(flushImmediately: Bool) {
        guard let url = currentURL, let player else { return }
        let totalDur = resolvedDurationSeconds()
        guard totalDur >= PlaybackProgressStore.minimumDurationSeconds else { return }
        let pos = absoluteCurrentSeconds()
        PlaybackProgressStore.shared.recordProgress(
            url: url,
            seconds: pos,
            durationSeconds: totalDur,
            flushImmediately: flushImmediately
        )
        if flushImmediately {
            PlaybackProgressStore.shared.saveAudioPreferences(volume: player.volume, isMuted: player.isMuted, flushImmediately: true)
        }
    }

    func handleItemReadyToPlay(item: AVPlayerItem, player: AVPlayer) {
        if let pending = pendingNativeResumeSeconds, pending >= PlaybackProgressStore.minimumResumeSeconds {
            pendingNativeResumeSeconds = nil
            PlayerRateHelper.seekPreservingState(player: player, targetSeconds: pending, preferredRate: preferredRate)
            showResumeBanner(seconds: pending)
        }
        Task { [weak self, weak item] in
            guard let self, let item else { return }
            await self.refreshMediaTracks(for: item)
        }
    }

    func showResumeBanner(seconds: Double) {
        resumeBannerTask?.cancel()
        resumeBannerSeconds = seconds
        resumeBannerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5.5))
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeOut(duration: 0.25)) { self.resumeBannerSeconds = nil }
        }
    }

    func dismissResumeBanner() {
        resumeBannerTask?.cancel()
        resumeBannerSeconds = nil
    }

    func restartFromBeginning() {
        guard let url = currentURL else { return }
        dismissResumeBanner()
        PlaybackProgressStore.shared.clearProgress(for: url)
        load(url: url, requestedOffset: 0, ignoreSavedProgress: true)
        presentOSD(L10n.pick("已从头播放", "Restarted from 00:00"))
    }

    func canSeekWithinCurrentBuffer(_ desiredAbsolute: Double) -> Bool {
        guard let meta = metadata, meta.isLiveHLS else { return true }
        if desiredAbsolute < streamBaseOffset - 0.5 { return false }
        guard let ranges = player?.currentItem?.loadedTimeRanges, !ranges.isEmpty else { return true }
        let maxLocal = ranges.map { $0.timeRangeValue.start.seconds + $0.timeRangeValue.duration.seconds }
            .filter(\.isFinite)
            .max() ?? 0
        return desiredAbsolute <= (streamBaseOffset + maxLocal + 22.0)
    }

    func reloadLiveStream(atOffset seconds: Double) {
        guard let url = currentURL else { return }
        let clamped = max(0, seconds)
        dismissResumeBanner()
        presentOSD("\(formatClock(clamped)) 流式定位…")
        load(url: url, requestedOffset: clamped, ignoreSavedProgress: true)
    }

    func refreshMediaTracks(for item: AVPlayerItem) async {
        let asset = item.asset
        let aGroup = try? await asset.loadMediaSelectionGroup(for: .audible)
        let lGroup = try? await asset.loadMediaSelectionGroup(for: .legible)
        let selection = item.currentMediaSelection
        guard !Task.isCancelled, player?.currentItem === item else { return }

        audibleGroup = aGroup
        legibleGroup = lGroup

        if let aGroup {
            audioTracks = aGroup.options.enumerated().map { idx, opt in
                CinemaMediaTrackOption(id: idx, title: opt.displayName.isEmpty ? "音轨 \(idx + 1)" : opt.displayName)
            }
            let selected = selection.selectedMediaOption(in: aGroup)
            selectedAudioOptionIndex = selected.flatMap { aGroup.options.firstIndex(of: $0) }
        } else {
            audioTracks = []
            selectedAudioOptionIndex = nil
        }

        if let lGroup {
            subtitleTracks = lGroup.options.enumerated().map { idx, opt in
                CinemaMediaTrackOption(id: idx, title: opt.displayName.isEmpty ? "字幕 \(idx + 1)" : opt.displayName)
            }
            let selected = selection.selectedMediaOption(in: lGroup)
            selectedSubtitleOptionIndex = selected.flatMap { lGroup.options.firstIndex(of: $0) } ?? -1
        } else {
            subtitleTracks = []
            selectedSubtitleOptionIndex = -1
        }
    }

    func selectAudioTrack(index: Int) {
        guard let group = audibleGroup, index >= 0, index < group.options.count,
              let item = player?.currentItem else { return }
        item.select(group.options[index], in: group)
        selectedAudioOptionIndex = index
        presentOSD(L10n.pick("音轨：\(audioTracks[index].title)", "Audio: \(audioTracks[index].title)"))
    }

    func selectSubtitleTrack(index: Int?) {
        guard let group = legibleGroup, let item = player?.currentItem else { return }
        if let index, index >= 0, index < group.options.count {
            item.select(group.options[index], in: group)
            selectedSubtitleOptionIndex = index
            presentOSD(L10n.pick("字幕：\(subtitleTracks[index].title)", "Subtitles: \(subtitleTracks[index].title)"))
        } else {
            item.select(nil, in: group)
            selectedSubtitleOptionIndex = -1
            presentOSD(L10n.pick("已关闭字幕", "Subtitles Off"))
        }
    }

    func formatClock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    func stopPlayerOnly() {
        removePeriodicProgressObserver()
        playerCancellables.removeAll()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver); self.endObserver = nil }
        player?.pause(); player?.replaceCurrentItem(with: nil); player = nil
    }

    func cleanupSession() {
        playbackSession?.invalidate()
        playbackSession = nil
    }

    func presentOSD(_ text: String) {
        osdMessage = text; osdHideTask?.cancel()
        osdHideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1150))
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeOut(duration: 0.2)) { self.osdMessage = nil }
        }
    }

    func installObservers(for avPlayer: AVPlayer, item: AVPlayerItem) {
        playerCancellables.removeAll()
        item.publisher(for: \.status, options: [.new]).receive(on: RunLoop.main).sink { [weak self, weak item, weak avPlayer] status in
            guard let self else { return }
            if status == .readyToPlay, let item, let avPlayer {
                self.handleItemReadyToPlay(item: item, player: avPlayer)
            } else if status == .failed {
                self.errorReason = item?.error?.localizedDescription ?? "当前媒体无法由系统播放器解码。"
            }
        }.store(in: &playerCancellables)

        avPlayer.publisher(for: \.rate, options: [.new]).receive(on: RunLoop.main).sink { [weak self] newRate in
            guard let self else { return }
            if newRate != 0 {
                if abs(self.activeRate - newRate) > 0.005 { self.activeRate = newRate }
                if newRate > 0 && newRate <= 3.0 && PlayerRateHelper.presets.contains(where: { abs($0 - newRate) < 0.02 }) {
                    self.preferredRate = newRate
                }
            } else if self.activeRate < 0 || self.activeRate > 3.0 {
                self.activeRate = self.preferredRate
            }
        }.store(in: &playerCancellables)

        avPlayer.publisher(for: \.timeControlStatus, options: [.new]).receive(on: RunLoop.main).sink { [weak self] status in
            guard let self else { return }
            switch status {
            case .playing:
                self.scheduleHUDHide(after: 2.2)
            case .paused:
                self.hudHideTask?.cancel()
                if !self.showHUD {
                    withAnimation(.easeOut(duration: 0.16)) { self.showHUD = true }
                }
            default:
                break
            }
        }.store(in: &playerCancellables)

        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let finishedURL = self.currentURL {
                    PlaybackProgressStore.shared.clearProgress(for: finishedURL)
                }
                guard self.autoPlayNext, self.playlistURLs.count > 1 else { return }
                self.stepEpisode(by: 1)
            }
        }
    }

    func scheduleHUDHide(after delaySeconds: Double = 2.2) {
        hudHideTask?.cancel()
        hudHideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard !Task.isCancelled, let self else { return }
            if self.player?.timeControlStatus == .playing && !self.isHoveringTopHUD && !self.showShortcutPopover {
                withAnimation(.easeOut(duration: 0.28)) { self.showHUD = false }
            }
        }
    }
}
