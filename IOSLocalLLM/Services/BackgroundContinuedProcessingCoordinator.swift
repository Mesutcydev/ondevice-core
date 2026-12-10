import Foundation
#if canImport(BackgroundTasks) && os(iOS) && !targetEnvironment(macCatalyst)
import BackgroundTasks
#endif

// MARK: - BackgroundContinuedProcessingCoordinator
//
// Coordinates iOS 26+ `BGContinuedProcessingTask` leases for user-initiated
// GPU (MLX, llama.cpp, Image Generation) and Neural Engine (Core AI, Core ML,
// MPSGraph) workloads so an in-flight generation can finish cleanly if the
// user switches apps instead of being aborted on backgrounding.
//
// Safety invariants preserved:
//   1. Strictly entitlement-gated via `EntitlementsProbe` (signature + profile)
//      and hardware-gated via `BGTaskScheduler.supportedResources`. Unentitled
//      sideloads, unsupported devices, and Mac Catalyst degrade cleanly to
//      foreground-only execution with zero traps.
//   2. Only acquires `MLXGenerationGate`'s background GPU lease AFTER the OS
//      actually invokes the `BGContinuedProcessingTask` launch handler for a
//      `.gpu` request, and drops the lease immediately on completion or
//      `expirationHandler`.
//   3. Expiration always triggers cooperative cancellation and notifies
//      `LifecycleController` to run deferred background cleanup.

@MainActor
final class BackgroundContinuedProcessingCoordinator {

    static let shared = BackgroundContinuedProcessingCoordinator()

    static let identifierPrefix = "com.token.TokenAI.continued-inference."

    enum WorkloadKind: Sendable, Equatable {
        /// Metal / MLX / llama.cpp / Stable Diffusion workloads requiring GPU.
        case gpu
        /// Core AI / Core ML / MPSGraph workloads using the Neural Engine.
        case neuralEngine
    }

    struct Availability: Sendable, Equatable {
        let gpuEntitled: Bool
        let gpuHardwareSupported: Bool
        let neuralEngineEntitled: Bool

        var canContinueGPU: Bool { gpuEntitled && gpuHardwareSupported }
        var canContinueNeuralEngine: Bool { neuralEngineEntitled }

        func canContinue(_ kind: WorkloadKind) -> Bool {
            switch kind {
            case .gpu: return canContinueGPU
            case .neuralEngine: return canContinueNeuralEngine
            }
        }
    }

    private struct ActiveLease {
        let tokenID: String
        let taskIdentifier: String
        let kind: WorkloadKind
        let totalUnitCount: Int64
        let onExpire: @MainActor () -> Void
        #if canImport(BackgroundTasks) && os(iOS) && !targetEnvironment(macCatalyst)
        var task: BGContinuedProcessingTask?
        #endif
    }

    private var activeLease: ActiveLease?
    private var registeredTaskIdentifiers = Set<String>()
    private var gpuLeaseEpoch: UInt64 = 0

    private init() {}

    /// Pure availability snapshot for diagnostics and policy decisions.
    static func currentAvailability() -> Availability {
        let gpuEntitled = EntitlementsProbe.isBackgroundGPUUsable
        let aneEntitled = EntitlementsProbe.isBackgroundInferenceUsable
        #if canImport(BackgroundTasks) && os(iOS) && !targetEnvironment(macCatalyst)
        let gpuSupported = BGTaskScheduler.supportedResources.contains(.gpu)
        #else
        let gpuSupported = false
        #endif
        return Availability(
            gpuEntitled: gpuEntitled,
            gpuHardwareSupported: gpuSupported,
            neuralEngineEntitled: aneEntitled
        )
    }

    /// True while a continued-processing lease has been submitted or granted
    /// for an in-flight workload.
    var hasActiveLease: Bool {
        activeLease != nil
    }

