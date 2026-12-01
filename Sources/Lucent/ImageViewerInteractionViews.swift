import AppKit
import SwiftUI

struct AnimatedOrStaticImageRepresentable: NSViewRepresentable {
    let image: NSImage

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.animates = true
        view.canDrawSubviewsIntoLayer = true
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        view.image = image
        return view
    }

    func updateNSView(_ nsView: NSImageView, context: Context) {
        if nsView.image !== image {
            nsView.image = image
        }
    }
}

struct ImageCanvasInteractionOverlay: NSViewRepresentable {
    let canPan: Bool
    let onScrollZoom: (CGFloat) -> Void
    let onPanDelta: (CGFloat, CGFloat) -> Void
    let onDoubleClick: () -> Void
    var onSwipeHorizontal: ((Int) -> Void)? = nil
    var onDropHighlight: ((Bool) -> Void)? = nil
    var onDropImageURLs: (([URL]) -> Void)? = nil
    let onKeyCommand: (NSEvent) -> Bool

    func makeNSView(context: Context) -> ImageCanvasInteractionNSView {
        let view = ImageCanvasInteractionNSView()
        sync(view)
        view.installMonitorIfNeeded()
        return view
    }

    func updateNSView(_ nsView: ImageCanvasInteractionNSView, context: Context) {
        sync(nsView)
        nsView.installMonitorIfNeeded()
    }

    static func dismantleNSView(_ nsView: ImageCanvasInteractionNSView, coordinator: ()) {
        nsView.removeMonitor()
    }

    private func sync(_ view: ImageCanvasInteractionNSView) {
        view.canPan = canPan
        view.onScrollZoom = onScrollZoom
        view.onPanDelta = onPanDelta
        view.onDoubleClick = onDoubleClick
        view.onSwipeHorizontal = onSwipeHorizontal
        view.onDropHighlight = onDropHighlight
        view.onDropImageURLs = onDropImageURLs
        view.onKeyCommand = onKeyCommand
    }
}

@MainActor
final class ImageCanvasInteractionNSView: NSView {
    var canPan: Bool = false {
        didSet { if oldValue != canPan { window?.invalidateCursorRects(for: self) } }
    }
    var onScrollZoom: ((CGFloat) -> Void)?
    var onPanDelta: ((CGFloat, CGFloat) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onSwipeHorizontal: ((Int) -> Void)?
    var onDropHighlight: ((Bool) -> Void)?
    var onDropImageURLs: (([URL]) -> Void)?
    var onKeyCommand: ((NSEvent) -> Bool)?

    private var isDragging = false
    private var lastDragPoint: NSPoint = .zero
    private var swipeAccumX: CGFloat = 0
    private var swipeAccumY: CGFloat = 0
    private var didTriggerSwipe = false
    private var lastSwipeTimestamp: TimeInterval = 0
    nonisolated(unsafe) private var keyMonitor: Any?

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let win = window {
            registerForDraggedTypes([.fileURL])
            installMonitorIfNeeded()
            DispatchQueue.main.async { [weak self, weak win] in
                guard let self, let win, self.window === win else { return }
                let resp = win.firstResponder
                if resp == nil || resp === win {
                    win.makeFirstResponder(self)
                }
            }
        } else {
            unregisterDraggedTypes()
            removeMonitor()
        }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard !MediaDropExtractor.extractURLs(from: sender, allowedKinds: MediaDropExtractor.imageKinds).isEmpty else {
            return []
        }
        onDropHighlight?(true)
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onDropHighlight?(false)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        onDropHighlight?(false)
        let urls = MediaDropExtractor.extractURLs(from: sender, allowedKinds: MediaDropExtractor.imageKinds)
        guard !urls.isEmpty else { return false }
        onDropImageURLs?(urls)
        return true
    }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if canPan {
            addCursorRect(bounds, cursor: isDragging ? .closedHand : .openHand)
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        guard canPan else { return }
        isDragging = true
        lastDragPoint = convert(event.locationInWindow, from: nil)
        window?.invalidateCursorRects(for: self)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging, canPan else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let dx = pt.x - lastDragPoint.x
        let dy = pt.y - lastDragPoint.y
        lastDragPoint = pt
        onPanDelta?(dx, dy)
    }

