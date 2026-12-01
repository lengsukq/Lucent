import Foundation
import SwiftUI
import LucentCore

extension OmniFilter {
    var symbolName: String {
        switch self {
        case .all: "sparkles"
        case .files: "magnifyingglass"
        case .clipboard: "doc.on.clipboard.fill"
        case .plugins: "puzzlepiece.extension.fill"
        }
    }

    var placeholder: String {
        let raw = switch self {
        case .all: "搜应用(拼音)、文件名、!脚本、算式、ts/uuid/qr/;短语、备份..."
        case .files: "仅搜索磁盘文件：ext:swift  pic:  video:  folder:  !tmp ..."
        case .clipboard: "仅搜索剪贴板历史（文本 / #色值 / 图片 / 文件）..."
        case .plugins: "筛选插件或按 Tab 进入单插件专属列表（⌘, 直达该插件设置）..."
        }
        return L10n.translate(raw)
    }
}

enum SettingsSection: String, CaseIterable, Identifiable, Hashable {
    case general, homeLayout, capture, monitor, network, cache, search
    case mos, lumaLink, clipboard, scripts, snippets, plugins, pluginDetail, shortcuts, backup, about

    var id: String { rawValue }

    static let coreSidebarSections: [SettingsSection] = [
        .general, .homeLayout, .capture, .scripts, .snippets, .shortcuts, .plugins, .cache, .backup, .about
    ]

    static let builtinPluginSections: [SettingsSection] = [.mos, .monitor]

    var canonicalSection: SettingsSection {
        switch self {
        case .search: .general
        case .clipboard: .cache
        case .lumaLink: .plugins
        default: self
        }
    }

    var title: String {
        let raw = switch self {
        case .general: "通用与检索"
        case .homeLayout: L10n.pick("启动页定制", "Home Layout")
        case .capture: L10n.pick("截图与录屏", "Capture & GIF")
        case .monitor: "系统脉搏监控"
        case .network: "网络流量"
        case .cache: "存储与缓存"
        case .search: "检索范围"
        case .mos: "鼠标滚轮"
        case .lumaLink: "流光随行"
        case .clipboard: "剪贴板隐私"
        case .scripts: L10n.pick("脚本快捷库", "Quick Scripts")
        case .snippets: "快捷短语"
        case .plugins: "插件与 MCP"
        case .pluginDetail: "插件独立设置"
        case .shortcuts: "全局热键"
        case .backup: "导出与备份"
        case .about: "关于流光"
        }
        return L10n.translate(raw)
    }

    var symbolName: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .homeLayout: "square.grid.3x2.fill"
        case .capture: "camera.viewfinder"
        case .monitor: "waveform.path.ecg"
        case .network: "network"
        case .cache: "internaldrive.fill"
        case .search: "magnifyingglass.circle.fill"
        case .mos: "computermouse.fill"
        case .lumaLink: "ipad.and.iphone"
        case .clipboard: "doc.on.clipboard.fill"
        case .scripts: "terminal.fill"
        case .snippets: "text.quote"
        case .plugins: "puzzlepiece.extension.fill"
        case .pluginDetail: "wand.and.stars"
        case .shortcuts: "command.square.fill"
        case .backup: "externaldrive.badge.icloud"
        case .about: "sparkles"
        }
    }

    var badgeColors: (top: Color, bottom: Color) {
        switch self {
        case .general: (.cyan, .blue)
        case .homeLayout: (.cyan, .indigo)
        case .capture: (.pink, .purple)
        case .monitor: (.mint, .cyan)
        case .network: (.cyan, .teal)
        case .cache: (.orange, .indigo)
        case .search: (.teal, .blue)
        case .mos: (.cyan, .indigo)
        case .lumaLink: (.cyan, .blue)
        case .clipboard: (.orange, .pink)
        case .scripts: (.teal, .indigo)
        case .snippets: (.cyan, .indigo)
        case .plugins: (.purple, .indigo)
        case .pluginDetail: (.purple, .cyan)
        case .shortcuts: (.mint, .teal)
        case .backup: (.blue, .purple)
        case .about: (.indigo, .purple)
        }
    }
}

enum WindowRoute: Hashable {
    case workspace
    case networkMonitor
    case settings(SettingsSection)
    case pluginSettings(String)
    case pluginPanel(PluginFloatingPanelRequest, PluginViewPayload?)
    case documentReader(URL, [URL])
    case imageViewer(URL, [URL], Bool)
    case videoPlayer(URL, [URL], Bool)
}

enum EverythingScope: Hashable, Identifiable {
    case allVolumes
    case quickUserFolders
    case home
    case volume(name: String, mountPath: String)

    init(persisted: PersistedEverythingScope) {
        switch persisted {
        case .allVolumes: self = .allVolumes
        case .quickUserFolders: self = .quickUserFolders
        case .home: self = .home
        case .volume(let name, let mountPath): self = .volume(name: name, mountPath: mountPath)
        }
    }

    var persisted: PersistedEverythingScope {
        switch self {
        case .allVolumes: .allVolumes
        case .quickUserFolders: .quickUserFolders
        case .home: .home
        case .volume(let name, let mountPath): .volume(name: name, mountPath: mountPath)
        }
    }

