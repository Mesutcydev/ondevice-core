import Foundation
import UIKit
import SwiftUI

// MARK: - LifecycleController
//
// Single authority for reacting to scene-phase transitions.
//
// Design invariants:
//  1. The SwiftUI `.onChange(of: scenePhase)` callback MUST return immediately.
//     It only signals this actor's `handle(phase:)`, never does real work.
//  2. Repeated `.inactive` events are idempotent — an epoch counter invalidates
//     stale transition work.
//  3. `.inactive` is treated as transient (Control Center, alert dialogs, app
//     switcher preview). Models are NOT unloaded; only camera-feed submission
//     is paused.
//  4. `.background` does bounded cleanup: cancel inference cooperatively, stop
//     camera, persist a small recovery breadcrumb, schedule MLX teardown with
//     an iOS background task. It does NOT block suspension.
//  5. `.active` cancels any obsolete background cleanup and resumes camera only
//     after permissions + runtime state are valid. Models are NOT auto-reloaded.

@MainActor
final class LifecycleController: Sendable {

    static let shared = LifecycleController()

    // MARK: - Epoch system

    /// Incremented on every lifecycle intent. Stale transition tasks check
    /// this after every suspension point and bail if it changed.
    private var lifecycleEpoch: UInt64 = 0

    /// Currently running background-transition task, if any. Cancelled when
    /// a new transition arrives or when `.active` is reached.
    private var backgroundTransitionTask: Task<Void, Never>?

    /// Background task identifier from UIApplication. Nil when no background
    /// task is active.
    private var bgTaskID: UIBackgroundTaskIdentifier = .invalid

    /// True when the expiration handler fired — cleanup must bail immediately.
    private var bgTaskExpired = false

    /// Tracks whether the scene is currently backgrounded and whether full
    /// model teardown was deferred for an active `BGContinuedProcessingTask`.
    private var isBackgrounded = false
    private var deferredCleanupPending = false

    // MARK: - Lifecycle entry points

    /// Called from SwiftUI's `.onChange(of: scenePhase)`. Returns immediately;
    /// all work is dispatched asynchronously.
    func handle(phase: ScenePhase) {
        // Bump the epoch so any in-flight transition work sees it's stale.
        lifecycleEpoch &+= 1
        let epoch = lifecycleEpoch

        switch phase {
        case .active:
            Task { await onActive(epoch: epoch) }
        case .inactive:
            Task { await onInactive(epoch: epoch) }
        case .background:
            Task { await onBackground(epoch: epoch) }
        @unknown default:
            break
        }
    }

    // MARK: - .inactive

    /// Transient — do NOT unload models. Pause camera, stop accepting new
    /// Lens requests. Debounce destructive cleanup because Control Center,
    /// alerts, and system overlays all trigger `.inactive`.
    private func onInactive(epoch: UInt64) async {
        guard epoch == lifecycleEpoch else { return }
        Diagnostics.shared.breadcrumb("scene inactive · epoch=\(epoch)", category: "lifecycle")

        // Camera pauses itself via its own didEnterBackground notification
        // observer. The capture session stays alive during .inactive (Control
        // Center / alert dialogs don't kill it).

        guard epoch == lifecycleEpoch else { return }

        // Stop accepting new Lens requests — any in-flight describe() will
        // complete naturally.
        LensInferenceLoop.shared.suspendNewRequests()

        RecoveryManager.shared.markRunning(
            slot: LensInferenceLoop.shared.activeRepoID != nil ? "lens" : "assistant",
            modelID: CodingAssistantService.shared.activeModelRepoID,
            operation: "inactive"
        )
    }

    // MARK: - .background

