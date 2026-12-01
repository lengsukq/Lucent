import Foundation
import LucentFoundation

public struct PlaybackProgressEntry: Codable, Sendable, Equatable {
    public let fileKey: String
    public let seconds: Double
    public let durationSeconds: Double
    public let updatedAtEpoch: Double

    public init(fileKey: String, seconds: Double, durationSeconds: Double, updatedAtEpoch: Double = Date().timeIntervalSince1970) {
        self.fileKey = fileKey
        self.seconds = seconds
        self.durationSeconds = durationSeconds
        self.updatedAtEpoch = updatedAtEpoch
    }
}

public struct PlaybackProgressSnapshot: Codable, Sendable, Equatable {
    public var preferredVolume: Float?
    public var isMuted: Bool?
    public var entries: [String: PlaybackProgressEntry]

    public init(preferredVolume: Float? = nil, isMuted: Bool? = nil, entries: [String: PlaybackProgressEntry] = [:]) {
        self.preferredVolume = preferredVolume
        self.isMuted = isMuted
        self.entries = entries
    }
}

public final class PlaybackProgressStore: @unchecked Sendable {
    public static let shared = PlaybackProgressStore()
    public static let minimumDurationSeconds: Double = 90.0
    public static let minimumResumeSeconds: Double = 10.0
    public static let completionFraction: Double = 0.92
    public static let maxEntries: Int = 200

    private let lock = NSLock()
    private let fileURL: URL
    private var snapshot: PlaybackProgressSnapshot
    private var lastPersistEpoch: Double = 0

    public init(fileURL: URL = LucentAppPaths.configFileURL("watch-progress.json")) {
        self.fileURL = fileURL
        self.snapshot = AtomicJSONStore.load(PlaybackProgressSnapshot.self, from: fileURL, fallback: PlaybackProgressSnapshot())
    }

    public static func fileKey(for url: URL, fileSize: Int64? = nil) -> String {
        let std = url.standardizedFileURL
        let resolvedSize = fileSize ?? Int64((try? std.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        return "\(std.path)#\(max(0, resolvedSize))"
    }

    public func resumableSeconds(for url: URL, fileSize: Int64? = nil) -> Double? {
        let key = Self.fileKey(for: url, fileSize: fileSize)
        return lock.withLock {
            guard let entry = snapshot.entries[key], Self.shouldKeepResume(seconds: entry.seconds, durationSeconds: entry.durationSeconds) else {
                return nil
            }
            return entry.seconds
        }
    }

    public func recordProgress(
        url: URL,
        seconds: Double,
        durationSeconds: Double,
        fileSize: Int64? = nil,
        flushImmediately: Bool = false
    ) {
        guard seconds.isFinite else { return }
        let key = Self.fileKey(for: url, fileSize: fileSize)
        let now = Date().timeIntervalSince1970
        let shouldWrite: Bool = lock.withLock {
            if Self.shouldKeepResume(seconds: seconds, durationSeconds: durationSeconds) {
                snapshot.entries[key] = PlaybackProgressEntry(
                    fileKey: key,
                    seconds: seconds,
                    durationSeconds: durationSeconds,
                    updatedAtEpoch: now
                )
                pruneIfNeededLocked()
            } else {
                snapshot.entries.removeValue(forKey: key)
            }
            if flushImmediately || now - lastPersistEpoch >= 4.0 {
                lastPersistEpoch = now
                return true
            }
            return false
        }
        if shouldWrite {
            persist()
        }
    }

    public func clearProgress(for url: URL, fileSize: Int64? = nil) {
        let key = Self.fileKey(for: url, fileSize: fileSize)
        let changed = lock.withLock {
            snapshot.entries.removeValue(forKey: key) != nil
        }
        if changed {
            persist()
        }
    }

    public func audioPreferences() -> (volume: Float, isMuted: Bool) {
        lock.withLock {
            let vol = min(1.0, max(0.0, snapshot.preferredVolume ?? 1.0))
            return (vol, snapshot.isMuted ?? false)
        }
    }

    public func saveAudioPreferences(volume: Float, isMuted: Bool, flushImmediately: Bool = true) {
        let clamped = min(1.0, max(0.0, volume))
        let now = Date().timeIntervalSince1970
        let shouldWrite = lock.withLock { () -> Bool in
            snapshot.preferredVolume = clamped
            snapshot.isMuted = isMuted
            if flushImmediately || now - lastPersistEpoch >= 3.0 {
                lastPersistEpoch = now
                return true
            }
            return false
        }
        if shouldWrite {
            persist()
        }
    }

    public static func shouldKeepResume(seconds: Double, durationSeconds: Double) -> Bool {
        guard seconds.isFinite, durationSeconds.isFinite, durationSeconds >= minimumDurationSeconds else {
            return false
        }
        if seconds < minimumResumeSeconds {
            return false
        }
        if seconds / durationSeconds >= completionFraction || (durationSeconds - seconds) < 20.0 {
            return false
        }
        return true
    }

    private func pruneIfNeededLocked() {
        guard snapshot.entries.count > Self.maxEntries else { return }
        let sorted = snapshot.entries.values.sorted { $0.updatedAtEpoch > $1.updatedAtEpoch }
        var kept: [String: PlaybackProgressEntry] = [:]
        kept.reserveCapacity(Self.maxEntries)
        for item in sorted.prefix(Self.maxEntries) {
            kept[item.fileKey] = item
        }
        snapshot.entries = kept
    }

    private func persist() {
        let copy = lock.withLock { snapshot }
        _ = AtomicJSONStore.save(copy, to: fileURL)
    }
}
