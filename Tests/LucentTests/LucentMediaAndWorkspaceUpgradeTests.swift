import AVFoundation
import Foundation
import Testing
@testable import LucentCore
@testable import LucentFoundation
@testable import LucentMedia
@testable import LucentSearch

@Suite("Media Playback Performance, Pipe Drain Safety & Workspace Navigation")
struct LucentMediaAndWorkspaceUpgradeTests {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lucent-media-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("BoundedPipeBuffer drains safely even when handle was already detached or closed")
    func boundedPipeBufferNoCrashOnClosedHandle() throws {
        let pipe = Pipe()
        pipe.fileHandleForWriting.write(Data("line-one\nline-two\n".utf8))
        try pipe.fileHandleForWriting.close()

        let buf = BoundedPipeBuffer(maxBytes: 1_024)
        buf.attach(to: pipe.fileHandleForReading)
        let first = buf.drainAndDetach(from: pipe.fileHandleForReading)
        #expect(first.contains("line-one"))
        #expect(first.contains("line-two"))

        // Calling drainAndDetach a second time on the already-closed handle must not throw ObjC NSException.
        let second = buf.drainAndDetach(from: pipe.fileHandleForReading)
        #expect(second == first)

        let closedPipe = Pipe()
        try closedPipe.fileHandleForReading.close()
        let emptyBuf = BoundedPipeBuffer(maxBytes: 512)
        #expect(emptyBuf.drainAndDetach(from: closedPipe.fileHandleForReading).isEmpty)
    }

    @Test("Container routing separates ISOBMFF/native audio from non-native MKV/AVI/WebM")
    func containerClassificationRoutesCleanly() throws {
        #expect(Hev1ResourceLoader.isISOBMFFURL(URL(fileURLWithPath: "/tmp/movie.mp4")))
        #expect(Hev1ResourceLoader.isISOBMFFURL(URL(fileURLWithPath: "/tmp/clip.MOV")))
        #expect(!Hev1ResourceLoader.isISOBMFFURL(URL(fileURLWithPath: "/tmp/anime.mkv")))
        #expect(!Hev1ResourceLoader.isISOBMFFURL(URL(fileURLWithPath: "/tmp/legacy.avi")))

        #expect(VideoPlaybackCompat.isNativeAVFoundationContainer(URL(fileURLWithPath: "/tmp/song.m4a")))
        #expect(VideoPlaybackCompat.isNativeAVFoundationContainer(URL(fileURLWithPath: "/tmp/lossless.flac")))
        #expect(!VideoPlaybackCompat.isNativeAVFoundationContainer(URL(fileURLWithPath: "/tmp/movie.mkv")))
        #expect(!VideoPlaybackCompat.isNativeAVFoundationContainer(URL(fileURLWithPath: "/tmp/stream.webm")))
    }

    @Test("Non-native container fails fast when FFmpeg remux is disabled")
    func nonNativeContainerFailsFastWithoutFFmpeg() async throws {
        let dir = try makeTempDir("fast-unsupported")
        defer { try? FileManager.default.removeItem(at: dir) }
        let mkv = dir.appendingPathComponent("sample.mkv")
        try Data([0x1A, 0x45, 0xDF, 0xA3, 0x00, 0x01]).write(to: mkv)

        let result = await VideoPlaybackCompat.preparePlayback(for: mkv, allowFFmpegRemux: false)
        if case .unsupported = result {
            // expected
        } else {
            Issue.record("Expected .unsupported when allowFFmpegRemux == false on dummy MKV")
        }
    }