    /// Bounded cleanup. Must not block the suspension. Uses an iOS background
    /// task with an expiration handler so the OS can kill us cleanly if
    /// cleanup takes too long.
    private func onBackground(epoch: UInt64) async {
        guard epoch == lifecycleEpoch else { return }
        isBackgrounded = true
        Diagnostics.shared.breadcrumb("scene background · epoch=\(epoch)", category: "lifecycle")

        // Clear the crash marker before the first suspension point. iOS may
        // suspend or terminate a backgrounded process while an awaited
        // service shutdown is still pending; leaving the foreground marker
        // armed until after that await misclassifies an ordinary background
        // termination as a jetsam/watchdog crash on the next launch.
        CrashReporter.shared.markCleanShutdown()

        // Before generation is cancelled below: a cancelled voice reply would
        // otherwise try to reopen the mic in the background.
        VoiceConversationService.shared.suspendForBackground()

        // Acquire the background assertion before awaiting server shutdown so
        // iOS does not suspend the process mid-stop. Capture the local ID so a
        // stale task can never end a newer transition's assertion.
        let stopTaskToken = BackgroundTaskToken()
        stopTaskToken.id = beginBackgroundTask(named: "LifecycleBackgroundStop") {
            Task { @MainActor in
                let id = stopTaskToken.id
                stopTaskToken.id = .invalid
                if id != .invalid {
                    UIApplication.shared.endBackgroundTask(id)
                }
            }
        }
        await LocalAPIManager.shared.stop()
        await BridgeManager.shared.stop()
        if stopTaskToken.id != .invalid {
            UIApplication.shared.endBackgroundTask(stopTaskToken.id)
            stopTaskToken.id = .invalid
        }

        // The user can be back before both servers have stopped. Going on
        // would stop the reply they returned to, and `onActive` found the
        // servers still running, so it didn't start them.
        guard epoch == lifecycleEpoch else {
            if !isBackgrounded { await startNetworkServices() }
            return
        }

        // Cancel any previous background transition.
        backgroundTransitionTask?.cancel()

        // Mark running state BEFORE starting cleanup.
        // If we get killed mid-cleanup, next launch sees unclean exit.
        RecoveryManager.shared.markRunning(
            slot: LensInferenceLoop.shared.activeRepoID != nil ? "lens" : "assistant",
            modelID: CodingAssistantService.shared.activeModelRepoID,
            operation: "background_transition"
        )

        // Block new Lens requests IMMEDIATELY — camera stops in background.
        LensInferenceLoop.shared.suspendNewRequests()

        // If a user-initiated workload holds a granted BGContinuedProcessingTask
        // lease (Background GPU or Neural Engine Inference), keep that in-flight
        // workload alive and defer heavy runtime unload until it finishes or
        // expires. Still persist conversations and recovery metadata now.
        if BackgroundContinuedProcessingCoordinator.shared.hasGrantedLease {
            deferredCleanupPending = true
            RecoveryManager.shared.markCleanShutdown(phase: "background_continued")
            RecoveryManager.shared.flush()
            ConversationStore.shared.flush()
            Diagnostics.shared.breadcrumb(
                "background cleanup deferred for continued processing · epoch=\(epoch)",
                category: "lifecycle"
            )
            return
        }

        deferredCleanupPending = false
        beginImmediateBackgroundCleanup(epoch: epoch)
    }

    /// Invoked by `BackgroundContinuedProcessingCoordinator` once a continued
    /// task finishes or expires. If the app is still backgrounded, executes the
    /// normal bounded teardown and GPU cache reclamation.
    func performDeferredBackgroundCleanupIfNeeded() {
        guard isBackgrounded, deferredCleanupPending else { return }
        guard !BackgroundContinuedProcessingCoordinator.shared.hasGrantedLease else { return }
        deferredCleanupPending = false
        beginImmediateBackgroundCleanup(epoch: lifecycleEpoch)
    }

    private func beginImmediateBackgroundCleanup(epoch: UInt64) {
        // Remember an explicitly-started cold model load before cancellation
        // changes its state, so returning to the foreground can resume it.
        CodingAssistantService.shared.noteLifecycleInterruption()

        // Cancel active generation cooperatively. This sets the cancel flag
        // so the next token-iteration sees it and unwinds.
        CodingAssistantService.shared.stopGeneration()
        FastVLMService.shared.stopGeneration()
        ImageGenerationService.shared.cancel()
        MLXVisionService.shared.cancelCurrentInference()

        guard epoch == lifecycleEpoch else { return }

        // Save the minimal recovery record synchronously (small, atomic write).
        RecoveryManager.shared.markCleanShutdown(phase: "background")
        RecoveryManager.shared.flush()

        // Persist the conversation store. scheduleSave() is async; flush()
        // writes immediately but is small JSON.
        ConversationStore.shared.flush()

        // Begin a background task for MLX teardown. End any stale ID first so
        // rapid transitions cannot leak a previous assertion.
        endBackgroundTaskIfNeeded()
        bgTaskExpired = false
        let taskID = beginBackgroundTask(named: "LifecycleCleanup") { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.bgTaskExpired = true
                self.backgroundTransitionTask?.cancel()
                Diagnostics.shared.breadcrumb("background task expired", category: "lifecycle")
                // iOS kills an app whose expired task is still open, and the
                // cleanup's own defer only runs once its awaits return. The
                // flag stays set so the cleanup still sees the expiry.
                self.endBackgroundTask(id: self.bgTaskID, resetExpired: false)
            }
        }
        bgTaskID = taskID