    /// True only when the OS has actively granted a continued-processing task
    /// (GPU or Neural Engine) right now.
    var hasGrantedLease: Bool {
        guard let lease = activeLease else { return false }
        #if canImport(BackgroundTasks) && os(iOS) && !targetEnvironment(macCatalyst)
        return lease.task != nil
        #else
        return false
        #endif
    }

    /// True only when the OS has actively granted a `.gpu` continued-processing
    /// task right now.
    var hasGrantedGPULease: Bool {
        guard let lease = activeLease, lease.kind == .gpu else { return false }
        #if canImport(BackgroundTasks) && os(iOS) && !targetEnvironment(macCatalyst)
        return lease.task != nil
        #else
        return false
        #endif
    }

    private static func taskIdentifier(for kind: WorkloadKind) -> String {
        switch kind {
        case .gpu: return identifierPrefix + "gpu"
        case .neuralEngine: return identifierPrefix + "ane"
        }
    }

    private func setGPULeaseOnGate(_ active: Bool) {
        gpuLeaseEpoch &+= 1
        let epoch = gpuLeaseEpoch
        Task { await MLXGenerationGate.shared.setBackgroundGPULeaseActive(active, epoch: epoch) }
    }

    /// Request a continued-processing lease for a user-initiated workload.
    /// Returns a lease token ID if submitted, or `nil` if unsupported /
    /// unentitled / rejected by the scheduler.
    @discardableResult
    func begin(
        kind: WorkloadKind,
        title: String,
        subtitle: String,
        totalUnitCount: Int64 = 100,
        onExpire: @escaping @MainActor () -> Void
    ) -> String? {
        let availability = Self.currentAvailability()
        guard availability.canContinue(kind) else { return nil }

        // Only one heavy continued inference workload at a time (single-heavy-
        // runtime residency policy).
        if let existing = activeLease {
            finish(leaseID: existing.tokenID, success: false)
        }

        #if canImport(BackgroundTasks) && os(iOS) && !targetEnvironment(macCatalyst)
        let taskIdentifier = Self.taskIdentifier(for: kind)
        let tokenID = "\(taskIdentifier).\(UUID().uuidString.prefix(8))"

        if !registeredTaskIdentifiers.contains(taskIdentifier) {
            let registered = BGTaskScheduler.shared.register(
                forTaskWithIdentifier: taskIdentifier,
                using: nil
            ) { [weak self] bgTask in
                guard let continuedTask = bgTask as? BGContinuedProcessingTask else {
                    bgTask.setTaskCompleted(success: false)
                    return
                }
                // BGTask.h requires setting expirationHandler synchronously
                // before the launch handler returns.
                continuedTask.expirationHandler = { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.handleExpiration(taskIdentifier: taskIdentifier)
                    }
                }
                Task { @MainActor [weak self] in
                    self?.attach(continuedTask, taskIdentifier: taskIdentifier)
                }
            }

            guard registered else {
                Diagnostics.shared.breadcrumb(
                    "continued processing registration failed · id=\(taskIdentifier)",
                    category: "lifecycle"
                )
                return nil
            }
            registeredTaskIdentifiers.insert(taskIdentifier)
        }

        let request = BGContinuedProcessingTaskRequest(
            identifier: taskIdentifier,
            title: title,
            subtitle: subtitle
        )
        request.strategy = .fail
        if kind == .gpu {
            request.requiredResources = .gpu
        }

        activeLease = ActiveLease(
            tokenID: tokenID,
            taskIdentifier: taskIdentifier,
            kind: kind,
            totalUnitCount: max(1, totalUnitCount),
            onExpire: onExpire,
            task: nil
        )

