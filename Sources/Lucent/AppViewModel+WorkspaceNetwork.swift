import AppKit
import Foundation
import LucentCore

extension AppViewModel {
    func loadNetworkShareConfig() {
        let cfg = NetworkShareStore.load()
        workspace.networkBookmarks = cfg.bookmarks
        workspace.customNetworkSubnets = cfg.customSubnets
        workspace.scanWebDAVPorts = cfg.scanWebDAVPorts
        workspace.scanNFSPort = cfg.scanNFSPort
        refreshNetworkBookmarkMountStates(volumes: cachedVolumes)
    }

    func persistNetworkShareConfig() {
        let cfg = NetworkShareConfig(
            bookmarks: workspace.networkBookmarks,
            customSubnets: workspace.customNetworkSubnets,
            scanWebDAVPorts: workspace.scanWebDAVPorts,
            scanNFSPort: workspace.scanNFSPort
        )
        do {
            try NetworkShareStore.save(cfg)
        } catch {
            diagnostic = UserFacingDiagnostic(
                title: "保存网络书签失败",
                reason: error.localizedDescription,
                dataSafety: "当前会话状态保留，但磁盘配置未更新。",
                nextStep: "请检查 ~/Library/Application Support/Lucent 目录权限后重试。"
            )
        }
    }

