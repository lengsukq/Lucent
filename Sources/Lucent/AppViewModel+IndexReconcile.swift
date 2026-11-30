import Foundation
import LucentCore

extension AppViewModel {
    func activateAndReconcileCachedSnapshot(
        _ cached: EverythingIndex,
        scopeKey: String,
        excludedPaths: Set<String>
    ) async {
        let idleDirs = runtime.idleDirtyDirectories.union(runtime.pendingFSEventDirs)
        let idleRecDirs = runtime.idleDirtyRecursiveDirectories.union(runtime.pendingRecursiveFSEventDirs)
        runtime.idleDirtyDirectories.removeAll()
        runtime.idleDirtyRecursiveDirectories.removeAll()
        runtime.pendingFSEventDirs.removeAll()
        runtime.pendingRecursiveFSEventDirs.removeAll()
        runtime.pendingLatestEventId = 0
        runtime.pendingEventIdsWrapped = false
        let needsColdReconcile = !runtime.reconciledColdScopeKeys.contains(scopeKey)

        everythingIndex = cached
        runtime.activeIndexScopeKey = scopeKey
        everythingNodeCount = cached.nodes.count
        isIndexingEverything = false
        refreshDisplayedCandidates()
        ensureFSEventWatcherRunning(roots: cached.rootURLs, scopeKey: scopeKey, sinceEventId: cached.lastEventId)
        runtime.fsEventWatcher?.flushAsync()
        scheduleIdleIndexUnloadIfOverlayHidden()

        guard needsColdReconcile || !idleDirs.isEmpty || !idleRecDirs.isEmpty else { return }
        await runSerializedReconcile(
            baseIndex: cached,
            scopeKey: scopeKey,
            dirtyDirs: idleDirs,
            recursiveDirs: idleRecDirs,
            fullMtimeScan: needsColdReconcile,
            excludedPaths: excludedPaths
        )
    }

    func slowOrRemoteRootPaths(for index: EverythingIndex) -> Set<String> {
        let vols = cachedVolumes.sorted { $0.mountPath.count > $1.mountPath.count }
        var skipped = Set<String>()
        for root in index.rootURLs {
            let path = root.standardizedFileURL.path
            let summary = vols.first(where: {
                path == $0.mountPath || path.hasPrefix($0.mountPath == "/" ? "/" : $0.mountPath + "/")
            }) ?? VolumeInspector.inspect(url: root)
            if let summary, VolumeInspector.isSlowOrRemoteVolume(summary) {
                skipped.insert(path)
            }
        }
        return skipped
    }

    func runSerializedReconcile(
        baseIndex: EverythingIndex,
        scopeKey: String,
        dirtyDirs: Set<String>,
        recursiveDirs: Set<String>,
        fullMtimeScan: Bool,
        excludedPaths: Set<String>,
        priority: TaskPriority = .userInitiated
    ) async {
        runtime.fsEventApplyToken = UUID()
        runtime.fsEventApplyTask?.cancel()
        runtime.fsEventApplyTask = nil
        let mergedDirty = dirtyDirs.union(runtime.inFlightFSEventDirs)
        let mergedRec = recursiveDirs.union(runtime.inFlightRecursiveFSEventDirs)
        runtime.inFlightFSEventDirs.removeAll()
        runtime.inFlightRecursiveFSEventDirs.removeAll()

        let token = UUID()
        runtime.reconcileToken = token
        runtime.isReconcilingIndex = true
        defer {
            if self.runtime.reconcileToken == token {
                self.runtime.isReconcilingIndex = false
            }
        }

        let skippedSlowRoots = fullMtimeScan ? slowOrRemoteRootPaths(for: baseIndex) : []
        let maxNodes = max(700_000, baseIndex.nodes.count + 50_000)
        let synced = await Task.detached(priority: priority) {
            fullMtimeScan
                ? baseIndex.reconcilingFilesystemChangesSinceSnapshot(
                    additionalDirtyDirs: mergedDirty,
                    recursiveSubtreeDirs: mergedRec,
                    maxNodes: maxNodes,
                    excludedPaths: excludedPaths,
                    skippedRootPaths: skippedSlowRoots
                  )
                : baseIndex.applyingFSEventDirectories(
                    mergedDirty,
                    recursiveSubtreeDirs: mergedRec,
                    maxNodes: maxNodes,
                    excludedPaths: excludedPaths
                  )
        }.value
        guard !Task.isCancelled, runtime.reconcileToken == token else { return }

        let wakeRequestedDuringScan = runtime.needsWakeReconcile
        if fullMtimeScan && !wakeRequestedDuringScan {
            runtime.reconciledColdScopeKeys.insert(scopeKey)
        }
        if everythingIndex?.rootPaths == baseIndex.rootPaths {
            let nodesChanged = synced.nodes != baseIndex.nodes
            everythingIndex = synced
            everythingNodeCount = synced.nodes.count
            if nodesChanged {
                runtime.indexContentRevision &+= 1
                runtime.hasUnsavedIndexChanges = true
                refreshDisplayedCandidates()
                scheduleSnapshotSave(synced, scopeKey: scopeKey, revision: runtime.indexContentRevision)
            }
        }
        runtime.isReconcilingIndex = false

        if wakeRequestedDuringScan, let latest = everythingIndex {
            runtime.needsWakeReconcile = false
            await runSerializedReconcile(
                baseIndex: latest,
                scopeKey: scopeKey,
                dirtyDirs: [],
                recursiveDirs: [],
                fullMtimeScan: true,
                excludedPaths: excludedPaths,
                priority: .utility
            )
            return
        }
        drainPendingFSEventsIfNeeded(scopeKey: scopeKey)
    }

