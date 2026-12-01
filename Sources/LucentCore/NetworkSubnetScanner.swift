import Darwin
import Foundation
import LucentFoundation

public struct NetworkSubnetScanProgress: Sendable, Equatable {
    public let scannedTargets: Int
    public let totalTargets: Int
    public let foundCount: Int

    public init(scannedTargets: Int, totalTargets: Int, foundCount: Int) {
        self.scannedTargets = scannedTargets
        self.totalTargets = totalTargets
        self.foundCount = foundCount
    }

    public var fraction: Double {
        guard totalTargets > 0 else { return 0 }
        return min(1.0, Double(scannedTargets) / Double(totalTargets))
    }
}

public struct NetworkProbePortSpec: Sendable, Hashable {
    public let port: UInt16
    public let shareProtocol: NetworkShareProtocol
    public let useTLS: Bool

    public init(port: UInt16, shareProtocol: NetworkShareProtocol, useTLS: Bool) {
        self.port = port
        self.shareProtocol = shareProtocol
        self.useTLS = useTLS
    }
}

public enum NetworkSubnetScanner {
    public static let defaultMaxConcurrency = 48
    public static let defaultTimeoutMs: Int32 = NetworkTCPProber.defaultTimeoutMs

    public static func defaultPorts(includeWebDAV: Bool, includeNFS: Bool) -> [NetworkProbePortSpec] {
        var specs: [NetworkProbePortSpec] = [
            NetworkProbePortSpec(port: 445, shareProtocol: .smb, useTLS: false)
        ]
        if includeWebDAV {
            specs.append(NetworkProbePortSpec(port: 5006, shareProtocol: .webdav, useTLS: true))
            specs.append(NetworkProbePortSpec(port: 5005, shareProtocol: .webdav, useTLS: false))
        }
        if includeNFS {
            specs.append(NetworkProbePortSpec(port: 2049, shareProtocol: .nfs, useTLS: false))
        }
        return specs
    }