    @Test("LocalHLSHTTPServer handles GET, HEAD, 206 Byte Range, 404 and session cleanup")
    func localHLSServerAndSessionCleanup() async throws {
        let dir = try makeTempDir("hls-http")
        let m3u8URL = dir.appendingPathComponent("stream.m3u8")
        let initURL = dir.appendingPathComponent("init.mp4")
        let playlistBody = "#EXTM3U\n#EXT-X-VERSION:7\n"
        let payload = Data("0123456789ABCDEF".utf8)
        try Data(playlistBody.utf8).write(to: m3u8URL)
        try payload.write(to: initURL)

        let server = try #require(LocalHLSHTTPServer(rootDirectory: dir))
        let port = try #require(server.start())
        let session = VideoPlaybackSessionHandle {
            server.stop()
            try? FileManager.default.removeItem(at: dir)
        }
        defer { session.invalidate() }

        let config = URLSessionConfiguration.ephemeral
        let client = URLSession(configuration: config)
        defer { client.invalidateAndCancel() }

        let (m3u8Data, m3u8Resp) = try await client.data(from: URL(string: "http://127.0.0.1:\(port)/stream.m3u8")!)
        let httpM3U8 = try #require(m3u8Resp as? HTTPURLResponse)
        #expect(httpM3U8.statusCode == 200)
        #expect(httpM3U8.value(forHTTPHeaderField: "Content-Type")?.contains("mpegurl") == true)
        #expect(String(data: m3u8Data, encoding: .utf8) == playlistBody)

        var headReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/init.mp4")!)
        headReq.httpMethod = "HEAD"
        let (headData, headResp) = try await client.data(for: headReq)
        let httpHead = try #require(headResp as? HTTPURLResponse)
        #expect(httpHead.statusCode == 200)
        #expect(httpHead.value(forHTTPHeaderField: "Content-Length") == "16")
        #expect(headData.isEmpty)

        var rangeReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/init.mp4")!)
        rangeReq.setValue("bytes=2-7", forHTTPHeaderField: "Range")
        let (rangeData, rangeResp) = try await client.data(for: rangeReq)
        let httpRange = try #require(rangeResp as? HTTPURLResponse)
        #expect(httpRange.statusCode == 206)
        #expect(httpRange.value(forHTTPHeaderField: "Content-Range") == "bytes 2-7/16")
        #expect(String(data: rangeData, encoding: .utf8) == "234567")

        let (_, missingResp) = try await client.data(from: URL(string: "http://127.0.0.1:\(port)/missing.m4s")!)
        #expect((missingResp as? HTTPURLResponse)?.statusCode == 404)

        session.invalidate()
        session.invalidate()
        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }

    @Test("FFmpeg MKV playback starts cleanly with ready AVPlayerItem and session handle")
    func ffmpegMKVLivePlaybackStartsCleanly() async throws {
        guard let ffmpegPath = HostToolingStatus.detect().ffmpegPath else {
            return
        }
        let dir = try makeTempDir("mkv-live")
        defer { try? FileManager.default.removeItem(at: dir) }
        let mkv = dir.appendingPathComponent("test.mkv")
        let gen = try ProcessSupervisor.shared.run(
            executableURL: URL(fileURLWithPath: ffmpegPath),
            arguments: [
                "-y", "-nostdin", "-loglevel", "error",
                "-f", "lavfi", "-i", "color=c=blue:s=320x240:r=30:d=1.2",
                "-c:v", "libx264", "-pix_fmt", "yuv420p", mkv.path
            ],
            timeoutSeconds: 15,
            maxOutputBytes: 4_096
        )
        #expect(gen.exitCode == 0)

        let playback = await VideoPlaybackCompat.preparePlayback(for: mkv)
        guard case .ready(let item, let metadata, let session) = playback else {
            Issue.record("Expected ready playback for H.264 MKV")
            return
        }
        defer { session?.invalidate() }
        #expect(item.preferredForwardBufferDuration >= 3.0)
        #expect(metadata.codecBadge.contains("快封") || metadata.codecBadge.contains("流式"))
    }

    @Test("VolumeInspector reports statfs capacity and MediaClassifier sorts sibling images naturally")
    func volumeInspectorAndSiblingImages() throws {
        let rootSummary = try #require(VolumeInspector.inspect(url: URL(fileURLWithPath: "/")))
        #expect(rootSummary.mountPath == "/")
        #expect((rootSummary.totalBytes ?? 0) > 0)
        #expect((rootSummary.availableBytes ?? -1) >= 0)

        let dir = try makeTempDir("siblings")
        defer { try? FileManager.default.removeItem(at: dir) }
        let p2 = dir.appendingPathComponent("shot2.png")
        let p10 = dir.appendingPathComponent("shot10.png")
        let p1 = dir.appendingPathComponent("shot1.png")
        let txt = dir.appendingPathComponent("notes.txt")
        for u in [p2, p10, p1, txt] {
            try Data([0x89, 0x50, 0x4E, 0x47]).write(to: u)
        }
        let ordered = MediaClassifier.siblingMediaURLs(around: p2, matching: [.image]).map(\.lastPathComponent)
        #expect(ordered == ["shot1.png", "shot2.png", "shot10.png"])
    }

