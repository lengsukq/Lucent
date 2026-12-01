import Darwin
import Foundation
import LucentFoundation
import LucentSearch

/// Stateless matching & diagnostic translation helpers for mounted network shares.
public enum NetworkShareMountMatcher {
    public static func matchMountedBookmarkPaths(
        bookmarks: [NetworkShareBookmark],
        mountedVolumes: [VolumeSummary],
        remountURLProvider: (URL) -> URL? = NetworkShareMountService.remountURL(forMountedVolume:)
    ) -> [String: String] {
        let networkVolumes = mountedVolumes.filter { $0.formatKind.isNetwork }
        guard !bookmarks.isEmpty, !networkVolumes.isEmpty else { return [:] }

        let fingerprints = networkVolumes.map { vol -> (vol: VolumeSummary, host: String, path: String, proto: VolumeFormatKind) in
            let remount = remountURLProvider(URL(fileURLWithPath: vol.mountPath))
            let parsed = extractHostAndPath(remountURL: remount, mountSource: vol.mountSource)
            return (vol, parsed.host, parsed.path, vol.formatKind)
        }

        var matched: [String: String] = [:]
        for bookmark in bookmarks {
            let expectedHost = bookmark.normalizedHost
            let expectedPath = bookmark.normalizedSharePath.lowercased()
            let expectedFormat = volumeFormat(for: bookmark.shareProtocol)
            if let exact = fingerprints.first(where: {
                $0.proto == expectedFormat && $0.host == expectedHost && (expectedPath.isEmpty || $0.path == expectedPath)
            }) {
                matched[bookmark.id] = exact.vol.mountPath
            }
        }
        return matched
    }

    public static func bookmarkDraft(
        fromMountedVolume volume: VolumeSummary,
        remountURL: URL? = nil
    ) -> NetworkShareBookmark? {
        guard volume.formatKind.isNetwork else { return nil }
        let resolvedURL = remountURL ?? NetworkShareMountService.remountURL(
            forMountedVolume: URL(fileURLWithPath: volume.mountPath)
        )
        if let resolvedURL, let parsed = NetworkShareURLParser.parseAddress(resolvedURL.absoluteString) {
            return NetworkShareBookmark(
                displayName: volume.name,
                shareProtocol: parsed.shareProtocol,
                host: parsed.host,
                port: parsed.port,
                sharePath: parsed.sharePath,
                useTLS: parsed.useTLS,
                authMode: (parsed.username?.isEmpty == false) ? .registeredUser : .systemPrompt,
                username: parsed.username ?? ""
            )
        }
        let fallback = extractHostAndPath(remountURL: nil, mountSource: volume.mountSource)
        guard !fallback.host.isEmpty else { return nil }
        let proto: NetworkShareProtocol = switch volume.formatKind {
        case .webdav: .webdav
        case .nfs: .nfs
        default: .smb
        }
        return NetworkShareBookmark(
            displayName: volume.name,
            shareProtocol: proto,
            host: fallback.host,
            sharePath: fallback.path,
            useTLS: proto == .webdav,
            authMode: .systemPrompt
        )
    }

    public static func translateMountStatus(
        _ status: Int32,
        host: String,
        shareProtocol: NetworkShareProtocol
    ) -> LucentError {
        let protoName = shareProtocol.badgeTitle
        switch status {
        case EAUTH, EACCES, EPERM:
            return .networkOperationFailed(
                title: "\(protoName) 身份认证失败",
                reason: "远端主机“\(host)”拒绝了当前账号或密码（错误码 \(status)）。",
                nextStep: "请检查用户名与密码，或切换为「访客免密」/「系统认证弹窗」重试。"
            )
        case EHOSTUNREACH, ENETUNREACH:
            return .networkOperationFailed(
                title: "目标子网或主机不可达",
                reason: "无法路由到“\(host)”（错误码 \(status)）。",
                nextStep: "请确认本机与目标处于同一局域网，或跨子网路由 / EasyTier / Tailscale / WireGuard 隧道已联通。"
            )
        case ETIMEDOUT:
            return .networkOperationFailed(
                title: "连接 \(protoName) 服务器超时",
                reason: "等待“\(host)”响应超时（错误码 \(status)）。",
                nextStep: "请确认目标防火墙已放行端口，并检查跨子网链路延迟。"
            )
        case ECONNREFUSED:
            return .networkOperationFailed(
                title: "远端未开放 \(protoName) 服务",
                reason: "主机“\(host)”拒绝了端口连接（错误码 \(status)）。",
                nextStep: "请在目标设备开启文件共享（SMB / WebDAV / NFS）或核对自定义端口。"
            )
        case -6003, -5998:
            return .networkOperationFailed(
                title: "目标主机没有可挂载的共享目录",
                reason: "“\(host)”未导出任何可见共享（错误码 \(status)）。",
                nextStep: "请在远端主机添加共享文件夹并授予当前账户读取权限。"
            )
        case -6004:
            return .networkOperationFailed(
                title: "远端不支持访客免密登录",
                reason: "主机“\(host)”禁止 Guest 匿名访问（错误码 \(status)）。",
                nextStep: "请切换为「账号与密码」并填写有效凭据后重试。"
            )
        case ECANCELED:
            return .networkOperationFailed(
                title: "已取消网络连接",
                reason: "用户或系统中止了与“\(host)”的挂载流程。",
                nextStep: "可随时重新点击书签发起连接。"
            )
        default:
            return .networkOperationFailed(
                title: "挂载 \(protoName) 共享失败",
                reason: "系统 NetFS 返回错误码 \(status)（主机：\(host)）。",
                nextStep: "请核对协议、端口、共享目录名及登录凭据后重试。"
            )
        }
    }

    public static func extractHostAndPath(remountURL: URL?, mountSource: String?) -> (host: String, path: String) {
        if let remountURL, let comps = URLComponents(url: remountURL, resolvingAgainstBaseURL: false), let host = comps.host {
            let path = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
            return (host.lowercased(), path)
        }
        guard let raw = mountSource?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return ("", "")
        }
        // Handle SMB f_mntfromname (`//user@10.0.111.100/Media`) or NFS (`10.0.111.100:/volume1/share`).
        if raw.hasPrefix("//") {
            let trimmed = String(raw.dropFirst(2))
            let withoutUser = trimmed.split(separator: "@", maxSplits: 1).last.map(String.init) ?? trimmed
            let segs = withoutUser.split(separator: "/", maxSplits: 1).map(String.init)
            let hostOnly = (segs.first ?? "").split(separator: ":").first.map(String.init) ?? ""
            let path = (segs.count > 1 ? segs[1] : "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return (hostOnly.lowercased(), path.lowercased())
        }
        if let colonIdx = raw.firstIndex(of: ":"), !raw.contains("://") {
            let host = String(raw[..<colonIdx]).lowercased()
            let path = String(raw[raw.index(after: colonIdx)...]).trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
            return (host, path)
        }
        if let parsed = NetworkShareURLParser.parseAddress(raw) {
            return (parsed.host.lowercased(), parsed.sharePath.lowercased())
        }
        return ("", "")
    }

    private static func volumeFormat(for proto: NetworkShareProtocol) -> VolumeFormatKind {
        switch proto {
        case .smb: .smb
        case .webdav: .webdav
        case .nfs: .nfs
        }
    }
}
