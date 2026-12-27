import XCTest
@testable import IOSLocalLLM

@MainActor
final class AgeAssuranceTests: XCTestCase {
    private final class MemoryStorage: ParentalControlStorage {
        var data: Data?
        func read() throws -> Data? { data }
        func write(_ data: Data?) throws { self.data = data }
    }

    func testRangeSnapshotBracketsMatchAB1043() {
        let under13NoLower = DeclaredAgeRangeService.RangeSnapshot(
            lowerBound: nil, upperBound: 12, declaration: .guardianDeclared, hasCommunicationLimits: false
        )
        XCTAssertEqual(under13NoLower.bracket, .under13)

        let under13 = DeclaredAgeRangeService.RangeSnapshot(
            lowerBound: 0, upperBound: 12, declaration: .confirmed, hasCommunicationLimits: true
        )
        XCTAssertEqual(under13.bracket, .under13)

        let ages13To15 = DeclaredAgeRangeService.RangeSnapshot(
            lowerBound: 13, upperBound: 15, declaration: .guardianDeclared, hasCommunicationLimits: false
        )
        XCTAssertEqual(ages13To15.bracket, .ages13To15)

        let ages16To17 = DeclaredAgeRangeService.RangeSnapshot(
            lowerBound: 16, upperBound: 17, declaration: .selfDeclared, hasCommunicationLimits: false
        )
        XCTAssertEqual(ages16To17.bracket, .ages16To17)

        let adult = DeclaredAgeRangeService.RangeSnapshot(
            lowerBound: 18, upperBound: nil, declaration: .confirmed, hasCommunicationLimits: false
        )
        XCTAssertEqual(adult.bracket, .adult18Plus)

        let unknown = DeclaredAgeRangeService.RangeSnapshot(
            lowerBound: nil, upperBound: nil, declaration: nil, hasCommunicationLimits: false
        )
        XCTAssertEqual(unknown.bracket, .unknown)
    }

    func testPolicyEvaluationCoversAllStates() {
        let under13 = AgeAssurancePolicy.evaluate(
            outcome: .shared(.init(lowerBound: 0, upperBound: 12, declaration: .guardianDeclared, hasCommunicationLimits: true)),
            regulatoryRequired: true
        )
        XCTAssertTrue(under13.isAppBlockedUnder13)
        XCTAssertTrue(under13.restrictsImageGeneration)
        XCTAssertTrue(under13.hasCommunicationLimits)
        XCTAssertNotNil(under13.imageGenerationRestriction)

        let ages13To15 = AgeAssurancePolicy.evaluate(
            outcome: .shared(.init(lowerBound: 13, upperBound: 15, declaration: .confirmed, hasCommunicationLimits: false)),
            regulatoryRequired: true
        )
        XCTAssertFalse(ages13To15.isAppBlockedUnder13)
        XCTAssertTrue(ages13To15.restrictsImageGeneration)
        XCTAssertNotNil(ages13To15.imageGenerationRestriction)

        for snap in [
            DeclaredAgeRangeService.RangeSnapshot(lowerBound: 16, upperBound: 17, declaration: .selfDeclared, hasCommunicationLimits: false),
            DeclaredAgeRangeService.RangeSnapshot(lowerBound: 18, upperBound: nil, declaration: .confirmed, hasCommunicationLimits: false)
        ] {
            let decision = AgeAssurancePolicy.evaluate(outcome: .shared(snap), regulatoryRequired: true)
            XCTAssertFalse(decision.isAppBlockedUnder13)
            XCTAssertFalse(decision.restrictsImageGeneration)
            XCTAssertNil(decision.imageGenerationRestriction)
        }

        let declinedRegulated = AgeAssurancePolicy.evaluate(outcome: .declined, regulatoryRequired: true)
        XCTAssertFalse(declinedRegulated.isAppBlockedUnder13)
        XCTAssertTrue(declinedRegulated.restrictsImageGeneration)
        XCTAssertNotNil(declinedRegulated.imageGenerationRestriction)

        let declinedUnregulated = AgeAssurancePolicy.evaluate(outcome: .declined, regulatoryRequired: false)
        XCTAssertFalse(declinedUnregulated.isAppBlockedUnder13)
        XCTAssertFalse(declinedUnregulated.restrictsImageGeneration)
        XCTAssertNil(declinedUnregulated.imageGenerationRestriction)

        // Fail-closed in regulated regions when onboarding was declined or network failed.
        for failClosedOutcome: DeclaredAgeRangeService.Outcome in [.unavailable(.declinedOnboarding), .unavailable(.network)] {
            let regulated = AgeAssurancePolicy.evaluate(outcome: failClosedOutcome, regulatoryRequired: true)
            XCTAssertFalse(regulated.isAppBlockedUnder13)
            XCTAssertTrue(regulated.restrictsImageGeneration)
            XCTAssertNotNil(regulated.imageGenerationRestriction)

            let unregulated = AgeAssurancePolicy.evaluate(outcome: failClosedOutcome, regulatoryRequired: false)
            XCTAssertFalse(unregulated.isAppBlockedUnder13)
            XCTAssertFalse(unregulated.restrictsImageGeneration)
            XCTAssertNil(unregulated.imageGenerationRestriction)
        }

        for outcome: DeclaredAgeRangeService.Outcome? in [nil, .unentitled, .unavailable(.notAvailable)] {
            let decision = AgeAssurancePolicy.evaluate(outcome: outcome, regulatoryRequired: true)
            XCTAssertFalse(decision.isAppBlockedUnder13)
            XCTAssertFalse(decision.restrictsImageGeneration)
            XCTAssertNil(decision.imageGenerationRestriction)
        }
    }

