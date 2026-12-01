import AppKit
import Foundation
import LucentCore

private final class SidePreviewImageBox: NSObject, @unchecked Sendable {
    let cgImage: CGImage
    let dimensions: CGSize?

    init(cgImage: CGImage, dimensions: CGSize?) {
        self.cgImage = cgImage
        self.dimensions = dimensions
    }
}

@MainActor
enum WorkspaceSidePreviewCache {
    private static let cache: NSCache<NSURL, SidePreviewImageBox> = {
        let c = NSCache<NSURL, SidePreviewImageBox>()
        c.countLimit = 24
        c.totalCostLimit = 24 * 1024 * 1024
        return c
    }()

    fileprivate static func image(for url: URL) -> SidePreviewImageBox? {
        cache.object(forKey: url as NSURL)
    }

    fileprivate static func store(_ box: SidePreviewImageBox, for url: URL, cost: Int) {
        cache.setObject(box, forKey: url as NSURL, cost: max(1, cost))
    }

    static func clearAll() {
        cache.removeAllObjects()
    }
}

extension AppViewModel {
    func startPreview(for entry: FileEntry) {
        runtime.previewTask?.cancel(); runtime.hashTask?.cancel()
        computedSHA256 = nil; isComputingSHA256 = false; ocrResultText = ""; barcodeResults = []
        if entry.mediaKind == .image, let cached = WorkspaceSidePreviewCache.image(for: entry.url) {
            previewState = .image(entry, cached.cgImage, cached.dimensions)
            preloadNeighborSideImages(around: entry)
            return
        }
        if entry.mediaKind == .video || entry.mediaKind == .audio {
            previewState = .videoOrAudio(entry)
            return
        }
        if entry.mediaKind == .pdf {
            previewState = .pdf(entry)
            return
        }
        let targetID = entry.id
        runtime.previewTask = Task {
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled else { return }
            if (entry.mediaKind == .image || entry.mediaKind == .markdown || entry.mediaKind == .text),
               self.selectedEntry?.id == targetID {
                self.previewState = .loading(entry)
            }
            switch entry.mediaKind {
            case .image:
                let loaded = await Task.detached(priority: .userInitiated) {
                    (MediaClassifier.makeThumbnail(at: entry.url), MediaClassifier.readImageDimensions(at: entry.url))
                }.value
                guard !Task.isCancelled else { return }
                if let cg = loaded.0 {
                    WorkspaceSidePreviewCache.store(
                        SidePreviewImageBox(cgImage: cg, dimensions: loaded.1),
                        for: entry.url,
                        cost: max(1, cg.bytesPerRow * cg.height)
                    )
                    previewState = .image(entry, cg, loaded.1)
                    preloadNeighborSideImages(around: entry)
                } else {
                    previewState = .folderOrGeneric(entry)
                }
            case .video, .audio: previewState = .videoOrAudio(entry)
            case .pdf: previewState = .pdf(entry)
            case .markdown:
                let loaded = await Task.detached(priority: .userInitiated) {
                    let doc = MediaClassifier.loadDocumentText(at: entry.url, maxBytes: 32_768)
                    let parsed = MarkdownDocumentParser.parse(doc.text)
                    return (parsed, doc.isTruncated)
                }.value
                guard !Task.isCancelled else { return }
                previewState = .markdown(entry, loaded.0, loaded.1)
            case .text:
                let loaded = await Task.detached(priority: .userInitiated) { MediaClassifier.loadTextPreview(at: entry.url) }.value
                guard !Task.isCancelled else { return }
                previewState = .text(entry, loaded.text, loaded.isTruncated)
            case .folder, .archive, .other: previewState = .folderOrGeneric(entry)
            }
        }
    }

    private func preloadNeighborSideImages(around entry: FileEntry) {
        let visible = activePaneState.visibleEntries
        guard let idx = visible.firstIndex(where: { $0.id == entry.id }) else { return }
        for offset in [1, -1] {
            let nIdx = idx + offset
            guard nIdx >= 0 && nIdx < visible.count else { continue }
            let neighbor = visible[nIdx]
            guard neighbor.mediaKind == .image,
                  WorkspaceSidePreviewCache.image(for: neighbor.url) == nil else { continue }
            let url = neighbor.url
            Task.detached(priority: .utility) {
                guard let cg = MediaClassifier.makeThumbnail(at: url) else { return }
                let dims = MediaClassifier.readImageDimensions(at: url)
                await MainActor.run {
                    WorkspaceSidePreviewCache.store(
                        SidePreviewImageBox(cgImage: cg, dimensions: dims),
                        for: url,
                        cost: max(1, cg.bytesPerRow * cg.height)
                    )
                }
            }
        }
    }

    func computeSHA256ForSelection() {
        guard let entry = selectedEntry, !entry.isDirectory else { return }
        runtime.hashTask?.cancel(); isComputingSHA256 = true; computedSHA256 = nil
        let targetURL = entry.url
        runtime.hashTask = Task {
            let result = await Task.detached(priority: .utility) { try? DirectoryScanner.computeSHA256(for: targetURL) }.value
            guard !Task.isCancelled else { return }
            isComputingSHA256 = false; computedSHA256 = result ?? "计算失败"
        }
    }
}
