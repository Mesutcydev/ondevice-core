import AVFoundation
import Speech
import Combine
import UIKit

// MARK: - SpeechDictationService
// Wraps SFSpeechRecognizer + AVAudioEngine. Two operating modes:
//
//   Single-shot (chat composer):
//     start { transcript, isFinal in … }   // default continuous = false
//     The recognizer's first `isFinal` tears the audio graph down and
//     deactivates the shared AVAudioSession.
//
//   Continuous (voice-conversation):
//     start(continuous: true) { transcript, _ in … }
//     The audio engine + tap stay alive across recognizer phrase boundaries.
//     Internally we just rotate to a fresh recognition request when the
//     recognizer declares isFinal, so background noise can no longer cause
//     a stop/restart cycle. The caller owns the audio session lifecycle —
//     SpeechDictationService.cleanup() does NOT setActive(false) in this
//     mode, letting the parent service keep `.playAndRecord` hot for the
//     TTS that comes next.
//
//   pauseRecognition() / resumeRecognition()
//     For continuous mode. Ends the current SFSpeechRecognizer request so
//     the mic stops transcribing (for example, while we're speaking to the
//     user via TTS — otherwise we'd transcribe our own output back into the
//     next user turn). The audio engine keeps running so level metering
//     remains available for the orb UI.

@MainActor
final class SpeechDictationService: ObservableObject {

    // MARK: - Published state

    @Published private(set) var isRecording = false
    @Published private(set) var isAuthorized = false
    @Published private(set) var levelMeter: Float = 0   // 0–1, for waveform UI
    @Published private(set) var lastError: String?

    // MARK: - Private

    private let recognizer = SpeechDictationService.makeRecognizer()

    /// Picks the best available SFSpeechRecognizer using a locale chain:
    ///
    ///   0. user-pinned locale (`AppSettings.sttLocaleOverride`)
    ///   1. exact device locale (e.g. `tr-TR`)
    ///   2. any region for the device's language (e.g. `tr_*` → first match)
    ///   3. `en-US` as the universal fallback
    ///   4. the first locale SFSpeechRecognizer actually supports
    ///
    /// At each step we additionally require `isAvailable == true`. Without
    /// the chain, a user on `tr-TR` whose recognizer briefly reports
    /// unavailable would silently fall back to `en-US` and start
    /// transcribing their Turkish as garbled English. With it, we try a
    /// neighbouring Turkish region before crossing the language line.
    private static func makeRecognizer() -> SFSpeechRecognizer? {
        let supported = SFSpeechRecognizer.supportedLocales()
        let deviceLocale = Locale.current
        let deviceLangCode = deviceLocale.language.languageCode?.identifier

        var candidates: [Locale] = []

        // User pin takes precedence over the device locale. Only honour
        // it when SFSpeechRecognizer can actually recognise the value;
        // an outdated saved identifier should fall through to the auto
        // chain rather than silently disabling dictation.
        let pinned = UserDefaults.standard.string(forKey: "sttLocaleOverride") ?? ""
        if !pinned.isEmpty {
            let pinLocale = Locale(identifier: pinned)
            if supported.contains(where: { $0.identifier == pinLocale.identifier })
                || SFSpeechRecognizer(locale: pinLocale) != nil {
                candidates.append(pinLocale)
            }
        }

        candidates.append(deviceLocale)

        // Same language, any region.
        if let lang = deviceLangCode {
            let sameLang = supported
                .filter { $0.language.languageCode?.identifier == lang }
                .filter { $0.identifier != deviceLocale.identifier }
            candidates.append(contentsOf: sameLang)
        }

        // Universal English fallback.
        candidates.append(Locale(identifier: "en-US"))

        // Last-ditch: anything the OS supports.
        candidates.append(contentsOf: supported)

        var seen = Set<String>()
        for locale in candidates where seen.insert(locale.identifier).inserted {
            if let rec = SFSpeechRecognizer(locale: locale), rec.isAvailable {
                if locale.identifier != deviceLocale.identifier {
                    Diagnostics.shared.warning("Falling back from \(deviceLocale.identifier) to \(locale.identifier)", category: "speechdictation")
                }
                return rec
            }
        }
        return nil
    }
    private let audioEngine = AVAudioEngine()

    /// Lock guarding the recognition request the audio tap feeds. The tap
    /// runs on a real-time render thread while the main actor swaps the
    /// request on every phrase rotation / pause / cleanup — and in
    /// continuous mode the tap is NOT removed across those swaps (the
    /// engine stays hot for level metering). Reading a class reference
    /// while it's being reassigned is a retain/release data race →
    /// intermittent EXC_BAD_ACCESS ("voice mode crashes sometimes").
    /// All access to `_request` goes through this lock so the tap always
    /// sees a safely-retained snapshot.
    private let requestLock = NSLock()
    private nonisolated(unsafe) var _request: SFSpeechAudioBufferRecognitionRequest?
    private var request: SFSpeechAudioBufferRecognitionRequest? {
        get { requestLock.lock(); defer { requestLock.unlock() }; return _request }
        set { requestLock.lock(); _request = newValue; requestLock.unlock() }
    }

    /// Appends a captured buffer to the current request under the lock.
    /// `nonisolated` so the audio tap can call it directly without hopping
    /// to the main actor (which would add latency and drop buffers).
    /// Snapshotting under the lock holds a +1 on the request for the
    /// duration of `append`, so a concurrent `request = nil` on the main
    /// actor can't free it out from under us. `append(_:)` itself is
    /// documented safe to call from any thread.
    private nonisolated func appendToCurrentRequest(_ buffer: AVAudioPCMBuffer) {
        requestLock.lock()
        let req = _request
        requestLock.unlock()
        req?.append(buffer)
    }

