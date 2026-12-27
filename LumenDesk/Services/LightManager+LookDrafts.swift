import SwiftUI
import Foundation

// MARK: - Look previews
//
// One preview runs at a time, and it belongs to whoever started it: a room's
// Look shelf or one composer. It remembers the opening state of the lights it
// shows and gives each one back exactly once. As soon as anything else is
// asked of one of those lights, that light stops being the preview's to
// restore. Preview reuses the same `applySceneSnapshot` path as Apply, so it
// cannot drift from what the saved Look does.

enum LookPreviewOwner: Equatable {
    case shelf(roomID: UUID)
    case composer(UUID)
    case rehearsal
}

struct LookPreview: Equatable {
    let id: UUID
    let owner: LookPreviewOwner
    var name: String
    /// Every light the Look asked for.
    var requestedIDs: Set<String>
    /// Lights showing the preview, which Restore will put back.
    var shownIDs: Set<String>
    /// Lights changed by hand since, which Restore leaves alone.
    var supersededIDs: Set<String> = []
}

/// How a running preview is going, light by light. Sending to a light is not
/// the same as the light showing it, so the counts are kept apart.
struct LookPreviewReport: Equatable {
    var requested = 0
    var attempted = 0
    var confirmed = 0
    /// Sent to lights that cannot report that kind of change.
    var unreadable = 0
    var failed = 0
    var skipped = 0
    var superseded = 0

    var summary: String {
        func lights(_ n: Int) -> String { "\(n) light\(n == 1 ? "" : "s")" }
        guard attempted > 0 else { return "Preview off" }
        var parts = ["Shown on \(attempted) of \(lights(requested))"]
        if confirmed > 0 { parts.append("\(confirmed) confirmed") }
        if unreadable > 0 { parts.append("\(unreadable) sent, can\u{2019}t confirm") }
        let waiting = attempted - confirmed - unreadable - failed
        if waiting > 0 { parts.append("\(waiting) not confirmed yet") }
        if failed > 0 { parts.append("\(failed) did not take it") }
        if skipped > 0 { parts.append("\(skipped) skipped, not answering") }
        if superseded > 0 { parts.append("\(superseded) changed by hand since") }
        return parts.joined(separator: " \u{00B7} ")
    }
}

/// Who a preview could reach, worked out before anything is sent.
struct LookPreviewEligibility: Equatable {
    var requested: Int
    var eligible: Int
    var notAnswering: Int
    var notFound: Int

    var canPreview: Bool { eligible > 0 }

    /// Why there is nothing to preview. Nil when there is.
    var reason: String? {
        guard !canPreview else { return nil }
        if requested == 0 { return "Include at least one light to preview." }
        if notFound == requested {
            return requested == 1
                ? "The light in this Look hasn\u{2019}t been found on the network yet."
                : "None of the \(requested) lights in this Look have been found on the network yet."
        }
        return requested == 1
            ? "The light in this Look isn\u{2019}t answering, so there\u{2019}s nothing to preview on."
            : "None of the \(requested) lights in this Look are answering, so there\u{2019}s nothing to preview on."
    }
}

extension LightManager {
    func previewEligibility(for deviceIDs: Set<String>) -> LookPreviewEligibility {
        let found = devices.filter { deviceIDs.contains($0.id) }
        let answering = found.filter { !$0.isStale }.count
        return LookPreviewEligibility(requested: deviceIDs.count, eligible: answering,
                                      notAnswering: found.count - answering,
                                      notFound: deviceIDs.count - found.count)
    }