    var id: String {
        switch self {
        case .allVolumes: "all"
        case .quickUserFolders: "quick"
        case .home: "home"
        case .volume(_, let path): "vol:\(path)"
        }
    }

    var title: String {
        switch self {
        case .allVolumes: L10n.translate("全盘 + 外置盘")
        case .quickUserFolders: L10n.translate("常用目录")
        case .home: L10n.translate("个人主目录")
        case .volume(let name, _): name
        }
    }

    func resolveRootURLs(volumes: [VolumeSummary] = VolumeInspector.externalVolumes()) -> [URL] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        switch self {
        case .allVolumes:
            let externals = volumes.filter { !$0.formatKind.isNetwork }.map { URL(fileURLWithPath: $0.mountPath) }
            return [home] + externals
        case .quickUserFolders:
            let desktop = fm.urls(for: .desktopDirectory, in: .userDomainMask).first ?? home.appendingPathComponent("Desktop")
            let downloads = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? home.appendingPathComponent("Downloads")
            let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first ?? home.appendingPathComponent("Documents")
            return [desktop, downloads, documents]
        case .home:
            return [home]
        case .volume(_, let mountPath):
            return [URL(fileURLWithPath: mountPath)]
        }
    }
}

struct WorkspaceTab: Identifiable, Hashable {
    let id: UUID
    var directoryURL: URL
    var filterText: String = ""

    init(id: UUID = UUID(), directoryURL: URL) {
        self.id = id
        self.directoryURL = directoryURL
    }

    var title: String {
        let name = directoryURL.lastPathComponent
        return name.isEmpty ? directoryURL.path : name
    }
}

struct PaneState {
    var tabs: [WorkspaceTab]
    var activeTabID: UUID
    var entries: [FileEntry] = [] {
        didSet { rebuildCategoryCounts() }
    }
    private(set) var categoryCounts: [WorkspaceMediaFilter: Int] = [.all: 0]
    var volumeSummary: VolumeSummary?
    var sortField: SortField = .name
    var sortOrder: LucentSortOrder = .ascending
    var foldersFirst: Bool = true
    var mediaFilter: WorkspaceMediaFilter = .all
    var displayMode: WorkspaceDisplayMode = .list
    var showHidden: Bool = false
    var recursiveSearch: Bool = true
    var isSearchingSubfolders: Bool = false
    var recursiveSearchHits: [FileEntry] = []
    var isScanning: Bool = false
    var history: [URL] = []
    var diagnostic: UserFacingDiagnostic?

    var activeTabIndex: Int { tabs.firstIndex(where: { $0.id == activeTabID }) ?? 0 }
    var currentDirectory: URL {
        get { tabs[activeTabIndex].directoryURL }
        set { tabs[activeTabIndex].directoryURL = newValue }
    }
    var filterText: String {
        get { tabs[activeTabIndex].filterText }
        set { tabs[activeTabIndex].filterText = newValue }
    }

    var visibleEntries: [FileEntry] {
        let needle = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        let immediate = entries.filter { entry in
            guard mediaFilter.matches(entry) else { return false }
            guard !needle.isEmpty else { return true }
            return WorkspaceSearchMatcher.matchesEntry(
                name: entry.name,
                extensionLower: entry.extensionLowercased,
                isDirectory: entry.isDirectory && !entry.isPackage,
                rawQuery: needle,
                allowPinyin: true
            )
        }
        guard !needle.isEmpty, recursiveSearch, !recursiveSearchHits.isEmpty else { return immediate }
        var seen = Set(immediate.map(\.id))
        var combined = immediate
        for hit in recursiveSearchHits where mediaFilter.matches(hit) && seen.insert(hit.id).inserted {
            combined.append(hit)
        }
        return combined
    }

    func relativeSubfolderPath(for entry: FileEntry) -> String? {
        let base = currentDirectory.standardizedFileURL.path
        let parent = entry.url.deletingLastPathComponent().standardizedFileURL.path
        guard parent != base else { return nil }
        let prefix = base == "/" ? "/" : base + "/"
        guard parent.hasPrefix(prefix) else { return nil }
        return String(parent.dropFirst(prefix.count))
    }

    func categoryCount(for filter: WorkspaceMediaFilter) -> Int { categoryCounts[filter, default: 0] }

    private mutating func rebuildCategoryCounts() {
        var counts: [WorkspaceMediaFilter: Int] = [.all: entries.count]
        for entry in entries {
            if entry.isDirectory && !entry.isPackage {
                counts[.folder, default: 0] += 1; continue
            }
            switch entry.mediaKind {
            case .image: counts[.image, default: 0] += 1
            case .video: counts[.video, default: 0] += 1
            case .audio: counts[.audio, default: 0] += 1
            case .markdown, .text, .pdf: counts[.document, default: 0] += 1
            case .archive: counts[.archive, default: 0] += 1
            case .folder, .other: break
            }
        }
        categoryCounts = counts
    }
}

enum PreviewContentState {
    case empty
    case loading(FileEntry)
    case image(FileEntry, CGImage, CGSize?)
    case videoOrAudio(FileEntry)
    case pdf(FileEntry)
    case markdown(FileEntry, [MarkdownBlock], Bool)
    case text(FileEntry, String, Bool)
    case folderOrGeneric(FileEntry)
}