    @Test("FFmpeg MKV offset Live HLS starts cleanly at target seek offset")
    func ffmpegMKVOffsetLiveHLSStartsCleanly() async throws {
        guard let ffmpegPath = HostToolingStatus.detect().ffmpegPath else { return }
        let dir = try makeTempDir("mkv-offset")
        defer { try? FileManager.default.removeItem(at: dir) }
        let mkv = dir.appendingPathComponent("long.mkv")
        let gen = try ProcessSupervisor.shared.run(
            executableURL: URL(fileURLWithPath: ffmpegPath),
            arguments: [
                "-y", "-nostdin", "-loglevel", "error",
                "-f", "lavfi", "-i", "color=c=green:s=320x240:r=24:d=4.0",
                "-c:v", "libx264", "-pix_fmt", "yuv420p", mkv.path
            ],
            timeoutSeconds: 15,
            maxOutputBytes: 4_096
        )
        #expect(gen.exitCode == 0)

        let playback = await VideoPlaybackCompat.preparePlayback(for: mkv, startOffsetSeconds: 1.5)
        guard case .ready(_, let metadata, let session) = playback else {
            Issue.record("Expected ready offset Live HLS playback")
            return
        }
        defer { session?.invalidate() }
        #expect(metadata.isLiveHLS)
        #expect(metadata.streamOffsetSeconds >= 1.4)
        #expect(metadata.durationSeconds >= 3.5)
    }

    @Test("PlaybackProgressStore honors duration thresholds, clears completed videos, and persists audio prefs")
    func playbackProgressStoreAndAudioPrefs() throws {
        let dir = try makeTempDir("progress-store")
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeURL = dir.appendingPathComponent("watch-progress.json")
        let videoURL = dir.appendingPathComponent("episode01.mkv")
        try Data(repeating: 0x11, count: 4_096).write(to: videoURL)

        let store = PlaybackProgressStore(fileURL: storeURL)
        // < 90s short clip should not save resume point
        store.recordProgress(url: videoURL, seconds: 25, durationSeconds: 60, flushImmediately: true)
        #expect(store.resumableSeconds(for: videoURL) == nil)

        // Valid long video mid-watch position saves and restores across reloads
        store.recordProgress(url: videoURL, seconds: 245.5, durationSeconds: 1_200, flushImmediately: true)
        store.saveAudioPreferences(volume: 0.65, isMuted: true, flushImmediately: true)

        let reloaded = PlaybackProgressStore(fileURL: storeURL)
        #expect(abs((reloaded.resumableSeconds(for: videoURL) ?? 0) - 245.5) < 0.01)
        let audio = reloaded.audioPreferences()
        #expect(abs(audio.volume - 0.65) < 0.01 && audio.isMuted)

        // Watching past 92% clears saved resume point
        reloaded.recordProgress(url: videoURL, seconds: 1_185, durationSeconds: 1_200, flushImmediately: true)
        #expect(reloaded.resumableSeconds(for: videoURL) == nil)
    }

    @Test("Workspace archive-into-folder and PluginIconResolver SF Symbol filtering work safely")
    func archiveIntoNewFolderAndIconResolverSafety() throws {
        let dir = try makeTempDir("archive-folder")
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("shotA.png")
        let b = dir.appendingPathComponent("shotB.png")
        try Data([0x89, 0x50]).write(to: a)
        try Data([0x89, 0x50]).write(to: b)

        let folder = try WorkspaceFileOperations.createFolder(named: "精选归档", in: dir)
        let moved = try WorkspaceFileOperations.moveItems([a, b], to: folder)
        #expect(moved.count == 2)
        #expect(!FileManager.default.fileExists(atPath: a.path))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("shotA.png").path))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("shotB.png").path))

        #expect(PluginIconResolver.looksLikeRelativeFilePath("icon.svg"))
        #expect(PluginIconResolver.looksLikeRelativeFilePath("assets/logo.png"))
        #expect(!PluginIconResolver.looksLikeRelativeFilePath("sparkles"))
        #expect(!PluginIconResolver.looksLikeRelativeFilePath("photo.on.rectangle"))
    }
}
