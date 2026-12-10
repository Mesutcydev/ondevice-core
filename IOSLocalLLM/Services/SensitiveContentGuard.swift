import CoreGraphics
import Foundation
#if canImport(SensitiveContentAnalysis)
import SensitiveContentAnalysis
#endif

// MARK: - SensitiveContentGuard
//
// Entitlement-gated wrapper over Apple's on-device SensitiveContentAnalysis
// framework (`com.apple.developer.sensitivecontentanalysis.client` =
// `["analysis"]`). Complements `ParentalControlManager` for Image Studio and
// Lens without transmitting any media off-device.

enum SensitiveContentGuard {

    enum Policy: Equatable, Sendable {
        case unentitled
        case disabled
        case simpleIntervention
        case descriptiveIntervention

        var requiresScreening: Bool {
            self == .simpleIntervention || self == .descriptiveIntervention
        }
    }

    enum Verdict: Equatable, Sendable {
        case unentitled
        case disabled
        case safe
        case sensitive(Policy)
        case unavailable
    }

    static var isEntitled: Bool {
        EntitlementsProbe.isSensitiveContentAnalysisUsable
    }

    static var currentPolicy: Policy {
        guard isEntitled else { return .unentitled }
        #if canImport(SensitiveContentAnalysis)
        let analyzer = SCSensitivityAnalyzer()
        switch analyzer.analysisPolicy {
        case .disabled:
            return .disabled
        case .simpleInterventions:
            return .simpleIntervention
        case .descriptiveInterventions:
            return .descriptiveIntervention
        @unknown default:
            return .disabled
        }
        #else
        return .disabled
        #endif
    }

    /// Analyze an in-memory image on-device when both the entitlement and
    /// device Sensitive Content Warning / Communication Safety policy are active.
    static func analyze(image: CGImage) async -> Verdict {
        let policy = currentPolicy
        guard policy.requiresScreening else {
            return policy == .unentitled ? .unentitled : .disabled
        }
        #if canImport(SensitiveContentAnalysis)
        do {
            let analyzer = SCSensitivityAnalyzer()
            let analysis = try await analyzer.analyzeImage(image)
            return analysis.isSensitive ? .sensitive(policy) : .safe
        } catch {
            Diagnostics.shared.breadcrumb("sensitive content image check unavailable", category: "safety")
            return .unavailable
        }
        #else
        return .disabled
        #endif
    }

    /// Analyze a local image file on-device.
    static func analyze(fileURL: URL) async -> Verdict {
        let policy = currentPolicy
        guard policy.requiresScreening else {
            return policy == .unentitled ? .unentitled : .disabled
        }
        #if canImport(SensitiveContentAnalysis)
        do {
            let analyzer = SCSensitivityAnalyzer()
            let analysis = try await analyzer.analyzeImage(at: fileURL)
            return analysis.isSensitive ? .sensitive(policy) : .safe
        } catch {
            Diagnostics.shared.breadcrumb("sensitive content file check unavailable", category: "safety")
            return .unavailable
        }
        #else
        return .disabled
        #endif
    }
}
