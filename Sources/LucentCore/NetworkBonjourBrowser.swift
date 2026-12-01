import dnssd
import Foundation
import LucentFoundation
import Network

/// On-demand Bonjour/mDNS browser for LAN file sharing services (`_smb._tcp`, `_webdav._tcp`, `_webdavs._tcp`, `_nfs._tcp`).
/// Runs strictly while the File Workbench network sheet is open and tears down all browsers and `dnssd` handles on `stop()`.
public final class NetworkBonjourBrowser: @unchecked Sendable {
    private struct ServiceSpec: Sendable {
        let bonjourType: String
        let shareProtocol: NetworkShareProtocol
        let useTLS: Bool
    }

    private final class ResolveHandle: @unchecked Sendable {
        let key: String
        let serviceName: String
        let spec: ServiceSpec
        let txtPath: String
        weak var owner: NetworkBonjourBrowser?
        var ref: DNSServiceRef?
        var finished = false

        init(key: String, serviceName: String, spec: ServiceSpec, txtPath: String, owner: NetworkBonjourBrowser) {
            self.key = key
            self.serviceName = serviceName
            self.spec = spec
            self.txtPath = txtPath
            self.owner = owner
        }
    }

    private static let specs: [ServiceSpec] = [
        ServiceSpec(bonjourType: "_smb._tcp", shareProtocol: .smb, useTLS: false),
        ServiceSpec(bonjourType: "_webdav._tcp", shareProtocol: .webdav, useTLS: false),
        ServiceSpec(bonjourType: "_webdavs._tcp", shareProtocol: .webdav, useTLS: true),
        ServiceSpec(bonjourType: "_nfs._tcp", shareProtocol: .nfs, useTLS: false)
    ]

    private let queue = DispatchQueue(label: "app.lucent.workspace.bonjour", qos: .userInitiated)
    private let onHostsChanged: @Sendable ([DiscoveredNetworkHost]) -> Void
    private var browsers: [NWBrowser] = []
    private var activeResolvers: [String: ResolveHandle] = [:]
    private var hostsByServiceKey: [String: DiscoveredNetworkHost] = [:]
    private var isRunning = false

    public init(onHostsChanged: @escaping @Sendable ([DiscoveredNetworkHost]) -> Void) {
        self.onHostsChanged = onHostsChanged
    }

    deinit {
        stop()
    }

    public func start() {
        queue.async { [weak self] in
            guard let self, !self.isRunning else { return }
            self.isRunning = true
            for spec in Self.specs {
                let params = NWParameters()
                params.includePeerToPeer = false
                let browser = NWBrowser(for: .bonjourWithTXTRecord(type: spec.bonjourType, domain: nil), using: params)
                browser.browseResultsChangedHandler = { [weak self] results, _ in
                    self?.handleResults(results, spec: spec)
                }
                browser.stateUpdateHandler = { _ in }
                browser.start(queue: self.queue)
                self.browsers.append(browser)
            }
        }
    }