    private var task: SFSpeechRecognitionTask?
    private var onTranscript: ((String, Bool) -> Void)?
    private var recordingGeneration: UInt64 = 0
    private var configChangeObserver: NSObjectProtocol?
    private var mediaResetObserver: NSObjectProtocol?
    /// When true: rotate recognition requests on `isFinal` instead of
    /// cleaning up; cleanup leaves the audio session active for the caller.
    private var continuous: Bool = false
    /// While true the audio tap drops incoming buffers on the floor. Used
    /// during TTS playback to keep the engine running (so level meter +
    /// VAD stay live) without feeding the assistant's own voice back into
    /// the recogniser.
    // ponytail: read on the audio tap thread without a lock, exactly as before
    // the iOS 27 @Sendable tap made that visible. A torn Bool read only delays
    // pause/resume by one buffer; move to Synchronization.Atomic if these flags
    // ever gate anything stronger than dropping audio.
    nonisolated(unsafe) private var inputPaused: Bool = false
    /// Bumped on every pause / stop / new recognition request so a cancelled
    /// SFSpeechRecognitionTask's async completion cannot call `cleanup()` or
    /// rotate into a fresh request after we've intentionally paused for TTS.
    /// Without this, the first turn's endAudio/cancel tears the continuous
    /// session down (`isRecording = false`) and `resumeRecognition()` becomes
    /// a silent no-op — UI shows Listening but the mic never comes back.
    private var recognitionGeneration: UInt64 = 0
    /// When the current recognition request started, and how many requests in
    /// a row failed within a second of starting (see `restartAfterRecognitionError`).
    private var recognitionStartedAt = Date()
    /// False when iOS stopped the input engine behind our back (route
    /// change, Siri, another app taking the mic); voice mode then rebuilds it.
    var isEngineRunning: Bool { audioEngine.isRunning }
    private var fastRecognitionFailures = 0

    /// When true (continuous / voice-conversation mode) the tap resamples each
    /// buffer to 16 kHz mono and accumulates it for the neural VAD. Kept hot
    /// even while `inputPaused` so barge-in can fire during TTS playback.
    nonisolated(unsafe) private var captureVADFrames: Bool = false
    /// 16 kHz mono frames awaiting the VAD. Written from the audio render
    /// thread, drained by the listening loop on the main actor — lock-guarded
    /// for the same reason as `_request`.
    private let vadFrameLock = NSLock()
    private nonisolated(unsafe) var vadFrames: [Float] = []

    /// Resample one tap buffer to 16 kHz mono and append it for the VAD.
    /// `nonisolated` so it runs inline on the audio thread (same pattern as
    /// the Whisper single-shot tap). Bounded so a stalled drain can't grow
    /// it without limit.
    private nonisolated func captureFramesForVAD(_ buffer: AVAudioPCMBuffer) {
        guard let samples = WhisperContext.resampleTo16kMonoFloat(buffer),
              !samples.isEmpty else { return }
        vadFrameLock.lock()
        vadFrames.append(contentsOf: samples)
        let cap = 32_000   // ~2 s @ 16 kHz
        if vadFrames.count > cap { vadFrames.removeFirst(vadFrames.count - cap) }
        vadFrameLock.unlock()
    }

    /// Voice conversation with LFM3-Omni listening: the user's audio for the
    /// current turn (16 kHz mono, never the assistant's own voice), which Omni
    /// re-transcribes when Apple Speech's endpointing ends the turn.
    nonisolated(unsafe) private var captureTurnAudio: Bool = false
    private let turnAudioLock = NSLock()
    private nonisolated(unsafe) var turnAudio: [Float] = []

    private nonisolated func captureTurnFrames(_ buffer: AVAudioPCMBuffer) {
        guard let samples = WhisperContext.resampleTo16kMonoFloat(buffer), !samples.isEmpty else { return }
        turnAudioLock.lock()
        turnAudio.append(contentsOf: samples)
        let cap = 960_000   // 60 s @ 16 kHz
        if turnAudio.count > cap { turnAudio.removeFirst(turnAudio.count - cap) }
        turnAudioLock.unlock()
    }

    /// Hands over and clears the current turn's audio.
    func takeTurnAudio() -> [Float] {
        turnAudioLock.lock()
        defer { turnAudio.removeAll(keepingCapacity: true); turnAudioLock.unlock() }
        return turnAudio
    }

    /// Pulls and clears the 16 kHz frames captured since the last call.
    /// Returns empty when frame capture is off or nothing has arrived.
    func drainVADFrames() -> [Float] {
        vadFrameLock.lock(); defer { vadFrameLock.unlock() }
        let out = vadFrames
        vadFrames.removeAll(keepingCapacity: true)
        return out
    }

    deinit {
        if let token = configChangeObserver { NotificationCenter.default.removeObserver(token) }
        if let token = mediaResetObserver { NotificationCenter.default.removeObserver(token) }
        task?.cancel()
        requestLock.lock()
        _request?.endAudio()
        _request = nil
        requestLock.unlock()
        // Stop engine + clear tap on the main thread rather than an arbitrary
        // deallocating thread.
        let engine = audioEngine
        if Thread.isMainThread {
            if engine.isRunning { engine.stop() }
            engine.inputNode.removeTap(onBus: 0)
        } else {
            DispatchQueue.main.async {
                if engine.isRunning { engine.stop() }
                engine.inputNode.removeTap(onBus: 0)
            }
        }
    }