    func previewReport() -> LookPreviewReport? {
        guard let preview = lookPreview else { return nil }
        var report = LookPreviewReport(requested: preview.requestedIDs.count)
        report.attempted = preview.shownIDs.count
        report.superseded = preview.supersededIDs.count
        report.skipped = max(0, report.requested - report.attempted - report.superseded)
        for id in preview.shownIDs {
            let command = commandState(for: id)
            switch command.lifecycle {
            case .confirmed: report.confirmed += 1
            case .sent: report.unreadable += 1
            case .failed, .timedOut: report.failed += 1
            case .applied where !commandPendingIDs.contains(id)
                    && !commandCoordinator.state.unreadableLayoutIDs.contains(id):
                // Read back a moment ago; the badge is still settling.
                report.confirmed += 1
            default: break
            }
        }
        return report
    }

    /// Shows `snapshots` on their lights as a reversible preview. Pass the
    /// id returned last time to update the running preview in place; a stale
    /// id (the preview was ended elsewhere) returns nil and touches nothing.
    /// Returns nil, with no preview running, when no light can show it.
    @discardableResult
    func previewComposedLook(_ snapshots: [String: DeviceSnapshot], updating previewID: UUID? = nil,
                             owner: LookPreviewOwner = .rehearsal, name: String = "Look") -> UUID? {
        if let previewID {
            guard rehearsalSceneID == previewID else { return nil }
        } else {
            stopSceneRehearsal(restore: true)
        }
        // A light changed by hand mid-preview is no longer the preview's.
        let superseded = lookPreview?.supersededIDs ?? []
        let targets = devices.filter { snapshots[$0.id] != nil && !$0.isStale && !superseded.contains($0.id) }
        guard beginOrUpdatePreview(on: targets, requested: Set(snapshots.keys), owner: owner, name: name) else {
            return nil
        }
        for device in targets {
            guard let snap = snapshots[device.id] else { continue }
            applySceneSnapshot(snap, to: device)
        }
        let requested = snapshots.count
        lastActionSummary = targets.count == requested
            ? "Previewing \u{201C}\(name)\u{201D} on \(requested) light\(requested == 1 ? "" : "s")"
            : "Previewing \u{201C}\(name)\u{201D} on \(targets.count) of \(requested) lights"
        return rehearsalSceneID
    }

    /// Takes the lights a preview is about to show, keeping each one's true
    /// opening state, and gives back any that left it. With no light to show
    /// it on, the preview ends and this returns false.
    func beginOrUpdatePreview(on targets: [LightDevice], requested: Set<String>,
                              owner: LookPreviewOwner, name: String, id: UUID = UUID()) -> Bool {
        let targetIDs = Set(targets.map(\.id))
        let originals = Dictionary(rehearsalSnapshot.map { ($0.deviceID, $0) },
                                   uniquingKeysWith: { first, _ in first })
        restoreDeviceStates(rehearsalSnapshot.filter { !targetIDs.contains($0.deviceID) })
        guard !targets.isEmpty else {
            endPreviewSession()
            return false
        }
        cancelIdentifications(deviceIDs: targetIDs, restore: true)
        let inherited = stopEffects(touching: targetIDs)
        cancelPendingBrightness(deviceIDs: targetIDs)
        // A queued solid-colour write must not land after an immediate panel
        // or matrix write and flatten the preview back to one colour.
        commandCoordinator.cancel(deviceIDs: targetIDs)
        rehearsalSnapshot = targets.map { originals[$0.id] ?? inherited[$0.id] ?? snapshot($0) }
        if rehearsalSceneID == nil || lookPreview == nil {
            lookPreview = LookPreview(id: id, owner: owner, name: name, requestedIDs: requested, shownIDs: targetIDs)
            rehearsalSceneID = id
        } else {
            lookPreview?.name = name
            lookPreview?.requestedIDs = requested
            lookPreview?.shownIDs = targetIDs
        }
        previewIsNewestChange = true
        recomputeCanUndo()
        return true
    }

