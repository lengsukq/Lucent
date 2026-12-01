import Darwin
import Foundation
import LucentFoundation
import LucentSearch
import NetFS

/// Native macOS `NetFS` soft-mount & unmount coordinator for SMB, WebDAV, and NFS shares.
public enum NetworkShareMountService {
    private static let mountQueue = DispatchQueue(label: "app.lucent.workspace.netfs", qos: .userInitiated)

    private final class PendingMountState: @unchecked Sendable {
        let lock = NSLock()
        var requestID: AsyncRequestID?
        var completed = false
        var cancelled = false
    }

    public static func mount(
        bookmark: NetworkShareBookmark,
        password: String? = nil,
        allowInteractiveAuth: Bool = true
    ) async throws -> [URL] {
        let mountURL = try NetworkShareURLParser.buildMountURL(for: bookmark)
        let openOpts = buildOpenOptions(for: bookmark, allowInteractiveAuth: allowInteractiveAuth)
        let mountOpts = buildMountOptions()
        let userCF: CFString? = bookmark.authMode == .registeredUser && !bookmark.username.isEmpty
            ? bookmark.username as CFString : nil
        let passCF: CFString? = bookmark.authMode == .registeredUser && !(password?.isEmpty ?? true)
            ? (password ?? "") as CFString : nil

        let pending = PendingMountState()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                var reqID: AsyncRequestID?
                let launchStatus = NetFSMountURLAsync(
                    mountURL as CFURL, nil, userCF, passCF, openOpts, mountOpts, &reqID, mountQueue
                ) { status, _, mountpoints in
                    guard pending.lock.withLock({
                        guard !pending.completed else { return false }
                        pending.completed = true
                        return true
                    }) else { return }
                    if status == 0 {
                        let urls = extractMountPointURLs(mountpoints)
                        if urls.isEmpty {
                            continuation.resume(throwing: NetworkShareMountMatcher.translateMountStatus(
                                -6602, host: bookmark.host, shareProtocol: bookmark.shareProtocol
                            ))
                        } else {
                            continuation.resume(returning: urls)
                        }
                    } else {
                        continuation.resume(throwing: NetworkShareMountMatcher.translateMountStatus(
                            status, host: bookmark.host, shareProtocol: bookmark.shareProtocol
                        ))
                    }
                }

                if launchStatus != 0 {
                    let shouldResume = pending.lock.withLock { () -> Bool in
                        guard !pending.completed else { return false }
                        pending.completed = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(throwing: NetworkShareMountMatcher.translateMountStatus(
                            launchStatus, host: bookmark.host, shareProtocol: bookmark.shareProtocol
                        ))
                    }
                    return
                }

                let cancelNow: AsyncRequestID? = pending.lock.withLock {
                    pending.requestID = reqID
                    guard pending.cancelled, !pending.completed else { return nil }
                    pending.completed = true
                    return reqID
                }
                if let cancelNow {
                    _ = NetFSMountURLCancel(cancelNow)
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            let toCancel: AsyncRequestID? = pending.lock.withLock {
                pending.cancelled = true
                return pending.completed ? nil : pending.requestID
            }
            if let toCancel { _ = NetFSMountURLCancel(toCancel) }
        }
    }

    public static func unmount(volumeURL: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            FileManager.default.unmountVolume(at: volumeURL, options: []) { error in
                if let error {
                    continuation.resume(throwing: LucentError.networkOperationFailed(
                        title: "推出网络卷失败",
                        reason: "无法卸载“\(volumeURL.lastPathComponent)”：\(error.localizedDescription)",
                        nextStep: "请确认没有其他应用或终端正在占用该共享中的文件后重试。"
                    ))
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }

    public static func remountURL(forMountedVolume volumeURL: URL) -> URL? {
        guard let raw = NetFSCopyURLForRemountingVolume(volumeURL as CFURL)?.takeRetainedValue() as URL? else {
            return nil
        }
        guard var comps = URLComponents(url: raw, resolvingAgainstBaseURL: false) else { return raw }
        comps.password = nil
        return comps.url
    }

    private static func buildOpenOptions(for bookmark: NetworkShareBookmark, allowInteractiveAuth: Bool) -> NSMutableDictionary {
        let opts = NSMutableDictionary()
        switch bookmark.authMode {
        case .guest:
            opts[kNetFSUseGuestKey] = true
            opts[kNAUIOptionKey] = allowInteractiveAuth ? kNAUIOptionAllowUI : kNAUIOptionNoUI
        case .registeredUser:
            opts[kNAUIOptionKey] = allowInteractiveAuth ? kNAUIOptionAllowUI : kNAUIOptionNoUI
        case .systemPrompt:
            opts[kNAUIOptionKey] = kNAUIOptionAllowUI
        }
        return opts
    }

    private static func buildMountOptions() -> NSMutableDictionary {
        let opts = NSMutableDictionary()
        opts[kNetFSSoftMountKey] = true
        opts[kNetFSAllowSubMountsKey] = true
        return opts
    }

    private static func extractMountPointURLs(_ rawMountpoints: CFArray?) -> [URL] {
        guard let paths = rawMountpoints as? [String] else { return [] }
        return paths.filter { !$0.isEmpty }.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }
}