    func refreshNetworkBookmarkMountStates(volumes: [VolumeSummary]) {
        let bookmarks = workspace.networkBookmarks
        workspaceRuntime.networkMountMatchTask?.cancel()
        guard !bookmarks.isEmpty else {
            workspace.mountedBookmarkPaths = [:]
            return
        }
        workspaceRuntime.networkMountMatchTask = Task { [weak self] in
            let mapping = await Task.detached(priority: .utility) {
                NetworkShareMountMatcher.matchMountedBookmarkPaths(bookmarks: bookmarks, mountedVolumes: volumes)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.workspace.mountedBookmarkPaths = mapping
        }
    }

    func presentNetworkConnectSheet(editing bookmark: NetworkShareBookmark? = nil) {
        workspace.editingNetworkBookmark = bookmark
        workspace.showNetworkConnectSheet = true
    }

    func connectNetworkBookmark(_ bookmark: NetworkShareBookmark, in pane: PaneSide? = nil) {
        let targetPane = pane ?? activePane
        if let mountedPath = workspace.mountedBookmarkPaths[bookmark.id],
           FileManager.default.fileExists(atPath: mountedPath) {
            activePane = targetPane
            navigate(pane: targetPane, to: URL(fileURLWithPath: mountedPath, isDirectory: true))
            serviceMessage = L10n.pick("已进入「\(bookmark.effectiveTitle)」", "Opened \(bookmark.effectiveTitle)")
            return
        }
        let savedPassword = try? NetworkShareStore.loadPassword(forBookmarkID: bookmark.id)
        connectAdHocNetworkShare(
            bookmark: bookmark,
            password: savedPassword,
            saveBookmark: false,
            updatePassword: false,
            in: targetPane
        )
    }

    func connectAdHocNetworkShare(
        bookmark: NetworkShareBookmark,
        password: String?,
        saveBookmark: Bool,
        updatePassword: Bool = true,
        in pane: PaneSide? = nil,
        completion: (@MainActor (Result<URL, Error>) -> Void)? = nil
    ) {
        let targetPane = pane ?? activePane
        workspaceRuntime.networkMountTask?.cancel()
        workspace.mountingBookmarkID = bookmark.id
        serviceMessage = L10n.pick("正在连接 \(bookmark.effectiveTitle)…", "Connecting to \(bookmark.effectiveTitle)…")

        workspaceRuntime.networkMountTask = Task { [weak self] in
            guard let self else { return }
            do {
                let mountedURLs = try await NetworkShareMountService.mount(
                    bookmark: bookmark,
                    password: password,
                    allowInteractiveAuth: true
                )
                guard !Task.isCancelled, let primaryURL = mountedURLs.first else { return }
                var updated = bookmark
                updated.lastConnectedAt = Date()
                if saveBookmark {
                    self.saveNetworkBookmark(updated, password: password, updatePassword: updatePassword)
                } else if let idx = self.workspace.networkBookmarks.firstIndex(where: { $0.id == bookmark.id }) {
                    self.workspace.networkBookmarks[idx].lastConnectedAt = updated.lastConnectedAt
                    self.persistNetworkShareConfig()
                }
                self.workspace.mountingBookmarkID = nil
                self.workspace.mountedBookmarkPaths[bookmark.id] = primaryURL.standardizedFileURL.path
                self.activePane = targetPane
                self.navigate(pane: targetPane, to: primaryURL)
                self.refreshLocations()
                let extraNote = mountedURLs.count > 1 ? "（共挂载 \(mountedURLs.count) 个共享）" : ""
                self.serviceMessage = "已挂载「\(primaryURL.lastPathComponent)」\(extraNote)"
                completion?(.success(primaryURL))
            } catch is CancellationError {
                self.workspace.mountingBookmarkID = nil
                self.serviceMessage = L10n.pick("已取消网络连接", "Network connection cancelled")
                completion?(.failure(CancellationError()))
            } catch {
                self.workspace.mountingBookmarkID = nil
                if completion == nil {
                    self.presentNetworkDiagnostic(error)
                }
                completion?(.failure(error))
            }
        }
    }

    func cancelActiveNetworkMount() {
        workspaceRuntime.networkMountTask?.cancel()
        workspaceRuntime.networkMountTask = nil
        workspace.mountingBookmarkID = nil
    }

    func unmountNetworkVolume(at volumeURL: URL) {
        let stdMount = volumeURL.standardizedFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser
        for side in [PaneSide.left, PaneSide.right] {
            let currentPath = (side == .left ? leftPane : rightPane).currentDirectory.standardizedFileURL.path
            if currentPath == stdMount || currentPath.hasPrefix(stdMount + "/") {
                navigate(pane: side, to: home, pushHistory: false)
            }
        }
        directoryCache.invalidate(directoryURL: volumeURL)
        serviceMessage = L10n.pick("正在推出「\(volumeURL.lastPathComponent)」…", "Ejecting \(volumeURL.lastPathComponent)…")

        Task { [weak self] in
            guard let self else { return }
            do {
                try await NetworkShareMountService.unmount(volumeURL: volumeURL)
                self.workspace.mountedBookmarkPaths = self.workspace.mountedBookmarkPaths.filter { $0.value != stdMount }
                self.refreshLocations()
                self.serviceMessage = L10n.pick("已安全推出「\(volumeURL.lastPathComponent)」", "Ejected \(volumeURL.lastPathComponent)")
            } catch {
                self.presentNetworkDiagnostic(error)
            }
        }
    }

    func pinMountedNetworkVolume(_ volume: VolumeSummary) {
        Task { [weak self] in
            let draft = await Task.detached(priority: .userInitiated) {
                NetworkShareMountMatcher.bookmarkDraft(fromMountedVolume: volume)
            }.value
            guard let self else { return }
            guard let draft else {
                self.diagnostic = UserFacingDiagnostic(
                    title: "无法提取网络共享地址",
                    reason: "系统未返回“\(volume.name)”的远端挂载 URL。",
                    dataSafety: "未改动现有配置。",
                    nextStep: "可按 ⌘K 手动填写该服务器地址并保存书签。"
                )
                return
            }
            if self.workspace.networkBookmarks.contains(where: {
                $0.shareProtocol == draft.shareProtocol
                    && $0.normalizedHost == draft.normalizedHost
                    && $0.normalizedSharePath.lowercased() == draft.normalizedSharePath.lowercased()
            }) {
                self.serviceMessage = L10n.pick("该网络共享已在侧栏书签中", "Already in network bookmarks")
                return
            }
            self.saveNetworkBookmark(draft, password: nil, updatePassword: false)
            self.workspace.mountedBookmarkPaths[draft.id] = volume.mountPath
            self.serviceMessage = L10n.pick("已收藏「\(draft.effectiveTitle)」到侧栏", "Bookmarked \(draft.effectiveTitle)")
        }
    }

    func saveNetworkBookmark(_ bookmark: NetworkShareBookmark, password: String?, updatePassword: Bool) {
        if let idx = workspace.networkBookmarks.firstIndex(where: { $0.id == bookmark.id }) {
            workspace.networkBookmarks[idx] = bookmark
        } else {
            workspace.networkBookmarks.append(bookmark)
        }
        persistNetworkShareConfig()
        if bookmark.authMode != .registeredUser {
            try? NetworkShareStore.deletePassword(forBookmarkID: bookmark.id)
        } else if updatePassword {
            do {
                try NetworkShareStore.savePassword(password ?? "", forBookmarkID: bookmark.id)
            } catch {
                presentNetworkDiagnostic(error)
            }
        }
        refreshNetworkBookmarkMountStates(volumes: cachedVolumes)
    }

    func deleteNetworkBookmark(id: String) {
        workspace.networkBookmarks.removeAll { $0.id == id }
        workspace.mountedBookmarkPaths.removeValue(forKey: id)
        try? NetworkShareStore.deletePassword(forBookmarkID: id)
        persistNetworkShareConfig()
        serviceMessage = L10n.pick("已删除网络书签并清理对应加密凭据", "Deleted network bookmark and stored credential")
    }

    func addCustomNetworkSubnet(_ rawCIDR: String) -> String? {
        do {
            let validated = try NetworkShareStore.validateCIDR(rawCIDR)
            if !workspace.customNetworkSubnets.contains(validated.canonicalCIDR) {
                workspace.customNetworkSubnets.append(validated.canonicalCIDR)
                persistNetworkShareConfig()
            }
            return nil
        } catch let err as LucentError {
            return err.diagnostic.reason
        } catch {
            return error.localizedDescription
        }
    }

    func removeCustomNetworkSubnet(_ cidr: String) {
        workspace.customNetworkSubnets.removeAll { $0 == cidr }
        persistNetworkShareConfig()
    }

    func updateNetworkScanPortOptions(webDAV: Bool, nfs: Bool) {
        workspace.scanWebDAVPorts = webDAV
        workspace.scanNFSPort = nfs
        persistNetworkShareConfig()
    }

    private func presentNetworkDiagnostic(_ error: Error) {
        if let lmErr = error as? LucentError {
            diagnostic = lmErr.diagnostic
        } else {
            diagnostic = UserFacingDiagnostic(
                title: "网络连接未完成",
                reason: error.localizedDescription,
                dataSafety: "本地与远端文件均未发生改动。",
                nextStep: "请检查网络连通性、防火墙端口与共享权限后重试。"
            )
        }
    }
}
