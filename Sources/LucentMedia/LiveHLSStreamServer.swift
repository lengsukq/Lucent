import Darwin
import Foundation
import LucentFoundation
import Network

public final class VideoPlaybackSessionHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var cleanedUp = false
    private let cleanupAction: () -> Void

    public init(tempFileURL: URL) {
        self.cleanupAction = {
            try? FileManager.default.removeItem(at: tempFileURL)
        }
    }

    init(cleanupAction: @escaping () -> Void) {
        self.cleanupAction = cleanupAction
    }

    deinit {
        invalidate()
    }

    public func invalidate() {
        let shouldRun = lock.withLock { () -> Bool in
            if cleanedUp { return false }
            cleanedUp = true
            return true
        }
        if shouldRun {
            cleanupAction()
        }
    }
}

final class LocalHLSHTTPServer: @unchecked Sendable {
    private let rootDirectory: URL
    private let queue = DispatchQueue(label: "app.lucent.hls.loopback", qos: .userInitiated)
    private let listener: NWListener
    private(set) var port: UInt16 = 0

    init?(rootDirectory: URL) {
        self.rootDirectory = rootDirectory
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        guard let created = try? NWListener(using: params) else { return nil }
        self.listener = created
    }

    func start() -> UInt16? {
        let readySem = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.port = self?.listener.port?.rawValue ?? 0
                readySem.signal()
            case .failed, .cancelled:
                readySem.signal()
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.handleConnection(connection)
        }
        listener.start(queue: queue)
        _ = readySem.wait(timeout: .now() + 2.0)
        return port > 0 ? port : nil
    }

    func stop() {
        listener.newConnectionHandler = nil
        listener.stateUpdateHandler = nil
        listener.cancel()
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 32_768) { [weak self] data, _, _, _ in
            guard let self, let data, let requestText = String(data: data, encoding: .utf8),
                  let firstLine = requestText.split(separator: "\r\n").first else {
                connection.cancel()
                return
            }
            let parts = firstLine.split(separator: " ")
            guard parts.count >= 2 else {
                connection.cancel()
                return
            }
            let method = String(parts[0]).uppercased()
            let rawPath = String(parts[1]).split(separator: "?").first.map(String.init) ?? "/"
            let fileName = URL(fileURLWithPath: rawPath).lastPathComponent
            guard method == "GET" || method == "HEAD",
                  !fileName.isEmpty, fileName != ".", fileName != "..", !fileName.contains("/") else {
                self.sendEmpty(connection: connection, status: "400 Bad Request")
                return
            }

            let fileURL = self.rootDirectory.appendingPathComponent(fileName)
            guard let fileData = try? Data(contentsOf: fileURL, options: [.mappedIfSafe]) else {
                self.sendEmpty(connection: connection, status: "404 Not Found")
                return
            }
            let range = Self.parseByteRange(from: requestText, totalLength: fileData.count)
            self.sendFileData(
                connection: connection,
                data: fileData,
                contentType: Self.mimeType(for: fileName),
                range: range,
                headOnly: method == "HEAD"
            )
        }
    }

    private func sendEmpty(connection: NWConnection, status: String) {
        let resp = "HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        connection.send(content: resp.data(using: .utf8), completion: .contentProcessed { _ in connection.cancel() })
    }

    private func sendFileData(
        connection: NWConnection,
        data: Data,
        contentType: String,
        range: ClosedRange<Int>?,
        headOnly: Bool
    ) {
        let total = data.count
        var headers = [String]()
        let body: Data
        if let range {
            let slice = data[range]
            body = Data(slice)
            headers.append("HTTP/1.1 206 Partial Content")
            headers.append("Content-Range: bytes \(range.lowerBound)-\(range.upperBound)/\(total)")
        } else {
            body = data
            headers.append("HTTP/1.1 200 OK")
        }
        headers.append("Content-Type: \(contentType)")
        headers.append("Content-Length: \(body.count)")
        headers.append("Accept-Ranges: bytes")
        if contentType == "application/vnd.apple.mpegurl" {
            headers.append("Cache-Control: no-cache")
        }
        headers.append("Connection: close")
        var response = (headers.joined(separator: "\r\n") + "\r\n\r\n").data(using: .utf8) ?? Data()
        if !headOnly {
            response.append(body)
        }
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }

    private static func parseByteRange(from request: String, totalLength: Int) -> ClosedRange<Int>? {
        guard totalLength > 0 else { return nil }
        for line in request.split(separator: "\r\n") {
            let lower = line.lowercased()
            guard lower.hasPrefix("range:") else { continue }
            guard let eq = lower.range(of: "bytes=") else { continue }
            let spec = lower[eq.upperBound...].trimmingCharacters(in: .whitespaces)
            let bounds = spec.split(separator: "-", omittingEmptySubsequences: false)
            guard bounds.count == 2, let start = Int(bounds[0]) else { continue }
            let end = Int(bounds[1]) ?? (totalLength - 1)
            let clampedEnd = min(totalLength - 1, end)
            if start >= 0 && start <= clampedEnd {
                return start...clampedEnd
            }
        }
        return nil
    }

    private static func mimeType(for fileName: String) -> String {
        let lower = fileName.lowercased()
        if lower.hasSuffix(".m3u8") { return "application/vnd.apple.mpegurl" }
        if lower.hasSuffix(".mp4") || lower.hasSuffix(".m4s") { return "video/iso.segment" }
        if lower.hasSuffix(".ts") { return "video/mp2t" }
        return "application/octet-stream"
    }
}

