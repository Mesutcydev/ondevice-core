import Foundation

#if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
import ActivityKit

@MainActor
final class DownloadLiveActivityManager {
    static let shared = DownloadLiveActivityManager()
    private var activities: [String: Activity<DownloadActivityAttributes>] = [:]
    private var updates: [String: Task<Void, Never>] = [:]
    private var endingTasks: [String: Task<Void, Never>] = [:]
    private var endingTaskTokens: [String: UUID] = [:]
    private var endingActivityIDs: Set<String> = []
    private var pendingStartTokens: [String: UUID] = [:]
    private var pendingDisplayNames: [String: String] = [:]
    private var confirmedActiveRepoIDs: Set<String> = []
    private var lastUpdate: [String: Date] = [:]
    private var latestStates: [String: DownloadActivityAttributes.ContentState] = [:]

    private init() {
        // Activities belong to the OS and survive process termination.
        // Keep at most one activity per repoID and immediately end duplicates.
        for activity in Activity<DownloadActivityAttributes>.activities
            where activity.activityState == .active || activity.activityState == .stale {
            let repoID = activity.attributes.repoID
            if activities[repoID] != nil {
                endActivity(activity, phase: .cancelled, immediate: true)
                continue
            }
            activities[repoID] = activity
            latestStates[repoID] = activity.content.state
        }
        // Sweep orphaned activities left behind by a prior crash after launch
        // recovery has had an opportunity to restore active background transfers.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self else { return }
            let coordinatorActiveIDs = Set(
                BackgroundDownloadCoordinator.shared.jobs.values
                    .filter { $0.state == .transferring || $0.state == .verifying }
                    .map(\.id)
            )
            self.reconcileOrphanedActivities(
                activeRepoIDs: self.confirmedActiveRepoIDs.union(coordinatorActiveIDs)
            )
        }
    }

    @discardableResult
    func start(repoID: String, displayName: String? = nil) -> Bool {
        confirmedActiveRepoIDs.insert(repoID)
        let resolvedDisplayName = displayName ?? pendingDisplayNames[repoID] ?? repoID
        pendingDisplayNames[repoID] = resolvedDisplayName

        // Query again at the user action: ActivityKit can restore its list
        // after this singleton was initialized during app launch. Never
        // re-attach an activity that a pending `end()` is about to terminate.
        if activities[repoID] == nil,
           let restored = Activity<DownloadActivityAttributes>.activities.first(where: {
               $0.attributes.repoID == repoID
                   && ($0.activityState == .active || $0.activityState == .stale)
                   && !endingActivityIDs.contains($0.id)
           }) {
            activities[repoID] = restored
            latestStates[repoID] = restored.content.state
        }
        if let activity = activities[repoID],
           !endingActivityIDs.contains(activity.id),
           activity.activityState == .active || activity.activityState == .stale {
            pendingStartTokens.removeValue(forKey: repoID)
            return true
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            pendingStartTokens.removeValue(forKey: repoID)
            return false
        }

        // If an async `end()` is still terminating a previous activity for this
        // repoID, serialize the new `request` behind it so we neither re-attach
        // the dying activity nor race two concurrent Live Activities.
        if let pendingEnd = endingTasks[repoID] {
            let token = UUID()
            pendingStartTokens[repoID] = token
            if latestStates[repoID] == nil {
                latestStates[repoID] = DownloadActivityAttributes.ContentState(
                    progress: 0, downloadedBytes: 0, totalBytes: 0,
                    currentFile: "", filesDone: 0, filesTotal: 0, phase: .downloading
                )
            }
            Task { @MainActor [weak self] in
                await pendingEnd.value
                guard let self, self.pendingStartTokens[repoID] == token else { return }
                self.pendingStartTokens.removeValue(forKey: repoID)
                guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
                let state = self.latestStates[repoID] ?? DownloadActivityAttributes.ContentState(
                    progress: 0, downloadedBytes: 0, totalBytes: 0,
                    currentFile: "", filesDone: 0, filesTotal: 0, phase: .downloading
                )
                self.requestActivity(
                    repoID: repoID,
                    displayName: self.pendingDisplayNames[repoID] ?? resolvedDisplayName,
                    state: state
                )
            }
            return true
        }

        pendingStartTokens.removeValue(forKey: repoID)
        let state = DownloadActivityAttributes.ContentState(progress: 0, downloadedBytes: 0, totalBytes: 0,
            currentFile: "", filesDone: 0, filesTotal: 0, phase: .downloading)
        return requestActivity(repoID: repoID, displayName: resolvedDisplayName, state: state)
    }

    @discardableResult
    private func requestActivity(
        repoID: String,
        displayName: String,
        state: DownloadActivityAttributes.ContentState
    ) -> Bool {
        do {
            let activity = try Activity<DownloadActivityAttributes>.request(
                attributes: .init(repoID: repoID, displayName: displayName),
                content: .init(state: state, staleDate: .now.addingTimeInterval(120)), pushType: nil)
            activities[repoID] = activity
            latestStates[repoID] = state
            return true
        } catch {
            Diagnostics.shared.breadcrumb("Download Live Activity unavailable", category: "liveactivity")
            return false
        }
    }

    /// Ends any stale or active ActivityKit activities whose `repoID` is not in
    /// `activeRepoIDs` (for example, leftovers from a prior crash).
    func reconcileOrphanedActivities(activeRepoIDs: Set<String>) {
        let orphans = Activity<DownloadActivityAttributes>.activities.filter { activity in
            (activity.activityState == .active || activity.activityState == .stale)
                && !activeRepoIDs.contains(activity.attributes.repoID)
                && !endingActivityIDs.contains(activity.id)
        }
        for activity in orphans {
            let repoID = activity.attributes.repoID
            if activities[repoID]?.id == activity.id {
                activities.removeValue(forKey: repoID)
                latestStates.removeValue(forKey: repoID)
                lastUpdate.removeValue(forKey: repoID)
                updates.removeValue(forKey: repoID)
            }
            pendingStartTokens.removeValue(forKey: repoID)
            endActivity(activity, phase: .cancelled, immediate: true)
        }
    }

    func update(repoID: String, progress: Double, downloadedBytes: Int64, totalBytes: Int64,
                currentFile: String, filesDone: Int, filesTotal: Int,
                phase: DownloadActivityAttributes.Phase = .downloading) {
        confirmedActiveRepoIDs.insert(repoID)
        let previous = latestStates[repoID]
        let state = DownloadActivityAttributes.ContentState(
            progress: min(1, max(0, progress.isFinite ? progress : 0)),
            downloadedBytes: max(0, downloadedBytes), totalBytes: max(0, totalBytes),
            currentFile: String(currentFile.prefix(100)), filesDone: filesDone, filesTotal: filesTotal, phase: phase)
        latestStates[repoID] = state
        guard let activity = activities[repoID], !endingActivityIDs.contains(activity.id) else { return }
        // Byte callbacks can arrive hundreds of times a second. Publish at
        // most once per second, plus phase changes. Serialize updates so an
        // older tick cannot land after pause, cancellation or completion.
        guard previous?.phase != phase || Date().timeIntervalSince(lastUpdate[repoID] ?? .distantPast) >= 1 else { return }
        lastUpdate[repoID] = .now
        let prior = updates[repoID]
        updates[repoID] = Task {
            await prior?.value
            guard activities[repoID]?.id == activity.id, !endingActivityIDs.contains(activity.id) else { return }
            await activity.update(.init(state: state, staleDate: .now.addingTimeInterval(120)))
        }
    }

    func finish(repoID: String) { end(repoID: repoID, phase: .completed) }
    func pause(repoID: String) { end(repoID: repoID, phase: .paused) }
    func cancel(repoID: String) { end(repoID: repoID, phase: .cancelled) }
    func fail(repoID: String, reason: String) { end(repoID: repoID, phase: .failed) }

    private func end(repoID: String, phase: DownloadActivityAttributes.Phase) {
        confirmedActiveRepoIDs.remove(repoID)
        pendingStartTokens.removeValue(forKey: repoID)
        pendingDisplayNames.removeValue(forKey: repoID)
        var matching = Activity<DownloadActivityAttributes>.activities.filter {
            $0.attributes.repoID == repoID && !endingActivityIDs.contains($0.id)
        }
        if let tracked = activities.removeValue(forKey: repoID),
           !endingActivityIDs.contains(tracked.id),
           !matching.contains(where: { $0.id == tracked.id }) {
            matching.append(tracked)
        }
        guard !matching.isEmpty else { return }
        let latest = latestStates.removeValue(forKey: repoID)
        let priorUpdate = updates.removeValue(forKey: repoID)
        let priorEnd = endingTasks[repoID]
        lastUpdate.removeValue(forKey: repoID)
        let ids = matching.map(\.id)
        endingActivityIDs.formUnion(ids)
        let token = UUID()
        endingTaskTokens[repoID] = token
        endingTasks[repoID] = Task { @MainActor [weak self] in
            await priorUpdate?.value
            await priorEnd?.value
            for activity in matching {
                var state = latest ?? activity.content.state
                state.phase = phase
                if phase == .completed { state.progress = 1; state.filesDone = state.filesTotal }
                await activity.end(.init(state: state, staleDate: nil),
                    dismissalPolicy: phase == .cancelled ? .immediate : .after(.now.addingTimeInterval(6)))
            }
            guard let self else { return }
            self.endingActivityIDs.subtract(ids)
            if self.endingTaskTokens[repoID] == token {
                self.endingTaskTokens.removeValue(forKey: repoID)
                self.endingTasks.removeValue(forKey: repoID)
            }
        }
    }

    private func endActivity(
        _ activity: Activity<DownloadActivityAttributes>,
        phase: DownloadActivityAttributes.Phase,
        immediate: Bool
    ) {
        let repoID = activity.attributes.repoID
        let id = activity.id
        endingActivityIDs.insert(id)
        let priorEnd = endingTasks[repoID]
        let token = UUID()
        endingTaskTokens[repoID] = token
        endingTasks[repoID] = Task { @MainActor [weak self] in
            await priorEnd?.value
            var state = activity.content.state
            state.phase = phase
            await activity.end(.init(state: state, staleDate: nil),
                dismissalPolicy: immediate ? .immediate : .after(.now.addingTimeInterval(6)))
            guard let self else { return }
            self.endingActivityIDs.remove(id)
            if self.endingTaskTokens[repoID] == token {
                self.endingTaskTokens.removeValue(forKey: repoID)
                self.endingTasks.removeValue(forKey: repoID)
            }
        }
    }
}
#else
@MainActor
final class DownloadLiveActivityManager {
    static let shared = DownloadLiveActivityManager()
    enum Phase { case downloading, verifying, preparing }
    @discardableResult func start(repoID: String, displayName: String? = nil) -> Bool { false }
    func reconcileOrphanedActivities(activeRepoIDs: Set<String>) {}
    func update(repoID: String, progress: Double, downloadedBytes: Int64, totalBytes: Int64,
                currentFile: String, filesDone: Int, filesTotal: Int, phase: Phase = .downloading) {}
    func finish(repoID: String) {}
    func pause(repoID: String) {}
    func cancel(repoID: String) {}
    func fail(repoID: String, reason: String) {}
}
#endif
