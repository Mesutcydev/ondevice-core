import AVFoundation
import CoreImage
import UIKit
import Combine
import os         // OSAllocatedUnfairLock

// MARK: - Frame output delegate

protocol CameraServiceDelegate: AnyObject {
    func cameraService(_ service: CameraService, didOutput pixelBuffer: CVPixelBuffer, frameIndex: Int)
}

// MARK: - CameraService

final class CameraService: NSObject, ObservableObject {
    // Published state for UI
    @Published var isRunning = false
    @Published var error: CameraError?

    // Capture configuration, demand and foreground state belong to processingQueue.
    // Permission completion may configure an idle session but never acquires ownership.
    private var isConfigured = false
    private var configurationPending = false
    private var demand = CaptureSessionDemand()
    private let ownershipID = UUID()

    // Published camera control state
    @Published private(set) var zoomFactor: CGFloat = 1.0
    @Published private(set) var minZoom: CGFloat = 1.0
    @Published private(set) var maxZoom: CGFloat = 5.0
    @Published private(set) var torchOn: Bool = false
    @Published private(set) var torchAvailable: Bool = false
    @Published private(set) var focusIndicator: CGPoint? = nil   // normalized 0–1 device coords

    // Lock-guarded delegate so processingQueue reads never race MainActor writes.
    private let delegateLock = NSLock()
    private nonisolated(unsafe) weak var _delegate: CameraServiceDelegate?
    var delegate: CameraServiceDelegate? {
        get { delegateLock.lock(); defer { delegateLock.unlock() }; return _delegate }
        set { delegateLock.lock(); _delegate = newValue; delegateLock.unlock() }
    }

    // Pending one-shot still captures. Keyed by UUID so each 2 s timeout can
    // remove and resume only its own continuation without swapping `delegate`
    // or clobbering the live preview callback.
    private let pendingOneShots = OSAllocatedUnfairLock<[UUID: CheckedContinuation<CVPixelBuffer?, Never>]>(initialState: [:])

    // Session + I/O
    let captureSession = AVCaptureSession()
    private var videoOutput = AVCaptureVideoDataOutput()
    private var videoDevice: AVCaptureDevice?
    private var cachedMinZoom: CGFloat = 1.0
    private var cachedMaxZoom: CGFloat = 5.0

    // Frame management
    private let processingQueue = DispatchQueue(label: "com.token.TokenAI.camera", qos: .userInteractive)
    private var frameIndex: Int = 0
    // Was a plain Bool. Promoted to a lock so the read-then-flip inside
    // captureOutput is one atomic critical section — the serial-queue
    // contract today makes the race window theoretical, but tying
    // correctness to that contract is fragile and the lock costs ~25 ns.
    // Drop-when-busy semantics are unchanged; only the gate plumbing is.
    private let isProcessingFrame = OSAllocatedUnfairLock<Bool>(initialState: false)

    // Lifecycle & session observers — torn down in deinit
    private var bgObserver: NSObjectProtocol?
    private var fgObserver: NSObjectProtocol?
    private var thermalObserver: NSObjectProtocol?
    private var interruptedObserver: NSObjectProtocol?
    private var interruptionEndedObserver: NSObjectProtocol?
    private var runtimeErrorObserver: NSObjectProtocol?

    // MARK: - Init / Deinit

    override init() {
        super.init()
        installLifecycleObservers()
    }

    // MARK: - Lifecycle passthrough (driven by LifecycleController)

    func deactivateForLifecycle() {
        processingQueue.async { [weak self] in
            guard let self else { return }
            self.demand.isForeground = false
            self.reconcileCapture()
        }
    }

    func reactivateForLifecycle() {
        processingQueue.async { [weak self] in
            guard let self else { return }
            self.demand.isForeground = true
            self.reconcileCapture()
        }
    }

