import AppKit
import LucentCore
import SwiftUI

@MainActor
final class ImageViewerState: ObservableObject {
    @Published var zoomMode: ZoomMode = .fit
    @Published var scale: CGFloat = 1.0
    @Published var panOffset: CGSize = .zero
    @Published var currentURL: URL?
    @Published var playlistURLs: [URL] = []
    @Published var loadedImage: NSImage?
    @Published var pixelSize: CGSize?
    @Published var isLoading: Bool = false
    @Published var hasFailedLoad: Bool = false
    @Published var isHoveringCanvas: Bool = false
    @Published var quarterTurns: Int = 0
    @Published var toastText: String?
    var onTitleChange: ((String) -> Void)?

    private var toastTask: Task<Void, Never>?
    private var imageLoadTask: Task<Void, Never>?
    private var loadingSpinnerTask: Task<Void, Never>?
    private var siblingScanTask: Task<Void, Never>?

    enum ZoomMode: Equatable {
        case fit
        case manual
    }

    func configure(initialURL: URL, providedSiblings: [URL]) {
        let canonical = initialURL.standardizedFileURL
        let cleanProvided = deduplicateStandardized(providedSiblings, ensuring: canonical)
        if cleanProvided.count > 1 {
            playlistURLs = cleanProvided
        } else {
            playlistURLs = [canonical]
            siblingScanTask?.cancel()
            siblingScanTask = Task { [weak self] in
                let scanned = await Task.detached(priority: .utility) {
                    MediaClassifier.siblingMediaURLs(around: canonical, matching: [.image])
                }.value
                guard !Task.isCancelled, let self else { return }
                let ordered = self.deduplicateStandardized(scanned, ensuring: canonical)
                guard ordered.count > 1 else { return }
                self.playlistURLs = ordered
                if let active = self.currentURL, let idx = ordered.firstIndex(of: active) {
                    ImageViewerDecodedCache.shared.preloadNeighbors(around: idx, in: ordered)
                }
            }
        }
        selectImage(at: canonical)
    }