        // BGTaskScheduler.h warns against calling submitTaskRequest on the main thread.
        Task.detached(priority: .utility) { [weak self] in
            BGTaskScheduler.shared.submitTaskRequest(request) { error in
                guard let error else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.activeLease?.tokenID == tokenID else { return }
                    Diagnostics.shared.breadcrumb(
                        "continued processing submit rejected · \(error.localizedDescription)",
                        category: "lifecycle"
                    )
                    let wasGPU = self.activeLease?.kind == .gpu
                    self.activeLease = nil
                    if wasGPU {
                        self.setGPULeaseOnGate(false)
                    }
                    LifecycleController.shared.performDeferredBackgroundCleanupIfNeeded()
                }
            }
        }

        Diagnostics.shared.breadcrumb(
            "continued processing submitted · kind=\(kind) id=\(tokenID)",
            category: "lifecycle"
        )
        return tokenID
        #else
        return nil
        #endif
    }

    /// Report progress so iOS knows the continued task is advancing and does
    /// not expire it as stalled.
    func updateProgress(
        leaseID: String?,
        completedUnitCount: Int64,
        totalUnitCount: Int64? = nil,
        title: String? = nil,
        subtitle: String? = nil
    ) {
        guard let leaseID, let lease = activeLease, lease.tokenID == leaseID else { return }
        #if canImport(BackgroundTasks) && os(iOS) && !targetEnvironment(macCatalyst)
        guard let task = lease.task else { return }
        if let totalUnitCount, totalUnitCount > 0 {
            task.progress.totalUnitCount = totalUnitCount
        }
        task.progress.completedUnitCount = min(completedUnitCount, task.progress.totalUnitCount)
        if let title, let subtitle {
            task.updateTitle(title, subtitle: subtitle)
        }
        #endif
    }

    /// Complete an active continued-processing lease and release any background
    /// GPU permission immediately.
    func finish(leaseID: String?, success: Bool) {
        guard let leaseID, let lease = activeLease, lease.tokenID == leaseID else { return }
        activeLease = nil

        if lease.kind == .gpu {
            setGPULeaseOnGate(false)
        }

        #if canImport(BackgroundTasks) && os(iOS) && !targetEnvironment(macCatalyst)
        if let task = lease.task {
            if success, task.progress.completedUnitCount < task.progress.totalUnitCount {
                task.progress.completedUnitCount = task.progress.totalUnitCount
            }
            task.setTaskCompleted(success: success)
        } else {
            // Cancel the pending request so it doesn't count against iOS's
            // pending-task cap or fire late after the workload ended.
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: lease.taskIdentifier)
        }
        #endif

        Diagnostics.shared.breadcrumb(
            "continued processing finished · success=\(success) id=\(leaseID)",
            category: "lifecycle"
        )
        LifecycleController.shared.performDeferredBackgroundCleanupIfNeeded()
    }

    // MARK: - Internal

    #if canImport(BackgroundTasks) && os(iOS) && !targetEnvironment(macCatalyst)
    private func attach(
        _ task: BGContinuedProcessingTask,
        taskIdentifier: String
    ) {
        guard var lease = activeLease, lease.taskIdentifier == taskIdentifier, lease.task == nil else {
            task.setTaskCompleted(success: false)
            return
        }

        task.progress.totalUnitCount = max(1, lease.totalUnitCount)
        lease.task = task
        activeLease = lease

        if lease.kind == .gpu {
            setGPULeaseOnGate(true)
        }

        Diagnostics.shared.breadcrumb(
            "continued processing granted · kind=\(lease.kind) id=\(lease.tokenID)",
            category: "lifecycle"
        )
    }

    private func handleExpiration(taskIdentifier: String) {
        guard let lease = activeLease, lease.taskIdentifier == taskIdentifier else { return }
        activeLease = nil

        Diagnostics.shared.breadcrumb(
            "continued processing expired · kind=\(lease.kind) id=\(lease.tokenID)",
            category: "lifecycle"
        )

        if lease.kind == .gpu {
            setGPULeaseOnGate(false)
        }

        lease.onExpire()
        lease.task?.setTaskCompleted(success: false)
        LifecycleController.shared.performDeferredBackgroundCleanupIfNeeded()
    }
    #endif
}