    private func installEngineObservers() {
        removeEngineObservers()
        let center = NotificationCenter.default
        configChangeObserver = center.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: audioEngine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording, !self.continuous else { return }
                let callback = self.onTranscript
                self.lastError = "Audio route changed during dictation."
                self.cleanup()
                callback?("", true)
            }
        }
        mediaResetObserver = center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording else { return }
                let callback = self.onTranscript
                self.lastError = "Audio system was reset during dictation."
                self.cleanup()
                callback?("", true)
            }
        }
    }

    private func removeEngineObservers() {
        let center = NotificationCenter.default
        if let token = configChangeObserver {
            center.removeObserver(token)
            configChangeObserver = nil
        }
        if let token = mediaResetObserver {
            center.removeObserver(token)
            mediaResetObserver = nil
        }
    }

    // MARK: - Authorization

    /// Returns true if the user grants permission. Triggers the system prompt
    /// on first call. Subsequent calls return the cached state.
    func requestAuthorization() async -> Bool {
        // Speech recognition permission
        let speechStatus: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status)
            }
        }

        // Microphone permission
        let micStatus: Bool = await withCheckedContinuation { cont in
            AVAudioApplication.requestRecordPermission { granted in
                cont.resume(returning: granted)
            }
        }

        let ok = speechStatus == .authorized && micStatus
        isAuthorized = ok
        if !ok {
            lastError = speechStatus == .denied
                ? "Speech recognition permission denied. Enable in Settings."
                : "Microphone permission denied. Enable in Settings."
        }
        return ok
    }

    /// LFM3-Omni transcription: chosen in Settings, and only in builds that
    /// can load Omni. Hold-to-talk records like Whisper; conversation keeps
    /// Apple Speech for turn-taking and has Omni re-transcribe each turn.
    static var usesOmni: Bool {
        AppSettings.shared.sttProvider == "omni" && LFM3Catalog.isEnabled && LFM3Catalog.omniRuntimeAvailable
    }

    /// Apple SpeechAnalyzer: chosen in Settings; hold-to-talk records the
    /// clip like Whisper, conversation keeps SFSpeechRecognizer streaming.
    static var usesAnalyzer: Bool {
        AppSettings.shared.sttProvider == "analyzer" && AppleSpeechAnalyzerTranscriber.isAvailable
    }

    /// Parakeet TDT v3: chosen in Settings once downloaded; hold-to-talk only.
    static var usesParakeet: Bool {
        AppSettings.shared.sttProvider == "parakeet" && VoiceModelBundleValidator.isParakeetAvailable()
    }

    /// Nemotron 3.5 ASR: chosen in Settings once downloaded; hold-to-talk only.
    static var usesNemotron: Bool {
        AppSettings.shared.sttProvider == "nemotron" && VoiceModelBundleValidator.isNemotronAvailable()
    }

    var supportsLocalDictation: Bool {
        Self.usesOmni || Self.usesAnalyzer || Self.usesParakeet || Self.usesNemotron
            || (AppSettings.shared.sttProvider == "whisper" && WhisperModelCatalog.isInstalled)
            || (recognizer?.isAvailable == true && recognizer?.supportsOnDeviceRecognition == true)
    }

    var isAvailable: Bool {
        recognizer?.isAvailable == true
    }

    // MARK: - Start / Stop

    /// Starts streaming partial transcripts to `onTranscript`. The callback
    /// receives the running transcript and a boolean `isFinal` flag.
    /// When `continuous` is true (voice-conversation mode), the audio engine
    /// stays running across SFSpeechRecognizer's internal phrase boundaries
    /// and the AVAudioSession is left active when the service is stopped —
    /// the caller owns that lifecycle so TTS can speak through the same
    /// session without re-activation hiccups.
    var isCapturingInput: Bool { audioEngine.isRunning && !inputPaused }
    private let audioOwnerID = UUID()

    func start(continuous: Bool = false,
               _ onTranscript: @escaping (String, Bool) -> Void) throws {
        guard !isRecording else { return }
        VoiceAudioSessionManager.shared.acquire(audioOwnerID)
        defer {
            if !isRecording { VoiceAudioSessionManager.shared.release(audioOwnerID, deactivateIfUnused: true) }
        }

        // Provider routing. Whisper is only valid in single-shot mode —
        // it isn't a streaming model, so continuous-mode voice
        // conversations always fall through to SFSpeechRecognizer
        // regardless of the setting. The Whisper path also requires a
        // model on disk; missing model → fall back to system so the
        // user isn't silently broken if they enabled the toggle then
        // deleted the model.
        let wantsWhisper = AppSettings.shared.sttProvider == "whisper"
        if (wantsWhisper && WhisperModelCatalog.isInstalled) || Self.usesOmni || Self.usesAnalyzer || Self.usesParakeet
            || Self.usesNemotron, !continuous {
            // Same 16 kHz hold-to-talk capture; the provider picks the transcriber.
            try startWhisperSingleShot(onTranscript)
            return
        }
        if wantsWhisper, continuous {
            lastError = "Whisper is hold-to-talk only. Conversation uses on-device Apple Speech."
        }

        guard let recognizer, recognizer.isAvailable else {
            throw NSError(domain: "SpeechDictation", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "Speech recognition isn't available right now."
            ])
        }
        guard recognizer.supportsOnDeviceRecognition else {
            throw NSError(domain: "SpeechDictation", code: -2, userInfo: [
                NSLocalizedDescriptionKey: "On-device speech recognition isn't available on this device. Conversation will not send audio off-device."
            ])
        }

        self.onTranscript = onTranscript
        self.continuous = continuous
        self.inputPaused = false
        // Feed the neural VAD only in conversation mode. Cleared in cleanup().
        self.captureVADFrames = continuous
        self.captureTurnAudio = continuous && Self.usesOmni
        _ = takeTurnAudio()
        vadFrameLock.lock(); vadFrames.removeAll(keepingCapacity: true); vadFrameLock.unlock()
        lastError = nil
        fastRecognitionFailures = 0

        let session = AVAudioSession.sharedInstance()
        if continuous {
            // Conversation mode: caller (VoiceConversationService) has
            // already set the session to .playAndRecord so TTS can come
            // through the same route. We just make sure it's active.
            try? session.setActive(true, options: [])
        } else {
            // Single-shot dictation — record-only is fine and gives us the
            // measurement mode which is tuned for mic-up-close speech.
            try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        }

        // Tap audio engine — installed once and left in place across
        // recognition-request rotations. The tap closure appends to whatever
        // `request` is currently set, so swapping the request mid-stream
        // doesn't lose any audio.
        let inputNode = audioEngine.inputNode

        // Voice processing (echo cancellation, noise suppression, AGC) is
        // the industry-standard barge-in enabler: without it, the mic
        // picks up the assistant's own TTS through the loudspeaker and
        // re-transcribes it. AVAudioInputNode flips this on with a
        // single call (iOS 13+). It's a no-op outside of continuous
        // conversation mode — single-shot dictation already runs against
        // a quiet room.
        //
        // The user-facing toggle (`AppSettings.voiceProcessingEnabled`)
        // is a safety valve: on a handful of audio routes, voice
        // processing has been observed to interact with `.spokenAudio`
        // mode and produce distorted TTS. If a user reports residual
        // garble after the session-idempotency fix, they can disable
        // this in Voice settings and confirm the diagnosis.
        if continuous && AppSettings.shared.voiceProcessingEnabled {
            do {
                try inputNode.setVoiceProcessingEnabled(true)
            } catch {
                // Older devices / certain audio routes refuse voice
                // processing. Barge-in becomes less reliable but the
                // rest of the conversation flow still works.
                Diagnostics.shared.error("voice processing unavailable: \(error)", category: "speechdictation")
            }
        }

        // Defensive format query. On first launch right after the user
        // grants microphone permission, the AVAudioSession can still be
        // settling and `outputFormat(forBus: 0)` returns a 0 Hz / 0-channel
        // "no input route" sentinel — sometimes accompanied by an earlier
        // `IPCAUClient: can't connect to server (-66748)` in the log.
        // Installing a tap with that format trips
        // `IsFormatSampleRateAndChannelCountValid` and converts to an
        // uncatchable Obj-C exception that terminates the app. Validate
        // here and throw a Swift error so the caller can transition to a
        // recoverable failed state and let the user retry.
        // Readiness guard only (throws on the transient 0 Hz / 0-channel
        // format). We do NOT pass this format to installTap: after
        // setVoiceProcessingEnabled(true), or on an 8 kHz Bluetooth HFP route,
        // passing an explicit format trips AVAudioEngine's "Failed to create
        // tap due to format mismatch" Obj-C exception and kills the app. Pass
        // nil so the tap uses the node's actual running format — SFSpeech and
        // the RMS meter accept any Float32 mono buffer.
        _ = try validInputFormat(inputNode, label: "system dictation")
        inputNode.removeTap(onBus: 0)
        try inputNode.installAudioTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] tapBuffer, _ in
            guard let self else { return }
            let buffer = AVAudioPCMBuffer(copying: tapBuffer)
            // Compute RMS even when paused — caller relies on the level
            // meter for VAD calibration and orb animation.
            if let channelData = buffer.floatChannelData?[0] {
                let frameCount = Int(buffer.frameLength)
                var sum: Float = 0
                for i in 0..<frameCount { sum += channelData[i] * channelData[i] }
                let rms = sqrt(sum / Float(max(frameCount, 1)))
                let normalised = min(1.0, max(0.0, rms * 8))
                Task { @MainActor [weak self] in self?.levelMeter = normalised }
            }
            // Feed the neural VAD regardless of pause state — barge-in has to
            // keep detecting the user's voice while the assistant is speaking.
            if self.captureVADFrames { self.captureFramesForVAD(buffer) }
            // Drop audio into the recogniser only when not paused.
            guard !self.inputPaused else { return }
            if self.captureTurnAudio { self.captureTurnFrames(buffer) }
            self.appendToCurrentRequest(buffer)
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            try? inputNode.setVoiceProcessingEnabled(false)
            captureVADFrames = false
            captureTurnAudio = false
            vadFrameLock.lock(); vadFrames.removeAll(keepingCapacity: true); vadFrameLock.unlock()
            _ = takeTurnAudio()
            self.onTranscript = nil
            throw error
        }

        recordingGeneration &+= 1
        installEngineObservers()

        // Spin up the first recognition request. In continuous mode every
        // `isFinal` rotates instead of tearing down.
        startRecognitionRequest()

        isRecording = true
        HapticManager.impact(.medium)
    }

    /// Installs a fresh SFSpeechAudioBufferRecognitionRequest + recognitionTask
    /// and points `self.request` at it.
    private func startRecognitionRequest() {
        guard let recognizer else { return }
        // Invalidate in-flight completions before tearing down any prior task
        // so their cancel/isFinal handlers can't cleanup() or double-rotate.
        recognitionGeneration &+= 1
        let generation = recognitionGeneration
        // Defensive teardown: if a request/task already exists (e.g. a resume
        // raced an in-flight completion during barge-in, or two
        // return-to-listening paths both fired), end and cancel it before
        // creating a new one. Overwriting `request`/`task` without this orphans
        // a live SFSpeechRecognitionTask that keeps consuming the audio tap and
        // delivering stale partials into `onTranscript` — a "hears itself" /
        // battery-drain leak.
        if request != nil || task != nil {
            request?.endAudio()
            task?.cancel()
            request = nil
            task = nil
        }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.requiresOnDeviceRecognition = true
        request = req
        recognitionStartedAt = Date()

        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // Stale callback from a paused/rotated/stopped request.
                guard generation == self.recognitionGeneration else { return }
                if let result {
                    self.fastRecognitionFailures = 0
                    let text = result.bestTranscription.formattedString
                    self.onTranscript?(text, result.isFinal)
                }
                let finished = (error != nil) || (result?.isFinal ?? false)
                guard finished else { return }
                // Intentional pause for thinking/TTS — do not cleanup or rotate.
                // resumeRecognition() owns the next request.
                if self.inputPaused { return }
                guard self.isRecording else { return }
                if self.continuous {
                    if error == nil {
                        // Phrase boundary — keep the mic open and rotate.
                        self.rotateRecognitionRequest()
                    } else {
                        // Transient recognizer failure must not kill the
                        // conversation loop (that was the "listening but dead
                        // mic after first reply" path when cancel → cleanup).
                        self.restartAfterRecognitionError()
                    }
                } else {
                    self.cleanup()
                }
            }
        }
    }

    /// A request that ran a while and then errored (a silence timeout, a
    /// dropped phrase) restarts at once, as before. One that failed within a
    /// second of starting means the recognizer itself is failing: restarting
    /// at once spun up a new task per callback, so back off and tell the user.
    private func restartAfterRecognitionError() {
        let failedFast = Date().timeIntervalSince(recognitionStartedAt) < 1
        fastRecognitionFailures = failedFast ? fastRecognitionFailures + 1 : 0
        let delay = Self.recognitionRetryDelay(fastFailures: fastRecognitionFailures)
        guard delay > 0 else { startRecognitionRequest(); return }
        if fastRecognitionFailures == 5 {
            lastError = "Speech recognition keeps failing."
            ToastCenter.shared.error("Speech recognition isn't responding",
                                     detail: "Still retrying. End and restart voice mode if it doesn't recover.")
        }
        let generation = recognitionGeneration
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            // A pause, resume or stop in the meantime owns the next request.
            guard let self, generation == self.recognitionGeneration,
                  self.isRecording, self.continuous, !self.inputPaused else { return }
            self.startRecognitionRequest()
        }
    }

    /// 0 for an ordinary restart; then 0.25, 0.5, 1, 2, 2… seconds.
    nonisolated static func recognitionRetryDelay(fastFailures: Int) -> Double {
        guard fastFailures > 0 else { return 0 }
        return min(2, 0.25 * pow(2, Double(min(fastFailures, 8) - 1)))
    }

    private func rotateRecognitionRequest() {
        // startRecognitionRequest bumps recognitionGeneration and cancels the
        // prior task; no need to end/cancel here (avoids a double-cancel race).
        startRecognitionRequest()
    }

    func stop() {
        guard isRecording else { return }
        HapticManager.impact(.light)
        // Whisper path: finalize routes the accumulated buffer through
        // WhisperContext.transcribe + fires the transcript callback,
        // and also tears down the audio graph itself. SFSpeechRecognizer
        // path: invalidate callbacks, end the request, tear down locally
        // (do not wait for isFinal — that used to race into cleanup twice).
        recognitionGeneration &+= 1
        if hasWhisperBuffer {
            finalizeWhisperSession()
        } else {
            request?.endAudio()
            task?.cancel()
            request = nil
            task = nil
            cleanup()
        }
    }

    /// Continuous mode only. Ends the current recognition request without
    /// stopping the audio engine. The mic stays hot for level metering /
    /// VAD; the recogniser just stops transcribing until resume.
    func pauseRecognition() {
        guard continuous, isRecording else { return }
        inputPaused = true
        invalidateRecognitionTask()
    }

    /// Stop the mic graph for TTS. Leaving `AVAudioEngine` running under
    /// `.playAndRecord` forces AVSpeech through a full-duplex path that
    /// sounds thin/synthetic ("zombie") even on the built-in speaker.
    /// Recognition is already paused; this also tears down the input tap
    /// so the session can safely flip to `.playback`.
    func pauseEngineForTTS() {
        guard continuous, isRecording else { return }
        inputPaused = true
        invalidateRecognitionTask()
        if audioEngine.isRunning { audioEngine.stop() }
        audioEngine.inputNode.removeTap(onBus: 0)
        try? audioEngine.inputNode.setVoiceProcessingEnabled(false)
        levelMeter = 0
        captureVADFrames = false
        captureTurnAudio = false
        vadFrameLock.lock(); vadFrames.removeAll(keepingCapacity: true); vadFrameLock.unlock()
    }

    /// Ends the active recognition task and bumps `recognitionGeneration` so
    /// its completion handler is a no-op. Shared by pause paths.
    private func invalidateRecognitionTask() {
        recognitionGeneration &+= 1
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
    }

    /// Continuous mode only. Starts a fresh recognition request and lets the
    /// audio tap feed it again.
    /// - Returns: `false` when the continuous session is gone or the engine
    ///   could not be restarted (caller should surface a failed phase).
    @discardableResult
    func resumeRecognition() -> Bool {
        guard continuous, isRecording else {
            lastError = "Couldn't resume listening after speech playback."
            return false
        }
        inputPaused = false
        captureVADFrames = continuous
        captureTurnAudio = continuous && Self.usesOmni
        // A new turn starts after the reply: drop audio from before it.
        _ = takeTurnAudio()
        // After TTS we may have stopped the engine entirely (pauseEngineForTTS).
        // After a route change it may also be dead. Rebuild the tap + start
        // before opening a new recognition request.
        if !audioEngine.isRunning {
            do {
                try AVAudioSession.sharedInstance().setActive(true, options: [])
                try reinstallInputTap()
                audioEngine.prepare()
                try audioEngine.start()
            } catch {
                lastError = "Couldn't resume listening after an audio interruption."
                ToastCenter.shared.error("Microphone unavailable",
                                          detail: "Tap End and re-enter voice mode to retry.")
                return false
            }
        }
        startRecognitionRequest()
        return true
    }

    /// Re-install the continuous-mode input tap after `pauseEngineForTTS`
    /// removed it. Mirrors the tap setup in `start(continuous:)` without
    /// re-running session category / permission work.
    private func reinstallInputTap() throws {
        let inputNode = audioEngine.inputNode
        if continuous && AppSettings.shared.voiceProcessingEnabled {
            do {
                try inputNode.setVoiceProcessingEnabled(true)
            } catch {
                Diagnostics.shared.error("voice processing unavailable on resume: \(error)", category: "speechdictation")
            }
        }
        _ = try validInputFormat(inputNode, label: "system dictation resume")
        inputNode.removeTap(onBus: 0)
        try inputNode.installAudioTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] tapBuffer, _ in
            guard let self else { return }
            let buffer = AVAudioPCMBuffer(copying: tapBuffer)
            if let channelData = buffer.floatChannelData?[0] {
                let frameCount = Int(buffer.frameLength)
                var sum: Float = 0
                for i in 0..<frameCount { sum += channelData[i] * channelData[i] }
                let rms = sqrt(sum / Float(max(frameCount, 1)))
                let normalised = min(1.0, max(0.0, rms * 8))
                Task { @MainActor [weak self] in self?.levelMeter = normalised }
            }
            if self.captureVADFrames { self.captureFramesForVAD(buffer) }
            guard !self.inputPaused else { return }
            if self.captureTurnAudio { self.captureTurnFrames(buffer) }
            self.appendToCurrentRequest(buffer)
        }
        captureVADFrames = continuous
        captureTurnAudio = continuous && Self.usesOmni
    }

    private func cleanup() {
        recordingGeneration &+= 1
        removeEngineObservers()
        if audioEngine.isRunning { audioEngine.stop() }
        audioEngine.inputNode.removeTap(onBus: 0)
        // Reset voice processing so the next single-shot dictation
        // session starts from a clean input node (the setting persists
        // on AVAudioEngine across stops otherwise).
        try? audioEngine.inputNode.setVoiceProcessingEnabled(false)
        task?.cancel()
        task = nil
        request = nil
        onTranscript = nil
        isRecording = false
        levelMeter = 0
        inputPaused = false
        captureVADFrames = false
        captureTurnAudio = false
        vadFrameLock.lock(); vadFrames.removeAll(keepingCapacity: true); vadFrameLock.unlock()
        whisperAudioLock.lock(); _whisperBuffer = nil; whisperAudioLock.unlock()
        // Continuous mode: the VoiceConversationService owns the session.
        // It needs to stay active so the very next TTS utterance plays
        // immediately. Deactivating here was the root cause of "voice mode
        // STT works but the assistant never speaks back".
        let wasContinuous = continuous
        continuous = false
        VoiceAudioSessionManager.shared.release(audioOwnerID, deactivateIfUnused: !wasContinuous)
    }

    /// Returns the input node's current format only if it's actually usable.
    /// Throws otherwise so the caller can show a recoverable error instead of
    /// hitting AVAudioEngine's hard assertion on `installTap`.
    ///
    /// The "0 Hz / 0 channels" case happens transiently when the audio
    /// session was activated a moment ago but the RemoteIO audio unit
    /// hasn't bound to the hardware route yet — most commonly right after
    /// the user grants microphone permission for the first time, or after
    /// `setVoiceProcessingEnabled(true)` reconfigures the input node.
    private func validInputFormat(_ inputNode: AVAudioInputNode,
                                  label: String) throws -> AVAudioFormat {
        let format = inputNode.outputFormat(forBus: 0)
        if format.sampleRate > 0 && format.channelCount > 0 { return format }
        // Last-ditch: ask for the hardware-side format instead of the
        // post-processing output format. On most devices these are
        // identical, but on routes where the output side is degenerate
        // the input side sometimes still has the real hardware rate.
        let hwFormat = inputNode.inputFormat(forBus: 0)
        if hwFormat.sampleRate > 0 && hwFormat.channelCount > 0 { return hwFormat }
        Diagnostics.shared.error("\(label) input format invalid: out=\(format), in=\(hwFormat)",
                                 category: "speechdictation")
        throw NSError(domain: "SpeechDictation", code: -2, userInfo: [
            NSLocalizedDescriptionKey:
                "Microphone isn't ready yet. Tap voice mode again in a moment."
        ])
    }

    // MARK: - Whisper single-shot path
    //
    // Parallel mic-capture flow that accumulates Float32 PCM buffers in
    // memory until the caller stops dictation, then ships the whole buffer
    // through whisper.cpp for transcription. Single-shot only — Whisper
    // isn't a streaming model, so the continuous voice-conversation flow
    // keeps using SFSpeechRecognizer (unchanged above).
    //
    // We deliberately reuse the EXISTING audio engine + tap and the same
    // level-meter calculation so the chat composer's waveform UI keeps
    // working with either provider. The only divergence is what we do
    // with the buffer: SFSpeechRecognizer streams it to the recogniser
    // request, whereas Whisper appends it to `whisperBuffer` and waits
    // for stop() to fire the transcription.

    /// Accumulated Float32 mono 16 kHz samples for the active Whisper
    /// dictation session. Nil outside an active session. Guarded by
    /// `whisperAudioLock` so the audio tap accumulates without per-buffer
    /// MainActor Task hops.
    private let whisperAudioLock = NSLock()
    private nonisolated(unsafe) var _whisperBuffer: [Float]?

    private var hasWhisperBuffer: Bool {
        whisperAudioLock.lock(); defer { whisperAudioLock.unlock() }
        return _whisperBuffer != nil
    }

    private nonisolated func appendWhisperSamples(_ samples: [Float]) {
        let cap = 960_000 // 60 s @ 16 kHz, matching turnAudio
        whisperAudioLock.lock()
        if var buf = _whisperBuffer, buf.count < cap {
            let remaining = cap - buf.count
            buf.append(contentsOf: samples.prefix(remaining))
            _whisperBuffer = buf
        }
        whisperAudioLock.unlock()
    }

    private func drainWhisperBuffer() -> [Float] {
        whisperAudioLock.lock()
        defer { _whisperBuffer = nil; whisperAudioLock.unlock() }
        return _whisperBuffer ?? []
    }

    private func startWhisperSingleShot(_ onTranscript: @escaping (String, Bool) -> Void) throws {
        self.onTranscript = onTranscript
        self.continuous = false
        self.inputPaused = false
        whisperAudioLock.lock(); _whisperBuffer = []; whisperAudioLock.unlock()
        lastError = nil

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
        try session.setActive(true, options: .notifyOthersOnDeactivation)

        let inputNode = audioEngine.inputNode
        // Same defensive guard + nil-format tap as the SFSpeech path (see the
        // comment there). resampleTo16kMonoFloat handles whatever rate the
        // node delivers, so an 8 kHz HFP route degrades gracefully instead of
        // crashing.
        _ = try validInputFormat(inputNode, label: "whisper dictation")
        inputNode.removeTap(onBus: 0)
        try inputNode.installAudioTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] tapBuffer, _ in
            guard let self else { return }
            let buffer = AVAudioPCMBuffer(copying: tapBuffer)
            // Same RMS → level meter math as the SFSpeech path so the
            // composer's waveform UI doesn't behave differently between
            // providers.
            if let channelData = buffer.floatChannelData?[0] {
                let frameCount = Int(buffer.frameLength)
                var sum: Float = 0
                for i in 0..<frameCount { sum += channelData[i] * channelData[i] }
                let rms = sqrt(sum / Float(max(frameCount, 1)))
                let normalised = min(1.0, max(0.0, rms * 8))
                Task { @MainActor [weak self] in self?.levelMeter = normalised }
            }
            // Append resampled samples directly under lock. Resampling
            // per-buffer (vs. once at the end) keeps memory bounded and
            // avoids spawning a MainActor Task for every audio callback.
            guard let samples = WhisperContext.resampleTo16kMonoFloat(buffer),
                  !samples.isEmpty else { return }
            self.appendWhisperSamples(samples)
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            try? inputNode.setVoiceProcessingEnabled(false)
            whisperAudioLock.lock(); _whisperBuffer = nil; whisperAudioLock.unlock()
            self.onTranscript = nil
            throw error
        }

        recordingGeneration &+= 1
        installEngineObservers()
        isRecording = true
        HapticManager.impact(.medium)
    }

    /// Transcribe the accumulated buffer with Whisper. Called from
    /// stop() when the active provider is Whisper. Reads off the main
    /// actor (Whisper inference is heavy) and re-enters MainActor to
    /// fire the transcript callback.
    ///
    /// On failure the user sees a Toast explaining what went wrong
    /// instead of an empty transcript box that looks like the recogniser
    /// ignored them. The cached `WhisperRuntime.shared` keeps the
    /// 142 MB model resident across calls so the dictation tap-to-stop
    /// → text latency is dominated by inference, not model load.
    private func finalizeWhisperSession() {
        let buffer = drainWhisperBuffer()
        let callback = onTranscript
        // Capture generation after cleanup bumps it; if a new recording starts
        // while transcription is in flight, its start bumps recordingGeneration
        // again and stale results are dropped instead of racing onTranscript.
        cleanup()
        let gen = recordingGeneration
        let deliver: @MainActor (String) -> Void = { [weak self] text in
            guard let self, self.recordingGeneration == gen else { return }
            callback?(text, true)
        }
        guard !buffer.isEmpty else {
            deliver("")
            return
        }
        #if LFM3_OMNI
        if Self.usesOmni {
            Task { @MainActor in
                do {
                    let text = try await LlamaCppVLMService.shared.omniTranscribe(
                        samples: buffer, language: Locale.current.language.languageCode?.identifier)
                    deliver(text)
                } catch {
                    ToastCenter.shared.error("LFM3 Omni transcription failed", detail: error.localizedDescription)
                    deliver("")
                }
            }
            return
        }
        #endif
        if Self.usesAnalyzer {
            Task { @MainActor in
                do {
                    let text = try await AppleSpeechAnalyzerTranscriber.transcribe(samples: buffer) {
                        ToastCenter.shared.info("Downloading Apple's speech model",
                                                detail: "iOS installs it once for this language.")
                    }
                    deliver(text)
                } catch {
                    ToastCenter.shared.error("Apple transcription failed", detail: error.localizedDescription)
                    deliver("")
                }
            }
            return
        }
        if Self.usesParakeet, let directory = VoiceModelBundleValidator.parakeetDirectoryURL() {
            // ~700 MB once loaded, so it loads per dictation, behind the same
            // gates as the other heavy runtimes, and is freed right after.
            let needed = Int64(Double(VoiceModelBundleValidator.parakeetModelBytes) * MemoryAdvisor.loadSpikeMultiplier)
                + MemoryAdvisor.loadHeadroomReserve
            guard !DeviceSafetyMonitor.shared.shouldStopHeavyWork,
                  MemoryAdvisor.availableMemoryForModel >= needed else {
                ToastCenter.shared.error("Parakeet can't run right now",
                                         detail: "The phone is too warm or low on memory. Try again, or switch speech-to-text to System.")
                deliver("")
                return
            }
            Task.detached(priority: .userInitiated) {
                do {
                    let text = try ParakeetTranscriber(directory: directory).transcribe(buffer)
                    await MainActor.run { deliver(text) }
                } catch {
                    Diagnostics.shared.error("transcription failed: \(error)", category: "parakeet")
                    await MainActor.run {
                        ToastCenter.shared.error("Parakeet transcription failed", detail: error.localizedDescription)
                        deliver("")
                    }
                }
            }
            return
        }
        if Self.usesNemotron, let directory = VoiceModelBundleValidator.nemotronDirectoryURL() {
            // Same per-dictation load and gates as Parakeet (~1.2 GB at peak).
            let needed = Int64(Double(VoiceModelBundleValidator.nemotronModelBytes) * MemoryAdvisor.loadSpikeMultiplier)
                + MemoryAdvisor.loadHeadroomReserve
            guard !DeviceSafetyMonitor.shared.shouldStopHeavyWork,
                  MemoryAdvisor.availableMemoryForModel >= needed else {
                ToastCenter.shared.error("Nemotron can't run right now",
                                         detail: "The phone is too warm or low on memory. Try again, or switch speech-to-text to System.")
                deliver("")
                return
            }
            // The language prompt follows the device locale (e.g. tr_TR); an
            // unknown one falls back to the model's automatic slot.
            let language = Locale.current.identifier
            Task.detached(priority: .userInitiated) {
                do {
                    let text = try NemotronTranscriber(directory: directory).transcribe(buffer, language: language)
                    await MainActor.run { deliver(text) }
                } catch {
                    Diagnostics.shared.error("transcription failed: \(error)", category: "nemotron")
                    await MainActor.run {
                        ToastCenter.shared.error("Nemotron transcription failed", detail: error.localizedDescription)
                        deliver("")
                    }
                }
            }
            return
        }
        guard let modelPath = WhisperModelCatalog.installedModelPath() else {
            lastError = "No whisper model installed."
            ToastCenter.shared.error(
                "Whisper model missing",
                detail: "Download it in Voice settings, or switch STT back to System."
            )
            deliver("")
            return
        }
        // Tear down the audio graph BEFORE running inference. Whisper
        // transcription can take ~1-2 seconds on A17 Pro; we don't want
        // the mic indicator to keep showing during that window.
        let fileBytes = (try? FileManager.default.attributesOfItem(atPath: modelPath)[.size] as? Int64) ?? 150_000_000
        let needed = Int64(Double(fileBytes) * MemoryAdvisor.loadSpikeMultiplier) + MemoryAdvisor.loadHeadroomReserve
        guard !DeviceSafetyMonitor.shared.shouldStopHeavyWork,
              UIApplication.shared.applicationState == .active,
              MemoryAdvisor.availableMemoryForModel >= needed else {
            ToastCenter.shared.error(
                "Whisper can't run right now",
                detail: "The phone is too warm, low on memory, or backgrounded. Try again, or switch speech-to-text to System."
            )
            deliver("")
            return
        }
        Task.detached(priority: .userInitiated) {
            do {
                // Serialized cached runtime — reuses a previously loaded
                // context safely without racing whisper_full across calls.
                let text = try WhisperRuntime.shared.transcribe(
                    modelPath: modelPath,
                    samples: buffer,
                    language: "auto"
                )
                await MainActor.run { deliver(text) }
            } catch {
                // Drop the cached context — if the failure was due to a
                // corrupt or partially-written model file, the next try
                // should reload from disk fresh.
                WhisperRuntime.shared.unload()
                let message: String
                if let werror = error as? WhisperError,
                   let described = werror.errorDescription {
                    message = described
                } else {
                    message = error.localizedDescription
                }
                Diagnostics.shared.error("transcription failed: \(error)", category: "whisper")
                await MainActor.run {
                    ToastCenter.shared.error(
                        "Whisper transcription failed",
                        detail: message
                    )
                    deliver("")
                }
            }
        }
    }
}

