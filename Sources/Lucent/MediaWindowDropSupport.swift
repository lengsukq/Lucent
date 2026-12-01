import AppKit
import LucentCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum MediaDropExtractor {
    static let videoAndAudioKinds: Set<PreviewMediaKind> = [.video, .audio]
    static let imageKinds: Set<PreviewMediaKind> = [.image]
    static let documentKinds: Set<PreviewMediaKind> = [.markdown, .text]

    static func extractURLs(from draggingInfo: NSDraggingInfo, allowedKinds: Set<PreviewMediaKind>) -> [URL] {
        let pb = draggingInfo.draggingPasteboard
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let rawURLs = pb.readObjects(forClasses: [NSURL.self], options: options) as? [URL] else {
            return []
        }
        return filterValidURLs(rawURLs, allowedKinds: allowedKinds)
    }

    static func extractURLs(from providers: [NSItemProvider], allowedKinds: Set<PreviewMediaKind>) async -> [URL] {
        var collected: [URL] = []
        for provider in providers {
            guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { continue }
            if let url = await loadFileURL(from: provider) {
                collected.append(url)
            }
        }
        return filterValidURLs(collected, allowedKinds: allowedKinds)
    }

    private static func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else if let str = item as? String, let url = URL(string: str) {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    static func filterValidURLs(_ urls: [URL], allowedKinds: Set<PreviewMediaKind>) -> [URL] {
        var seen = Set<URL>()
        var matched: [URL] = []
        for raw in urls where raw.isFileURL {
            let std = raw.standardizedFileURL
            let isDir = (try? std.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard !isDir, allowedKinds.contains(MediaClassifier.classify(url: std, isDirectory: false)) else { continue }
            if seen.insert(std).inserted {
                matched.append(std)
            }
        }
        return matched
    }
}

@MainActor
final class MediaDropTargetState: ObservableObject {
    @Published var isTargeted: Bool = false
}

struct MediaDropOverlayBanner: View {
    let symbol: String
    let message: String

    var body: some View {
        ZStack {
            Color.cyan.opacity(0.08)
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.cyan.opacity(0.85), style: StrokeStyle(lineWidth: 2.2, dash: [8, 5]))
                .padding(10)
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.cyan)
                Text(message)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(Color.black.opacity(0.78), in: Capsule())
            .overlay { Capsule().strokeBorder(Color.cyan.opacity(0.55), lineWidth: 0.9) }
            .shadow(color: .black.opacity(0.32), radius: 10, y: 3)
        }
        .allowsHitTesting(false)
    }
}

extension View {
    func mediaFileDropTarget(
        allowedKinds: Set<PreviewMediaKind>,
        symbol: String,
        message: String,
        externalHighlight: Bool = false,
        onDropURLs: @escaping ([URL]) -> Void
    ) -> some View {
        modifier(MediaFileDropModifier(
            allowedKinds: allowedKinds,
            symbol: symbol,
            message: message,
            externalHighlight: externalHighlight,
            onDropURLs: onDropURLs
        ))
    }
}

private struct MediaFileDropModifier: ViewModifier {
    let allowedKinds: Set<PreviewMediaKind>
    let symbol: String
    let message: String
    let externalHighlight: Bool
    let onDropURLs: ([URL]) -> Void
    @StateObject private var state = MediaDropTargetState()

    func body(content: Content) -> some View {
        content
            .overlay {
                if state.isTargeted || externalHighlight {
                    MediaDropOverlayBanner(symbol: symbol, message: message)
                        .transition(.opacity)
                }
            }
            .onDrop(of: [UTType.fileURL], isTargeted: $state.isTargeted) { providers in
                Task { @MainActor in
                    let urls = await MediaDropExtractor.extractURLs(from: providers, allowedKinds: allowedKinds)
                    if !urls.isEmpty {
                        onDropURLs(urls)
                    }
                }
                return true
            }
    }
}
