import AppKit
import LucentCore
import SwiftUI

struct ReadOnlyImageViewerSheet: View {
    let initialURL: URL
    let siblingURLs: [URL]
    let windowKey: String
    var onTitleChange: ((String) -> Void)? = nil
    let onClose: () -> Void
    @StateObject private var state = ImageViewerState()
    @StateObject private var dropUI = MediaDropTargetState()

    private var activeURL: URL { state.currentURL ?? initialURL.standardizedFileURL }

    var body: some View {
        let list = state.playlistURLs
        let indexText = list.count <= 1 ? nil : "\((list.firstIndex(of: activeURL) ?? 0) + 1) / \(list.count)"

        SecondaryWindowScaffold(
            title: "只读看图",
            subtitle: indexText,
            symbol: "photo.on.rectangle.angled",
            pinWindowKey: windowKey
        ) {
            VStack(spacing: 8) {
                toolbarCard(listCount: list.count)
                canvasArea(listCount: list.count)
                if list.count > 1 {
                    ImageViewerFilmstripBar(
                        urls: list,
                        activeURL: activeURL,
                        onSelect: { selected in state.selectImage(at: selected) },
                        onStep: { delta in state.step(by: delta, fallback: initialURL) }
                    )
                }
            }
        }
        .frame(minWidth: 780, minHeight: 560)
        .mediaFileDropTarget(
            allowedKinds: MediaDropExtractor.imageKinds,
            symbol: "photo.fill",
            message: "松手立即看图",
            externalHighlight: dropUI.isTargeted
        ) { urls in
            if let first = urls.first {
                state.configure(initialURL: first, providedSiblings: urls.count > 1 ? urls : [])
            }
        }
        .onAppear {
            state.onTitleChange = onTitleChange
            state.configure(initialURL: initialURL, providedSiblings: siblingURLs)
        }
        .onDisappear { state.stop() }
    }

