import LucentCore
import SwiftUI

struct OverlayPluginDetailLensCard: View {
    @ObservedObject var viewModel: AppViewModel
    let plugin: PluginDescriptor
    let candidate: LauncherCandidate

    var body: some View {
        let tint = PluginVisualPalette.tint(from: plugin.manifest.accentColor, fallback: plugin.isBuiltin ? .mint : .cyan)
        let missingCaps = plugin.isBuiltin ? [] : plugin.declaredCapabilities.filter { !plugin.grantedCapabilities.contains($0) }
        let missingPermLabels = missingCaps.map(\.title) + (plugin.isBuiltin ? [] : plugin.revokedResourceScopes.map(\.title))
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                PluginIconBadge(plugin: plugin, size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(plugin.displayName).font(.headline).foregroundStyle(LiquidColors.textPrimary)
                    LiquidStatusPill(title: plugin.displayCategoryBadge, tint: tint)
                }
            }
            Text(plugin.effectiveStatusSummary).font(.caption).foregroundStyle(LiquidColors.textSecondary)
            if !missingPermLabels.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Label(L10n.pick("待授权能力：\(missingPermLabels.joined(separator: "、"))", "Needs permissions: \(missingPermLabels.joined(separator: ", "))"), systemImage: "lock.shield.fill")
                        .font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                    Button(L10n.pick("一键授权并运行", "Grant & Run")) { viewModel.grantMissingCapabilitiesAndRerun(plugin) }
                        .buttonStyle(GlassPillButtonStyle(prominent: true, compact: true))
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: LiquidRadii.control, style: .continuous))
            }
            LiquidSectionDivider()
            OverlayMetadataRow(key: L10n.pick("触发词", "Keywords"), val: plugin.effectiveKeywords.joined(separator: ", "))
            OverlayMetadataRow(key: L10n.pick("子功能", "Commands"), val: "\(plugin.declaredCommands.count)")
            OverlayMetadataRow(key: L10n.pick("全局热键", "Hotkey"), val: plugin.effectiveHotKey ?? L10n.pick("未绑定", "None"))
            Spacer()
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    Button(L10n.pick("打开/运行 ↩", "Run ↩")) { viewModel.executeCandidate(candidate) }.buttonStyle(GlassPillButtonStyle(prominent: true))
                    if viewModel.scopedPluginID != plugin.id {
                        Button(L10n.pick("子功能列表 ⇥", "Commands ⇥")) { viewModel.enterPluginScopedOverlay(plugin) }.buttonStyle(GlassPillButtonStyle())
                    }
                }
                HStack(spacing: 7) {
                    if !plugin.isBuiltin && (plugin.manifest.mode == .view || plugin.manifest.window != nil) {
                        Button(plugin.manifest.window != nil ? L10n.pick("桌面悬浮窗", "Widget") : L10n.pick("悬浮窗", "Float")) {
                            viewModel.openPreferredFloatingWindow(for: plugin)
                        }.buttonStyle(GlassPillButtonStyle())
                    }
                    Button(L10n.pick("设置 ⌘,", "Settings ⌘,")) { viewModel.openPluginSettings(id: plugin.id) }.buttonStyle(GlassPillButtonStyle())
                    Button(plugin.pinnedInOverlay ? L10n.pick("移出快捷按钮", "Unpin") : L10n.pick("快捷按钮", "Quick Btn")) {
                        viewModel.togglePluginOverlayPin(plugin)
                    }.buttonStyle(GlassPillButtonStyle())
                }
            }
        }
        .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .liquidGlassCard(cornerRadius: LiquidRadii.card, solidReadable: true)
    }
}

private struct OverlayMetadataRow: View {
    let key: String; let val: String
    var body: some View {
        HStack {
            Text(key).font(.caption).foregroundStyle(LiquidColors.textSecondary)
            Spacer()
            Text(val).font(.caption.monospaced()).foregroundStyle(LiquidColors.textPrimary).lineLimit(1)
        }
    }
}