    public static func detectLocalSubnets() -> [NetworkInterfaceSubnet] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        var seen = Set<String>()
        var results: [(subnet: NetworkInterfaceSubnet, priority: Int)] = []
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
                  let addr = ptr.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let ifName = String(cString: ptr.pointee.ifa_name)
            guard let ipv4 = NetworkTCPProber.numericIPv4(addr),
                  let candidate = LumaLinkNetworkResolver.classifyInterface(name: ifName, ipv4: ipv4),
                  candidate.kind != .bridge else { continue }
            let mask = ptr.pointee.ifa_netmask.flatMap { NetworkTCPProber.numericIPv4($0) } ?? "255.255.255.0"
            guard let subnet = subnetDescriptor(interfaceName: ifName, ipv4: ipv4, netmask: mask, kind: candidate.kind),
                  seen.insert(subnet.id).inserted else { continue }
            results.append((subnet, candidate.priority))
        }
        return results.sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            return lhs.subnet.cidr < rhs.subnet.cidr
        }.map(\.subnet)
    }

    public static func subnetDescriptor(
        interfaceName: String,
        ipv4: String,
        netmask: String,
        kind: LumaLinkInterfaceKind
    ) -> NetworkInterfaceSubnet? {
        guard let ipValue = NetworkShareStore.ipv4ToUInt32(ipv4),
              !LumaLinkNetworkResolver.isIgnoredIPv4(ipv4) else { return nil }
        let rawPrefix = NetworkShareStore.prefixLength(fromNetmask: netmask) ?? 24
        // Point-to-point VPN interfaces (utun / EasyTier / Tailscale) often report /32 or wide /10 masks;
        // converge safely to a /24 probe window centered on the interface IP.
        let effectivePrefix = (24...30).contains(rawPrefix) ? rawPrefix : 24
        let narrowed = !(24...30).contains(rawPrefix) && rawPrefix != 24
        let mask: UInt32 = UInt32.max << UInt32(32 - effectivePrefix)
        let network = ipValue & mask
        let hostCount = max(0, (1 << (32 - effectivePrefix)) - 2)
        let cidr = "\(NetworkShareStore.uint32ToIPv4(network))/\(effectivePrefix)"
        return NetworkInterfaceSubnet(
            interfaceName: interfaceName,
            ipv4: ipv4,
            netmask: netmask,
            cidr: cidr,
            kind: kind,
            hostCount: hostCount,
            isNarrowedWindow: narrowed
        )
    }

    public static func expandHosts(
        for cidr: ValidatedCIDR,
        excluding localIPs: Set<String> = []
    ) -> [String] {
        let count = 1 << (32 - cidr.prefixLength)
        guard count > 0, count <= NetworkShareStore.maxScanHostsPerCIDR else { return [] }
        if cidr.prefixLength == 32 {
            let ip = NetworkShareStore.uint32ToIPv4(cidr.networkAddress)
            return localIPs.contains(ip) ? [] : [ip]
        }
        if cidr.prefixLength == 31 {
            return (0..<2).compactMap { offset in
                let ip = NetworkShareStore.uint32ToIPv4(cidr.networkAddress &+ UInt32(offset))
                return localIPs.contains(ip) ? nil : ip
            }
        }
        var hosts: [String] = []
        hosts.reserveCapacity(max(0, count - 2))
        for offset in 1..<(count - 1) {
            let ip = NetworkShareStore.uint32ToIPv4(cidr.networkAddress &+ UInt32(offset))
            if !localIPs.contains(ip) { hosts.append(ip) }
        }
        return hosts
    }

    public static func probeSingleHost(
        _ rawHost: String,
        ports: [NetworkProbePortSpec] = defaultPorts(includeWebDAV: true, includeNFS: true),
        timeoutMs: Int32 = 700
    ) async -> [DiscoveredNetworkHost] {
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard NetworkShareURLParser.isValidHost(host) else { return [] }
        let resolvedIP = NetworkTCPProber.resolveFirstIPv4(for: host)
        return await withTaskGroup(of: DiscoveredNetworkHost?.self) { group in
            for spec in ports {
                group.addTask {
                    guard let ms = NetworkTCPProber.probeTCPPort(
                        host: resolvedIP ?? host, port: spec.port, timeoutMs: timeoutMs
                    ) else { return nil }
                    return DiscoveredNetworkHost(
                        name: host,
                        host: host,
                        resolvedIP: resolvedIP,
                        shareProtocol: spec.shareProtocol,
                        port: spec.port,
                        useTLS: spec.useTLS,
                        source: .subnetScan(cidr: host),
                        interfaceLabel: L10n.pick("单机探测", "Direct Probe"),
                        latencyMs: ms
                    )
                }
            }
            var found: [DiscoveredNetworkHost] = []
            for await item in group { if let item { found.append(item) } }
            return found.sorted { $0.port < $1.port }
        }
    }

    public static func scanSubnets(
        _ targets: [(cidr: ValidatedCIDR, label: String)],
        ports: [NetworkProbePortSpec],
        excludingLocalIPs: Set<String> = [],
        maxConcurrency: Int = defaultMaxConcurrency,
        timeoutMs: Int32 = defaultTimeoutMs,
        onHostFound: (@Sendable (DiscoveredNetworkHost) -> Void)? = nil,
        onProgress: (@Sendable (NetworkSubnetScanProgress) -> Void)? = nil
    ) async -> [DiscoveredNetworkHost] {
        guard !targets.isEmpty, !ports.isEmpty else { return [] }
        var workItems: [(ip: String, cidr: String, label: String, spec: NetworkProbePortSpec)] = []
        var seenHostPorts = Set<String>()
        for target in targets {
            for ip in expandHosts(for: target.cidr, excluding: excludingLocalIPs) {
                for spec in ports where seenHostPorts.insert("\(ip):\(spec.port)").inserted {
                    workItems.append((ip, target.cidr.canonicalCIDR, target.label, spec))
                }
            }
        }
        let total = workItems.count
        guard total > 0 else { return [] }
        onProgress?(NetworkSubnetScanProgress(scannedTargets: 0, totalTargets: total, foundCount: 0))

        let limit = max(1, min(maxConcurrency, 64))
        var nextIndex = 0
        var scanned = 0
        var discovered: [DiscoveredNetworkHost] = []

        await withTaskGroup(of: DiscoveredNetworkHost?.self) { group in
            func enqueueNext() {
                guard !Task.isCancelled, nextIndex < workItems.count else { return }
                let item = workItems[nextIndex]
                nextIndex += 1
                group.addTask {
                    guard !Task.isCancelled,
                          let latency = NetworkTCPProber.probeTCPPort(host: item.ip, port: item.spec.port, timeoutMs: timeoutMs) else {
                        return nil
                    }
                    return DiscoveredNetworkHost(
                        name: item.ip,
                        host: item.ip,
                        resolvedIP: item.ip,
                        shareProtocol: item.spec.shareProtocol,
                        port: item.spec.port,
                        useTLS: item.spec.useTLS,
                        source: .subnetScan(cidr: item.cidr),
                        interfaceLabel: item.label,
                        latencyMs: latency
                    )
                }
            }

            for _ in 0..<min(limit, total) { enqueueNext() }
            for await hit in group {
                scanned += 1
                if let hit {
                    discovered.append(hit)
                    onHostFound?(hit)
                }
                if scanned % 16 == 0 || scanned == total || hit != nil {
                    onProgress?(NetworkSubnetScanProgress(scannedTargets: scanned, totalTargets: total, foundCount: discovered.count))
                }
                enqueueNext()
            }
        }
        return discovered.sorted { lhs, rhs in
            if lhs.host != rhs.host { return lhs.host.localizedStandardCompare(rhs.host) == .orderedAscending }
            return lhs.port < rhs.port
        }
    }
}