    deinit {
        if let o = bgObserver { NotificationCenter.default.removeObserver(o) }
        if let o = fgObserver { NotificationCenter.default.removeObserver(o) }
        if let o = thermalObserver { NotificationCenter.default.removeObserver(o) }
        if let o = interruptedObserver { NotificationCenter.default.removeObserver(o) }
        if let o = interruptionEndedObserver { NotificationCenter.default.removeObserver(o) }
        if let o = runtimeErrorObserver { NotificationCenter.default.removeObserver(o) }
        let stranded = pendingOneShots.withLock { map -> [CheckedContinuation<CVPixelBuffer?, Never>] in
            let values = Array(map.values)
            map.removeAll()
            return values
        }
        for cont in stranded { cont.resume(returning: nil) }
        let session = captureSession
        processingQueue.async { if session.isRunning { session.stopRunning() } }
    }

    /// Auto-suspend the capture session when the app backgrounds so we don't
    /// pin the camera + drain battery while the user is elsewhere. Resume
    /// when they come back.
    private func installLifecycleObservers() {
        bgObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.deactivateForLifecycle()
        }
        fgObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.reactivateForLifecycle()
        }
        // Thermal degradation: halve the frame-rate cap while the device
        // is hot, restore when it cools. Raw ProcessInfo state is fine
        // here — the camera cap is cheap to flip and needs no hysteresis.
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.processingQueue.async { [weak self] in self?.applyThermalFrameRate() }
        }
        interruptedObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.wasInterruptedNotification,
            object: captureSession, queue: nil
        ) { [weak self] note in
            self?.processingQueue.async { [weak self] in
                guard let self else { return }
                let running = self.captureSession.isRunning
                let reason = (note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? NSNumber)?.intValue
                Diagnostics.shared.warning(
                    "capture session interrupted (reason=\(reason.map(String.init) ?? "unknown"))",
                    category: "camera"
                )
                DispatchQueue.main.async { [weak self] in
                    self?.isRunning = running
                }
            }
        }
        interruptionEndedObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.interruptionEndedNotification,
            object: captureSession, queue: nil
        ) { [weak self] _ in
            self?.processingQueue.async { [weak self] in
                guard let self else { return }
                Diagnostics.shared.notice("capture session interruption ended", category: "camera")
                DispatchQueue.main.async { [weak self] in
                    if case .configurationFailed = self?.error {
                        self?.error = nil
                    }
                }
                self.reconcileCapture()
            }
        }
        runtimeErrorObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: captureSession, queue: nil
        ) { [weak self] note in
            self?.processingQueue.async { [weak self] in
                guard let self else { return }
                let nsError = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
                let description = nsError?.localizedDescription ?? "unknown runtime error"
                Diagnostics.shared.warning("capture session runtime error: \(description)", category: "camera")
                let running = self.captureSession.isRunning
                let shouldRecover = nsError?.code == AVError.Code.mediaServicesWereReset.rawValue
                if shouldRecover {
                    self.reconcileCapture()
                } else {
                    DispatchQueue.main.async { [weak self] in
                        self?.isRunning = running
                        if !running {
                            self?.error = .configurationFailed
                        }
                    }
                }
            }
        }
    }

    // MARK: - Setup

    func configure() {
        processingQueue.async { [weak self] in
            guard let self, !self.isConfigured, !self.configurationPending else { return }
            self.configurationPending = true
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                self?.processingQueue.async { [weak self] in
                    guard let self else { return }
                    self.configurationPending = false
                    if granted { self.setupSession() }
                    else { DispatchQueue.main.async { self.error = .permissionDenied } }
                }
            }
        }
    }

    private func setupSession() {
        dispatchPrecondition(condition: .onQueue(processingQueue))
        guard !isConfigured else { return }
        captureSession.beginConfiguration()
        defer {
            captureSession.commitConfiguration()
            reconcileCapture()
        }

        // Use the best back camera on iPhone 17 Pro Max
        videoDevice = bestBackCamera()
        guard let device = videoDevice,
              let input = try? AVCaptureDeviceInput(device: device) else {
            DispatchQueue.main.async { self.error = .deviceUnavailable }
            return
        }

        // 1080p, not 4K. The only consumer of these buffers is a VLM
        // sampling only on user-triggered captures plus short follow-up bursts
        // (the model downsamples to well
        // below 1080p anyway) — running the sensor + ISP at 4K was pure
        // thermal/battery cost with zero caption-quality benefit.
        captureSession.sessionPreset = .hd1920x1080

        guard captureSession.canAddInput(input), captureSession.canAddOutput(videoOutput) else {
            DispatchQueue.main.async { self.error = .deviceUnavailable }
            return
        }
        captureSession.addInput(input)

        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: processingQueue)

        if captureSession.canAddOutput(videoOutput) {
            captureSession.addOutput(videoOutput)
        }

        // Lock to portrait. The Lens is a still-capture/analysis surface, not a
        // video recorder, so the preview is capped below 30 fps to reduce ISP
        // work and heat while keeping framing responsive.
        if let connection = videoOutput.connection(with: .video) {
            connection.videoRotationAngle = 90
            if connection.isVideoStabilizationSupported {
                // ANY stabilisation mode crops the sensor for headroom; on
                // this hardware that crop renders as a visible centred
                // translucent band against the full-bleed preview. With
                // `cinematicExtended` it was severe, with `.standard` it was
                // a faint ghost. `.off` is what finally clears it — and the
                // app doesn't need stabilisation: the only consumer of the
                // pixel buffers is a still-frame VLM, not a video recorder.
                connection.preferredVideoStabilizationMode = .off
            }
        }

        isConfigured = true
        configureFrameRate(for: device, targetFPS: 24)

        // Surface camera capabilities for UI
        let minAvailable = Swift.max(1.0, device.minAvailableVideoZoomFactor)
        let maxAvailable = Swift.min(10.0, device.maxAvailableVideoZoomFactor)
        let initialZoom = device.videoZoomFactor
        let hasTorch = device.hasTorch && device.isTorchAvailable
        cachedMinZoom = minAvailable
        cachedMaxZoom = maxAvailable
        DispatchQueue.main.async { [weak self] in
            self?.minZoom = minAvailable
            self?.maxZoom = maxAvailable
            self?.zoomFactor = initialZoom
            self?.torchAvailable = hasTorch
        }
    }

    private func bestBackCamera() -> AVCaptureDevice? {
        // Prefer ProRes-capable camera for highest quality
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInTripleCamera, .builtInDualWideCamera, .builtInWideAngleCamera],
            mediaType: .video,
            position: .back
        )
        if let back = discovery.devices.first { return back }

        #if targetEnvironment(macCatalyst)
        // Macs have no rear camera. Fall back to whatever video device is
        // present (built-in FaceTime camera, Continuity Camera, or an
        // external/USB webcam) so the Lens still works; if none exists the
        // caller surfaces `.deviceUnavailable` and the UI degrades.
        let anyVideo = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        )
        return anyVideo.devices.first ?? AVCaptureDevice.default(for: .video)
        #else
        return nil
        #endif
    }

    private func configureFrameRate(for device: AVCaptureDevice, targetFPS: Int) {
        guard let format = device.formats.last(where: {
            let dims = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
            return dims.width >= 1920 &&
                   $0.videoSupportedFrameRateRanges.contains(where: { $0.maxFrameRate >= Double(targetFPS) })
        }) else { return }

        do {
            try device.lockForConfiguration()
            device.activeFormat = format
            applyFrameDurations(device, format: format, targetFPS: targetFPS)
            device.unlockForConfiguration()
        } catch {
            Diagnostics.shared.warning(
                "lockForConfiguration failed: \(error.localizedDescription)",
                category: "camera"
            )
        }
    }

    /// Retunes ONLY the frame-duration caps on the already-selected active
    /// format — no `activeFormat` reassignment. The thermal governor uses
    /// this: reselecting and assigning `activeFormat` on every thermal
    /// transition tears down and rebuilds the format, glitching the preview
    /// and dropping frames. The format chosen at setup already spans the
    /// 12–24 fps range, so only the min/max duration needs to move.
    private func setFrameRateCapOnly(for device: AVCaptureDevice, targetFPS: Int) {
        do {
            try device.lockForConfiguration()
            applyFrameDurations(device, format: device.activeFormat, targetFPS: targetFPS)
            device.unlockForConfiguration()
        } catch {
            Diagnostics.shared.warning(
                "frame-rate retune failed: \(error.localizedDescription)",
                category: "camera"
            )
        }
    }

    /// Sets the min/max frame durations for a target fps cap. Caller holds the
    /// device configuration lock. Cap at `targetFPS` but DON'T pin: min frame
    /// duration is the SHORTEST frame time (highest fps) — setting it to
    /// 1/target caps the rate. Max frame duration is the LONGEST frame time
    /// (lowest fps) — leaving it at the format's supported maximum lets
    /// auto-exposure stretch frames in low light and lets the thermal governor
    /// drop the rate when hot. The previous min == max pin defeated both.
    private func applyFrameDurations(_ device: AVCaptureDevice,
                                     format: AVCaptureDevice.Format,
                                     targetFPS: Int) {
        device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: CMTimeScale(targetFPS))
        if let longest = format.videoSupportedFrameRateRanges
            .map(\.maxFrameDuration)
            .max(by: { CMTimeCompare($0, $1) < 0 }) {
            device.activeVideoMaxFrameDuration = longest
        } else {
            device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: CMTimeScale(targetFPS))
        }
    }

    /// Thermal degradation (L2): drop the frame-rate cap to 12 fps when
    /// the device is .serious/.critical, restore 24 fps at .nominal/.fair.
    /// Frame rate only — the session preset and active format are untouched.
    private func applyThermalFrameRate() {
        dispatchPrecondition(condition: .onQueue(processingQueue))
        guard captureSession.isRunning, let device = videoDevice else { return }
        switch ProcessInfo.processInfo.thermalState {
        case .serious, .critical:
            setFrameRateCapOnly(for: device, targetFPS: 12)
        default:
            setFrameRateCapOnly(for: device, targetFPS: 24)
        }
    }

    // MARK: - Start / Stop

    func start() {
        processingQueue.async { [weak self] in
            guard let self else { return }
            self.demand.isRequested = true
            self.reconcileCapture()
        }
    }

    func stop() {
        processingQueue.async { [weak self] in
            guard let self else { return }
            self.demand.isRequested = false
            self.reconcileCapture()
        }
    }

    private func reconcileCapture() {
        dispatchPrecondition(condition: .onQueue(processingQueue))
        let shouldRun = isConfigured && demand.shouldRun
        if shouldRun != captureSession.isRunning {
            if shouldRun { captureSession.startRunning() }
            else { captureSession.stopRunning() }
            #if DEBUG
            Logger(subsystem: "com.token.TokenAI", category: "sensor-ownership")
                .debug("camera operation=\(self.ownershipID.uuidString, privacy: .public) running=\(self.captureSession.isRunning) requested=\(self.demand.isRequested) foreground=\(self.demand.isForeground)")
            #endif
        }
        let running = captureSession.isRunning
        DispatchQueue.main.async { [weak self] in self?.isRunning = running }
    }

    // MARK: - Camera controls (zoom, focus, torch)

    /// Smoothly ramps the zoom factor. Clamped to [minZoom, maxZoom].
    func setZoom(_ factor: CGFloat, ramped: Bool = false) {
        processingQueue.async { [weak self] in
            guard let self, let device = self.videoDevice else { return }
            let clamped = max(self.cachedMinZoom, min(self.cachedMaxZoom, factor))
            do {
                try device.lockForConfiguration()
                if ramped {
                    device.ramp(toVideoZoomFactor: clamped, withRate: 2.0)
                } else {
                    device.videoZoomFactor = clamped
                }
                device.unlockForConfiguration()
                DispatchQueue.main.async { [weak self] in
                    self?.zoomFactor = clamped
                }
            } catch {
                Diagnostics.shared.warning(
                    "zoom failed: \(error.localizedDescription)",
                    category: "camera"
                )
            }
        }
    }

    /// Focuses + meters at a point in the preview's normalized 0–1 coordinate
    /// space (top-left origin). Updates `focusIndicator` for the overlay reticle.
    func focus(at previewPoint: CGPoint) {
        processingQueue.async { [weak self] in
            guard let self, let device = self.videoDevice else { return }
            // AVCaptureDevice expects 0..1 in device coords (landscape).
            // The connection rotation is 90°, so SwiftUI (x, y) → device (y, 1-x).
            let devicePoint = CGPoint(x: previewPoint.y, y: 1.0 - previewPoint.x)
            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = devicePoint
                }
                if device.isFocusModeSupported(.autoFocus) {
                    device.focusMode = .autoFocus
                }
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = devicePoint
                }
                if device.isExposureModeSupported(.autoExpose) {
                    device.exposureMode = .autoExpose
                }
                device.unlockForConfiguration()
            } catch {
                Diagnostics.shared.warning(
                    "focus failed: \(error.localizedDescription)",
                    category: "camera"
                )
                return
            }

            DispatchQueue.main.async { [weak self] in
                self?.focusIndicator = previewPoint
                // Hide the reticle after 1.2s
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                    if self?.focusIndicator == previewPoint {
                        self?.focusIndicator = nil
                    }
                }
            }
        }
    }

    /// Toggles or sets the torch state. No-op when torch is not available.
    func setTorch(on: Bool) {
        processingQueue.async { [weak self] in
            guard let self, let device = self.videoDevice, device.hasTorch, device.isTorchAvailable else { return }
            do {
                try device.lockForConfiguration()
                if on {
                    try device.setTorchModeOn(level: 1.0)
                } else {
                    device.torchMode = .off
                }
                device.unlockForConfiguration()
                DispatchQueue.main.async { [weak self] in
                    self?.torchOn = on
                }
            } catch {
                Diagnostics.shared.warning(
                    "torch failed: \(error.localizedDescription)",
                    category: "camera"
                )
            }
        }
    }

    func toggleTorch() { setTorch(on: !torchOn) }

    // MARK: - Capture still for FastVLM

    /// Grabs the next frame from the live 1080p stream. No reconfiguration
    /// happens — 1080p comfortably exceeds what any of the VLM consumers
    /// can ingest, and a one-shot 4K preset flip would glitch the preview
    /// for no caption-quality gain.
    func captureHighResFrame() async -> CVPixelBuffer? {
        // The live output already delivers full-res (1080p) frames; just grab the next one.
        let id = UUID()
        return await withCheckedContinuation { continuation in
            pendingOneShots.withLock { $0[id] = continuation }

            // Timeout fallback. Removes and resumes only this entry if
            // captureOutput has not already drained it.
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self else { return }
                let timedOut = self.pendingOneShots.withLock { $0.removeValue(forKey: id) }
                timedOut?.resume(returning: nil)
            }
        }
    }
}

