import Foundation
import LucentCore
import SwiftUI

@MainActor
final class WorkspaceNetworkConnectController: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case discover
        case manual
        case bookmarks

        var id: String { rawValue }
        var title: String {
            switch self {
            case .discover: L10n.pick("发现与子网", "Discover & Subnets")
            case .manual: L10n.pick("手动直连", "Direct Connect")
            case .bookmarks: L10n.pick("已保存书签", "Bookmarks")
            }
        }
    }

    @Published var activeTab: Tab = .discover
    @Published var localSubnets: [NetworkInterfaceSubnet] = []
    @Published var selectedSubnetCIDRs: Set<String> = []
    @Published var customSubnetInput: String = ""
    @Published var customSubnetError: String?

    @Published var bonjourHosts: [DiscoveredNetworkHost] = []
    @Published var scannedHosts: [DiscoveredNetworkHost] = []
    @Published var isScanningSubnets: Bool = false
    @Published var scanProgress: NetworkSubnetScanProgress?

    @Published var quickAddressText: String = ""
    @Published var selectedProtocol: NetworkShareProtocol = .smb
    @Published var host: String = ""
    @Published var portText: String = ""
    @Published var sharePath: String = ""
    @Published var useTLS: Bool = true
    @Published var authMode: NetworkShareAuthMode = .registeredUser
    @Published var username: String = ""
    @Published var password: String = ""
    @Published var displayName: String = ""
    @Published var subnetHint: String = ""
    @Published var saveToBookmarks: Bool = true
    @Published var pinnedInSidebar: Bool = true
    @Published var editingBookmarkID: String?
    @Published var hasExistingPassword: Bool = false

    @Published var isProbingSingleHost: Bool = false
    @Published var singleHostProbes: [DiscoveredNetworkHost] = []
    @Published var isConnecting: Bool = false
    @Published var inlineError: String?

    var bonjourBrowser: NetworkBonjourBrowser?
    var subnetScanTask: Task<Void, Never>?
    var singleProbeTask: Task<Void, Never>?
    var subnetDetectTask: Task<Void, Never>?

    var mergedDiscoveredHosts: [DiscoveredNetworkHost] {
        var byID: [String: DiscoveredNetworkHost] = [:]
        for item in scannedHosts { byID[item.id] = item }
        for item in bonjourHosts {
            if let existing = byID[item.id] {
                byID[item.id] = DiscoveredNetworkHost(
                    name: item.name,
                    host: item.host,
                    resolvedIP: item.resolvedIP ?? existing.resolvedIP,
                    shareProtocol: item.shareProtocol,
                    port: item.port,
                    sharePath: item.sharePath.isEmpty ? existing.sharePath : item.sharePath,
                    useTLS: item.useTLS,
                    source: .bonjour,
                    interfaceLabel: item.interfaceLabel,
                    latencyMs: existing.latencyMs ?? item.latencyMs
                )
            } else {
                byID[item.id] = item
            }
        }
        return byID.values.sorted { lhs, rhs in
            let lBonjour = lhs.source == .bonjour
            let rBonjour = rhs.source == .bonjour
            if lBonjour != rBonjour { return lBonjour }
            if lhs.name != rhs.name { return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending }
            return lhs.port < rhs.port
        }
    }

    func startSession(editing bookmark: NetworkShareBookmark?, customSubnets: [String]) {
        if let bookmark {
            loadBookmarkForEditing(bookmark)
            activeTab = .manual
        } else {
            activeTab = .discover
        }
        selectedSubnetCIDRs.formUnion(customSubnets)
        refreshLocalSubnets(customSubnets: customSubnets)
        startBonjour()
    }

    func stopAll() {
        bonjourBrowser?.stop()
        bonjourBrowser = nil
        subnetScanTask?.cancel(); subnetScanTask = nil
        singleProbeTask?.cancel(); singleProbeTask = nil
        subnetDetectTask?.cancel(); subnetDetectTask = nil
        isScanningSubnets = false
        isProbingSingleHost = false
    }

    func refreshLocalSubnets(customSubnets: [String]) {
        subnetDetectTask?.cancel()
        subnetDetectTask = Task { [weak self] in
            let detected = await Task.detached(priority: .userInitiated) {
                NetworkSubnetScanner.detectLocalSubnets()
            }.value
            guard !Task.isCancelled, let self else { return }
            self.localSubnets = detected
            if self.selectedSubnetCIDRs.isEmpty {
                self.selectedSubnetCIDRs = Set(detected.map(\.cidr) + customSubnets)
            } else {
                self.selectedSubnetCIDRs.formUnion(detected.map(\.cidr))
            }
        }
    }

    func toggleSubnetSelection(_ cidr: String) {
        if selectedSubnetCIDRs.contains(cidr) {
            selectedSubnetCIDRs.remove(cidr)
        } else {
            selectedSubnetCIDRs.insert(cidr)
        }
    }

    func startSubnetScan(customSubnets: [String], includeWebDAV: Bool, includeNFS: Bool) {
        stopSubnetScan()
        inlineError = nil
        customSubnetError = nil

        var targetPairs: [(cidr: ValidatedCIDR, label: String)] = []
        var seenCIDRs = Set<String>()
        for iface in localSubnets where selectedSubnetCIDRs.contains(iface.cidr) {
            if let valid = try? NetworkShareStore.validateCIDR(iface.cidr),
               seenCIDRs.insert(valid.canonicalCIDR).inserted {
                targetPairs.append((valid, "\(iface.kind.badgeTitle) · \(iface.interfaceName)"))
            }
        }
        for raw in customSubnets where selectedSubnetCIDRs.contains(raw) {
            if let valid = try? NetworkShareStore.validateCIDR(raw),
               seenCIDRs.insert(valid.canonicalCIDR).inserted {
                targetPairs.append((valid, L10n.pick("自定义子网", "Custom Subnet")))
            }
        }
        guard !targetPairs.isEmpty else {
            customSubnetError = "请至少勾选一个本机局域网、虚拟组网或自定义子网。"
            return
        }

        let ports = NetworkSubnetScanner.defaultPorts(includeWebDAV: includeWebDAV, includeNFS: includeNFS)
        let localIPs = Set(localSubnets.map(\.ipv4))
        scannedHosts = []
        isScanningSubnets = true
        scanProgress = NetworkSubnetScanProgress(scannedTargets: 0, totalTargets: 1, foundCount: 0)

        subnetScanTask = Task { [weak self] in
            let results = await NetworkSubnetScanner.scanSubnets(
                targetPairs,
                ports: ports,
                excludingLocalIPs: localIPs,
                onHostFound: { [weak self] hit in
                    Task { @MainActor [weak self] in
                        guard let self, !self.scannedHosts.contains(where: { $0.id == hit.id }) else { return }
                        self.scannedHosts.append(hit)
                    }
                },
                onProgress: { [weak self] progress in
                    Task { @MainActor [weak self] in self?.scanProgress = progress }
                }
            )
            guard !Task.isCancelled, let self else { return }
            self.scannedHosts = results
            self.isScanningSubnets = false
        }
    }

    func stopSubnetScan() {
        subnetScanTask?.cancel()
        subnetScanTask = nil
        isScanningSubnets = false
    }

    private func startBonjour() {
        bonjourBrowser?.stop()
        let browser = NetworkBonjourBrowser { [weak self] hosts in
            Task { @MainActor [weak self] in self?.bonjourHosts = hosts }
        }
        bonjourBrowser = browser
        browser.start()
    }
}
