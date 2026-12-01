import Darwin
import Foundation
import Testing
@testable import LucentCore
@testable import LucentFoundation
@testable import LucentSearch

@Suite("File Workspace LAN & Cross-Subnet Connectivity")
struct LucentNetworkWorkspaceTests {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lucent-net-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("NetworkShareURLParser parses SMB, Windows UNC, WebDAV, NFS and enforces cleartext guard")
    func urlParserAndSecurityGuardrails() throws {
        let unc = try #require(NetworkShareURLParser.parseAddress(#"\\192.168.2.50\Media\Movies"#))
        #expect(unc.shareProtocol == .smb)
        #expect(unc.host == "192.168.2.50")
        #expect(unc.sharePath == "Media/Movies")

        let dav = try #require(NetworkShareURLParser.parseAddress("https://alice@nas.local:5006/dav/photos"))
        #expect(dav.shareProtocol == .webdav)
        #expect(dav.useTLS)
        #expect(dav.port == 5006)
        #expect(dav.username == "alice")
        #expect(dav.sharePath == "dav/photos")

        // Private virtual mesh subnet HTTP WebDAV is allowed; public internet cleartext HTTP is blocked.
        let lanHTTP = NetworkShareBookmark(
            shareProtocol: .webdav, host: "10.0.111.100", port: 5005, sharePath: "dav", useTLS: false
        )
        #expect(try NetworkShareURLParser.buildMountURL(for: lanHTTP).absoluteString == "http://10.0.111.100:5005/dav")

        let publicHTTP = NetworkShareBookmark(
            shareProtocol: .webdav, host: "files.example.com", sharePath: "dav", useTLS: false
        )
        #expect(throws: LucentError.self) {
            _ = try NetworkShareURLParser.buildMountURL(for: publicHTTP)
        }

