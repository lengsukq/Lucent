import AppKit
import Combine
import Foundation
import LucentCore

@MainActor
final class ClipboardRuntimeState {
    static let maxUndoDepth = 15

    var isSyncingPinnedStore: Bool = false
    private(set) var deletedUndoStack: [(entry: ClipboardEntry, index: Int)] = []
    var lastPasteboardChangeCount: Int = -1
    var monitorTask: Task<Void, Never>?

    var canUndo: Bool { !deletedUndoStack.isEmpty }

    func pushDeleted(entry: ClipboardEntry, index: Int) -> [ClipboardEntry] {
        deletedUndoStack.append((entry: entry, index: index))
        var evicted: [ClipboardEntry] = []
        while deletedUndoStack.count > Self.maxUndoDepth {
            evicted.append(deletedUndoStack.removeFirst().entry)
        }
        return evicted
    }

    func popDeleted() -> (entry: ClipboardEntry, index: Int)? {
        guard !deletedUndoStack.isEmpty else { return nil }
        return deletedUndoStack.removeLast()
    }

    func stopMonitor() {
        monitorTask?.cancel()
        monitorTask = nil
    }
}

@MainActor
final class WorkspaceRuntimeState {
    let directoryCache = WorkspaceDirectoryCache(maxEntries: 48)
    var selectionAnchorID: String?
    var activeDragURLs: [URL] = []
    var hasLoadedWorkspace: Bool = false

    var leftDirectoryTask: Task<Void, Never>?
    var rightDirectoryTask: Task<Void, Never>?
    var leftSearchTask: Task<Void, Never>?
    var rightSearchTask: Task<Void, Never>?
    var locationRefreshTask: Task<Void, Never>?
    var networkMountTask: Task<Void, Never>?
    var networkMountMatchTask: Task<Void, Never>?
    var volumeObservers: [NSObjectProtocol] = []

    func replaceDirectoryTask(_ task: Task<Void, Never>?, for pane: PaneSide) {
        if pane == .left {
            leftDirectoryTask?.cancel()
            leftDirectoryTask = task
        } else {
            rightDirectoryTask?.cancel()
            rightDirectoryTask = task
        }
    }

    func replaceSearchTask(_ task: Task<Void, Never>?, for pane: PaneSide) {
        if pane == .left {
            leftSearchTask?.cancel()
            leftSearchTask = task
        } else {
            rightSearchTask?.cancel()
            rightSearchTask = task
        }
    }

    func cancelAllTasks() {
        leftDirectoryTask?.cancel(); leftDirectoryTask = nil
        rightDirectoryTask?.cancel(); rightDirectoryTask = nil
        leftSearchTask?.cancel(); leftSearchTask = nil
        rightSearchTask?.cancel(); rightSearchTask = nil
        locationRefreshTask?.cancel(); locationRefreshTask = nil
        networkMountTask?.cancel(); networkMountTask = nil
        networkMountMatchTask?.cancel(); networkMountMatchTask = nil
    }

    func removeVolumeObservers() {
        let center = NSWorkspace.shared.notificationCenter
        for obs in volumeObservers { center.removeObserver(obs) }
        volumeObservers.removeAll()
    }
}

@MainActor
final class OverlayAndIndexRuntimeState {
    static let maxIdleDirtyDirectories = 4_096

    var searchTask: Task<Void, Never>?
    var everythingIndexTask: Task<Void, Never>?
    var everythingIndexTaskToken = UUID()
    var fsEventApplyTask: Task<Void, Never>?
    var fsEventApplyToken = UUID()
    var reconcileToken = UUID()
    var isReconcilingIndex: Bool = false
    var needsWakeReconcile: Bool = false
    var lastWakeReconcileAt: Date = .distantPast
    var pendingFSEventDirs: Set<String> = []
    var pendingRecursiveFSEventDirs: Set<String> = []
    var pendingLatestEventId: UInt64 = 0
    var pendingEventIdsWrapped: Bool = false
    var inFlightFSEventDirs: Set<String> = []
    var inFlightRecursiveFSEventDirs: Set<String> = []
    var idleDirtyDirectories: Set<String> = []
    var idleDirtyRecursiveDirectories: Set<String> = []
    var activeIndexScopeKey: String?
    var watchedIndexScopeKey: String?
    var reconciledColdScopeKeys: Set<String> = []
    var indexContentRevision: UInt64 = 0
    var hasUnsavedIndexChanges: Bool = false

    var previewTask: Task<Void, Never>?
    var hashTask: Task<Void, Never>?
    var indexUnloadTask: Task<Void, Never>?
    var queryIdleClearTask: Task<Void, Never>?
    var snapshotSaveTask: Task<Void, Never>?
    var snapshotSaveToken = UUID()
    var pluginRunTask: Task<Void, Never>?
    private(set) var activePluginRunToken = UUID()
    var backgroundPluginTasks: [String: Task<Void, Never>] = [:]

