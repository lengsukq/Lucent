import AppKit
import AVKit
import LucentCore
import SwiftUI

struct CinemaLoadingOverlayCard: View {
    let fileName: String
    let onOpenExternal: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.regular)
            Text("正在加载兼容媒体流…").font(.callout.weight(.semibold)).foregroundStyle(.white)
            Text(fileName).font(.caption).foregroundStyle(.white.opacity(0.68)).lineLimit(1)
            Button("使用外部播放器打开", action: onOpenExternal).buttonStyle(.borderedProminent).controlSize(.small)
        }
        .padding(22).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 0.9) }
    }
}

struct CinemaErrorOverlayCard: View {
    let reason: String
    let activeURL: URL
    let onOpenExternal: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            SquircleBadge(symbol: "exclamationmark.triangle.fill", topColor: .orange, bottomColor: .red, size: 42)
            Text(reason).font(.callout).foregroundStyle(.white).multilineTextAlignment(.center).frame(maxWidth: 380)
            HStack(spacing: 10) {
                Button("使用外部播放器打开", action: onOpenExternal).buttonStyle(.borderedProminent)
                Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([activeURL]) }.buttonStyle(.bordered)
            }
        }
        .padding(24).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 0.9) }
    }
}

@MainActor
private final class DrawerRowHoverState: ObservableObject {
    @Published var hoveredURL: URL?
}

struct CinemaEpisodeDrawerView: View {
    @ObservedObject var state: CinemaPlayerController
    let activeURL: URL
    @StateObject private var hoverState = DrawerRowHoverState()

    var body: some View {
        let items = state.filteredPlaylist
        let canonicalActive = activeURL.standardizedFileURL
        return HStack(spacing: 0) {
            Rectangle()
                .fill(Color.white.opacity(0.12))
                .frame(width: 1)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("播放列表")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text("\(state.playlistURLs.count)")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white.opacity(0.7))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.white.opacity(0.10), in: Capsule())
                    Spacer(minLength: 4)
                    Button { state.autoPlayNext.toggle() } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 9.5, weight: .bold))
                            Text("连播")
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(state.autoPlayNext ? .white : .white.opacity(0.65))
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8).padding(.vertical, 3.5)
                        .background(state.autoPlayNext ? Color.cyan.opacity(0.38) : Color.white.opacity(0.10), in: Capsule())
                        .overlay { Capsule().strokeBorder(state.autoPlayNext ? Color.cyan.opacity(0.55) : Color.white.opacity(0.14), lineWidth: 0.7) }
                    }
                    .buttonStyle(.plain).fixedSize(horizontal: true, vertical: false).help("播完当前项后自动播放同目录下一项")
                    Button { state.toggleEpisodeDrawer() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white.opacity(0.75))
                            .frame(width: 24, height: 24)
                            .background(Color.white.opacity(0.10), in: Circle())
                    }
                    .buttonStyle(.plain).fixedSize().help("收起列表 (L)")
                }
                .padding(.top, 12)
                .padding(.horizontal, 14)

                if state.playlistURLs.count > 4 {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.55))
                        TextField("", text: $state.episodeFilter, prompt: Text("筛选同目录曲目…").foregroundColor(.white.opacity(0.45)))
                            .textFieldStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(.white)
                        if !state.episodeFilter.isEmpty {
                            Button { state.episodeFilter = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.55))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white.opacity(0.16), lineWidth: 0.7) }
                    .padding(.horizontal, 12)
                }

                Divider().overlay(Color.white.opacity(0.08))

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(items, id: \.url) { item in
                                let selected = item.url.standardizedFileURL == canonicalActive
                                let hovered = hoverState.hoveredURL == item.url
                                let cleanName = item.url.deletingPathExtension().lastPathComponent
                                Button { state.load(url: item.url) } label: {
                                    HStack(alignment: .center, spacing: 8) {
                                        Group {
                                            if selected {
                                                Image(systemName: "speaker.wave.2.fill")
                                                    .font(.system(size: 10.5, weight: .bold))
                                                    .foregroundStyle(.cyan)
                                            } else {
                                                Text(String(format: "%02d", item.index + 1))
                                                    .font(.caption2.monospacedDigit().weight(.medium))
                                                    .foregroundStyle(.white.opacity(0.45))
                                            }
                                        }
                                        .frame(width: 22, alignment: .leading)

                                        Text(cleanName)
                                            .font(.caption.weight(selected ? .semibold : .regular))
                                            .foregroundStyle(selected ? .white : .white.opacity(0.86))
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 10).padding(.vertical, 7)
                                    .background(
                                        selected ? Color.cyan.opacity(0.22) : (hovered ? Color.white.opacity(0.07) : Color.clear),
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    )
                                    .overlay {
                                        if selected {
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .strokeBorder(Color.cyan.opacity(0.48), lineWidth: 0.8)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                                .onHover { inside in
                                    hoverState.hoveredURL = inside ? item.url : (hoverState.hoveredURL == item.url ? nil : hoverState.hoveredURL)
                                }
                                .help(item.url.lastPathComponent)
                                .id(item.url.standardizedFileURL)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.bottom, 12)
                    }
                    .onAppear {
                        DispatchQueue.main.async {
                            proxy.scrollTo(canonicalActive, anchor: .center)
                        }
                    }
                    .onChange(of: activeURL) { _, next in
                        withAnimation(.easeOut(duration: 0.18)) {
                            proxy.scrollTo(next.standardizedFileURL, anchor: .center)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 280)
        .frame(maxHeight: .infinity)
        .background(Color(red: 0.08, green: 0.085, blue: 0.11).opacity(0.88))
        .background(.ultraThinMaterial)
    }
}

struct CinemaCapsuleButton: View {
    var symbol: String? = nil; var label: String? = nil; var active: Bool = false; var helpText: String = ""
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)) }
                if let label { Text(label).font(.caption.weight(.medium)).lineLimit(1) }
            }
            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(.white).padding(.horizontal, label == nil ? 9 : 10).padding(.vertical, 5)
            .background(active ? Color.cyan.opacity(0.32) : Color.white.opacity(0.13), in: Capsule())
            .overlay { Capsule().strokeBorder(active ? Color.cyan.opacity(0.55) : Color.white.opacity(0.18), lineWidth: 0.7) }
        }
        .buttonStyle(.plain).fixedSize(horizontal: true, vertical: false).help(helpText)
    }
}