        // NFS requires an explicit export path.
        let emptyNFS = NetworkShareBookmark(shareProtocol: .nfs, host: "10.0.111.100", sharePath: "")
        #expect(throws: LucentError.self) {
            _ = try NetworkShareURLParser.buildMountURL(for: emptyNFS)
        }
        let validNFS = NetworkShareBookmark(shareProtocol: .nfs, host: "10.0.111.100", sharePath: "/volume1/share")
        #expect(try NetworkShareURLParser.buildMountURL(for: validNFS).absoluteString == "nfs://10.0.111.100/volume1/share")
        #expect(NetworkShareURLParser.parseAddress("smb://bad\nhost/share") == nil)
    }

    @Test("NetworkShareStore keeps passwords out of JSON and isolates them in LocalSecretVault")
    func storeVaultAndBackupSafety() throws {
        let dir = try makeTempDir("store")
        defer { try? FileManager.default.removeItem(at: dir) }
        let configURL = NetworkShareStore.defaultConfigURL(in: dir)
        let vaultURL = dir.appendingPathComponent(".vault/test.v2.enc")

        let bookmark = NetworkShareBookmark(
            id: "nas-easytier-1",
            displayName: "Mac mini EasyTier",
            shareProtocol: .smb,
            host: "10.0.111.100",
            sharePath: "Shared",
            authMode: .registeredUser,
            username: "queensu",
            subnetHint: "10.0.111.0/24"
        )
        let cfg = NetworkShareConfig(bookmarks: [bookmark], customSubnets: ["10.0.111.0/24"], scanWebDAVPorts: true)
        try NetworkShareStore.save(cfg, to: configURL)
        try NetworkShareStore.savePassword("SuperSecret#2026", forBookmarkID: bookmark.id, customVaultURL: vaultURL)

        let rawJSON = try String(contentsOf: configURL, encoding: .utf8)
        #expect(!rawJSON.contains("SuperSecret#2026"))
        #expect(NetworkShareStore.load(from: configURL) == cfg)
        #expect(try NetworkShareStore.loadPassword(forBookmarkID: bookmark.id, customVaultURL: vaultURL) == "SuperSecret#2026")
        #expect(NetworkShareStore.hasSavedPassword(forBookmarkID: bookmark.id, customVaultURL: vaultURL))

        // Verify backup archive includes network-shares.json without any secret leakage.
        let backupBytes = try BackupArchiveService.exportBackupData(appSupportDirectory: dir)
        let summary = try BackupArchiveService.inspectBackupData(backupBytes)
        #expect(summary.configFileNames.contains(NetworkShareStore.configFileName))
        let backupText = String(decoding: backupBytes, as: UTF8.self)
        #expect(!backupText.contains("SuperSecret#2026"))

        try NetworkShareStore.deletePassword(forBookmarkID: bookmark.id, customVaultURL: vaultURL)
        #expect(!NetworkShareStore.hasSavedPassword(forBookmarkID: bookmark.id, customVaultURL: vaultURL))
    }

    @Test("CIDR validation, VPN /32 subnet windowing, host expansion, and loopback TCP probe")
    func cidrValidationAndLoopbackTCPProbe() throws {
        let valid24 = try NetworkShareStore.validateCIDR("10.0.111.100/24")
        #expect(valid24.canonicalCIDR == "10.0.111.0/24")
        #expect(valid24.hostCount == 254)

        let singleHost = try NetworkShareStore.validateCIDR("100.64.12.8")
        #expect(singleHost.canonicalCIDR == "100.64.12.8/32")
        #expect(NetworkSubnetScanner.expandHosts(for: singleHost) == ["100.64.12.8"])

        let hosts24 = NetworkSubnetScanner.expandHosts(for: valid24, excluding: ["10.0.111.100"])
        #expect(hosts24.count == 253)
        #expect(!hosts24.contains("10.0.111.100"))
        #expect(hosts24.first == "10.0.111.1")
        #expect(hosts24.last == "10.0.111.254")

        #expect(throws: LucentError.self) { _ = try NetworkShareStore.validateCIDR("10.0.0.0/16") }
        #expect(throws: LucentError.self) { _ = try NetworkShareStore.validateCIDR("127.0.0.0/24") }
        #expect(throws: LucentError.self) { _ = try NetworkShareStore.validateCIDR("198.18.0.0/24") }

        // Point-to-point utun interface reporting /32 converges to a /24 probe window.
        let vpnSubnet = try #require(
            NetworkSubnetScanner.subnetDescriptor(
                interfaceName: "utun4", ipv4: "10.0.111.100", netmask: "255.255.255.255", kind: .tunnel
            )
        )
        #expect(vpnSubnet.cidr == "10.0.111.0/24")
        #expect(vpnSubnet.isNarrowedWindow)

        // Spin up an ephemeral loopback TCP socket to verify real non-blocking probeTCPPort().
        let listenFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        #expect(listenFD >= 0)
        defer { _ = Darwin.close(listenFD) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        #expect(bound == 0)
        #expect(Darwin.listen(listenFD, 4) == 0)
        var assigned = sockaddr_in()
        var assignedLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &assigned) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(listenFD, $0, &assignedLen)
            }
        }
        let openPort = UInt16(bigEndian: assigned.sin_port)
        let latency = NetworkTCPProber.probeTCPPort(host: "127.0.0.1", port: openPort, timeoutMs: 500)
        #expect(latency != nil)
    }

    @Test("Volume classification, Everything exclusion, network cache TTL, mount matcher & trash guard")
    func volumeClassificationCacheAndMatcher() throws {
        #expect(VolumeInspector.classifyFormat(fsType: "smbfs", isReadOnly: false) == .smb)
        #expect(VolumeInspector.classifyFormat(fsType: "webdav", isReadOnly: false) == .webdav)
        #expect(VolumeInspector.classifyFormat(fsType: "nfs", isReadOnly: false) == .nfs)
        #expect(VolumeFormatKind.smb.isNetwork && VolumeFormatKind.webdav.isNetwork && VolumeFormatKind.nfs.isNetwork)
        #expect(!VolumeFormatKind.apfs.isNetwork && !VolumeFormatKind.ntfsReadOnly.isNetwork)

        let dir = try makeTempDir("vols")
        defer { try? FileManager.default.removeItem(at: dir) }
        let localDisk = dir.appendingPathComponent("LocalSSD", isDirectory: true)
        let davMount = dir.appendingPathComponent("NAS-DAV", isDirectory: true)
        let nfsMount = dir.appendingPathComponent("NAS-NFS", isDirectory: true)
        try FileManager.default.createDirectory(at: localDisk, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: davMount, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nfsMount, withIntermediateDirectories: true)

        let localVol = VolumeSummary(
            name: "LocalSSD", mountPath: localDisk.path, fileSystemType: "apfs",
            formatKind: .apfs, isReadOnly: false, isExternal: true, totalBytes: nil, availableBytes: nil
        )
        let davVol = VolumeSummary(
            name: "NAS-DAV", mountPath: davMount.path, fileSystemType: "webdav",
            formatKind: .webdav, isReadOnly: false, isExternal: true, totalBytes: nil, availableBytes: nil,
            mountSource: "https://10.0.111.100:5006/dav"
        )
        let nfsVol = VolumeSummary(
            name: "NAS-NFS", mountPath: nfsMount.path, fileSystemType: "nfs",
            formatKind: .nfs, isReadOnly: false, isExternal: true, totalBytes: nil, availableBytes: nil,
            mountSource: "10.0.111.100:/volume1/share"
        )

        #expect(VolumeInspector.isSlowOrRemoteVolume(davVol))
        #expect(VolumeInspector.isSlowOrRemoteVolume(nfsVol))

        let roots = PersistedEverythingScope.allVolumes.resolveFilteredRoots(
            externals: [localVol, davVol, nfsVol], excludedPaths: []
        )
        let paths = Set(roots.allRoots.map(\.standardizedFileURL.path))
        #expect(paths.contains(localDisk.standardizedFileURL.path))
        #expect(!paths.contains(davMount.standardizedFileURL.path))
        #expect(!paths.contains(nfsMount.standardizedFileURL.path))

        // Network volume directory cache revalidation uses TTL only and does not need a live disk stat.
        let cache = WorkspaceDirectoryCache(maxEntries: 8)
        let missingRemoteURL = dir.appendingPathComponent("ghost-remote", isDirectory: true)
        cache.store(entries: [], volumeSummary: davVol, for: missingRemoteURL, includeHidden: false, directoryMTime: nil)
        let snap = try #require(cache.lookup(for: missingRemoteURL, includeHidden: false))
        #expect(!cache.needsBackgroundRevalidation(for: missingRemoteURL, cached: snap, maxFreshAge: 5))

        // Bookmark matcher correlates mounted SMB/WebDAV/NFS volumes cleanly.
        let davBookmark = NetworkShareBookmark(
            id: "b-dav", shareProtocol: .webdav, host: "10.0.111.100", port: 5006, sharePath: "dav", useTLS: true
        )
        let nfsBookmark = NetworkShareBookmark(
            id: "b-nfs", shareProtocol: .nfs, host: "10.0.111.100", sharePath: "volume1/share"
        )
        let matched = NetworkShareMountMatcher.matchMountedBookmarkPaths(
            bookmarks: [davBookmark, nfsBookmark],
            mountedVolumes: [davVol, nfsVol],
            remountURLProvider: { _ in nil }
        )
        #expect(matched["b-dav"] == davVol.mountPath)
        #expect(matched["b-nfs"] == nfsVol.mountPath)

        let draft = try #require(NetworkShareMountMatcher.bookmarkDraft(fromMountedVolume: nfsVol, remountURL: nil))
        #expect(draft.shareProtocol == .nfs && draft.host == "10.0.111.100" && draft.sharePath == "volume1/share")

        let authErr = NetworkShareMountMatcher.translateMountStatus(EAUTH, host: "10.0.111.100", shareProtocol: .smb)
        #expect(authErr.diagnostic.title.contains("认证"))
        let unsupportedErr = NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError)
        #expect(WorkspaceFileOperations.isUnsupportedTrashError(unsupportedErr))
    }
}