    public func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isRunning = false
            for browser in self.browsers {
                browser.browseResultsChangedHandler = nil
                browser.stateUpdateHandler = nil
                browser.cancel()
            }
            self.browsers.removeAll()
            for handle in self.activeResolvers.values {
                handle.finished = true
                if let ref = handle.ref {
                    DNSServiceRefDeallocate(ref)
                    handle.ref = nil
                }
            }
            self.activeResolvers.removeAll()
            self.hostsByServiceKey.removeAll()
        }
    }

    private func handleResults(_ results: Set<NWBrowser.Result>, spec: ServiceSpec) {
        guard isRunning else { return }
        var liveKeys = Set<String>()
        for result in results {
            guard case .service(let name, let type, let domain, _) = result.endpoint else { continue }
            let key = "\(type)|\(domain)|\(name)"
            liveKeys.insert(key)
            let txtPath = extractPathFromMetadata(result.metadata)
            if hostsByServiceKey[key] == nil, activeResolvers[key] == nil {
                startResolve(key: key, name: name, type: type, domain: domain, spec: spec, txtPath: txtPath)
            }
        }
        var removedAny = false
        for existingKey in Array(hostsByServiceKey.keys) where existingKey.hasPrefix("\(spec.bonjourType)|") {
            if !liveKeys.contains(existingKey) {
                hostsByServiceKey.removeValue(forKey: existingKey)
                cancelResolverOnQueue(key: existingKey)
                removedAny = true
            }
        }
        if removedAny { emitHostsOnQueue() }
    }

    private func startResolve(
        key: String,
        name: String,
        type: String,
        domain: String,
        spec: ServiceSpec,
        txtPath: String
    ) {
        let handle = ResolveHandle(key: key, serviceName: name, spec: spec, txtPath: txtPath, owner: self)
        activeResolvers[key] = handle
        let context = Unmanaged.passUnretained(handle).toOpaque()
        let callback: DNSServiceResolveReply = { _, _, _, err, _, hosttarget, port, _, _, ctx in
            guard let ctx else { return }
            let resolvedHandle = Unmanaged<ResolveHandle>.fromOpaque(ctx).takeUnretainedValue()
            guard !resolvedHandle.finished, let owner = resolvedHandle.owner else { return }
            owner.finishResolveOnQueue(
                handle: resolvedHandle,
                errorCode: err,
                rawHost: hosttarget.map { String(cString: $0) },
                port: UInt16(bigEndian: port)
            )
        }
        var ref: DNSServiceRef?
        let rc = DNSServiceResolve(&ref, 0, 0, name, type, domain, callback, context)
        if rc == kDNSServiceErr_NoError, let ref {
            handle.ref = ref
            DNSServiceSetDispatchQueue(ref, queue)
        } else {
            activeResolvers.removeValue(forKey: key)
        }
    }

    private func finishResolveOnQueue(
        handle: ResolveHandle,
        errorCode: DNSServiceErrorType,
        rawHost: String?,
        port: UInt16
    ) {
        cancelResolverOnQueue(key: handle.key)
        guard isRunning, errorCode == kDNSServiceErr_NoError, let rawHost else { return }
        let cleanHost = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !cleanHost.isEmpty else { return }
        let resolvedPort = port > 0 ? port : handle.spec.shareProtocol.defaultPort(useTLS: handle.spec.useTLS)
        let key = handle.key
        let name = handle.serviceName
        let spec = handle.spec
        let txtPath = handle.txtPath

        // Resolve IPv4 off the dnssd serial queue so Bonjour callbacks never block on mDNS lookup.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let ip = NetworkTCPProber.resolveFirstIPv4(for: cleanHost)
            let host = DiscoveredNetworkHost(
                name: name,
                host: cleanHost,
                resolvedIP: ip,
                shareProtocol: spec.shareProtocol,
                port: resolvedPort,
                sharePath: txtPath,
                useTLS: spec.useTLS,
                source: .bonjour,
                interfaceLabel: L10n.pick("同网段自动发现", "Bonjour LAN")
            )
            self?.queue.async { [weak self] in
                guard let self, self.isRunning else { return }
                self.hostsByServiceKey[key] = host
                self.emitHostsOnQueue()
            }
        }
    }

    private func cancelResolverOnQueue(key: String) {
        guard let handle = activeResolvers.removeValue(forKey: key) else { return }
        handle.finished = true
        if let ref = handle.ref {
            DNSServiceRefDeallocate(ref)
            handle.ref = nil
        }
    }

    private func emitHostsOnQueue() {
        let sorted = hostsByServiceKey.values.sorted { lhs, rhs in
            if lhs.name != rhs.name {
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            return lhs.port < rhs.port
        }
        onHostsChanged(sorted)
    }

    private func extractPathFromMetadata(_ metadata: NWBrowser.Result.Metadata) -> String {
        guard case .bonjour(let txtRecord) = metadata,
              case .string(let pathValue) = txtRecord.getEntry(for: "path") else {
            return ""
        }
        return pathValue.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}