    func selectImage(at url: URL) {
        let target = url.standardizedFileURL
        currentURL = target
        zoomMode = .fit
        scale = 1.0
        panOffset = .zero
        quarterTurns = 0
        onTitleChange?(target.lastPathComponent)
        imageLoadTask?.cancel()
        loadingSpinnerTask?.cancel()

        if let cached = ImageViewerDecodedCache.shared.cachedFullImage(for: target) {
            loadedImage = cached.image
            pixelSize = cached.pixelSize
            isLoading = false
            hasFailedLoad = false
            if let idx = playlistURLs.firstIndex(of: target) {
                ImageViewerDecodedCache.shared.preloadNeighbors(around: idx, in: playlistURLs)
            }
            return
        }

        isLoading = false
        hasFailedLoad = false
        loadingSpinnerTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(95))
            guard !Task.isCancelled, let self, self.currentURL == target else { return }
            self.isLoading = true
        }
        imageLoadTask = Task { [weak self] in
            let result = await ImageViewerDecodedCache.shared.loadFullImage(at: target)
            guard !Task.isCancelled, let self, self.currentURL == target else { return }
            self.loadingSpinnerTask?.cancel()
            self.isLoading = false
            self.loadedImage = result.image
            self.pixelSize = result.pixelSize
            self.hasFailedLoad = (result.image == nil)
            if let idx = self.playlistURLs.firstIndex(of: target) {
                ImageViewerDecodedCache.shared.preloadNeighbors(around: idx, in: self.playlistURLs)
            }
        }
    }

    private func deduplicateStandardized(_ urls: [URL], ensuring anchor: URL) -> [URL] {
        var seen = Set<URL>()
        var result: [URL] = []
        for raw in urls {
            let clean = raw.standardizedFileURL
            if seen.insert(clean).inserted {
                result.append(clean)
            }
        }
        if seen.insert(anchor).inserted {
            result.insert(anchor, at: 0)
        }
        return result
    }

    func step(by delta: Int, fallback: URL) {
        guard playlistURLs.count > 1 else { return }
        let active = currentURL ?? fallback
        let idx = playlistURLs.firstIndex(of: active) ?? 0
        let next = (idx + delta + playlistURLs.count) % playlistURLs.count
        selectImage(at: playlistURLs[next])
    }

    func jumpToEdge(first: Bool) {
        guard let target = first ? playlistURLs.first : playlistURLs.last else { return }
        selectImage(at: target)
    }

    func stop() {
        imageLoadTask?.cancel(); imageLoadTask = nil
        loadingSpinnerTask?.cancel(); loadingSpinnerTask = nil
        siblingScanTask?.cancel(); siblingScanTask = nil
        toastTask?.cancel(); toastTask = nil
    }

    func fitToWindow() {
        zoomMode = .fit; scale = 1.0; panOffset = .zero
    }

    func setActualSize(fitBaseScale: CGFloat) {
        zoomMode = .manual
        let ratio = fitBaseScale > 0.01 ? (1.0 / fitBaseScale) : 1.0
        scale = min(max(ratio, 0.25), 6.0)
        panOffset = .zero
    }

    func adjustScale(by factor: CGFloat) {
        zoomMode = .manual
        let next = min(max(scale * factor, 0.25), 6.0)
        scale = next
        if next <= 1.01 { panOffset = .zero }
    }

    func toggleDoubleClickZoom() {
        if zoomMode == .fit && abs(scale - 1.0) < 0.02 {
            zoomMode = .manual; scale = 2.0
        } else {
            fitToWindow()
        }
    }

    func copyImage(at url: URL, fallbackImage: NSImage?) {
        var copied = ScreenshotCompositor.copyImageFileToPasteboard(at: url)
        if !copied, let fallbackImage {
            let pb = NSPasteboard.general
            pb.clearContents()
            copied = pb.writeObjects([fallbackImage])
        }
        if copied { showToast(L10n.pick("已复制图片", "Copied")) }
    }

    func showToast(_ text: String) {
        toastText = text
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1050))
            guard !Task.isCancelled, let self, self.toastText == text else { return }
            self.toastText = nil
        }
    }

    func rotate(by quarterStep: Int) {
        quarterTurns = ((quarterTurns + quarterStep) % 4 + 4) % 4
        zoomMode = .fit
        scale = 1.0
        panOffset = .zero
        showToast(L10n.pick("已旋转 \(quarterTurns * 90)°", "Rotated \(quarterTurns * 90)°"))
    }

    func runCurrentOCR(fallback: URL) {
        let target = (currentURL ?? fallback).standardizedFileURL
        showToast(L10n.pick("正在识字…", "Recognizing text…"))
        Task { [weak self] in
            do {
                let analysis = try await Task.detached(priority: .userInitiated) {
                    try VisionService.analyzeTextAndBarcodes(at: target)
                }.value
                guard !Task.isCancelled else { return }
                OCRResultWindowController.shared.present(imageURL: target, analysis: analysis)
                let msg = (analysis.recognizedText.isEmpty && analysis.barcodes.isEmpty)
                    ? L10n.pick("未识别到文本或条码", "No text or barcode found")
                    : L10n.pick("识字完成 · 已复制到剪贴板", "OCR ready & copied")
                self?.showToast(msg)
            } catch {
                self?.showToast(L10n.pick("OCR 识字失败", "OCR failed"))
            }
        }
    }

    func trashCurrentAndAdvance(fallback: URL, onEmpty: @escaping () -> Void) {
        let target = (currentURL ?? fallback).standardizedFileURL
        let removedIndex = playlistURLs.firstIndex(of: target) ?? 0
        Task { [weak self] in
            do {
                _ = try await Task.detached(priority: .userInitiated) {
                    try WorkspaceFileOperations.trashItems([target])
                }.value
                guard let self else { return }
                ImageViewerDecodedCache.shared.invalidate(url: target)
                var nextList = self.playlistURLs
                nextList.removeAll { $0 == target }
                self.playlistURLs = nextList
                guard !nextList.isEmpty else {
                    onEmpty()
                    return
                }
                let nextIdx = min(removedIndex, nextList.count - 1)
                self.selectImage(at: nextList[nextIdx])
                self.showToast(L10n.pick("已移入废纸篓", "Moved to Trash"))
            } catch let err as LucentError {
                self?.showToast(err.diagnostic.reason)
            } catch {
                self?.showToast(L10n.pick("无法移入废纸篓：\(error.localizedDescription)", "Cannot move to Trash"))
            }
        }
    }
}
