import Foundation
import UIKit
#if canImport(DeclaredAgeRange)
import DeclaredAgeRange
#endif

// MARK: - DeclaredAgeRangeService
//
// Entitlement-gated wrapper over Apple's `DeclaredAgeRange` framework
// (`com.apple.developer.declared-age-range`). Allows Token AI to honor
// system-declared age ranges alongside the local PIN-based
// `ParentalControlManager` without storing birthdates or personal identity.

enum DeclaredAgeRangeService {

    enum Outcome: Equatable, Sendable {
        case unentitled
        case declined
        case shared(lowerBound: Int?, upperBound: Int?, hasCommunicationLimits: Bool)
        case unavailable
    }

    static var isEntitled: Bool {
        EntitlementsProbe.isDeclaredAgeRangeUsable
    }

    /// True when the current account/region is eligible for Declared Age Range
    /// features and this build is entitled.
    static func isEligibleForAgeFeatures() async -> Bool {
        guard isEntitled else { return false }
        #if canImport(DeclaredAgeRange)
        do {
            return try await AgeRangeService.shared.isEligibleForAgeFeatures
        } catch {
            return false
        }
        #else
        return false
        #endif
    }

    /// True when regional regulations require requesting an age range gate.
    static func requiresDeclaredAgeRange() async -> Bool {
        guard isEntitled else { return false }
        #if canImport(DeclaredAgeRange)
        do {
            let features = try await AgeRangeService.shared.requiredRegulatoryFeatures
            return features.contains(.declaredAgeRangeRequired)
        } catch {
            return false
        }
        #else
        return false
        #endif
    }

    /// Request the user's declared age range against Token AI's content gates
    /// (default thresholds: 13 and 18).
    @MainActor
    static func requestAgeRange(
        ageGates threshold1: Int = 13,
        _ threshold2: Int? = 18,
        in viewController: UIViewController
    ) async -> Outcome {
        guard isEntitled else { return .unentitled }
        #if canImport(DeclaredAgeRange)
        do {
            let response = try await AgeRangeService.shared.requestAgeRange(
                ageGates: threshold1,
                threshold2,
                in: viewController
            )
            switch response {
            case .declinedSharing:
                return .declined
            case .sharing(let range):
                return .shared(
                    lowerBound: range.lowerBound,
                    upperBound: range.upperBound,
                    hasCommunicationLimits: range.activeParentalControls.contains(.communicationLimits)
                )
            @unknown default:
                return .unavailable
            }
        } catch {
            return .unavailable
        }
        #else
        return .unavailable
        #endif
    }
}