    func testManagerSkipsAutomaticPromptOutsideRegulatedRegion() async {
        var requestCount = 0
        let manager = AgeAssuranceManager(
            isEntitledProvider: { true },
            eligibilityProvider: { true },
            regulatoryProvider: { .none }
        )

        await manager.evaluateOnLaunchIfNeeded {
            requestCount += 1
            return .shared(.init(lowerBound: 18, upperBound: nil, declaration: .confirmed, hasCommunicationLimits: false))
        }

        XCTAssertEqual(requestCount, 0)
        XCTAssertFalse(manager.isBlockedUnder13)
        XCTAssertFalse(manager.restrictsImageGeneration)
    }

    func testManagerPromptsOnceInRegulatedRegionAndRecoversOnManualCheck() async {
        var requestCount = 0
        let manager = AgeAssuranceManager(
            isEntitledProvider: { true },
            eligibilityProvider: { true },
            regulatoryProvider: { .init(declaredAgeRangeRequired: true) }
        )

        await manager.evaluateOnLaunchIfNeeded {
            requestCount += 1
            return .shared(.init(lowerBound: 0, upperBound: 12, declaration: .guardianDeclared, hasCommunicationLimits: true))
        }
        XCTAssertEqual(requestCount, 1)
        XCTAssertTrue(manager.isBlockedUnder13)
        XCTAssertTrue(manager.restrictsImageGeneration)
        XCTAssertTrue(manager.hasSystemCommunicationLimits)

        await manager.requestManually {
            requestCount += 1
            return .shared(.init(lowerBound: 16, upperBound: 17, declaration: .guardianDeclared, hasCommunicationLimits: false))
        }
        XCTAssertEqual(requestCount, 2)
        XCTAssertFalse(manager.isBlockedUnder13)
        XCTAssertFalse(manager.restrictsImageGeneration)

        await manager.evaluateOnLaunchIfNeeded {
            requestCount += 1
            return .declined
        }
        XCTAssertEqual(requestCount, 2)
    }

    func testSystemRestrictionTakesPrecedenceOverParentPIN() async throws {
        let storage = MemoryStorage()
        let ageAssurance = AgeAssuranceManager(
            isEntitledProvider: { true },
            eligibilityProvider: { true },
            regulatoryProvider: { .init(declaredAgeRangeRequired: true) }
        )
        let controls = ParentalControlManager(storage: storage, ageAssurance: ageAssurance)

        try controls.configure(pin: "123456", confirmation: "123456")
        try controls.setImageRestriction(false, pin: "123456")
        XCTAssertFalse(controls.blocksImageGeneration)
        XCTAssertNil(controls.imageGenerationRestriction)

        await ageAssurance.requestManually {
            .shared(.init(lowerBound: 13, upperBound: 15, declaration: .confirmed, hasCommunicationLimits: false))
        }

        XCTAssertTrue(controls.systemBlocksImageGeneration)
        XCTAssertFalse(controls.pinBlocksImageGeneration)
        XCTAssertTrue(controls.blocksImageGeneration)
        XCTAssertEqual(controls.imageGenerationRestriction, ageAssurance.imageGenerationRestriction)
    }

    func testManagerRechecksAfterNetworkOrDeclinedOnboardingInRegulatedRegion() async {
        for transientOutcome: DeclaredAgeRangeService.Outcome in [.unavailable(.declinedOnboarding), .unavailable(.network)] {
            var requestCount = 0
            let manager = AgeAssuranceManager(
                isEntitledProvider: { true },
                eligibilityProvider: { true },
                regulatoryProvider: { .init(declaredAgeRangeRequired: true) }
            )

            await manager.evaluateOnLaunchIfNeeded {
                requestCount += 1
                return transientOutcome
            }
            XCTAssertEqual(requestCount, 1)
            XCTAssertTrue(manager.restrictsImageGeneration)

            // Without foreground reset, a second launch check does not re-prompt.
            await manager.evaluateOnLaunchIfNeeded {
                requestCount += 1
                return .shared(.init(lowerBound: 18, upperBound: nil, declaration: .confirmed, hasCommunicationLimits: false))
            }
            XCTAssertEqual(requestCount, 1)

            // After foreground recheck reset, the next launch evaluation retries.
            manager.resetSessionForForegroundRecheck()
            await manager.evaluateOnLaunchIfNeeded {
                requestCount += 1
                return .shared(.init(lowerBound: 18, upperBound: nil, declaration: .confirmed, hasCommunicationLimits: false))
            }
            XCTAssertEqual(requestCount, 2)
            XCTAssertFalse(manager.restrictsImageGeneration)
        }
    }
}
