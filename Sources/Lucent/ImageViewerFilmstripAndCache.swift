import AppKit
import LucentCore
import SwiftUI

final class CachedDecodedImageBox: NSObject {
    let image: NSImage
    let pixelSize: CGSize?

    init(image: NSImage, pixelSize: CGSize?) {
        self.image = image
        self.pixelSize = pixelSize
    }
}

@MainActor
final class ImageViewerDecodedCache {
    static let shared = ImageViewerDecodedCache()

    private let fullCache: NSCache<NSURL, CachedDecodedImageBox> = {
        let c = NSCache<NSURL, CachedDecodedImageBox>()
        c.countLimit = 8
        c.totalCostLimit = 96 * 1024 * 1024
        return c
    }()

    private let thumbCache: NSCache<NSURL, NSImage> = {
        let c = NSCache<NSURL, NSImage>()
        c.countLimit = 100
        c.totalCostLimit = 12 * 1024 * 1024
        return c
    }()

    private var preloadTask: Task<Void, Never>?

    func cachedFullImage(for url: URL) -> (image: NSImage, pixelSize: CGSize?)? {
        guard let box = fullCache.object(forKey: url as NSURL) else { return nil }
        return (box.image, box.pixelSize)
    }

    func loadFullImage(at url: URL) async -> (image: NSImage?, pixelSize: CGSize?) {
        if let hit = cachedFullImage(for: url) {
            return (hit.image, hit.pixelSize)
        }
        let decoded = await Task.detached(priority: .userInitiated) { () -> (NSImage?, CGSize?) in
            let px = MediaClassifier.readImageDimensions(at: url)
            let img = NSImage(contentsOf: url)
            return (img, px)
        }.value
        guard let img = decoded.0 else {
            return (nil, decoded.1)
        }
        let px = decoded.1
        let estPixels = Int((px?.width ?? img.size.width) * (px?.height ?? img.size.height))
        let cost = max(1, estPixels * 4)
        fullCache.setObject(CachedDecodedImageBox(image: img, pixelSize: px), forKey: url as NSURL, cost: cost)
        return (img, px)
    }

    func preloadNeighbors(around index: Int, in urls: [URL]) {
        preloadTask?.cancel()
        guard urls.count > 1 else { return }
        var fullTargets: [URL] = []
        var thumbTargets: [URL] = []
        for delta in [1, -1, 2, -2, 3, -3, 4, -4] {
            let targetIdx = (index + delta + urls.count) % urls.count
            guard targetIdx != index else { continue }
            let targetURL = urls[targetIdx]
            if abs(delta) <= 2 && !fullTargets.contains(targetURL) {
                fullTargets.append(targetURL)
            }
            if !thumbTargets.contains(targetURL) {
                thumbTargets.append(targetURL)
            }
        }

        preloadTask = Task { [weak self] in
            for target in fullTargets {
                guard !Task.isCancelled else { return }
                if self?.cachedFullImage(for: target) == nil {
                    _ = await self?.loadFullImage(at: target)
                }
            }
            for target in thumbTargets {
                guard !Task.isCancelled else { return }
                if self?.cachedThumb(for: target) == nil {
                    _ = await self?.loadThumb(at: target)
                }
            }
        }
    }

    func cachedThumb(for url: URL) -> NSImage? {
        thumbCache.object(forKey: url as NSURL)
    }

    func invalidate(url: URL) {
        let std = url.standardizedFileURL as NSURL
        fullCache.removeObject(forKey: std)
        thumbCache.removeObject(forKey: std)
    }

    func clearAll() {
        preloadTask?.cancel()
        preloadTask = nil
        fullCache.removeAllObjects()
        thumbCache.removeAllObjects()
    }

    func loadThumb(at url: URL) async -> NSImage? {
        if let hit = cachedThumb(for: url) { return hit }
        let cg = await Task.detached(priority: .utility) {
            MediaClassifier.makeThumbnail(at: url, maxPixelSize: 120)
        }.value
        guard let cg else { return nil }
        let img = NSImage(cgImage: cg, size: .zero)
        thumbCache.setObject(img, forKey: url as NSURL, cost: max(1, cg.bytesPerRow * cg.height))
        return img
    }
}

struct ImageViewerEdgeArrowButton: View {
    let symbol: String
    let helpText: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 52)
                .background(Color.black.opacity(0.46), in: Capsule(style: .continuous))
                .overlay { Capsule(style: .continuous).strokeBorder(.white.opacity(0.24), lineWidth: 0.8) }
                .shadow(color: .black.opacity(0.22), radius: 8, y: 2)
        }
        .buttonStyle(.plain)
        .help(helpText)
    }
}

struct ImageViewerFilmstripBar: View {
    let urls: [URL]
    let activeURL: URL
    let onSelect: (URL) -> Void
    let onStep: (Int) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button { onStep(-1) } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 26, height: 46)
                    .background(LiquidColors.pillSurface.opacity(0.75), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("上一张 (←)")

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 6) {
                        ForEach(urls, id: \.self) { url in
                            let isActive = url == activeURL
                            Button { onSelect(url) } label: {
                                FilmstripThumbTile(url: url, isActive: isActive)
                            }
                            .buttonStyle(.plain)
                            .help(url.lastPathComponent)
                            .id(url)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                    .background(FilmstripHorizontalScrollBridge())
                }
                .onAppear {
                    centerStrip(proxy: proxy, animated: false)
                }
                .onChange(of: urls.count) { _, _ in
                    centerStrip(proxy: proxy, animated: false)
                }
                .onChange(of: activeURL) { _, nextURL in
                    withAnimation(.easeOut(duration: 0.16)) {
                        proxy.scrollTo(nextURL, anchor: .center)
                    }
                }
            }

            Button { onStep(1) } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 26, height: 46)
                    .background(LiquidColors.pillSurface.opacity(0.75), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("下一张 (→)")
        }
        .padding(.horizontal, 8)
        .frame(height: 62)
        .liquidGlassCard(cornerRadius: LiquidRadii.bento)
    }

    private func centerStrip(proxy: ScrollViewProxy, animated: Bool) {
        let target = activeURL
        DispatchQueue.main.async {
            if animated {
                withAnimation(.easeOut(duration: 0.16)) {
                    proxy.scrollTo(target, anchor: .center)
                }
            } else {
                proxy.scrollTo(target, anchor: .center)
            }
        }
    }
}

@MainActor
private final class FilmstripThumbLoader: ObservableObject {
    @Published var thumb: NSImage?
}

private struct FilmstripThumbTile: View {
    let url: URL
    let isActive: Bool
    @StateObject private var loader = FilmstripThumbLoader()

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(LiquidColors.pillSurface.opacity(0.75))
            if let thumb = loader.thumb {
                Image(nsImage: thumb)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "photo")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 46, height: 46)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(isActive ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: isActive ? 2.0 : 0.7)
        }
        .scaleEffect(isActive ? 1.04 : 0.96)
        .animation(.easeOut(duration: 0.14), value: isActive)
        .task(id: url) {
            if let cached = ImageViewerDecodedCache.shared.cachedThumb(for: url) {
                loader.thumb = cached
                return
            }
            let loaded = await ImageViewerDecodedCache.shared.loadThumb(at: url)
            if !Task.isCancelled {
                loader.thumb = loaded
            }
        }
    }
}