    override func mouseUp(with event: NSEvent) {
        if isDragging {
            isDragging = false
            window?.invalidateCursorRects(for: self)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if canPan && !event.modifierFlags.contains(.command) && !event.modifierFlags.contains(.option) && event.hasPreciseScrollingDeltas {
            if abs(event.scrollingDeltaX) > 0.2 || abs(event.scrollingDeltaY) > 0.2 {
                onPanDelta?(event.scrollingDeltaX, -event.scrollingDeltaY)
            }
            return
        }
        if !canPan && event.hasPreciseScrollingDeltas && event.modifierFlags.intersection([.command, .option]).isEmpty {
            if event.phase == .began {
                swipeAccumX = 0; swipeAccumY = 0; didTriggerSwipe = false
            } else if event.phase == .changed && event.momentumPhase.isEmpty && !didTriggerSwipe {
                swipeAccumX += event.scrollingDeltaX
                swipeAccumY += event.scrollingDeltaY
                if abs(swipeAccumX) >= 44 && abs(swipeAccumX) > abs(swipeAccumY) * 1.6 {
                    let now = ProcessInfo.processInfo.systemUptime
                    if now - lastSwipeTimestamp >= 0.30 {
                        lastSwipeTimestamp = now
                        didTriggerSwipe = true
                        onSwipeHorizontal?(swipeAccumX < 0 ? 1 : -1)
                        return
                    }
                }
            }
        }
        let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.deltaY * 12
        guard abs(dy) > 0.2 else { return }
        let step = min(max(dy * 0.0045, -0.22), 0.22)
        onScrollZoom?(1.0 + step)
    }

    override func magnify(with event: NSEvent) {
        let factor = max(0.5, min(1.8, 1.0 + event.magnification))
        onScrollZoom?(factor)
    }

    func installMonitorIfNeeded() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  let targetWin = self.window,
                  event.window === targetWin,
                  targetWin.isKeyWindow,
                  targetWin.attachedSheet == nil else { return event }
            if let resp = targetWin.firstResponder, resp is NSText || resp is NSTextField {
                return event
            }
            return self.onKeyCommand?(event) == true ? nil : event
        }
    }

    func removeMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }
}

struct FilmstripHorizontalScrollBridge: NSViewRepresentable {
    func makeNSView(context: Context) -> FilmstripWheelNSView {
        FilmstripWheelNSView()
    }

    func updateNSView(_ nsView: FilmstripWheelNSView, context: Context) {
        nsView.installIfNeeded()
    }

    static func dismantleNSView(_ nsView: FilmstripWheelNSView, coordinator: ()) {
        nsView.removeMonitor()
    }
}

@MainActor
final class FilmstripWheelNSView: NSView {
    nonisolated(unsafe) private var scrollMonitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window == nil ? removeMonitor() : installIfNeeded()
    }

    deinit {
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
    }

    func installIfNeeded() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self,
                  let targetWin = self.window,
                  event.window === targetWin,
                  let scrollView = self.enclosingScrollView,
                  let docView = scrollView.documentView else { return event }
            let ptInSV = scrollView.convert(event.locationInWindow, from: nil)
            guard scrollView.bounds.contains(ptInSV) else { return event }
            let rawY = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.deltaY * 18
            let rawX = event.hasPreciseScrollingDeltas ? event.scrollingDeltaX : event.deltaX * 18
            guard abs(rawY) > abs(rawX), abs(rawY) > 0.1 else { return event }
            let clip = scrollView.contentView
            let maxX = max(0, docView.bounds.width - clip.bounds.width)
            guard maxX > 0 else { return event }
            let currentOrigin = clip.bounds.origin
            let nextX = min(maxX, max(0, currentOrigin.x - rawY))
            clip.setBoundsOrigin(NSPoint(x: nextX, y: currentOrigin.y))
            scrollView.reflectScrolledClipView(clip)
            return nil
        }
    }

    func removeMonitor() {
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
            self.scrollMonitor = nil
        }
    }
}