enum LiveHLSStreamLauncher {
    static func start(
        sourceURL: URL,
        ffmpegPath: String,
        videoCodecArgs: [String],
        audioCodecArgs: [String],
        tempParentDir: URL,
        startOffsetSeconds: Double = 0,
        startupTimeoutSeconds: Double = 8.0
    ) async -> (streamURL: URL, session: VideoPlaybackSessionHandle)? {
        let hlsDir = tempParentDir.appendingPathComponent("hls-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: hlsDir, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        guard let server = LocalHLSHTTPServer(rootDirectory: hlsDir), let port = server.start() else {
            try? FileManager.default.removeItem(at: hlsDir)
            return nil
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpegPath)
        process.currentDirectoryURL = hlsDir
        var inputArgs = ["-y", "-nostdin", "-loglevel", "error", "-fflags", "+genpts"]
        if startOffsetSeconds > 1.0 {
            inputArgs += ["-ss", String(format: "%.2f", startOffsetSeconds)]
        }
        process.arguments = inputArgs + [
            "-i", sourceURL.path,
            "-map", "0:V:0", "-map", "0:a:0?"
        ] + videoCodecArgs + audioCodecArgs + [
            "-f", "hls",
            "-hls_time", "2",
            "-hls_playlist_type", "event",
            "-hls_segment_type", "fmp4",
            "-hls_fmp4_init_filename", "init.mp4",
            "-hls_segment_filename", "seg_%05d.m4s",
            "-hls_flags", "temp_file",
            "playlist.m3u8"
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        let cancellation = ProcessCancellationHandle()
        do {
            try process.run()
        } catch {
            server.stop()
            try? FileManager.default.removeItem(at: hlsDir)
            return nil
        }
        let pid = process.processIdentifier
        _ = setpgid(pid, pid)
        let resolvedPGID = getpgid(pid)
        let pgid = resolvedPGID > 1 ? resolvedPGID : pid
        cancellation.bind(pid: pid, pgid: pgid)
        ProcessSupervisor.shared.registerExternalGroup(pid: pid, pgid: pgid)
        process.terminationHandler = { _ in
            ProcessSupervisor.shared.unregisterExternalGroup(pid: pid)
        }

        let session = VideoPlaybackSessionHandle {
            cancellation.cancel()
            ProcessSupervisor.shared.unregisterExternalGroup(pid: pid)
            server.stop()
            try? FileManager.default.removeItem(at: hlsDir)
        }

        let m3u8URL = hlsDir.appendingPathComponent("playlist.m3u8")
        let initURL = hlsDir.appendingPathComponent("init.mp4")
        let deadline = Date().addingTimeInterval(startupTimeoutSeconds)

        while Date() < deadline {
            if Task.isCancelled {
                session.invalidate()
                return nil
            }
            if FileManager.default.fileExists(atPath: initURL.path),
               let playlist = try? String(contentsOf: m3u8URL, encoding: .utf8),
               let firstSegment = playlist.split(whereSeparator: \.isNewline).first(where: { $0.hasSuffix(".m4s") }),
               FileManager.default.fileExists(atPath: hlsDir.appendingPathComponent(String(firstSegment)).path) {
                if let url = URL(string: "http://127.0.0.1:\(port)/playlist.m3u8") {
                    return (url, session)
                }
            }
            if !process.isRunning && process.terminationStatus != 0 {
                session.invalidate()
                return nil
            }
            try? await Task.sleep(for: .milliseconds(35))
        }

        session.invalidate()
        return nil
    }
}
