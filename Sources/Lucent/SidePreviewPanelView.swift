import AppKit
import LucentCore
import SwiftUI

struct SidePreviewPanelView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject private var workspace: WorkspaceStore

    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        self._workspace = ObservedObject(wrappedValue: viewModel.workspace)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            let visible = viewModel.activePaneState.visibleEntries
            let currentIdx = viewModel.selectedEntry.flatMap { sel in visible.firstIndex(where: { $0.id == sel.id }) }
            HStack(spacing: 6) {
                Text("侧边实时预览").font(.subheadline.weight(.bold)).lineLimit(1)
                Spacer(minLength: 4)
                if let currentIdx, visible.count > 1 {
                    HStack(spacing: 2) {
                        Button { _ = viewModel.stepWorkspaceSelection(by: -1) } label: {
                            Image(systemName: "chevron.left").font(.system(size: 10, weight: .bold))
                                .frame(width: 20, height: 20).background(LiquidColors.pillSurface, in: Circle())
                        }
                        .buttonStyle(.plain).help("上一项 (← / ↑)")
                        Text("\(currentIdx + 1)/\(visible.count)")
                            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary).padding(.horizontal, 3)
                        Button { _ = viewModel.stepWorkspaceSelection(by: 1) } label: {
                            Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                                .frame(width: 20, height: 20).background(LiquidColors.pillSurface, in: Circle())
                        }
                        .buttonStyle(.plain).help("下一项 (→ / ↓)")
                    }
                }
                if let entry = viewModel.selectedEntry {
                    Text(entry.mediaKind.badgeTitle)
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                Button {
                    viewModel.showWorkspacePreview = false
                } label: {
                    Image(systemName: "sidebar.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(LiquidColors.textSecondary)
                        .frame(width: 24, height: 24)
                        .background(LiquidColors.pillSurface, in: Circle())
                }
                .buttonStyle(.plain)
                .help("收起右侧预览栏")
            }

            SideLivePreviewCard(previewState: viewModel.previewState)
                .frame(maxWidth: .infinity, minHeight: 220, maxHeight: .infinity, alignment: .center)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    if let entry = viewModel.selectedEntry {
                        viewModel.openEntry(entry, in: viewModel.activePane)
                    }
                }
                .onTapGesture {
                    guard let entry = viewModel.selectedEntry else { return }
                    if [.image, .markdown, .text].contains(entry.mediaKind) {
                        viewModel.openEntry(entry, in: viewModel.activePane)
                    }
                }

            if let entry = viewModel.selectedEntry {
                entryMetadataCard(entry)
                if !viewModel.ocrResultText.isEmpty || !viewModel.barcodeResults.isEmpty {
                    visionResultCard
                }
                quickActionsRow(entry)
            }
        }
        .padding(12)
        .liquidGlassCard(cornerRadius: LiquidRadii.bento)
    }

    @ViewBuilder
    private func entryMetadataCard(_ entry: FileEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(entry.name).font(.callout.weight(.semibold)).lineLimit(2)
            MetadataLine(label: "大小", value: entry.formattedSize)
            MetadataLine(label: "修改时间", value: entry.formattedDate)
            if !entry.tags.isEmpty {
                MetadataLine(label: "Finder 标签", value: entry.tags.joined(separator: ", "))
            }
            if !entry.isDirectory {
                HStack {
                    Text("SHA-256").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if viewModel.isComputingSHA256 {
                        ProgressView().controlSize(.small)
                    } else if let hash = viewModel.computedSHA256 {
                        Text(String(hash.prefix(16)) + "…")
                            .font(.caption2.monospaced())
                            .help(hash)
                    } else {
                        Button("计算校验") { viewModel.computeSHA256ForSelection() }
                            .buttonStyle(GlassPillButtonStyle())
                    }
                }
            }
        }
        .padding(10)
        .liquidGlassCard(cornerRadius: LiquidRadii.row, solidReadable: true)
    }

    @ViewBuilder
    private var visionResultCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("识别结果").font(.caption.weight(.semibold))
                Spacer()
                Button("复制") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(viewModel.ocrResultText, forType: .string)
                }
                .buttonStyle(GlassPillButtonStyle())
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    if !viewModel.ocrResultText.isEmpty {
                        Text(viewModel.ocrResultText)
                            .font(.caption)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    if !viewModel.barcodeResults.isEmpty {
                        Text("条码: \(viewModel.barcodeResults.joined(separator: ", "))")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxHeight: 96)
        }
        .padding(8)
        .liquidGlassCard(cornerRadius: LiquidRadii.row, solidReadable: true)
    }

    @ViewBuilder
    private func quickActionsRow(_ entry: FileEntry) -> some View {
        let siblingsImages = viewModel.activePaneState.visibleEntries.filter { $0.mediaKind == .image }.map(\.url)
        let siblingsVideos = viewModel.activePaneState.visibleEntries.filter { $0.mediaKind == .video }.map(\.url)
        let siblingsAudios = viewModel.activePaneState.visibleEntries.filter { $0.mediaKind == .audio }.map(\.url)
        let siblingsDocs = viewModel.activePaneState.visibleEntries.filter { $0.mediaKind == .markdown || $0.mediaKind == .text }.map(\.url)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if entry.mediaKind == .image {
                    Button("大图查看") { viewModel.openRoute(.imageViewer(entry.url, siblingsImages, false)) }
                        .buttonStyle(GlassPillButtonStyle(prominent: true))
                    Button("看图置顶") { viewModel.openRoute(.imageViewer(entry.url, siblingsImages, true)) }
                        .buttonStyle(GlassPillButtonStyle())
                    Button("贴图置顶") { PinWindowController.shared.pinImage(at: entry.url) }
                        .buttonStyle(GlassPillButtonStyle())
                } else if entry.mediaKind == .video {
                    Button("独立窗口播放") {
                        PreviewPlaybackRegistry.shared.pauseAll()
                        viewModel.openRoute(.videoPlayer(entry.url, siblingsVideos, false))
                    }
                    .buttonStyle(GlassPillButtonStyle(prominent: true))
                    Button("视频置顶") {
                        PreviewPlaybackRegistry.shared.pauseAll()
                        viewModel.openRoute(.videoPlayer(entry.url, siblingsVideos, true))
                    }
                    .buttonStyle(GlassPillButtonStyle())
                    Button("外部") { AppViewModel.openExternalMedia(entry.url) }
                        .buttonStyle(GlassPillButtonStyle())
                        .help("优先使用 IINA / 默认外部播放器打开")
                    Button("Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
                        .buttonStyle(GlassPillButtonStyle())
                } else if entry.mediaKind == .audio {
                    Button("独立窗口播放") {
                        PreviewPlaybackRegistry.shared.pauseAll()
                        viewModel.openRoute(.videoPlayer(entry.url, siblingsAudios, false))
                    }
                    .buttonStyle(GlassPillButtonStyle(prominent: true))
                    Button("外部打开") {
                        PreviewPlaybackRegistry.shared.pauseAll()
                        NSWorkspace.shared.open(entry.url)
                    }
                    .buttonStyle(GlassPillButtonStyle())
                    Button("Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
                        .buttonStyle(GlassPillButtonStyle())
                } else if entry.mediaKind == .markdown || entry.mediaKind == .text {
                    Button("独立窗口阅读") { viewModel.openRoute(.documentReader(entry.url, siblingsDocs)) }
                        .buttonStyle(GlassPillButtonStyle(prominent: true))
                    Button("Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
                        .buttonStyle(GlassPillButtonStyle())
                } else {
                    Button("Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
                        .buttonStyle(GlassPillButtonStyle())
                }
            }
            if entry.mediaKind == .image {
                HStack(spacing: 6) {
                    Button("OCR 识字") { viewModel.analyzeImageWithVision(at: entry.url) }
                        .buttonStyle(GlassPillButtonStyle())
                    Button("主体抠图") { viewModel.liftSubject(at: entry.url) }
                        .buttonStyle(GlassPillButtonStyle())
                    Button("Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
                        .buttonStyle(GlassPillButtonStyle())
                }
            }
        }
    }
}

private struct MetadataLine: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.caption.monospacedDigit()).lineLimit(1)
        }
    }
}
