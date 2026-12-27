import Combine
import Foundation

// MARK: - AgeAssuranceManager
//
// Lightweight coordinator for Apple's Declared Age Range API and regional
// age-assurance requirements. Keeps zero heavy app dependencies so it compiles
// cleanly in both the production app and QA/NativeUI.

@MainActor
final class AgeAssuranceManager: ObservableObject {

    static let shared = AgeAssuranceManager()

    @Published private(set) var outcome: DeclaredAgeRangeService.Outcome?
    @Published private(set) var isEntitled: Bool
    @Published private(set) var isEligibleForAgeFeatures: Bool = false
    @Published private(set) var regulatoryFeatures: DeclaredAgeRangeService.RegulatoryFeatures = .none
    @Published private(set) var isChecking: Bool = false
    @Published private(set) var lastCheckedAt: Date?

    /// Fires synchronously after age-assurance state changes so dependents
    /// (such as `ParentalControlManager`) recompute without a `willSet` lag.
    let stateDidChange = PassthroughSubject<Void, Never>()

    private let isEntitledProvider: () -> Bool
    private let eligibilityProvider: () async -> Bool
    private let regulatoryProvider: () async -> DeclaredAgeRangeService.RegulatoryFeatures
    private var hasAttemptedAutomaticRequest = false

    init(
        isEntitledProvider: @escaping () -> Bool = { DeclaredAgeRangeService.isEntitled },
        eligibilityProvider: @escaping () async -> Bool = { await DeclaredAgeRangeService.isEligibleForAgeFeatures() },
        regulatoryProvider: @escaping () async -> DeclaredAgeRangeService.RegulatoryFeatures = { await DeclaredAgeRangeService.requiredRegulatoryFeatures() }
    ) {
        self.isEntitledProvider = isEntitledProvider
        self.eligibilityProvider = eligibilityProvider
        self.regulatoryProvider = regulatoryProvider
        self.isEntitled = isEntitledProvider()
    }

    var decision: AgeAssurancePolicy.Decision {
        AgeAssurancePolicy.evaluate(
            outcome: outcome,
            regulatoryRequired: regulatoryFeatures.declaredAgeRangeRequired
        )
    }

    var isBlockedUnder13: Bool { decision.isAppBlockedUnder13 }
    var restrictsImageGeneration: Bool { decision.restrictsImageGeneration }
    var imageGenerationRestriction: String? { decision.imageGenerationRestriction }
    var hasSystemCommunicationLimits: Bool { decision.hasCommunicationLimits }
    var bracket: DeclaredAgeRangeService.AgeBracket { decision.bracket }

    var statusSummary: String {
        switch outcome {
        case .shared(let range):
            switch range.bracket {
            case .under13: return String(localized: "Under 13")
            case .ages13To15: return String(localized: "13–15")
            case .ages16To17: return String(localized: "16–17")
            case .adult18Plus: return String(localized: "18+")
            case .unknown: return String(localized: "Shared")
            }
        case .declined:
            return String(localized: "Not shared")
        case .unentitled:
            return String(localized: "Not available in this build")
        case .unavailable:
            return String(localized: "Unavailable")
        case nil:
            return isEntitled
                ? String(localized: "Not checked yet")
                : String(localized: "Not available in this build")
        }
    }

    /// Refresh eligibility and regional regulatory flags without showing a prompt.
    func refreshEligibility() async {
        let entitled = isEntitledProvider()
        isEntitled = entitled
        guard entitled else {
            isEligibleForAgeFeatures = false
            regulatoryFeatures = .none
            stateDidChange.send()
            return
        }
        async let eligible = eligibilityProvider()
        async let features = regulatoryProvider()
        isEligibleForAgeFeatures = await eligible
        regulatoryFeatures = await features
        stateDidChange.send()
    }

    /// Automatically request the system age range once when required by local law
    /// (for example, California AB 1043 / Texas / Utah / Louisiana), or when
    /// rechecking an account currently blocked under 13.
    func evaluateOnLaunchIfNeeded(
        requester: @escaping () async -> DeclaredAgeRangeService.Outcome
    ) async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }

        await refreshEligibility()
        guard isEntitled,
              regulatoryFeatures.declaredAgeRangeRequired,
              (!hasAttemptedAutomaticRequest || isBlockedUnder13) else {
            return
        }

        hasAttemptedAutomaticRequest = true
        outcome = await requester()
        lastCheckedAt = Date()
        stateDidChange.send()
    }

    /// Trigger an explicit user-initiated age range check from Settings or the gate view.
    func requestManually(
        requester: @escaping () async -> DeclaredAgeRangeService.Outcome
    ) async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }

        await refreshEligibility()
        guard isEntitled else {
            outcome = .unentitled
            lastCheckedAt = Date()
            stateDidChange.send()
            return
        }

        hasAttemptedAutomaticRequest = true
        outcome = await requester()
        lastCheckedAt = Date()
        stateDidChange.send()
    }

    /// Allow a fresh recheck when returning to the foreground if the user is
    /// currently blocked under 13, declined sharing/onboarding, or failed due
    /// to a network error in a regulated region.
    func resetSessionForForegroundRecheck() {
        guard regulatoryFeatures.declaredAgeRangeRequired else { return }
        if isBlockedUnder13
            || outcome == .declined
            || outcome == .unavailable(.declinedOnboarding)
            || outcome == .unavailable(.network) {
            hasAttemptedAutomaticRequest = false
        }
    }
}