        backgroundTransitionTask = Task {
            defer { endBackgroundTask(id: taskID) }

            await performBackgroundCleanup(epoch: epoch)
        }
    }

    private func performBackgroundCleanup(epoch: UInt64) async {
        Diagnostics.shared.breadcrumb("background cleanup begin · epoch=\(epoch)", category: "lifecycle")

        // 1. Cancel any in-flight MLX inference cooperatively.
        //    stopGeneration() was called above; now wait for the task to unwind.
        await CodingAssistantService.shared.cancelAndDrainInference()

        ConversationStore.shared.flush()

        guard epoch == lifecycleEpoch else { return }
        guard !bgTaskExpired else {
            Diagnostics.shared.breadcrumb("background cleanup aborted · expiration", category: "lifecycle")
            return
        }

        // 2. Unload heavy MLX runtimes. Single-heavy-runtime policy enforced
        //    by CodingAssistantService.unload() and LensInferenceLoop.unload().
        await CodingAssistantService.shared.unloadAndWaitForCleanup()
        LensInferenceLoop.shared.unload()
        FastVLMService.shared.unload()
        await LlamaCppVLMService.shared.unloadAndWaitForCleanup()

        guard epoch == lifecycleEpoch else { return }
        guard !bgTaskExpired else {
            Diagnostics.shared.breadcrumb("background cleanup aborted · expiration during unload", category: "lifecycle")
            return
        }

        // 3. Clear MLX GPU caches after all runtimes are released.
        await MLXGenerationGate.shared.clearCacheWhenIdle()

        Diagnostics.shared.breadcrumb("background cleanup complete · epoch=\(epoch)", category: "lifecycle")
    }

    // MARK: - .active

    private func onActive(epoch: UInt64) async {
        guard epoch == lifecycleEpoch else { return }
        isBackgrounded = false
        deferredCleanupPending = false
        Diagnostics.shared.breadcrumb("scene active · epoch=\(epoch)", category: "lifecycle")
        await startNetworkServices()

        // Cancel any background cleanup that's still running — we're back.
        backgroundTransitionTask?.cancel()
        endBackgroundTaskIfNeeded()

        // Re-arm the unclean-exit marker. A kill while active leaves it set.
        CrashReporter.shared.markRunning()
        RecoveryManager.shared.markRunning(
            slot: "foreground",
            modelID: CodingAssistantService.shared.activeModelRepoID,
            operation: "active"
        )

        // Resume Lens request acceptance.
        LensInferenceLoop.shared.resumeNewRequests()

        // Camera handles its own lifecycle via willEnterForeground notification.
        // Do not normally auto-load a large model. The sole exception is an
        // explicit cold load that this lifecycle controller interrupted when
        // the app backgrounded; resume that same selection without reporting
        // a false model failure.
        await CodingAssistantService.shared.resumeInterruptedLoadIfNeeded()
        // The local API's opt-in load follows lifecycle recovery so a
        // background cleanup cannot immediately unload the selected model.
        await LocalAPIManager.shared.autoLoadModelIfEnabled()
        await BackgroundModelDownloadRecovery.restore()
        Diagnostics.shared.breadcrumb("scene active complete · epoch=\(epoch)", category: "lifecycle")
    }

    private func startNetworkServices() async {
        guard !AgeAssuranceManager.shared.isBlockedUnder13,
              !LegalAcceptanceManager.shared.needsAnyAcceptance else { return }
        if AppSettings.shared.localAPIEnabled {
            await LocalAPIManager.shared.start()
        }
        // A paired Mac must be able to reconnect after an app relaunch without
        // requiring the user to open the Mac settings sheet first. The pairing
        // credentials already authorize the client; starting the LAN listener
        // here only restores the previously established local connection.
        if !BridgePairingStore.shared.clients().isEmpty,
           BridgeManager.shared.serverState == .stopped {
            await BridgeManager.shared.start()
        }
    }

    // MARK: - Background task management

    private final class BackgroundTaskToken: @unchecked Sendable {
        var id: UIBackgroundTaskIdentifier = .invalid
    }

    private func beginBackgroundTask(
        named name: String,
        expirationHandler: @escaping () -> Void
    ) -> UIBackgroundTaskIdentifier {
        UIApplication.shared.beginBackgroundTask(withName: name, expirationHandler: expirationHandler)
    }

    private func endBackgroundTask(id: UIBackgroundTaskIdentifier, resetExpired: Bool = true) {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        if bgTaskID == id {
            bgTaskID = .invalid
            if resetExpired {
                bgTaskExpired = false
            }
        }
    }

    private func endBackgroundTaskIfNeeded() {
        guard bgTaskID != .invalid else { return }
        endBackgroundTask(id: bgTaskID)
    }
}
