import Foundation
import UIKit
#if canImport(DeclaredAgeRange)
import DeclaredAgeRange
#endif

// MARK: - DeclaredAgeRangeService
//
// Entitlement-gated wrapper over Apple's `DeclaredAgeRange` framework
// (`com.apple.developer.declared-age-range`). Allows Token AI to honor
// system-declared age ranges (including California AB 1043 brackets:
// <13, 13–15, 16–17, 18+) alongside the local PIN-based
// `ParentalControlManager` without storing birthdates or personal identity.

enum DeclaredAgeRangeService {

    /// Statutory age gates matching California AB 1043 (`<13`, `13–15`, `16–17`, `18+`)
    /// and Token AI's `16+` App Store age rating.
    static let standardAgeGates: (Int, Int, Int) = (13, 16, 18)

    enum DeclarationSource: String, Equatable, Sendable {
        case selfDeclared
        case guardianDeclared
        case confirmed
        case other
    }

    enum AgeBracket: String, Equatable, Sendable {
        case under13
        case ages13To15
        case ages16To17
        case adult18Plus
        case unknown
    }

    struct RangeSnapshot: Equatable, Sendable {
        let lowerBound: Int?
        let upperBound: Int?
        let declaration: DeclarationSource?
        let hasCommunicationLimits: Bool

        var bracket: AgeBracket {
            if let upper = upperBound, upper < 13 { return .under13 }
            if let lower = lowerBound, lower >= 18 { return .adult18Plus }
            if let lower = lowerBound, lower >= 16 { return .ages16To17 }
            if let upper = upperBound, upper < 16 { return .ages13To15 }
            return .unknown
        }
    }

    struct RegulatoryFeatures: Equatable, Sendable {
        var declaredAgeRangeRequired: Bool = false
        var significantAppChangeRequiresParentalConsent: Bool = false
        var significantAppChangeRequiresAdultNotification: Bool = false

        static let none = RegulatoryFeatures()
    }

    enum ErrorReason: String, Equatable, Sendable {
        case notAvailable
        case invalidRequest
        case invalidAccount
        case declinedOnboarding
        case network
        case unknown
    }

    enum Outcome: Equatable, Sendable {
        case unentitled
        case declined
        case shared(RangeSnapshot)
        case unavailable(ErrorReason)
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

    /// Regional regulatory requirements applicable to the current account.
    static func requiredRegulatoryFeatures() async -> RegulatoryFeatures {
        guard isEntitled else { return .none }
        #if canImport(DeclaredAgeRange)
        do {
            let features = try await AgeRangeService.shared.requiredRegulatoryFeatures
            return RegulatoryFeatures(
                declaredAgeRangeRequired: features.contains(.declaredAgeRangeRequired),
                significantAppChangeRequiresParentalConsent: features.contains(.significantAppChangeRequiresParentalConsent),
                significantAppChangeRequiresAdultNotification: features.contains(.significantAppChangeRequiresAdultNotification)
            )
        } catch {
            return .none
        }
        #else
        return .none
        #endif
    }

    /// True when regional regulations require requesting an age range gate.
    static func requiresDeclaredAgeRange() async -> Bool {
        await requiredRegulatoryFeatures().declaredAgeRangeRequired
    }

    #if canImport(DeclaredAgeRange)
    static func mapDeclaration(_ declaration: AgeRangeService.AgeRangeDeclaration?) -> DeclarationSource? {
        guard let declaration else { return nil }
        switch declaration {
        case .selfDeclared:
            return .selfDeclared
        case .guardianDeclared:
            return .guardianDeclared
        case .confirmed:
            return .confirmed
        // Apple's six deprecated iOS 26.2 verification cases were renamed to `.confirmed`.
        default:
            return .confirmed
        }
    }

    static func interpret(response: AgeRangeService.Response) -> Outcome {
        switch response {
        case .declinedSharing:
            return .declined
        case .sharing(let range):
            return .shared(RangeSnapshot(
                lowerBound: range.lowerBound,
                upperBound: range.upperBound,
                declaration: mapDeclaration(range.ageRangeDeclaration),
                hasCommunicationLimits: range.activeParentalControls.contains(.communicationLimits)
            ))
        @unknown default:
            return .unavailable(.unknown)
        }
    }

