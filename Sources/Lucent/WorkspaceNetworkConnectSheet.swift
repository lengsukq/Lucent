import LucentCore
import SwiftUI

struct WorkspaceNetworkConnectSheet: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject private var workspace: WorkspaceStore
    @StateObject private var controller = WorkspaceNetworkConnectController()

    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        self._workspace = ObservedObject(wrappedValue: viewModel.workspace)
    }

    var body: some View {
        ZStack {
            LiquidFluidBackdrop()
            VStack(alignment: .leading, spacing: 12) {
                headerCard
                Group {
                    switch controller.activeTab {
                    case .discover:
                        WorkspaceNetworkDiscoverTabView(viewModel: viewModel, controller: controller)
                    case .manual:
                        WorkspaceNetworkManualTabView(controller: controller)
                    case .bookmarks:
                        bookmarksPanel
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                if let err = controller.inlineError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                footerActions
            }
            .padding(16)
        }
        .frame(width: 740, height: 556)
        .onAppear {
            controller.startSession(
                editing: workspace.editingNetworkBookmark,
                customSubnets: workspace.customNetworkSubnets
            )
        }
        .onDisappear {
            controller.stopAll()
            workspace.editingNetworkBookmark = nil
        }
    }

    private var headerCard: some View {
        HStack(spacing: 10) {
            SquircleBadge(symbol: "network", topColor: .teal, bottomColor: .blue, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text("局域网与跨子网文件互联").font(.headline)
                Text("原生 NetFS 软挂载 SMB / WebDAV / NFS · 支持同网段 Bonjour 与跨子网 / VPN 主动探测")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 4) {
                ForEach(WorkspaceNetworkConnectController.Tab.allCases) { tab in
                    Button(tab.title) {
                        controller.activeTab = tab
                        controller.inlineError = nil
                    }
                    .buttonStyle(GlassPillButtonStyle(prominent: controller.activeTab == tab, compact: true))
                }
            }
        }
        .padding(12)
        .liquidGlassCard(cornerRadius: LiquidRadii.card, solidReadable: true)
    }

    private var bookmarksPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            if workspace.networkBookmarks.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "bookmark.slash").font(.title2).foregroundStyle(.secondary)
                    Text("尚未保存任何局域网或跨子网书签。").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 7) {
                        ForEach(workspace.networkBookmarks) { item in
                            bookmarkManageRow(item)
                        }
                    }
                }
            }
        }
        .padding(12)
        .liquidGlassCard(cornerRadius: LiquidRadii.card, solidReadable: true)
    }

    private func bookmarkManageRow(_ item: NetworkShareBookmark) -> some View {
        let mountedPath = workspace.mountedBookmarkPaths[item.id]
        return HStack(spacing: 10) {
            SquircleBadge(symbol: item.shareProtocol.symbolName, topColor: mountedPath != nil ? .teal : .indigo, bottomColor: .blue, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.effectiveTitle).font(.callout.weight(.semibold)).lineLimit(1)
                    if mountedPath != nil { LiquidStatusPill(title: "已挂载", tint: .green, showDot: true) }
                    if NetworkShareStore.hasSavedPassword(forBookmarkID: item.id) {
                        LiquidStatusPill(title: "已存加密凭据", symbol: "lock.fill", tint: .cyan)
                    }
                }
                Text(item.displaySubtitle).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 6)
            Button(mountedPath != nil ? "打开" : "连接") {
                workspace.showNetworkConnectSheet = false
                viewModel.connectNetworkBookmark(item)
            }
            .buttonStyle(GlassPillButtonStyle(prominent: mountedPath == nil, compact: true))
            if let mountedPath {
                Button("推出") { viewModel.unmountNetworkVolume(at: URL(fileURLWithPath: mountedPath, isDirectory: true)) }
                    .buttonStyle(GlassPillButtonStyle(compact: true))
            }
            Button("编辑") {
                controller.loadBookmarkForEditing(item)
                controller.activeTab = .manual
            }
            .buttonStyle(GlassPillButtonStyle(compact: true))
            Button(role: .destructive) { viewModel.deleteNetworkBookmark(id: item.id) } label: {
                Image(systemName: "trash").font(.caption)
            }
            .buttonStyle(GlassPillButtonStyle(compact: true))
        }
        .padding(.horizontal, 9).padding(.vertical, 7)
        .background(LiquidColors.pillSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var footerActions: some View {
        HStack {
            if controller.isConnecting {
                ProgressView().controlSize(.small)
                Text("正在通过系统 NetFS 软挂载…").font(.caption).foregroundStyle(.secondary)
                Button("取消挂载") {
                    viewModel.cancelActiveNetworkMount()
                    controller.isConnecting = false
                }
                .buttonStyle(GlassPillButtonStyle(compact: true))
            }
            Spacer()
            Button("关闭") { workspace.showNetworkConnectSheet = false }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(GlassPillButtonStyle())
            if controller.activeTab == .manual {
                if controller.saveToBookmarks {
                    Button("仅保存书签") { saveManualBookmarkOnly() }
                        .buttonStyle(GlassPillButtonStyle())
                        .disabled(controller.isConnecting)
                }
                Button(controller.isConnecting ? "连接中…" : "连接并挂载") { submitManualConnect() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(GlassPillButtonStyle(prominent: true))
                    .disabled(controller.isConnecting)
            }
        }
    }

    private func saveManualBookmarkOnly() {
        do {
            let draft = try controller.buildDraftBookmark()
            let shouldUpdatePwd = !controller.password.isEmpty || !controller.hasExistingPassword
            viewModel.saveNetworkBookmark(draft, password: controller.password, updatePassword: shouldUpdatePwd)
            controller.inlineError = nil
            controller.activeTab = .bookmarks
        } catch let err as LucentError {
            controller.inlineError = "\(err.diagnostic.title)：\(err.diagnostic.reason)"
        } catch {
            controller.inlineError = error.localizedDescription
        }
    }

    private func submitManualConnect() {
        do {
            let draft = try controller.buildDraftBookmark()
            let resolvedPassword: String?
            if draft.authMode == .registeredUser {
                if !controller.password.isEmpty {
                    resolvedPassword = controller.password
                } else if let existingID = controller.editingBookmarkID {
                    resolvedPassword = try? NetworkShareStore.loadPassword(forBookmarkID: existingID)
                } else {
                    resolvedPassword = nil
                }
            } else {
                resolvedPassword = nil
            }
            let shouldUpdatePwd = !controller.password.isEmpty
            controller.inlineError = nil
            controller.isConnecting = true
            viewModel.connectAdHocNetworkShare(
                bookmark: draft,
                password: resolvedPassword,
                saveBookmark: controller.saveToBookmarks,
                updatePassword: shouldUpdatePwd
            ) { result in
                controller.isConnecting = false
                switch result {
                case .success:
                    workspace.showNetworkConnectSheet = false
                case .failure(let err as LucentError):
                    controller.inlineError = "\(err.diagnostic.title)：\(err.diagnostic.reason) \(err.diagnostic.nextStep)"
                case .failure(is CancellationError):
                    controller.inlineError = "已取消挂载。"
                case .failure(let err):
                    controller.inlineError = err.localizedDescription
                }
            }
        } catch let err as LucentError {
            controller.inlineError = "\(err.diagnostic.title)：\(err.diagnostic.reason) \(err.diagnostic.nextStep)"
        } catch {
            controller.inlineError = error.localizedDescription
        }
    }
}
