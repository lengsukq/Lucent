import AppKit
import LucentCore
import SwiftUI

@MainActor
extension MenuBarAndWindowCoordinator {
    func openMediaRoute(_ route: WindowRoute) {
        switch route {
        case .documentReader(let url, let siblings):
            let key = "doc:\(url.standardizedFileURL.path)"
            presentMediaSlotWindow(
                key: key,
                title: "文档阅读 · \(url.lastPathComponent)",
                size: NSSize(width: 920, height: 660),
                slotKind: .document,
                darkCinema: false,
                pinOnTop: false
            ) {
                DocumentReaderWindowView(
                    initialURL: url,
                    siblingURLs: siblings,
                    windowKey: key,
                    onTitleChange: { [weak self] fileName in
                        self?.updateWindowTitle(key: key, title: "文档阅读 · \(fileName)")
                    }
                ) { [weak self] in
                    self?.closeAnimated(key: key)
                }
            }
        case .imageViewer(let url, let siblings, let pinOnTop):
            let key = "img:\(url.standardizedFileURL.path)"
            presentMediaSlotWindow(
                key: key,
                title: "只读看图 · \(url.lastPathComponent)",
                size: NSSize(width: 920, height: 660),
                slotKind: .document,
                darkCinema: false,
                pinOnTop: pinOnTop
            ) {
                ReadOnlyImageViewerSheet(
                    initialURL: url,
                    siblingURLs: siblings,
                    windowKey: key,
                    onTitleChange: { [weak self] fileName in
                        self?.updateWindowTitle(key: key, title: "只读看图 · \(fileName)")
                    }
                ) { [weak self] in
                    self?.closeAnimated(key: key)
                }
            }
        case .videoPlayer(let url, let siblings, let pinOnTop):
            let key = "video:\(url.standardizedFileURL.path)"
            presentMediaSlotWindow(
                key: key,
                title: "影院播片 · \(url.lastPathComponent)",
                size: NSSize(width: 1080, height: 660),
                slotKind: .video,
                darkCinema: true,
                pinOnTop: pinOnTop
            ) {
                CinemaVideoPlayerSheet(
                    initialURL: url,
                    siblingURLs: siblings,
                    windowKey: key,
                    onTitleChange: { [weak self] fileName in
                        self?.updateWindowTitle(key: key, title: "影院播片 · \(fileName)")
                    }
                ) { [weak self] in
                    self?.closeAnimated(key: key)
                }
            }
        default:
            break
        }
    }

    func updateWindowTitle(key: String, title: String) {
        windowBaseTitles[key] = title
        windows[key]?.title = L10n.translate(title)
    }

    func closeAnimated(key: String) {
        if let win = windows[key] {
            WindowMotionAnimator.closeWindowAnimated(win)
        }
    }

    enum MediaSlotKind {
        case document
        case video
    }

    private func presentMediaSlotWindow<Content: View>(
        key: String,
        title: String,
        size: NSSize,
        slotKind: MediaSlotKind,
        darkCinema: Bool,
        pinOnTop: Bool,
        @ViewBuilder content: () -> Content
    ) {
        if let existing = windows[key] {
            if pinOnTop {
                WindowLevelStore.shared.setPinned(true, forKey: key)
            }
            if existing.isMiniaturized { existing.deminiaturize(nil) }
            syncDockPolicy()
            if !existing.isVisible {
                WindowMotionAnimator.present(existing, style: .standardWindow, makeKey: true)
            } else {
                existing.makeKeyAndOrderFront(nil)
            }
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        switch slotKind {
        case .document:
            docWindowOrder.append(key)
            while docWindowOrder.count > 6 {
                let evicted = docWindowOrder.removeFirst()
                windows[evicted]?.close()
            }
        case .video:
            videoWindowOrder.append(key)
            while videoWindowOrder.count > 8 {
                let evicted = videoWindowOrder.removeFirst()
                windows[evicted]?.close()
            }
        }

        let cascadeCount = windows.values.filter(\.isVisible).count
        presentWindow(
            key: key,
            title: title,
            size: size,
            cascadeStep: cascadeCount,
            darkCinema: darkCinema,
            pinOnTop: pinOnTop,
            activateApp: true,
            content: content
        )
    }
}