// MARK: - Apple SpeechAnalyzer (hold-to-talk)
//
// iOS 26+ on-device transcription: the system owns and updates the model,
// so there is nothing for the app to download. Hold-to-talk records the
// same 16 kHz clip as Whisper and hands it over when the user lets go;
// conversation mode keeps SFSpeechRecognizer's streaming partials.

enum AppleSpeechAnalyzerTranscriber {
    enum Failure: LocalizedError {
        case unsupportedLocale(String)
        case noAudioFormat

        var errorDescription: String? {
            switch self {
            case .unsupportedLocale(let id):
                return "Apple's on-device transcriber doesn't support \(id) yet. Switch speech-to-text back to System."
            case .noAudioFormat:
                return "Apple's on-device transcriber couldn't agree on an audio format."
            }
        }
    }

    static var isAvailable: Bool { SpeechTranscriber.isAvailable }

    /// Transcribes 16 kHz mono Float32 samples. When iOS hasn't installed
    /// this language's speech model yet, `onAssetDownload` runs first so the
    /// caller can tell the user Apple is downloading it.
    static func transcribe(samples: [Float],
                           locale: Locale = .current,
                           onAssetDownload: @escaping @MainActor () -> Void) async throws -> String {
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw Failure.unsupportedLocale(locale.identifier)
        }
        let transcriber = SpeechTranscriber(locale: supported, preset: .transcription)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            await onAssetDownload()
            try await request.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
              let buffer = pcmBuffer(samples, in: format) else {
            throw Failure.noAudioFormat
        }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (input, feed) = AsyncStream<AnalyzerInput>.makeStream()
        async let text = transcriber.results.reduce(into: "") { text, result in
            text += String(result.text.characters)
        }
        try await analyzer.start(inputSequence: input)
        feed.yield(AnalyzerInput(buffer: buffer))
        feed.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        return try await text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The recorded clip as one buffer in the analyzer's preferred format.
    private static func pcmBuffer(_ samples: [Float], in format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty,
              let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                         channels: 1, interleaved: false),
              let clip = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = clip.floatChannelData?[0] else { return nil }
        clip.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        if format == source { return clip }

        guard let converter = AVAudioConverter(from: source, to: format) else { return nil }
        let capacity = AVAudioFrameCount(Double(samples.count) * format.sampleRate / 16_000 + 1024)
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var error: NSError?
        var fed = false
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if fed {
                inputStatus.pointee = .endOfStream
                return nil
            }
            fed = true
            inputStatus.pointee = .haveData
            return clip
        }
        return error == nil && status != .error ? out : nil
    }
}