    private func toolbarCard(listCount: Int) -> some View {
        HStack(alignment: .center, spacing: 8) {
            SquircleBadge(symbol: "photo.fill", topColor: .pink, bottomColor: .purple, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(activeURL.lastPathComponent).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                if let px = state.pixelSize {
                    Text("\(Int(px.width)) × \(Int(px.height)) px")
                        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Text(state.zoomMode == .fit ? L10n.pick("适应", "Fit") : "\(Int(round(state.scale * 100)))%")
                .font(.caption2.monospacedDigit().weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(LiquidColors.pillSurface, in: Capsule())

            Spacer(minLength: 6)

            if listCount > 1 {
                Button { state.step(by: -1, fallback: initialURL) } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(GlassPillButtonStyle()).help("上一张 (←)")
                Button { state.step(by: 1, fallback: initialURL) } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(GlassPillButtonStyle()).help("下一张 (→)")
            }
            Button { state.adjustScale(by: 0.8) } label: { Image(systemName: "minus.magnifyingglass") }
                .buttonStyle(GlassPillButtonStyle()).help("缩小 (-)")
            Button("适应") { state.fitToWindow() }
                .buttonStyle(GlassPillButtonStyle(prominent: state.zoomMode == .fit)).help("适应窗口 (0 / 双击)")
            Button { state.adjustScale(by: 1.25) } label: { Image(systemName: "plus.magnifyingglass") }
                .buttonStyle(GlassPillButtonStyle()).help("放大 (+)")
            Button { state.rotate(by: 1) } label: { Image(systemName: "rotate.right") }
                .buttonStyle(GlassPillButtonStyle()).help("顺时针旋转 90° (R / ⌘R)")
            Button { state.runCurrentOCR(fallback: initialURL) } label: {
                Label("识字", systemImage: "text.viewfinder")
            }
            .buttonStyle(GlassPillButtonStyle()).help("离线 OCR 识字并自动复制")
            Button { state.copyImage(at: activeURL, fallbackImage: state.loadedImage) } label: {
                Label("复制", systemImage: "doc.on.doc")
            }
            .buttonStyle(GlassPillButtonStyle()).help("复制图片 (⌘C)")
            Button { PinWindowController.shared.pinImage(at: activeURL) } label: {
                Label("贴图置顶", systemImage: "pin.fill")
            }
            .buttonStyle(GlassPillButtonStyle(prominent: true))
            Button { state.trashCurrentAndAdvance(fallback: initialURL, onEmpty: onClose) } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(GlassPillButtonStyle()).help("移入系统废纸篓 (⌘⌫)")
            Button { NSWorkspace.shared.activateFileViewerSelecting([activeURL]) } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(GlassPillButtonStyle()).help("在 Finder 中显示")
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .liquidGlassCard(cornerRadius: LiquidRadii.bento)
    }

    private func canvasArea(listCount: Int) -> some View {
        GeometryReader { geo in
            let backingScale = max(1.0, NSScreen.main?.backingScaleFactor ?? 2.0)
            let logicalSize: CGSize = {
                if let px = state.pixelSize, px.width > 0, px.height > 0 {
                    return CGSize(width: px.width / backingScale, height: px.height / backingScale)
                }
                if let ns = state.loadedImage, ns.size.width > 0, ns.size.height > 0 {
                    return ns.size
                }
                return CGSize(width: 400, height: 300)
            }()
            let availW = max(120, geo.size.width - 28)
            let availH = max(120, geo.size.height - 28)
            let oddTurn = !state.quarterTurns.isMultiple(of: 2)
            let fitWidthBase = oddTurn ? logicalSize.height : logicalSize.width
            let fitHeightBase = oddTurn ? logicalSize.width : logicalSize.height
            let fitRatio = min(2.5, min(availW / fitWidthBase, availH / fitHeightBase))
            let drawW = logicalSize.width * fitRatio * state.scale
            let drawH = logicalSize.height * fitRatio * state.scale
            let visualW = oddTurn ? drawH : drawW
            let visualH = oddTurn ? drawW : drawH
            let canPan = state.loadedImage != nil && (visualW > geo.size.width + 4 || visualH > geo.size.height + 4)

            ZStack {
                if let nsImage = state.loadedImage {
                    AnimatedOrStaticImageRepresentable(image: nsImage)
                        .frame(width: drawW, height: drawH)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                        }
                        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
                        .rotationEffect(.degrees(Double(state.quarterTurns) * 90))
                        .offset(state.panOffset)
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .center)
                        .clipped()
                } else if state.isLoading {
                    ProgressView("正在解码图片…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if state.hasFailedLoad {
                    ContentUnavailableView("无法读取图像文件", systemImage: "photo")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                ImageCanvasInteractionOverlay(
                    canPan: canPan,
                    onScrollZoom: { factor in state.adjustScale(by: factor) },
                    onPanDelta: { dx, dy in
                        let maxX = max(0, (visualW - geo.size.width) / 2 + 40)
                        let maxY = max(0, (visualH - geo.size.height) / 2 + 40)
                        state.panOffset = CGSize(
                            width: min(max(state.panOffset.width + dx, -maxX), maxX),
                            height: min(max(state.panOffset.height - dy, -maxY), maxY)
                        )
                    },
                    onDoubleClick: { state.toggleDoubleClickZoom() },
                    onSwipeHorizontal: { delta in state.step(by: delta, fallback: initialURL) },
                    onDropHighlight: { dropUI.isTargeted = $0 },
                    onDropImageURLs: { urls in
                        if let first = urls.first {
                            state.configure(initialURL: first, providedSiblings: urls.count > 1 ? urls : [])
                        }
                    },
                    onKeyCommand: { event in handleViewerKey(event, fitRatio: fitRatio) }
                )

                if listCount > 1 && state.isHoveringCanvas {
                    HStack {
                        ImageViewerEdgeArrowButton(symbol: "chevron.left", helpText: "上一张 (←)") {
                            state.step(by: -1, fallback: initialURL)
                        }
                        Spacer()
                        ImageViewerEdgeArrowButton(symbol: "chevron.right", helpText: "下一张 (→)") {
                            state.step(by: 1, fallback: initialURL)
                        }
                    }
                    .padding(.horizontal, 12)
                    .transition(.opacity)
                }

                if let toast = state.toastText {
                    VStack {
                        PlayerOSDToastView(text: toast).padding(.top, 12)
                        Spacer()
                    }
                }
            }
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.14)) { state.isHoveringCanvas = hovering }
            }
        }
        .liquidGlassCard(cornerRadius: LiquidRadii.bento)
    }

    private func handleViewerKey(_ event: NSEvent, fitRatio: CGFloat) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let ch = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let code = event.keyCode
        if flags.isEmpty && (code == 53 || code == 49) { onClose(); return true }
        if flags.isEmpty && (code == 123 || code == 126) { state.step(by: -1, fallback: initialURL); return true }
        if flags.isEmpty && (code == 124 || code == 125) { state.step(by: 1, fallback: initialURL); return true }
        if flags.isEmpty && code == 115 { state.jumpToEdge(first: true); return true }
        if flags.isEmpty && code == 119 { state.jumpToEdge(first: false); return true }
        if (flags.isEmpty || flags == .command) && (ch == "+" || ch == "=") { state.adjustScale(by: 1.25); return true }
        if (flags.isEmpty || flags == .command) && ch == "-" { state.adjustScale(by: 0.8); return true }
        if (flags.isEmpty || flags == .command) && ch == "0" { state.fitToWindow(); return true }
        if (flags.isEmpty || flags == .command) && ch == "1" { state.setActualSize(fitBaseScale: fitRatio); return true }
        if (flags.isEmpty || flags == .command) && ch == "r" { state.rotate(by: 1); return true }
        if flags == [.command, .shift] && ch == "r" { state.rotate(by: -1); return true }
        if flags == .command && (code == 51 || code == 117) { state.trashCurrentAndAdvance(fallback: initialURL, onEmpty: onClose); return true }
        if flags == .command && ch == "c" { state.copyImage(at: activeURL, fallbackImage: state.loadedImage); return true }
        return false
    }
}
