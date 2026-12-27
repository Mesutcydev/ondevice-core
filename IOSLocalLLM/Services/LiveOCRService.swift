import Foundation
@preconcurrency import Vision
import CoreImage
import UIKit

// MARK: - LiveOCRService
// Continuously recognises text in incoming camera frames at a throttled rate
// (default ~2 fps). Publishes the result as an array of bounding boxes +
// recognised strings so the overlay view can render selectable highlights.

@MainActor
final class LiveOCRService: ObservableObject {

    static let shared = LiveOCRService()

    @Published private(set) var recognised: [OCRBox] = []
    @Published var enabled: Bool = false {
        didSet {
            if enabled != oldValue {
                generation &+= 1
            }
            if !enabled {
                recognised = []
            }
        }
    }

    struct OCRBox: Identifiable, Hashable {
        let id = UUID()
        let text: String
        /// Normalised 0–1 rect in image coordinates (origin bottom-left, Vision convention)
        let rect: CGRect
        let confidence: Float
    }

    private var lastProcessedAt: Date = .distantPast
    /// Frames per second cap for OCR — anything over ~2 fps makes the phone
    /// hotter without materially improving tap targets.
    private let throttleFPS: Double = 2.0
    private let recognitionQueue = DispatchQueue(label: "com.token.TokenAI.live-ocr",
                                                 qos: .utility)
    private var recognitionInFlight = false
    /// Monotonic counter bumped on enable/disable toggles so an in-flight
    /// Vision result from before a toggle-off→on can never publish stale boxes.
    private var generation: UInt64 = 0

    private init() {}

    // MARK: - Frame entry

    /// Called by AnalysisService for every camera frame. Throttles itself
    /// and runs VNRecognizeTextRequest in fast mode.
    func process(pixelBuffer: CVPixelBuffer) {
        guard enabled else { return }
        guard !recognitionInFlight else { return }
        let now = Date()
        if now.timeIntervalSince(lastProcessedAt) < 1.0 / throttleFPS { return }
        lastProcessedAt = now

        let myGeneration = generation
        let preferredLanguages = Locale.preferredLanguages
        let languages = preferredLanguages.isEmpty ? ["en-US"] : preferredLanguages
        recognitionInFlight = true

        // Copy out of the capture pool and run Vision on one utility queue so
        // the 1080p deep copy never blocks @MainActor and OCR jobs never stack.
        recognitionQueue.async { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    self?.recognitionInFlight = false
                }
            }
            guard let frame = AnalysisService.deepCopyPixelBuffer(pixelBuffer) else { return }
            let handler = VNImageRequestHandler(cvPixelBuffer: frame,
                                                 orientation: .right, options: [:])
            let request = VNRecognizeTextRequest { [weak self] req, error in
                guard let self, error == nil,
                      let results = req.results as? [VNRecognizedTextObservation]
                else { return }

                let boxes: [OCRBox] = results.compactMap { obs in
                    guard let top = obs.topCandidates(1).first,
                          top.confidence > 0.3 else { return nil }
                    return OCRBox(
                        text: top.string,
                        rect: obs.boundingBox,
                        confidence: top.confidence
                    )
                }
                Task { @MainActor [weak self] in
                    guard let self, self.enabled, self.generation == myGeneration else { return }
                    self.recognised = boxes
                }
            }
            request.recognitionLevel = .fast       // accuracy < .accurate but ~5x faster
            request.usesLanguageCorrection = false
            request.recognitionLanguages = languages
            try? handler.perform([request])
        }
    }

    func clear() {
        generation &+= 1
        recognised = []
    }
}