struct CinemaPlayerNSView: NSViewRepresentable {
    let player: AVPlayer
    let hudVisible: Bool
    let onMouseActivity: () -> Void
    var onMouseExitedWindow: (() -> Void)? = nil
    var onDropHighlight: ((Bool) -> Void)? = nil
    var onDropMediaURLs: (([URL]) -> Void)? = nil
    let onCommand: (PlayerKeyboardCommand, NSWindow?) -> Bool

    func makeNSView(context: Context) -> InteractiveAVPlayerView {
        let view = InteractiveAVPlayerView()
        view.capturesAllWindowKeys = true; view.controlsStyle = .floating; view.videoGravity = .resizeAspect
        view.allowsPictureInPicturePlayback = true; view.showsFullScreenToggleButton = true
        sync(view)
        view.player = player; return view
    }

    func updateNSView(_ nsView: InteractiveAVPlayerView, context: Context) {
        sync(nsView)
        if nsView.player !== player { nsView.player = player }
        nsView.setTrafficLightsVisible(hudVisible)
    }

    static func dismantleNSView(_ nsView: InteractiveAVPlayerView, coordinator: ()) {
        nsView.cleanupKeyMonitor(); nsView.player?.pause(); nsView.player = nil
    }

    private func sync(_ view: InteractiveAVPlayerView) {
        view.onMouseActivity = onMouseActivity
        view.onMouseExitedWindow = onMouseExitedWindow
        view.onDropHighlight = onDropHighlight
        view.onDropMediaURLs = onDropMediaURLs
        view.onCommand = { [weak view] cmd in onCommand(cmd, view?.window) }
    }
}

struct PlayerResetSpeedPill: View {
    let rateText: String
    var compact: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: compact ? 4 : 5) {
                Image(systemName: "arrow.counterclockwise.circle.fill").font(.system(size: compact ? 11 : 12, weight: .semibold)).foregroundStyle(.cyan)
                Text(compact ? L10n.pick("\(rateText) · 还原 1×", "\(rateText) · Reset 1×") : L10n.pick("当前 \(rateText) · 还原 1.0× (R)", "Speed \(rateText) · Reset 1.0× (R)"))
                    .font(.system(size: compact ? 11 : 12, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(.white).lineLimit(1)
            }
            .padding(.horizontal, compact ? 9 : 12).padding(.vertical, compact ? 4.5 : 6)
            .background(Color.black.opacity(0.76), in: Capsule())
            .overlay { Capsule().strokeBorder(Color.cyan.opacity(0.68), lineWidth: 1.0) }
            .shadow(color: .black.opacity(0.32), radius: 8, y: 3)
        }
        .buttonStyle(.plain)
        .help(L10n.pick("点击一键恢复 1.0× 正常倍速（快捷键 R / Z / 1）", "Click to restore 1.0× normal playback speed (R / Z / 1)"))
    }
}

struct PlayerOSDToastView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12.5, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(.white)
            .padding(.horizontal, 13).padding(.vertical, 6.5)
            .background(Color.black.opacity(0.72), in: Capsule())
            .overlay { Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8) }
            .allowsHitTesting(false)
    }
}