    func handleSystemDidWakeForIndex() {
        let now = Date()
        guard now.timeIntervalSince(runtime.lastWakeReconcileAt) >= 60 else { return }
        runtime.lastWakeReconcileAt = now
        runtime.reconciledColdScopeKeys.removeAll()
        guard let current = everythingIndex,
              let scopeKey = runtime.activeIndexScopeKey ?? runtime.watchedIndexScopeKey,
              !isIndexingEverything else { return }
        if runtime.isReconcilingIndex {
            runtime.needsWakeReconcile = true
            return
        }
        let excluded = generalPreferences.excludedIndexPathSet
        runtime.everythingIndexTask?.cancel()
        let token = UUID()
        runtime.everythingIndexTaskToken = token
        runtime.everythingIndexTask = Task { [weak self] in
            // Delay briefly after wake so macOS mount/disk wake I/O settles first.
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled, self.runtime.everythingIndexTaskToken == token else { return }
            let latest = self.everythingIndex ?? current
            await self.runSerializedReconcile(
                baseIndex: latest, scopeKey: scopeKey,
                dirtyDirs: [], recursiveDirs: [], fullMtimeScan: true, excludedPaths: excluded,
                priority: .utility
            )
        }
    }

    func prepareIndexForIdleUnload() {
        guard let snapshotToSave = everythingIndex else { return }
        let scopeKey = runtime.activeIndexScopeKey ?? runtime.watchedIndexScopeKey
        if runtime.isReconcilingIndex || isIndexingEverything {
            runtime.everythingIndexTaskToken = UUID()
            runtime.everythingIndexTask?.cancel()
            runtime.everythingIndexTask = nil
            runtime.reconcileToken = UUID()
            runtime.isReconcilingIndex = false
            runtime.needsWakeReconcile = false
            isIndexingEverything = false
            if let scopeKey { runtime.reconciledColdScopeKeys.remove(scopeKey) }
        }
        let unappliedDirs = runtime.inFlightFSEventDirs.union(runtime.pendingFSEventDirs)
        let unappliedRec = runtime.inFlightRecursiveFSEventDirs.union(runtime.pendingRecursiveFSEventDirs)
        if !unappliedDirs.isEmpty || !unappliedRec.isEmpty {
            if runtime.idleDirtyDirectories.count + unappliedDirs.count <= OverlayAndIndexRuntimeState.maxIdleDirtyDirectories {
                runtime.idleDirtyDirectories.formUnion(unappliedDirs)
                runtime.idleDirtyRecursiveDirectories.formUnion(unappliedRec)
            } else {
                runtime.idleDirtyDirectories.removeAll()
                runtime.idleDirtyRecursiveDirectories.removeAll()
                if let scopeKey { runtime.reconciledColdScopeKeys.remove(scopeKey) }
            }
        }
        runtime.fsEventApplyToken = UUID()
        runtime.fsEventApplyTask?.cancel()
        runtime.fsEventApplyTask = nil
        runtime.pendingFSEventDirs.removeAll()
        runtime.pendingRecursiveFSEventDirs.removeAll()
        runtime.inFlightFSEventDirs.removeAll()
        runtime.inFlightRecursiveFSEventDirs.removeAll()
        runtime.pendingLatestEventId = 0
        runtime.pendingEventIdsWrapped = false

        if runtime.hasUnsavedIndexChanges, let scopeKey {
            scheduleSnapshotSave(snapshotToSave, scopeKey: scopeKey, revision: runtime.indexContentRevision, immediate: true)
        }
        everythingIndex = nil
        runtime.activeIndexScopeKey = nil
        displayedCandidates = []
        MemoryStats.reclaimFreeHeapPages()
    }
}
