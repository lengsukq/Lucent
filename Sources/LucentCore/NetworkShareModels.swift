import Foundation
import LucentFoundation

public enum NetworkShareProtocol: String, Codable, CaseIterable, Identifiable, Sendable {
    case smb
    case webdav
    case nfs

    public var id: String { rawValue }

    public var badgeTitle: String {
        switch self {
        case .smb: "SMB"
        case .webdav: "WebDAV"
        case .nfs: "NFS"
        }
    }

    public var symbolName: String {
        switch self {
        case .smb: "externaldrive.connected.to.line.below.fill"
        case .webdav: "globe.desk.fill"
        case .nfs: "server.rack"
        }
    }

    public func defaultPort(useTLS: Bool = true) -> UInt16 {
        switch self {
        case .smb: 445
        case .webdav: useTLS ? 443 : 80
        case .nfs: 2049
        }
    }

    public func urlScheme(useTLS: Bool) -> String {
        switch self {
        case .smb: "smb"
        case .webdav: useTLS ? "https" : "http"
        case .nfs: "nfs"
        }
    }
}

public enum NetworkShareAuthMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case guest
    case registeredUser
    case systemPrompt

    public var id: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .guest: L10n.pick("访客免密", "Guest")
        case .registeredUser: L10n.pick("账号与密码", "Username & Password")
        case .systemPrompt: L10n.pick("系统认证弹窗", "System Prompt")
        }
    }
}

public struct NetworkShareBookmark: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var displayName: String
    public var shareProtocol: NetworkShareProtocol
    public var host: String
    public var port: UInt16?
    public var sharePath: String
    public var useTLS: Bool
    public var authMode: NetworkShareAuthMode
    public var username: String
    public var subnetHint: String
    public var pinnedInSidebar: Bool
    public var lastConnectedAt: Date?

    public init(
        id: String = UUID().uuidString.lowercased(),
        displayName: String = "",
        shareProtocol: NetworkShareProtocol = .smb,
        host: String,
        port: UInt16? = nil,
        sharePath: String = "",
        useTLS: Bool = true,
        authMode: NetworkShareAuthMode = .registeredUser,
        username: String = "",
        subnetHint: String = "",
        pinnedInSidebar: Bool = true,
        lastConnectedAt: Date? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.shareProtocol = shareProtocol
        self.host = host
        self.port = port
        self.sharePath = sharePath
        self.useTLS = useTLS
        self.authMode = authMode
        self.username = username
        self.subnetHint = subnetHint
        self.pinnedInSidebar = pinnedInSidebar
        self.lastConnectedAt = lastConnectedAt
    }

    public var effectiveTitle: String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let cleanShare = normalizedSharePath
        return cleanShare.isEmpty ? host : "\(host)/\(cleanShare)"
    }

    public var normalizedHost: String {
        host.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .lowercased()
    }

    public var normalizedSharePath: String {
        sharePath.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    public var resolvedPort: UInt16 {
        port ?? shareProtocol.defaultPort(useTLS: useTLS)
    }

    public var displaySubtitle: String {
        let portSuffix = port.map { ":\($0)" } ?? ""
        let pathSuffix = normalizedSharePath.isEmpty ? "" : "/\(normalizedSharePath)"
        return "\(shareProtocol.badgeTitle) · \(host)\(portSuffix)\(pathSuffix)"
    }
}

public struct NetworkInterfaceSubnet: Sendable, Identifiable, Hashable {
    public let id: String
    public let interfaceName: String
    public let ipv4: String
    public let netmask: String
    public let cidr: String
    public let kind: LumaLinkInterfaceKind
    public let hostCount: Int
    public let isNarrowedWindow: Bool

    public init(
        interfaceName: String,
        ipv4: String,
        netmask: String,
        cidr: String,
        kind: LumaLinkInterfaceKind,
        hostCount: Int,
        isNarrowedWindow: Bool = false
    ) {
        self.id = "\(interfaceName):\(cidr)"
        self.interfaceName = interfaceName
        self.ipv4 = ipv4
        self.netmask = netmask
        self.cidr = cidr
        self.kind = kind
        self.hostCount = hostCount
        self.isNarrowedWindow = isNarrowedWindow
    }

    public var displayTitle: String {
        "\(kind.badgeTitle) · \(interfaceName) (\(cidr))"
    }
}

public enum NetworkDiscoverySource: Sendable, Hashable {
    case bonjour
    case subnetScan(cidr: String)

    public var badgeTitle: String {
        switch self {
        case .bonjour: "Bonjour"
        case .subnetScan(let cidr): cidr
        }
    }
}

public struct DiscoveredNetworkHost: Sendable, Identifiable, Hashable {
    public let id: String
    public let name: String
    public let host: String
    public let resolvedIP: String?
    public let shareProtocol: NetworkShareProtocol
    public let port: UInt16
    public let sharePath: String
    public let useTLS: Bool
    public let source: NetworkDiscoverySource
    public let interfaceLabel: String
    public let latencyMs: Int?

    public init(
        name: String,
        host: String,
        resolvedIP: String? = nil,
        shareProtocol: NetworkShareProtocol,
        port: UInt16,
        sharePath: String = "",
        useTLS: Bool = true,
        source: NetworkDiscoverySource,
        interfaceLabel: String = "",
        latencyMs: Int? = nil
    ) {
        let keyHost = (resolvedIP ?? host).lowercased()
        self.id = "\(shareProtocol.rawValue)://\(keyHost):\(port)"
        self.name = name
        self.host = host
        self.resolvedIP = resolvedIP
        self.shareProtocol = shareProtocol
        self.port = port
        self.sharePath = sharePath
        self.useTLS = useTLS
        self.source = source
        self.interfaceLabel = interfaceLabel
        self.latencyMs = latencyMs
    }

    public var preferredConnectHost: String {
        if let resolvedIP, !resolvedIP.isEmpty { return resolvedIP }
        return host
    }
}

public struct NetworkShareConfig: Codable, Sendable, Equatable {
    public var bookmarks: [NetworkShareBookmark]
    public var customSubnets: [String]
    public var scanWebDAVPorts: Bool
    public var scanNFSPort: Bool

    public init(
        bookmarks: [NetworkShareBookmark] = [],
        customSubnets: [String] = [],
        scanWebDAVPorts: Bool = false,
        scanNFSPort: Bool = false
    ) {
        self.bookmarks = bookmarks
        self.customSubnets = customSubnets
        self.scanWebDAVPorts = scanWebDAVPorts
        self.scanNFSPort = scanNFSPort
    }
}