    /// Something else now owns these lights: a control, a Look, a show. The
    /// preview gives up its claim, so ending it later cannot undo that.
    /// Returns the opening state of the lights it let go.
    @discardableResult
    func supersedePreview(deviceIDs: Set<String>) -> [String: LightRuntimeSnapshot] {
        guard var preview = lookPreview else { return [:] }
        previewIsNewestChange = false
        let taken = preview.shownIDs.intersection(deviceIDs)
        guard !taken.isEmpty else { return [:] }
        let openings = Dictionary(rehearsalSnapshot.filter { taken.contains($0.deviceID) }.map { ($0.deviceID, $0) },
                                  uniquingKeysWith: { first, _ in first })
        rehearsalSnapshot.removeAll { taken.contains($0.deviceID) }
        preview.shownIDs.subtract(taken)
        preview.supersededIDs.formUnion(taken)
        if preview.shownIDs.isEmpty { endPreviewSession() } else { lookPreview = preview }
        return openings
    }

    /// Ends the running preview only if `owner` started it. A composer that
    /// closes has no say over a preview the shelf is running.
    func endPreview(ownedBy owner: LookPreviewOwner, restore: Bool) {
        guard lookPreview?.owner == owner else { return }
        stopSceneRehearsal(restore: restore)
    }

    /// Ends the running preview. Restore puts back the lights it still holds;
    /// keeping it leaves them as they are, with one Undo back to before.
    func stopSceneRehearsal(restore: Bool = true) {
        guard rehearsalSceneID != nil else { return }
        let held = rehearsalSnapshot
        let count = held.count
        endPreviewSession()
        if restore {
            let ids = Set(held.map(\.deviceID))
            cancelPendingBrightness(deviceIDs: ids)
            commandCoordinator.cancel(deviceIDs: ids)
            restoreDeviceStates(held)
            lastActionSummary = "Preview ended. \(count) light\(count == 1 ? " is" : "s are") back to how \(count == 1 ? "it was" : "they were")."
        } else if !held.isEmpty {
            undoStack.append(held)
            if undoStack.count > undoLimit { undoStack.removeFirst() }
            redoStack.removeAll()
            canRedo = false
            lastChangeTime = [:]
            recomputeCanUndo()
            lastActionSummary = "Kept the preview on \(count) light\(count == 1 ? "" : "s")"
        }
    }

    private func endPreviewSession() {
        rehearsalSnapshot = []
        lookPreview = nil
        previewIsNewestChange = false
        rehearsalSceneID = nil
        recomputeCanUndo()
    }
}

// MARK: - Saving Looks
//
// A Look counts as saved once storage has it, not before. Each of these builds
// the changed configuration, writes it, and only then publishes it; when the
// write fails nothing in the app changes and the caller gets the reason.

enum DurableSaveError: LocalizedError, Equatable {
    case storage(String)
    case nothingToSave(String)

    var errorDescription: String? {
        switch self {
        case .storage(let reason): return "Not saved: \(reason)"
        case .nothingToSave(let reason): return reason
        }
    }
}

extension LightManager {
    /// Writes a changed configuration and returns it. Nothing is published
    /// here: callers adopt the parts they changed once this has returned.
    @discardableResult
    func commitDurably(_ change: (inout PersistedApplicationState) -> Void) throws -> PersistedApplicationState {
        var candidate = persistedApplicationState()
        change(&candidate)
        // The Sample Room has no storage of its own to fail.
        guard demoWorkspaceController.allowsLivePersistence else { return candidate }
        do {
            try writeState(candidate)
        } catch {
            throw DurableSaveError.storage(error.localizedDescription)
        }
        // The candidate carried every change that was waiting to be written.
        deferredPersistenceTask?.cancel()
        deferredPersistenceTask = nil
        return candidate
    }