// MARK: - AVCaptureVideoDataOutputSampleBufferDelegate

extension CameraService: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        // Acquire-or-bail. Read-and-flip happen in one critical
        // section so the gate is race-free even if the queue contract
        // changes. If the gate is already taken, drop this frame —
        // matches the session's `alwaysDiscardsLateVideoFrames = true`
        // policy.
        let acquired: Bool = isProcessingFrame.withLock { busy in
            if busy { return false }
            busy = true
            return true
        }
        guard acquired else { return }
        // ORDERING: this defer must remain at the top of the function,
        // never nested inside an `if`. Releasing the gate before the
        // delegate call returns would let a re-entrant frame from the
        // serial queue enter captureOutput while the delegate is still
        // touching pixelBuffer. The early return below (no pixel buffer)
        // is also covered because defer fires on any function exit.
        defer { isProcessingFrame.withLock { $0 = false } }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        frameIndex += 1
        let currentFrame = frameIndex

        // Deliver the frame to any pending one-shot still captures without
        // disturbing the live preview delegate.
        let waiters = pendingOneShots.withLock { map -> [CheckedContinuation<CVPixelBuffer?, Never>] in
            guard !map.isEmpty else { return [] }
            let pending = Array(map.values)
            map.removeAll()
            return pending
        }
        for waiter in waiters {
            waiter.resume(returning: pixelBuffer)
        }

        // Continue delivering normally to the lock-guarded delegate.
        delegate?.cameraService(self, didOutput: pixelBuffer, frameIndex: currentFrame)
    }
}

// MARK: - Errors

enum CameraError: LocalizedError {
    case permissionDenied
    case deviceUnavailable
    case configurationFailed

    var errorDescription: String? {
        switch self {
        case .permissionDenied: return "Camera access denied. Enable in Settings."
        case .deviceUnavailable: return "No camera available on this device."
        case .configurationFailed: return "Failed to configure camera session."
        }
    }
}
