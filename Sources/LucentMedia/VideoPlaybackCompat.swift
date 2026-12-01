import AVFoundation
import CoreMedia
import Foundation
import LucentFoundation
import LucentSearch
import VideoToolbox

public struct VideoStreamMetadata: Sendable, Hashable {
    public let width: Int
    public let height: Int
    public let fps: Double
    public let codecBadge: String
    public let isAudioOnly: Bool
    public let durationSeconds: Double
    public let streamOffsetSeconds: Double
    public let isLiveHLS: Bool

    public init(
        width: Int, height: Int, fps: Double, codecBadge: String,
        isAudioOnly: Bool = false, durationSeconds: Double = 0,
        streamOffsetSeconds: Double = 0, isLiveHLS: Bool = false
    ) {
        self.width = width; self.height = height; self.fps = fps; self.codecBadge = codecBadge
        self.isAudioOnly = isAudioOnly; self.durationSeconds = durationSeconds
        self.streamOffsetSeconds = streamOffsetSeconds; self.isLiveHLS = isLiveHLS
    }

    public var resolutionLabel: String {
        if isAudioOnly { return "AUDIO" }
        if width >= 3800 || height >= 2100 { return "4K" }
        if width >= 1900 || height >= 1070 { return "1080P" }
        if width > 0 && height > 0 { return "\(width)×\(height)" }
        return "HD"
    }
}

public enum ResolvedVideoPlayback: @unchecked Sendable {
    case ready(item: AVPlayerItem, metadata: VideoStreamMetadata, session: VideoPlaybackSessionHandle?)
    case unsupported(reason: String)
}

private struct ProbedStreamSummary: Sendable {
    var videoCodec: String = ""
    var pixelFormat: String = ""
    var width: Int = 0
    var height: Int = 0
    var fps: Double = 0
    var durationSeconds: Double = 0
    var audioCodec: String = ""
}

