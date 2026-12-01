import Foundation
import LucentCore

extension WorkspaceNetworkConnectController {
    func applyQuickAddress() {
        inlineError = nil
        guard let parsed = NetworkShareURLParser.parseAddress(quickAddressText, fallbackProtocol: selectedProtocol) else {
            inlineError = "无法解析地址，请输入如 smb://10.0.111.100/Media、\\\\192.168.1.10\\Share 或 https://nas:5006/dav。"
            return
        }
        selectedProtocol = parsed.shareProtocol
        host = parsed.host
        portText = parsed.port.map(String.init) ?? ""
        sharePath = parsed.sharePath
        useTLS = parsed.useTLS
        if let user = parsed.username {
            username = user
            authMode = .registeredUser
        }
    }

    func applyDiscoveredHost(_ item: DiscoveredNetworkHost) {
        editingBookmarkID = nil
        hasExistingPassword = false
        inlineError = nil
        selectedProtocol = item.shareProtocol
        host = item.preferredConnectHost
        let defaultPort = item.shareProtocol.defaultPort(useTLS: item.useTLS)
        portText = item.port == defaultPort ? "" : String(item.port)
        sharePath = item.sharePath
        useTLS = item.useTLS
        displayName = item.name == item.preferredConnectHost ? "" : item.name
        subnetHint = item.source.badgeTitle
        authMode = item.shareProtocol == .nfs ? .guest : .systemPrompt
        password = ""
        activeTab = .manual
    }

    func loadBookmarkForEditing(_ bookmark: NetworkShareBookmark) {
        editingBookmarkID = bookmark.id
        displayName = bookmark.displayName
        selectedProtocol = bookmark.shareProtocol
        host = bookmark.host
        portText = bookmark.port.map(String.init) ?? ""
        sharePath = bookmark.sharePath
        useTLS = bookmark.useTLS
        authMode = bookmark.authMode
        username = bookmark.username
        password = ""
        subnetHint = bookmark.subnetHint
        saveToBookmarks = true
        pinnedInSidebar = bookmark.pinnedInSidebar
        hasExistingPassword = NetworkShareStore.hasSavedPassword(forBookmarkID: bookmark.id)
        inlineError = nil
    }

    func resetManualForm() {
        editingBookmarkID = nil; quickAddressText = ""; host = ""; portText = ""
        sharePath = ""; username = ""; password = ""; displayName = ""; subnetHint = ""
        selectedProtocol = .smb; useTLS = true; authMode = .registeredUser
        saveToBookmarks = true; pinnedInSidebar = true; hasExistingPassword = false
        inlineError = nil; singleHostProbes = []
    }

    func probeManualHost() {
        if host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !quickAddressText.isEmpty {
            applyQuickAddress()
        }
        let target = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard NetworkShareURLParser.isValidHost(target) else {
            inlineError = "请先输入有效的主机 IP 或域名再探测开放端口。"
            return
        }
        inlineError = nil
        singleProbeTask?.cancel()
        isProbingSingleHost = true
        singleHostProbes = []
        singleProbeTask = Task { [weak self] in
            let hits = await NetworkSubnetScanner.probeSingleHost(target)
            guard !Task.isCancelled, let self else { return }
            self.isProbingSingleHost = false
            self.singleHostProbes = hits
            if let first = hits.first {
                self.selectedProtocol = first.shareProtocol
                self.useTLS = first.useTLS
                let defPort = first.shareProtocol.defaultPort(useTLS: first.useTLS)
                self.portText = first.port == defPort ? "" : String(first.port)
            } else {
                self.inlineError = "未在 \(target) 探测到默认 SMB(445) / WebDAV(5005·5006) / NFS(2049) 端口；若使用自定义端口仍可直接连接。"
            }
        }
    }

    func buildDraftBookmark() throws -> NetworkShareBookmark {
        if host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !quickAddressText.isEmpty {
            applyQuickAddress()
        }
        let trimmedPort = portText.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedPort: UInt16?
        if trimmedPort.isEmpty {
            parsedPort = nil
        } else if let p = UInt16(trimmedPort), p > 0 {
            parsedPort = p
        } else {
            throw LucentError.networkOperationFailed(
                title: "端口号无效",
                reason: "端口“\(trimmedPort)”必须在 1~65535 之间。",
                nextStep: "留空以使用协议默认端口，或填入合法端口号。"
            )
        }
        let draft = NetworkShareBookmark(
            id: editingBookmarkID ?? UUID().uuidString.lowercased(),
            displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines),
            shareProtocol: selectedProtocol,
            host: host.trimmingCharacters(in: .whitespacesAndNewlines),
            port: parsedPort,
            sharePath: sharePath.trimmingCharacters(in: .whitespacesAndNewlines),
            useTLS: useTLS,
            authMode: authMode,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            subnetHint: subnetHint,
            pinnedInSidebar: pinnedInSidebar
        )
        _ = try NetworkShareURLParser.buildMountURL(for: draft)
        return draft
    }
}
