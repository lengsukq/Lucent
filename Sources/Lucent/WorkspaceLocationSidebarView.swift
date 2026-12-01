import AppKit
import LucentCore
import SwiftUI

struct LocationSidebarView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject private var workspace: WorkspaceStore

    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        self._workspace = ObservedObject(wrappedValue: viewModel.workspace)
    }

    private var pinnedBookmarks: [NetworkShareBookmark] {
        workspace.networkBookmarks.filter(\.pinnedInSidebar)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("位置与磁盘")
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button { viewModel.refreshLocations() } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderless)
                .help("刷新磁盘与挂载卷列表")
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(viewModel.locations) { item in
                        locationRow(item)
                    }

                    Divider().padding(.vertical, 5)
                    networkBookmarksSection
                }
            }

            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Text("宿主机工具链")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                ToolRow(label: "ntfs-3g", available: viewModel.toolingStatus.ntfs3gPath != nil)
                ToolRow(label: "ffmpeg", available: viewModel.toolingStatus.ffmpegPath != nil)
                ToolRow(label: "ffprobe", available: viewModel.toolingStatus.ffprobePath != nil)
            }
        }
        .padding(11)
        .liquidGlassCard(cornerRadius: LiquidRadii.bento)
    }

    @ViewBuilder
    private func locationRow(_ item: LocationItem) -> some View {
        let isActive = viewModel.activePaneState.currentDirectory.standardizedFileURL.path == item.url.standardizedFileURL.path
        let isNetwork = item.volumeSummary?.formatKind.isNetwork == true
        HStack(spacing: 4) {
            Button {
                viewModel.navigate(pane: viewModel.activePane, to: item.url)
            } label: {
                HStack(alignment: .center, spacing: 9) {
                    SquircleBadge(
                        symbol: item.kind.symbolName,
                        topColor: badgeTopColor(for: item.kind),
                        bottomColor: badgeBottomColor(for: item.kind),
                        size: 26
                    )
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(item.name)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(LiquidColors.textPrimary)
                            .lineLimit(1)
                        if let vol = item.volumeSummary {
                            Text(vol.formatKind.badgeText)
                                .font(.system(size: 10))
                                .foregroundStyle(vol.formatKind == .ntfsReadOnly ? .orange : (isNetwork ? .teal : .secondary))
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isNetwork {
                Button {
                    viewModel.unmountNetworkVolume(at: item.url)
                } label: {
                    Image(systemName: "eject.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(LiquidColors.textSecondary)
                        .padding(4)
                }
                .buttonStyle(.plain)
                .help("推出网络卷")
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(isActive ? LiquidColors.highlightGlow : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contextMenu {
            if let vol = item.volumeSummary, vol.formatKind.isNetwork {
                Button("收藏为侧栏书签") { viewModel.pinMountedNetworkVolume(vol) }
                Button("推出网络卷", role: .destructive) { viewModel.unmountNetworkVolume(at: item.url) }
                Divider()
            }
            Button("在访达中显示") { NSWorkspace.shared.open(item.url) }
        }
    }

    private var networkBookmarksSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text("局域网与子网")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(LiquidColors.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    viewModel.presentNetworkConnectSheet()
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.teal)
                }
                .buttonStyle(.plain)
                .help("连接局域网 / 跨子网服务器 (⌘K)")
            }
            .padding(.horizontal, 4)

            if pinnedBookmarks.isEmpty {
                Button {
                    viewModel.presentNetworkConnectSheet()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "network")
                            .font(.caption)
                            .foregroundStyle(.teal)
                        Text("连接 SMB / WebDAV / NFS…")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(LiquidColors.textSecondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 7)
                    .background(LiquidColors.pillSurface.opacity(0.6), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(LiquidColors.pillBorder.opacity(0.75), lineWidth: 0.7)
                    }
                }
                .buttonStyle(.plain)
            } else {
                ForEach(pinnedBookmarks) { bookmark in
                    bookmarkRow(bookmark)
                }
            }
        }
    }

    @ViewBuilder
    private func bookmarkRow(_ bookmark: NetworkShareBookmark) -> some View {
        let mountedPath = workspace.mountedBookmarkPaths[bookmark.id]
        let isMounted = mountedPath != nil
        let isMounting = workspace.mountingBookmarkID == bookmark.id
        let isActive = mountedPath != nil && viewModel.activePaneState.currentDirectory.standardizedFileURL.path == mountedPath

        Button {
            viewModel.connectNetworkBookmark(bookmark)
        } label: {
            HStack(alignment: .center, spacing: 8) {
                SquircleBadge(
                    symbol: bookmark.shareProtocol.symbolName,
                    topColor: isMounted ? .teal : .indigo,
                    bottomColor: isMounted ? .cyan : .blue,
                    size: 24
                )
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(bookmark.effectiveTitle)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(LiquidColors.textPrimary)
                            .lineLimit(1)
                        if isMounted {
                            Circle().fill(Color.green).frame(width: 5.5, height: 5.5)
                        }
                    }
                    Text(bookmark.displaySubtitle)
                        .font(.system(size: 9.5))
                        .foregroundStyle(LiquidColors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 2)
                if isMounting {
                    ProgressView().controlSize(.mini)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5.5)
            .background(isActive ? LiquidColors.highlightGlow : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(isMounted ? "打开共享目录" : "连接并挂载") {
                viewModel.connectNetworkBookmark(bookmark)
            }
            if viewModel.layoutMode == .dual {
                let other: PaneSide = viewModel.activePane == .left ? .right : .left
                Button(other == .right ? "在右栏打开" : "在左栏打开") {
                    viewModel.connectNetworkBookmark(bookmark, in: other)
                }
            }
            Button("编辑连接…") { viewModel.presentNetworkConnectSheet(editing: bookmark) }
            if let mountedPath {
                Button("推出网络卷") {
                    viewModel.unmountNetworkVolume(at: URL(fileURLWithPath: mountedPath, isDirectory: true))
                }
            }
            Divider()
            Button("删除书签", role: .destructive) { viewModel.deleteNetworkBookmark(id: bookmark.id) }
        }
    }

    private func badgeTopColor(for kind: LocationKind) -> Color {
        switch kind {
        case .external: .orange
        case .network: .teal
        default: .cyan
        }
    }

    private func badgeBottomColor(for kind: LocationKind) -> Color {
        switch kind {
        case .external: .red
        case .network: .blue
        default: .blue
        }
    }
}

private struct ToolRow: View {
    let label: String
    let available: Bool

    var body: some View {
        HStack(spacing: 4) {
            Text(label).font(.caption2.monospaced()).lineLimit(1)
            Spacer(minLength: 4)
            Text(available ? "已就绪" : "未安装")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(available ? .green : .secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }
}
