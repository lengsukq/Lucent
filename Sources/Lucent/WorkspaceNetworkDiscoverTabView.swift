import LucentCore
import SwiftUI

struct WorkspaceNetworkDiscoverTabView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var controller: WorkspaceNetworkConnectController
    @ObservedObject private var workspace: WorkspaceStore

    init(viewModel: AppViewModel, controller: WorkspaceNetworkConnectController) {
        self.viewModel = viewModel
        self.controller = controller
        self._workspace = ObservedObject(wrappedValue: viewModel.workspace)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            subnetSelectionCard
            discoveredHostsCard
        }
    }

    private var subnetSelectionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("局域网与虚拟组网 / 自定义子网")
                    .font(.caption.weight(.bold))
                Spacer()
                Button {
                    controller.refreshLocalSubnets(customSubnets: workspace.customNetworkSubnets)
                } label: {
                    Label("刷新网卡", systemImage: "arrow.clockwise")
                }
                .buttonStyle(GlassPillButtonStyle(compact: true))
            }

            FlowWrapLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                ForEach(controller.localSubnets) { iface in
                    let active = controller.selectedSubnetCIDRs.contains(iface.cidr)
                    Button {
                        controller.toggleSubnetSelection(iface.cidr)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: iface.kind == .tunnel ? "point.3.connected.trianglepath.dotted" : "wifi")
                                .font(.system(size: 10))
                            Text(iface.displayTitle)
                        }
                    }
                    .buttonStyle(GlassPillButtonStyle(prominent: active, compact: true))
                    .help(iface.isNarrowedWindow
                          ? "本机 IP \(iface.ipv4)（隧道/大掩码已自动收敛为 /24 探测窗口）"
                          : "本机 IP \(iface.ipv4) / 掩码 \(iface.netmask)")
                }
                ForEach(workspace.customNetworkSubnets, id: \.self) { cidr in
                    let active = controller.selectedSubnetCIDRs.contains(cidr)
                    HStack(spacing: 3) {
                        Button {
                            controller.toggleSubnetSelection(cidr)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "network").font(.system(size: 10))
                                Text(cidr)
                            }
                        }
                        .buttonStyle(GlassPillButtonStyle(prominent: active, compact: true))
                        Button {
                            controller.selectedSubnetCIDRs.remove(cidr)
                            viewModel.removeCustomNetworkSubnet(cidr)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("移除自定义子网")
                    }
                }
            }

            HStack(spacing: 8) {
                GlassInputField(
                    symbol: "plus.circle",
                    placeholder: "添加跨子网 CIDR（如 192.168.2.0/24 或 10.0.111.0/24）",
                    text: $controller.customSubnetInput
                )
                .onSubmit { submitCustomSubnet() }
                Button("添加子网") { submitCustomSubnet() }
                    .buttonStyle(GlassPillButtonStyle())
            }

            if let err = controller.customSubnetError {
                Text(err).font(.caption2).foregroundStyle(.red)
            }

            HStack(spacing: 10) {
                Text("探测协议：").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                LiquidStatusPill(title: "SMB 445", symbol: "checkmark", tint: .teal)
                Toggle("WebDAV (5005/5006)", isOn: Binding(
                    get: { workspace.scanWebDAVPorts },
                    set: { viewModel.updateNetworkScanPortOptions(webDAV: $0, nfs: workspace.scanNFSPort) }
                ))
                .toggleStyle(.checkbox)
                .font(.caption2)
                Toggle("NFS (2049)", isOn: Binding(
                    get: { workspace.scanNFSPort },
                    set: { viewModel.updateNetworkScanPortOptions(webDAV: workspace.scanWebDAVPorts, nfs: $0) }
                ))
                .toggleStyle(.checkbox)
                .font(.caption2)

                Spacer()
                if controller.isScanningSubnets {
                    Button("停止扫描") { controller.stopSubnetScan() }
                        .buttonStyle(GlassPillButtonStyle())
                } else {
                    Button {
                        controller.startSubnetScan(
                            customSubnets: workspace.customNetworkSubnets,
                            includeWebDAV: workspace.scanWebDAVPorts,
                            includeNFS: workspace.scanNFSPort
                        )
                    } label: {
                        Label("扫描选中子网", systemImage: "dot.radiowaves.left.and.right")
                    }
                    .buttonStyle(GlassPillButtonStyle(prominent: true))
                }
            }

            if let progress = controller.scanProgress, controller.isScanningSubnets {
                HStack(spacing: 8) {
                    ProgressView(value: progress.fraction).controlSize(.small)
                    Text("\(progress.scannedTargets)/\(progress.totalTargets) · 命中 \(progress.foundCount)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .liquidGlassCard(cornerRadius: LiquidRadii.card, solidReadable: true)
    }

    private var discoveredHostsCard: some View {
        let hosts = controller.mergedDiscoveredHosts
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("已发现的局域网 / 子网主机 (\(hosts.count))")
                    .font(.caption.weight(.bold))
                Spacer()
                LiquidStatusPill(title: "Bonjour 实时监听中", tint: .green, showDot: true)
            }

            if hosts.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "network.badge.shield.half.filled")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("暂未发现同网段共享主机，可点击「扫描选中子网」探测跨子网 / 虚拟组网主机，或切换到「手动直连」。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, minHeight: 140)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(hosts) { item in
                            hostRow(item)
                        }
                    }
                }
                .frame(minHeight: 150, maxHeight: 220)
            }
        }
        .padding(12)
        .liquidGlassCard(cornerRadius: LiquidRadii.card, solidReadable: true)
    }

    private func hostRow(_ item: DiscoveredNetworkHost) -> some View {
        HStack(spacing: 10) {
            SquircleBadge(
                symbol: item.shareProtocol.symbolName,
                topColor: item.source == .bonjour ? .teal : .indigo,
                bottomColor: .blue,
                size: 28
            )
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.name).font(.callout.weight(.semibold)).lineLimit(1)
                    LiquidStatusPill(title: item.shareProtocol.badgeTitle, tint: .teal)
                    LiquidStatusPill(title: item.source.badgeTitle, tint: item.source == .bonjour ? .green : .indigo)
                    if let ms = item.latencyMs {
                        Text("\(ms)ms").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                Text("\(item.preferredConnectHost):\(item.port)\(item.sharePath.isEmpty ? "" : "/\(item.sharePath)") · \(item.interfaceLabel)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Button("配置连接") {
                controller.applyDiscoveredHost(item)
            }
            .buttonStyle(GlassPillButtonStyle(compact: true))
        }
        .padding(.horizontal, 9).padding(.vertical, 7)
        .background(LiquidColors.pillSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func submitCustomSubnet() {
        let raw = controller.customSubnetInput
        if let err = viewModel.addCustomNetworkSubnet(raw) {
            controller.customSubnetError = err
        } else {
            if let valid = try? NetworkShareStore.validateCIDR(raw) {
                controller.selectedSubnetCIDRs.insert(valid.canonicalCIDR)
            }
            controller.customSubnetInput = ""
            controller.customSubnetError = nil
        }
    }
}
