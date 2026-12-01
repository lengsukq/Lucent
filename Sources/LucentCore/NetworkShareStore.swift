import Foundation
import LucentFoundation

public struct ValidatedCIDR: Sendable, Hashable {
    public let networkAddress: UInt32
    public let prefixLength: Int
    public let canonicalCIDR: String
    public let hostCount: Int

    public init(networkAddress: UInt32, prefixLength: Int, canonicalCIDR: String, hostCount: Int) {
        self.networkAddress = networkAddress
        self.prefixLength = prefixLength
        self.canonicalCIDR = canonicalCIDR
        self.hostCount = hostCount
    }
}

public enum NetworkShareStore {
    public static let configFileName = "network-shares.json"
    public static let minScanPrefixLength = 22
    public static let maxScanHostsPerCIDR = 1_024

    public static func defaultConfigURL(
        in appSupportDirectory: URL = LucentAppPaths.defaultAppSupportDirectory()
    ) -> URL {
        appSupportDirectory.appendingPathComponent(configFileName, isDirectory: false)
    }

    public static func load(from url: URL = defaultConfigURL()) -> NetworkShareConfig {
        AtomicJSONStore.load(NetworkShareConfig.self, from: url, fallback: NetworkShareConfig())
    }

    public static func save(_ config: NetworkShareConfig, to url: URL = defaultConfigURL()) throws {
        try AtomicJSONStore.writeThrowing(config, to: url)
    }

    // MARK: - Encrypted Credentials via LocalSecretVault (LCNTVLT2)

    public static func savePassword(
        _ password: String,
        forBookmarkID id: String,
        customVaultURL: URL? = nil
    ) throws {
        try LocalSecretVault.saveValue(
            password,
            service: LucentAppPaths.networkSharesKeychainService,
            account: id,
            customVaultURL: customVaultURL
        )
    }

    public static func loadPassword(
        forBookmarkID id: String,
        customVaultURL: URL? = nil
    ) throws -> String? {
        try LocalSecretVault.loadValue(
            service: LucentAppPaths.networkSharesKeychainService,
            account: id,
            customVaultURL: customVaultURL
        )
    }

    public static func hasSavedPassword(
        forBookmarkID id: String,
        customVaultURL: URL? = nil
    ) -> Bool {
        LocalSecretVault.hasValue(
            service: LucentAppPaths.networkSharesKeychainService,
            account: id,
            customVaultURL: customVaultURL
        )
    }

    public static func deletePassword(
        forBookmarkID id: String,
        customVaultURL: URL? = nil
    ) throws {
        try LocalSecretVault.deleteValue(
            service: LucentAppPaths.networkSharesKeychainService,
            account: id,
            customVaultURL: customVaultURL
        )
    }

    // MARK: - IPv4 & CIDR Validation

    public static func validateCIDR(_ rawInput: String) throws -> ValidatedCIDR {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LucentError.networkOperationFailed(
                title: "子网网段为空",
                reason: "请输入有效的 IPv4 网段（如 192.168.2.0/24 或 10.0.111.0/24）。",
                nextStep: "输入 CIDR 或单机 IPv4 地址后再添加。"
            )
        }
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2 else {
            throw invalidCIDRError(trimmed)
        }
        let ipText = String(parts[0])
        guard let ipValue = ipv4ToUInt32(ipText) else {
            throw invalidCIDRError(trimmed)
        }
        let prefix: Int
        if parts.count == 2 {
            guard let parsed = Int(parts[1]), (0...32).contains(parsed) else {
                throw invalidCIDRError(trimmed)
            }
            prefix = parsed
        } else {
            prefix = 32
        }

        if prefix < minScanPrefixLength {
            throw LucentError.networkOperationFailed(
                title: "扫描网段过大",
                reason: "网段 \(trimmed) 覆盖主机数过多，单次探测上限为 /\(minScanPrefixLength)（最多 \(maxScanHostsPerCIDR) 个地址）。",
                nextStep: "请缩小前缀（例如拆分为 /24 子网）或直接输入目标主机 IP。"
            )
        }
        guard !LumaLinkNetworkResolver.isIgnoredIPv4(ipText) else {
            throw LucentError.networkOperationFailed(
                title: "不支持扫描保留地址段",
                reason: "地址 \(ipText) 属于回环、组播、链路本地 (169.254/16) 或代理 Fake-IP (198.18/15)。",
                nextStep: "请输入真实局域网或虚拟组网（如 192.168.x.x / 10.x.x.x / 100.64.x.x）子网。"
            )
        }

        let mask: UInt32 = prefix == 0 ? 0 : (UInt32.max << UInt32(32 - prefix))
        let network = ipValue & mask
        let totalAddresses = 1 << (32 - prefix)
        let usableHosts = prefix >= 31 ? totalAddresses : max(0, totalAddresses - 2)
        let canonical = "\(uint32ToIPv4(network))/\(prefix)"
        return ValidatedCIDR(
            networkAddress: network,
            prefixLength: prefix,
            canonicalCIDR: canonical,
            hostCount: usableHosts
        )
    }

    public static func ipv4ToUInt32(_ ip: String) -> UInt32? {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var result: UInt32 = 0
        for part in parts {
            guard let octet = UInt8(part) else { return nil }
            result = (result << 8) | UInt32(octet)
        }
        return result
    }

    public static func uint32ToIPv4(_ value: UInt32) -> String {
        let a = (value >> 24) & 0xFF
        let b = (value >> 16) & 0xFF
        let c = (value >> 8) & 0xFF
        let d = value & 0xFF
        return "\(a).\(b).\(c).\(d)"
    }

    public static func prefixLength(fromNetmask mask: String) -> Int? {
        guard let value = ipv4ToUInt32(mask) else { return nil }
        if value == 0 { return 0 }
        let ones = value.nonzeroBitCount
        let expected: UInt32 = ones == 32 ? UInt32.max : (UInt32.max << UInt32(32 - ones))
        return value == expected ? ones : nil
    }

    private static func invalidCIDRError(_ raw: String) -> LucentError {
        LucentError.networkOperationFailed(
            title: "子网格式无效",
            reason: "无法解析“\(raw)”为合法的 IPv4 CIDR 网段。",
            nextStep: "请使用 IPv4/前缀 格式（例如 192.168.2.0/24 或 10.0.111.0/24）。"
        )
    }
}
