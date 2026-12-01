import LucentCore
import SwiftUI

struct WorkspaceNetworkManualTabView: View {
    @ObservedObject var controller: WorkspaceNetworkConnectController

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                quickAddressRow
                if !controller.singleHostProbes.isEmpty {
                    probeResultsRow
                }
                protocolRow
                hostAndPortRow
                sharePathAndNameRow
                authModeRow
                if controller.authMode == .registeredUser {
                    credentialInputsRow
                }
                bookmarkOptionsRow
            }
            .padding(14)
        }
        .liquidGlassCard(cornerRadius: LiquidRadii.card, solidReadable: true)
    }

    private var quickAddressRow: some View {
        HStack(spacing: 8) {
            GlassInputField(
                symbol: "link",
                placeholder: "快捷粘贴 smb://、\\\\192.168.1.10\\Share、https://nas:5006/dav 或裸 IP",
                text: $controller.quickAddressText
            )
            .onSubmit { controller.applyQuickAddress() }
            Button("解析填入") { controller.applyQuickAddress() }
                .buttonStyle(GlassPillButtonStyle())
            Button {
                controller.probeManualHost()
            } label: {
                if controller.isProbingSingleHost {
                    ProgressView().controlSize(.mini)
                } else {
                    Label("探测服务", systemImage: "waveform.path.ecg")
                }
            }
            .buttonStyle(GlassPillButtonStyle())
            .disabled(controller.isProbingSingleHost)
        }
    }

    private var probeResultsRow: some View {
        HStack(spacing: 6) {
            Text("已探测到开放端口：").font(.caption2).foregroundStyle(.secondary)
            ForEach(controller.singleHostProbes) { hit in
                Button("\(hit.shareProtocol.badgeTitle) :\(hit.port) (\(hit.latencyMs ?? 1)ms)") {
                    controller.selectedProtocol = hit.shareProtocol
                    controller.useTLS = hit.useTLS
                    let defPort = hit.shareProtocol.defaultPort(useTLS: hit.useTLS)
                    controller.portText = hit.port == defPort ? "" : String(hit.port)
                }
                .buttonStyle(GlassPillButtonStyle(compact: true))
            }
        }
    }

    private var protocolRow: some View {
        HStack(spacing: 8) {
            Text("协议").font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 48, alignment: .leading)
            ForEach(NetworkShareProtocol.allCases) { proto in
                Button(proto.badgeTitle) {
                    controller.selectedProtocol = proto
                    controller.inlineError = nil
                }
                .buttonStyle(GlassPillButtonStyle(prominent: controller.selectedProtocol == proto, compact: true))
            }
            if controller.selectedProtocol == .webdav {
                Toggle("HTTPS (TLS)", isOn: $controller.useTLS)
                    .toggleStyle(.switch)
                    .font(.caption)
            }
            Spacer()
        }
    }

    private var hostAndPortRow: some View {
        HStack(spacing: 8) {
            GlassInputField(symbol: "server.rack", placeholder: "主机 IP 或域名（如 10.0.111.100）", text: $controller.host)
            GlassInputField(symbol: "number", placeholder: "端口（留空默认）", text: $controller.portText)
                .frame(width: 156)
        }
    }

    private var sharePathAndNameRow: some View {
        HStack(spacing: 8) {
            GlassInputField(
                symbol: "folder",
                placeholder: controller.selectedProtocol == .nfs
                    ? "NFS 导出路径（必填，如 volume1/share）"
                    : "共享名/路径（SMB 留空则由系统弹窗选择共享）",
                text: $controller.sharePath
            )
            GlassInputField(symbol: "tag", placeholder: "书签显示名（可选）", text: $controller.displayName)
                .frame(width: 210)
        }
    }

    private var authModeRow: some View {
        HStack(spacing: 8) {
            Text("认证").font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 48, alignment: .leading)
            ForEach(NetworkShareAuthMode.allCases) { mode in
                Button(mode.localizedTitle) { controller.authMode = mode }
                    .buttonStyle(GlassPillButtonStyle(prominent: controller.authMode == mode, compact: true))
            }
            Spacer()
        }
    }

    private var credentialInputsRow: some View {
        HStack(spacing: 8) {
            GlassInputField(symbol: "person", placeholder: "用户名", text: $controller.username)
            HStack(spacing: 8) {
                Image(systemName: "key.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LiquidColors.textSecondary)
                    .frame(width: 22, height: 22)
                    .background(LiquidColors.pillSurface, in: Circle())
                SecureField(
                    controller.hasExistingPassword ? "已加密保存（留空则保持原密码）" : "密码（AES-GCM 加密存入本机保险箱）",
                    text: $controller.password
                )
                .textFieldStyle(.plain)
                .font(.caption.weight(.medium))
            }
            .padding(.leading, 7).padding(.trailing, 11).padding(.vertical, 6.5)
            .background(LiquidColors.pillSurface.opacity(0.85), in: Capsule(style: .continuous))
            .overlay { Capsule(style: .continuous).strokeBorder(LiquidColors.pillBorder, lineWidth: 0.85) }
        }
    }

    private var bookmarkOptionsRow: some View {
        HStack(spacing: 14) {
            Toggle("保存为网络书签", isOn: $controller.saveToBookmarks).toggleStyle(.checkbox).font(.caption)
            if controller.saveToBookmarks {
                Toggle("显示在左侧栏", isOn: $controller.pinnedInSidebar).toggleStyle(.checkbox).font(.caption)
            }
            Spacer()
            if controller.editingBookmarkID != nil {
                Button("重置为新建") { controller.resetManualForm() }
                    .buttonStyle(GlassPillButtonStyle(compact: true))
            }
        }
    }
}