    var appDirectoryWatcher: EverythingFSEventWatcher?
    var homeDirVnodeSource: DispatchSourceFileSystemObject?
    var appRefreshTask: Task<Void, Never>?
    var appRefreshToken = UUID()
    var appRefreshPending: Bool = false
    var appRefreshPendingForce: Bool = false
    var appRefreshPendingInvalidateIcons: Bool = false
    var lastAppsFingerprint: UInt64 = 0
    var watchedAppRootPaths: [String] = []
    var knownAppCanonicalPaths: Set<String> = []
    var workspaceLifecycleObservers: [NSObjectProtocol] = []

    var hotKeyBannerCancelAction: (() -> Void)?
    var hotKeyBannerDismissTask: Task<Void, Never>?

    var fsEventWatcher: EverythingFSEventWatcher?
    var pluginWatcher: PluginDirectoryWatcher?
    var scriptsWatcher: PluginDirectoryWatcher?
    var scriptsInProcessObserver: NSObjectProtocol?
    var scriptsDistributedObserver: NSObjectProtocol?
    var homeLayoutObserver: NSObjectProtocol?
    var usageCancellable: AnyCancellable?

    func beginForegroundRun() -> UUID {
        pluginRunTask?.cancel()
        let token = UUID()
        activePluginRunToken = token
        return token
    }

    func cancelOverlaySessionTasks() {
        searchTask?.cancel(); searchTask = nil
        previewTask?.cancel(); previewTask = nil
        hashTask?.cancel(); hashTask = nil
        pluginRunTask?.cancel(); pluginRunTask = nil
    }

    func stopIndexWatcher(cancelPendingSave: Bool = false) {
        fsEventWatcher?.stop()
        fsEventWatcher = nil
        watchedIndexScopeKey = nil
        reconcileToken = UUID()
        fsEventApplyToken = UUID()
        isReconcilingIndex = false
        needsWakeReconcile = false
        fsEventApplyTask?.cancel()
        fsEventApplyTask = nil
        pendingFSEventDirs.removeAll()
        pendingRecursiveFSEventDirs.removeAll()
        pendingLatestEventId = 0
        pendingEventIdsWrapped = false
        inFlightFSEventDirs.removeAll()
        inFlightRecursiveFSEventDirs.removeAll()
        idleDirtyDirectories.removeAll()
        idleDirtyRecursiveDirectories.removeAll()
        reconciledColdScopeKeys.removeAll()
        if cancelPendingSave {
            snapshotSaveToken = UUID()
            snapshotSaveTask?.cancel()
            snapshotSaveTask = nil
            hasUnsavedIndexChanges = false
        }
    }

    func stopAppWatcherAndTasks() {
        appDirectoryWatcher?.stop()
        appDirectoryWatcher = nil
        homeDirVnodeSource?.cancel()
        homeDirVnodeSource = nil
        watchedAppRootPaths.removeAll()
        appRefreshToken = UUID()
        appRefreshTask?.cancel()
        appRefreshTask = nil
        appRefreshPending = false
        appRefreshPendingForce = false
        appRefreshPendingInvalidateIcons = false
    }

    func removeWorkspaceLifecycleObservers() {
        let center = NSWorkspace.shared.notificationCenter
        for obs in workspaceLifecycleObservers { center.removeObserver(obs) }
        workspaceLifecycleObservers.removeAll()
    }

    func stopPluginWatcherAndTasks() {
        pluginWatcher?.stop()
        pluginWatcher = nil
        pluginRunTask?.cancel()
        pluginRunTask = nil
        for (_, task) in backgroundPluginTasks { task.cancel() }
        backgroundPluginTasks.removeAll()
    }

    func removeScriptObservers() {
        if let obs = scriptsInProcessObserver {
            NotificationCenter.default.removeObserver(obs)
            scriptsInProcessObserver = nil
        }
        if let dist = scriptsDistributedObserver {
            DistributedNotificationCenter.default().removeObserver(dist)
            scriptsDistributedObserver = nil
        }
        scriptsWatcher?.stop()
        scriptsWatcher = nil
    }

    func removeHomeLayoutObserver() {
        if let obs = homeLayoutObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
            homeLayoutObserver = nil
        }
    }

    func shutdownAll() {
        removeHomeLayoutObserver()
        removeScriptObservers()
        removeWorkspaceLifecycleObservers()
        stopAppWatcherAndTasks()
        stopPluginWatcherAndTasks()
        stopIndexWatcher(cancelPendingSave: true)
        usageCancellable?.cancel(); usageCancellable = nil
        cancelOverlaySessionTasks()
        everythingIndexTask?.cancel(); everythingIndexTask = nil
        indexUnloadTask?.cancel(); indexUnloadTask = nil
        queryIdleClearTask?.cancel(); queryIdleClearTask = nil
        hotKeyBannerDismissTask?.cancel(); hotKeyBannerDismissTask = nil
        hotKeyBannerCancelAction = nil
    }
}
