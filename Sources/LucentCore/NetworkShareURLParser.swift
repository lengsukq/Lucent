import Foundation
import LucentFoundation

public struct ParsedNetworkAddress: Sendable, Equatable {
    public let shareProtocol: NetworkShareProtocol
    public let host: String
    public let port: UInt16?
    public let sharePath: String
    public let useTLS: Bool
    public let username: String?

    public init(
        shareProtocol: NetworkShareProtocol,
        host: String,
        port: UInt16? = nil,
        sharePath: String = "",
        useTLS: Bool = true,
        username: String? = nil
    ) {
        self.shareProtocol = shareProtocol
        self.host = host
        self.port = port
        self.sharePath = sharePath
        self.useTLS = useTLS
        self.username = username
    }
}

public enum NetworkShareURLParser {
    public static func parseAddress(
        _ rawInput: String,
        fallbackProtocol: NetworkShareProtocol = .smb
    ) -> ParsedNetworkAddress? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 512,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }

        // Convert Windows UNC path (\\192.168.1.10\Share\Sub) directly to SMB.
        if trimmed.hasPrefix("\\\\") {
            let body = trimmed.dropFirst(2).replacingOccurrences(of: "\\", with: "/")
            let parts = body.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            guard let host = parts.first, isValidHost(host) else { return nil }
            let path = parts.dropFirst().joined(separator: "/")
            return ParsedNetworkAddress(shareProtocol: .smb, host: host, sharePath: path, useTLS: false)
        }

        let normalizedText: String
        let explicitScheme: String?
        if let schemeRange = trimmed.range(of: "://") {
            explicitScheme = String(trimmed[..<schemeRange.lowerBound]).lowercased()
            normalizedText = trimmed
        } else {
            explicitScheme = nil
            normalizedText = "\(fallbackProtocol.urlScheme(useTLS: true))://\(trimmed)"
        }

        guard let comps = URLComponents(string: normalizedText), let host = comps.host, isValidHost(host) else {
            return nil
        }
        guard let (proto, useTLS) = resolveProtocolAndTLS(scheme: explicitScheme, fallback: fallbackProtocol) else {
            return nil
        }
        let port = comps.port.flatMap { (1...65535).contains($0) ? UInt16($0) : nil }
        let path = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let user = comps.user?.trimmingCharacters(in: .whitespacesAndNewlines)
        return ParsedNetworkAddress(
            shareProtocol: proto,
            host: host,
            port: port,
            sharePath: path,
            useTLS: useTLS,
            username: (user?.isEmpty == false) ? user : nil
        )
    }

    public static func buildMountURL(for bookmark: NetworkShareBookmark) throws -> URL {
        let rawHost = bookmark.host.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard isValidHost(rawHost) else {
            throw LucentError.networkOperationFailed(
                title: "服务器地址无效",
                reason: "主机名或 IP“\(bookmark.host)”格式不合法或包含不允许的字符。",
                nextStep: "请输入有效的局域网/子网 IP 或主机名（例如 10.0.111.100 或 nas.local）。"
            )
        }
        if bookmark.shareProtocol == .webdav && !bookmark.useTLS && !WebDAVClient.isAllowedCleartextHTTPHost(rawHost) {
            throw LucentError.networkOperationFailed(
                title: "已拦截公网明文 HTTP WebDAV 挂载",
                reason: "目标主机“\(rawHost)”不属于本机或私网/虚拟组网地址段，明文 HTTP 存在凭据泄漏风险。",
                nextStep: "请开启 HTTPS (TLS) 后重试，或确认目标位于私网/组网子网内。"
            )
        }
        let cleanPath = bookmark.normalizedSharePath
        if bookmark.shareProtocol == .nfs && cleanPath.isEmpty {
            throw LucentError.networkOperationFailed(
                title: "NFS 挂载需要导出路径",
                reason: "NFS 协议必须指定远端导出目录（例如 volume1/share）。",
                nextStep: "请在「共享目录/路径」栏填写导出路径后重试。"
            )
        }

        var comps = URLComponents()
        comps.scheme = bookmark.shareProtocol.urlScheme(useTLS: bookmark.useTLS)
        comps.host = rawHost
        if let port = bookmark.port, port != bookmark.shareProtocol.defaultPort(useTLS: bookmark.useTLS) {
            comps.port = Int(port)
        }
        if !cleanPath.isEmpty {
            comps.path = "/\(cleanPath)"
        } else if bookmark.shareProtocol == .webdav {
            comps.path = "/"
        }
        guard let url = comps.url else {
            throw LucentError.networkOperationFailed(
                title: "无法构造挂载地址",
                reason: "服务器地址与路径组合无法编码为合法网络 URL。",
                nextStep: "请检查主机名、端口与共享路径中是否包含异常字符。"
            )
        }
        return url
    }

    public static func isValidHost(_ host: String) -> Bool {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !trimmed.isEmpty, trimmed.count <= 253 else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-:")
        return trimmed.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func resolveProtocolAndTLS(
        scheme: String?,
        fallback: NetworkShareProtocol
    ) -> (NetworkShareProtocol, Bool)? {
        guard let scheme else { return (fallback, fallback == .webdav) }
        switch scheme {
        case "smb", "cifs": return (.smb, false)
        case "https", "webdavs": return (.webdav, true)
        case "http", "webdav": return (.webdav, false)
        case "nfs": return (.nfs, false)
        default: return nil
        }
    }
}