    /// Saves the composer's draft, or throws and leaves everything as it was.
    /// `id` is the draft's own, kept across retries, so trying again can only
    /// ever produce one Look. Never sends anything to a light.
    @discardableResult
    func commitComposedLook(name: String, snapshots: [String: DeviceSnapshot],
                            replacing lookID: UUID? = nil, id: UUID = UUID()) throws -> LightingScene {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw DurableSaveError.nothingToSave("Give this Look a name first.") }
        guard !snapshots.isEmpty else {
            throw DurableSaveError.nothingToSave("Include at least one light to save this Look.")
        }
        if let existing = scenes.first(where: { $0.id == lookID ?? id }) {
            let updated = LightingScene(id: existing.id, name: trimmed, snapshots: snapshots,
                                        createdAt: existing.createdAt)
            try commitSceneUpdate(updated, revisionLabel: "Before composer edit")
            return updated
        }
        let look = LightingScene(id: id, name: trimmed, snapshots: snapshots)
        try commitNewLook(look)
        lastActionSummary = "Saved Look \u{201C}\(trimmed)\u{201D}"
        logActivity(.scene, title: "Look saved", detail: "\(trimmed): \(snapshots.count) fixtures")
        return look
    }

    /// `commitComposedLook` for callers with nowhere to show an error of
    /// their own: a failure is published and nil comes back.
    @discardableResult
    func saveComposedLook(name: String, snapshots: [String: DeviceSnapshot],
                          replacing lookID: UUID? = nil) -> LightingScene? {
        reportingFailure { try commitComposedLook(name: name, snapshots: snapshots, replacing: lookID) }
    }

    /// Adds a copy of a Look named "<name> copy". Sends nothing.
    @discardableResult
    func duplicateLook(_ lookID: UUID) -> LightingScene? {
        reportingFailure {
            guard let source = scenes.first(where: { $0.id == lookID }) else { return nil }
            let name = LookDraftBuilder.copyName(for: source.name, existing: scenes.map(\.name))
            let copy = LightingScene(name: name, snapshots: source.snapshots)
            try commitNewLook(copy, after: lookID)
            lastActionSummary = "Duplicated \u{201C}\(source.name)\u{201D} as \u{201C}\(name)\u{201D}"
            logActivity(.scene, title: "Look duplicated", detail: name)
            return copy
        }
    }

    func commitNewLook(_ look: LightingScene, after lookID: UUID? = nil) throws {
        let saved = try commitDurably { state in
            let index = state.scenes.firstIndex { $0.id == lookID }.map { $0 + 1 } ?? state.scenes.count
            state.scenes.insert(look, at: index)
        }
        scenes = saved.scenes
    }

    /// Replaces a Look and keeps its previous version, both or neither.
    func commitSceneUpdate(_ draft: LightingScene, revisionLabel: String) throws {
        guard let current = scenes.first(where: { $0.id == draft.id }) else { return }
        let saved = try commitDurably { state in
            guard let index = state.scenes.firstIndex(where: { $0.id == draft.id }) else { return }
            state.sceneRevisions.insert(SceneRevision(scene: current, label: revisionLabel), at: 0)
            state.sceneRevisions = Array(state.sceneRevisions.prefix(60))
            state.scenes[index] = draft
            state.sceneDrafts.removeValue(forKey: draft.id)
        }
        scenes = saved.scenes
        sceneRevisions = saved.sceneRevisions
        sceneDrafts = saved.sceneDrafts
        lastActionSummary = "Saved \(draft.name). Earlier versions are under Looks \u{203A} Previous versions."
    }

    /// A portable copy of the current configuration with this Look in it, for
    /// a draft this device could not store.
    func exportData(including look: LightingScene) throws -> Data {
        var state = persistedApplicationState()
        if let index = state.scenes.firstIndex(where: { $0.id == look.id }) {
            state.scenes[index] = look
        } else {
            state.scenes.append(look)
        }
        return try persistenceStore.exportConfiguration(from: state)
    }

    /// Runs a durable change for a caller that only needs to know whether it
    /// happened, and says why when it did not.
    @discardableResult
    func reportingFailure<Value>(_ work: () throws -> Value?) -> Value? {
        do {
            return try work()
        } catch {
            publishError("\(error.localizedDescription) Nothing was changed.")
            return nil
        }
    }
}