    static func interpret(error: any Error) -> Outcome {
        guard let serviceError = error as? AgeRangeService.Error else {
            return .unavailable(.unknown)
        }
        switch serviceError {
        case .notAvailable:
            return .unavailable(.notAvailable)
        case .invalidRequest:
            return .unavailable(.invalidRequest)
        case .invalidAccount:
            return .unavailable(.invalidAccount)
        case .declinedOnboarding:
            return .unavailable(.declinedOnboarding)
        case .network:
            return .unavailable(.network)
        @unknown default:
            return .unavailable(.unknown)
        }
    }
    #endif

    /// Request the user's declared age range against Token AI's content gates
    /// (default thresholds: 13, 16, and 18).
    @MainActor
    static func requestAgeRange(
        ageGates threshold1: Int = standardAgeGates.0,
        _ threshold2: Int? = standardAgeGates.1,
        _ threshold3: Int? = standardAgeGates.2,
        in viewController: UIViewController
    ) async -> Outcome {
        guard isEntitled else { return .unentitled }
        #if canImport(DeclaredAgeRange)
        do {
            let response = try await AgeRangeService.shared.requestAgeRange(
                ageGates: threshold1,
                threshold2,
                threshold3,
                in: viewController
            )
            return interpret(response: response)
        } catch {
            return interpret(error: error)
        }
        #else
        return .unavailable(.notAvailable)
        #endif
    }
}

// MARK: - AgeAssurancePolicy

enum AgeAssurancePolicy {

    struct Decision: Equatable, Sendable {
        let bracket: DeclaredAgeRangeService.AgeBracket
        let isAppBlockedUnder13: Bool
        let restrictsImageGeneration: Bool
        let imageGenerationRestriction: String?
        let hasCommunicationLimits: Bool
    }

    static func evaluate(
        outcome: DeclaredAgeRangeService.Outcome?,
        regulatoryRequired: Bool
    ) -> Decision {
        switch outcome {
        case .shared(let range):
            switch range.bracket {
            case .under13:
                return Decision(
                    bracket: .under13,
                    isAppBlockedUnder13: true,
                    restrictsImageGeneration: true,
                    imageGenerationRestriction: String(localized: "Token AI is not available for accounts under 13."),
                    hasCommunicationLimits: range.hasCommunicationLimits
                )
            case .ages13To15:
                return Decision(
                    bracket: .ages13To15,
                    isAppBlockedUnder13: false,
                    restrictsImageGeneration: true,
                    imageGenerationRestriction: String(localized: "Image generation is restricted for accounts under 16 based on your system age range."),
                    hasCommunicationLimits: range.hasCommunicationLimits
                )
            case .ages16To17, .adult18Plus, .unknown:
                return Decision(
                    bracket: range.bracket,
                    isAppBlockedUnder13: false,
                    restrictsImageGeneration: false,
                    imageGenerationRestriction: nil,
                    hasCommunicationLimits: range.hasCommunicationLimits
                )
            }
        case .declined, .unavailable(.declinedOnboarding), .unavailable(.network):
            if regulatoryRequired {
                let message: String
                if case .unavailable(.network) = outcome {
                    message = String(localized: "Image generation is restricted until your age range can be verified. Connect to the internet and retry in Settings → Parental controls.")
                } else {
                    message = String(localized: "Image generation is restricted until your age range is shared in Settings → Parental controls.")
                }
                return Decision(
                    bracket: .unknown,
                    isAppBlockedUnder13: false,
                    restrictsImageGeneration: true,
                    imageGenerationRestriction: message,
                    hasCommunicationLimits: false
                )
            }
            return Decision(
                bracket: .unknown,
                isAppBlockedUnder13: false,
                restrictsImageGeneration: false,
                imageGenerationRestriction: nil,
                hasCommunicationLimits: false
            )
        case nil, .unentitled, .unavailable:
            return Decision(
                bracket: .unknown,
                isAppBlockedUnder13: false,
                restrictsImageGeneration: false,
                imageGenerationRestriction: nil,
                hasCommunicationLimits: false
            )
        }
    }
}
