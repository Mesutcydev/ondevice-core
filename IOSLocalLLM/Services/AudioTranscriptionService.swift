import Foundation
import Speech
import AVFoundation

// MARK: - AudioTranscriptionService
// Transcribes a local audio file using Apple's SFSpeechRecognizer in
// on-device mode (no Apple Cloud round-trip when the device supports it).
// Whisper-Core ML can later be wired in here without changing the public API.
//
// Usage:
//   let text = try await AudioTranscriptionService.shared.transcribe(fileURL: url)
//   chatComposer.text = text

@MainActor
final class AudioTranscriptionService {

    static let shared = AudioTranscriptionService()

    private let recognizer = SFSpeechRecognizer(locale: Locale.current)
        ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))

    private init() {}

    /// Requests permission then transcribes the file. Returns plain text.
    func transcribe(fileURL: URL) async throws -> String {
        // Permission
        let speechStatus: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status)
            }
        }
        guard speechStatus == .authorized else {
            throw NSError(domain: "Transcription", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "Speech recognition permission denied."
            ])
        }

        guard let recognizer, recognizer.isAvailable else {
            throw NSError(domain: "Transcription", code: -2, userInfo: [
                NSLocalizedDescriptionKey: "Speech recognition not available right now."
            ])
        }

        let request = SFSpeechURLRecognitionRequest(url: fileURL)
        request.shouldReportPartialResults = false
        guard recognizer.supportsOnDeviceRecognition else {
            throw NSError(domain: "AudioTranscription", code: -2, userInfo: [
                NSLocalizedDescriptionKey: "On-device speech recognition isn't available on this device."
            ])
        }
        request.requiresOnDeviceRecognition = true

        let box = RecognitionContinuationBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let shouldCancel = box.setContinuation(continuation)
                if shouldCancel {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let task = recognizer.recognitionTask(with: request) { result, error in
                    if let error {
                        box.resume(throwing: error)
                        return
                    }
                    guard let result, result.isFinal else { return }
                    box.resume(returning: result.bestTranscription.formattedString)
                }
                box.setTask(task)
            }
        } onCancel: {
            box.cancel()
        }
    }
}

private final class RecognitionContinuationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String, Error>?
    private var task: SFSpeechRecognitionTask?
    private var isCancelled = false
    private var isFinished = false

    func setContinuation(_ continuation: CheckedContinuation<String, Error>) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if isCancelled {
            isFinished = true
            return true
        }
        self.continuation = continuation
        return false
    }

    func setTask(_ task: SFSpeechRecognitionTask) {
        var cancelImmediately = false
        lock.lock()
        if isCancelled {
            cancelImmediately = true
        } else if !isFinished {
            self.task = task
        }
        lock.unlock()
        if cancelImmediately { task.cancel() }
    }

    func resume(returning value: String) {
        lock.lock()
        guard !isFinished, let cont = continuation else {
            lock.unlock()
            return
        }
        isFinished = true
        continuation = nil
        task = nil
        lock.unlock()
        cont.resume(returning: value)
    }

    func resume(throwing error: Error) {
        lock.lock()
        guard !isFinished, let cont = continuation else {
            lock.unlock()
            return
        }
        isFinished = true
        continuation = nil
        task = nil
        lock.unlock()
        cont.resume(throwing: error)
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        let activeTask = task
        task = nil
        let cont: CheckedContinuation<String, Error>?
        if !isFinished, let pending = continuation {
            isFinished = true
            continuation = nil
            cont = pending
        } else {
            cont = nil
        }
        lock.unlock()
        activeTask?.cancel()
        cont?.resume(throwing: CancellationError())
    }
}