public enum VideoPlaybackCompat {
    private static let registerDecodersOnce: Void = {
        VTRegisterProfessionalVideoWorkflowVideoDecoders()
        VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9)
    }()

    private static let nativeAudioExtensions: Set<String> = [
        "m4a", "mp3", "aac", "wav", "aiff", "aif", "caf", "alac", "flac"
    ]
    private static let nativeCopyableVideoCodecs: Set<String> = [
        "h264", "avc1", "hevc", "h265", "av1", "vp9", "mpeg4", "prores", "mjpeg"
    ]
    private static let nativeCopyableAudioCodecs: Set<String> = [
        "aac", "ac3", "eac3", "alac", "mp3"
    ]
    private static let liveHLSThresholdBytes: Int64 = 15 * 1024 * 1024

    public static func ensureSystemDecodersRegistered() { _ = registerDecodersOnce }

    public static var tempDirectoryURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("lucent-cinema", isDirectory: true)
    }

    public static func isNativeAVFoundationContainer(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return Hev1ResourceLoader.isISOBMFFURL(url) || nativeAudioExtensions.contains(ext)
    }

    public static func preparePlayback(for url: URL, allowFFmpegRemux: Bool = true, startOffsetSeconds: Double = 0) async -> ResolvedVideoPlayback {
        ensureSystemDecodersRegistered()
        if Hev1ResourceLoader.isISOBMFFURL(url) {
            let scan = await Task.detached(priority: .userInitiated) { Hev1ResourceLoader.findHev1SampleEntryOffsets(in: url) }.value
            if !scan.offsets.isEmpty,
               let patchedAsset = Hev1ResourceLoader.makePatchedAsset(fileURL: url, fileSize: scan.fileSize, patchOffsets: scan.offsets),
               let meta = await inspectDecodableMedia(in: patchedAsset, badgeSuffix: "HEVC · 硬解直开") {
                return .ready(item: makePlayerItem(asset: patchedAsset, bufferDuration: 3.0), metadata: meta, session: nil)
            }
            let nativeAsset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
            if let meta = await inspectDecodableMedia(in: nativeAsset, badgeSuffix: "原生直开") {
                return .ready(item: makePlayerItem(asset: nativeAsset, bufferDuration: 3.0), metadata: meta, session: nil)
            }
        } else if nativeAudioExtensions.contains(url.pathExtension.lowercased()) {
            let nativeAsset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
            if let meta = await inspectDecodableMedia(in: nativeAsset, badgeSuffix: "原生直开") {
                return .ready(item: AVPlayerItem(asset: nativeAsset), metadata: meta, session: nil)
            }
        }
        if allowFFmpegRemux, let ffmpegPath = HostToolingStatus.detect().ffmpegPath {
            return await prepareViaFFmpeg(url: url, ffmpegPath: ffmpegPath, startOffsetSeconds: startOffsetSeconds)
        }
        return .unsupported(reason: "当前媒体封装或编码超出 macOS 原生解码范围，建议使用外部播放器打开。")
    }

    public static func cleanupTempDirectory() { try? FileManager.default.removeItem(at: tempDirectoryURL) }

    private static func makePlayerItem(asset: AVURLAsset, bufferDuration: TimeInterval) -> AVPlayerItem {
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = bufferDuration
        return item
    }

    private static func prepareViaFFmpeg(url: URL, ffmpegPath: String, startOffsetSeconds: Double) async -> ResolvedVideoPlayback {
        let probePath = HostToolingStatus.detect().ffprobePath
        let isAudioExt = MediaClassifier.classify(url: url, isDirectory: false) == .audio
        let fileSize = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        try? FileManager.default.createDirectory(at: tempDirectoryURL, withIntermediateDirectories: true)

        if isAudioExt {
            if let m4aURL = await remuxAudioToM4A(sourceURL: url, ffmpegPath: ffmpegPath) {
                let asset = AVURLAsset(url: m4aURL)
                if let meta = await inspectDecodableMedia(in: asset, badgeSuffix: "音频快转") {
                    return .ready(item: AVPlayerItem(asset: asset), metadata: meta, session: VideoPlaybackSessionHandle(tempFileURL: m4aURL))
                }
                try? FileManager.default.removeItem(at: m4aURL)
            }
            return .unsupported(reason: "当前音频编码暂不支持内置解码，建议使用外部播放器打开。")
        }

        let probed = await Task.detached(priority: .userInitiated) {
            probeMediaInfo(sourceURL: url, ffprobePath: probePath, ffmpegPath: ffmpegPath)
        }.value

        if startOffsetSeconds <= 1.0 && fileSize > 0 && fileSize < liveHLSThresholdBytes {
            if let fastMP4 = await remuxSmallVideoToMP4(sourceURL: url, ffmpegPath: ffmpegPath, probed: probed) {
                let asset = AVURLAsset(url: fastMP4)
                if let meta = await inspectDecodableMedia(in: asset, badgeSuffix: "快封直开") {
                    return .ready(item: makePlayerItem(asset: asset, bufferDuration: 3.0), metadata: meta, session: VideoPlaybackSessionHandle(tempFileURL: fastMP4))
                }
                try? FileManager.default.removeItem(at: fastMP4)
            }
        }

        let offset = max(0, startOffsetSeconds)
        let copyVideo = canCopyVideoStream(probed)
        let copyAudio = probed.audioCodec.isEmpty || nativeCopyableAudioCodecs.contains(probed.audioCodec)
        let vArgs = copyVideo ? videoCopyArgs(for: probed.videoCodec) : ["-c:v", "h264_videotoolbox", "-q:v", "65", "-pix_fmt", "yuv420p"]
        let aArgs = copyAudio ? ["-c:a", "copy"] : ["-c:a", "aac", "-b:a", "192k"]

        if let started = await LiveHLSStreamLauncher.start(
            sourceURL: url, ffmpegPath: ffmpegPath, videoCodecArgs: vArgs, audioCodecArgs: aArgs,
            tempParentDir: tempDirectoryURL, startOffsetSeconds: offset
        ) {
            let meta = makeMetadata(from: probed, badgeSuffix: copyVideo ? "流式快封 · 硬解" : "硬件转流 · 极速首帧", streamOffset: offset, isLiveHLS: true)
            return .ready(item: makePlayerItem(asset: AVURLAsset(url: started.streamURL), bufferDuration: 4.0), metadata: meta, session: started.session)
        }
        if copyVideo,
           let fallback = await LiveHLSStreamLauncher.start(
               sourceURL: url, ffmpegPath: ffmpegPath,
               videoCodecArgs: ["-c:v", "h264_videotoolbox", "-q:v", "65", "-pix_fmt", "yuv420p"],
               audioCodecArgs: ["-c:a", "aac", "-b:a", "192k"], tempParentDir: tempDirectoryURL, startOffsetSeconds: offset
           ) {
            let meta = makeMetadata(from: probed, badgeSuffix: "硬件转流 · 极速首帧", streamOffset: offset, isLiveHLS: true)
            return .ready(item: makePlayerItem(asset: AVURLAsset(url: fallback.streamURL), bufferDuration: 4.0), metadata: meta, session: fallback.session)
        }
        return .unsupported(reason: "当前媒体封装或编码超出 macOS 原生解码范围，建议使用外部播放器打开。")
    }

    private static func canCopyVideoStream(_ probed: ProbedStreamSummary) -> Bool {
        nativeCopyableVideoCodecs.contains(probed.videoCodec) && !(probed.videoCodec == "h264" && probed.pixelFormat.contains("10"))
    }

    private static func videoCopyArgs(for codec: String) -> [String] {
        (codec == "hevc" || codec == "h265") ? ["-c:v", "copy", "-tag:v", "hvc1"] : ["-c:v", "copy"]
    }

    private static func makeMetadata(from probed: ProbedStreamSummary, badgeSuffix: String, streamOffset: Double, isLiveHLS: Bool) -> VideoStreamMetadata {
        let label = VideoStreamMetadata(width: probed.width, height: probed.height, fps: probed.fps, codecBadge: "").resolutionLabel
        return VideoStreamMetadata(
            width: probed.width, height: probed.height, fps: probed.fps, codecBadge: "\(label) \(badgeSuffix)",
            durationSeconds: probed.durationSeconds, streamOffsetSeconds: streamOffset, isLiveHLS: isLiveHLS
        )
    }

    private static func inspectDecodableMedia(in asset: AVURLAsset, badgeSuffix: String) async -> VideoStreamMetadata? {
        let rawDur = (try? await asset.load(.duration)) ?? .zero
        let durSec = CMTimeGetSeconds(rawDur)
        let cleanDur = (durSec.isFinite && durSec > 0) ? durSec : 0
        let videoTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        if !videoTracks.isEmpty {
            var bestMeta: VideoStreamMetadata?
            for track in videoTracks {
                guard let (decodable, playable, size, rawFPS) = try? await track.load(.isDecodable, .isPlayable, .naturalSize, .nominalFrameRate),
                      decodable && playable else { continue }
                let fps = Double(rawFPS), w = Int(abs(size.width)), h = Int(abs(size.height))
                let label = VideoStreamMetadata(width: w, height: h, fps: fps, codecBadge: "").resolutionLabel
                let candidate = VideoStreamMetadata(width: w, height: h, fps: fps, codecBadge: "\(label) \(badgeSuffix)", durationSeconds: cleanDur)
                if bestMeta == nil || (fps > 0 && (bestMeta?.fps ?? 0) == 0) || (w * h > (bestMeta?.width ?? 0) * (bestMeta?.height ?? 0)) { bestMeta = candidate }
                if w > 0 && h > 0 && fps > 0 { break }
            }
            return bestMeta
        }
        let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        for track in audioTracks {
            if let (decodable, playable) = try? await track.load(.isDecodable, .isPlayable), decodable && playable {
                let extUpper = asset.url.pathExtension.uppercased()
                return VideoStreamMetadata(width: 0, height: 0, fps: 0, codecBadge: "\(extUpper.isEmpty ? "音频" : extUpper) · \(badgeSuffix)", isAudioOnly: true, durationSeconds: cleanDur)
            }
        }
        return nil
    }

    private static func remuxAudioToM4A(sourceURL: URL, ffmpegPath: String) async -> URL? {
        await Task.detached(priority: .userInitiated) {
            let destURL = tempDirectoryURL.appendingPathComponent("\(UUID().uuidString).m4a")
            let args = ["-y", "-nostdin", "-loglevel", "error", "-i", sourceURL.path, "-vn", "-c:a", "aac", "-b:a", "256k", destURL.path]
            guard let res = try? ProcessSupervisor.shared.run(executableURL: URL(fileURLWithPath: ffmpegPath), arguments: args, timeoutSeconds: 45, maxOutputBytes: 4096),
                  res.exitCode == 0, FileManager.default.fileExists(atPath: destURL.path) else {
                try? FileManager.default.removeItem(at: destURL); return nil
            }
            return destURL
        }.value
    }

    private static func remuxSmallVideoToMP4(sourceURL: URL, ffmpegPath: String, probed: ProbedStreamSummary) async -> URL? {
        await Task.detached(priority: .userInitiated) {
            let destURL = tempDirectoryURL.appendingPathComponent("\(UUID().uuidString).mp4")
            let copyVideo = canCopyVideoStream(probed)
            let copyAudio = probed.audioCodec.isEmpty || nativeCopyableAudioCodecs.contains(probed.audioCodec)
            let vArgs = copyVideo ? videoCopyArgs(for: probed.videoCodec) : ["-c:v", "h264_videotoolbox", "-q:v", "65", "-pix_fmt", "yuv420p"]
            let aArgs = copyAudio ? ["-c:a", "copy"] : ["-c:a", "aac", "-b:a", "192k"]
            let args = ["-y", "-nostdin", "-loglevel", "error", "-fflags", "+genpts", "-i", sourceURL.path, "-map", "0:V:0", "-map", "0:a:0?"] + vArgs + aArgs + [destURL.path]
            if let res = try? ProcessSupervisor.shared.run(executableURL: URL(fileURLWithPath: ffmpegPath), arguments: args, timeoutSeconds: 30, maxOutputBytes: 4096),
               res.exitCode == 0, FileManager.default.fileExists(atPath: destURL.path) { return destURL }
            try? FileManager.default.removeItem(at: destURL)
            if copyVideo {
                let fallbackArgs = ["-y", "-nostdin", "-loglevel", "error", "-i", sourceURL.path, "-map", "0:V:0", "-map", "0:a:0?", "-c:v", "h264_videotoolbox", "-q:v", "65", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "192k", destURL.path]
                if let res = try? ProcessSupervisor.shared.run(executableURL: URL(fileURLWithPath: ffmpegPath), arguments: fallbackArgs, timeoutSeconds: 45, maxOutputBytes: 4096),
                   res.exitCode == 0, FileManager.default.fileExists(atPath: destURL.path) { return destURL }
                try? FileManager.default.removeItem(at: destURL)
            }
            return nil
        }.value
    }

    private static func probeMediaInfo(sourceURL: URL, ffprobePath: String?, ffmpegPath: String) -> ProbedStreamSummary {
        var summary = ProbedStreamSummary()
        if let ffprobePath,
           let res = try? ProcessSupervisor.shared.run(
               executableURL: URL(fileURLWithPath: ffprobePath),
               arguments: ["-v", "error", "-show_entries", "format=duration:stream=codec_type,codec_name,pix_fmt,width,height,r_frame_rate,disposition", "-of", "json", sourceURL.path],
               timeoutSeconds: 4, maxOutputBytes: 65_536
           ),
           let data = res.stdout.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let durStr = (json["format"] as? [String: Any])?["duration"] as? String, let dur = Double(durStr), dur.isFinite, dur > 0 {
                summary.durationSeconds = dur
            }
            if let streams = json["streams"] as? [[String: Any]] {
                for s in streams {
                    let kind = (s["codec_type"] as? String ?? "").lowercased()
                    let codec = (s["codec_name"] as? String ?? "").lowercased()
                    let attachedPic = ((s["disposition"] as? [String: Any])?["attached_pic"] as? Int) == 1
                    if kind == "video" && !attachedPic && summary.videoCodec.isEmpty {
                        summary.videoCodec = codec; summary.pixelFormat = (s["pix_fmt"] as? String ?? "").lowercased()
                        summary.width = s["width"] as? Int ?? 0; summary.height = s["height"] as? Int ?? 0
                        summary.fps = parseFrameRate(s["r_frame_rate"] as? String)
                    } else if kind == "audio" && summary.audioCodec.isEmpty {
                        summary.audioCodec = codec
                    }
                }
            }
            if !summary.videoCodec.isEmpty || !summary.audioCodec.isEmpty { return summary }
        }
        let info = try? ProcessSupervisor.shared.run(executableURL: URL(fileURLWithPath: ffmpegPath), arguments: ["-nostdin", "-hide_banner", "-i", sourceURL.path], timeoutSeconds: 4, maxOutputBytes: 8192)
        let stderr = (info?.stderr ?? "").lowercased()
        summary.videoCodec = extractFFmpegStreamCodec(from: stderr, marker: "video: ") ?? ""
        summary.audioCodec = extractFFmpegStreamCodec(from: stderr, marker: "audio: ") ?? ""
        return summary
    }

    private static func parseFrameRate(_ raw: String?) -> Double {
        guard let raw, !raw.isEmpty else { return 0 }
        let parts = raw.split(separator: "/")
        guard parts.count == 2, let num = Double(parts[0]), let den = Double(parts[1]), den > 0 else { return Double(raw) ?? 0 }
        let val = num / den
        return (val.isFinite && val > 0 && val <= 240) ? val : 0
    }

    private static func extractFFmpegStreamCodec(from text: String, marker: String) -> String? {
        guard let range = text.range(of: marker) else { return nil }
        let token = text[range.upperBound...].prefix { $0.isLetter || $0.isNumber || $0 == "_" }
        return token.isEmpty ? nil : String(token)
    }
}
