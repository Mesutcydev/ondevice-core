import SwiftUI
import OnDeviceUI
#if canImport(DeclaredAgeRange)
import DeclaredAgeRange
#endif

// MARK: - Under13GateView
//
// Full-screen gate shown whenever Apple's Declared Age Range API confirms the
// current account is under 13. Prevents access to Token AI while allowing a
// parent/guardian or user to recheck after updating settings.

struct Under13GateView: View {
    @ObservedObject var ageAssurance: AgeAssuranceManager
    #if canImport(DeclaredAgeRange)
    @Environment(\.requestAgeRange) private var requestAgeRange
    #endif
    @Environment(\.openURL) private var openURL

    @MainActor
    init(ageAssurance: AgeAssuranceManager? = nil) {
        self.ageAssurance = ageAssurance ?? .shared
    }

    var body: some View {
        ZStack {
            ODPageBackground().ignoresSafeArea()
            VStack(spacing: 24) {
                Spacer()
                Image(systemName: "person.badge.shield.checkmark")
                    .font(.system(size: 52, weight: .regular))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)

                VStack(spacing: 10) {
                    Text("Not available under 13")
                        .font(.title2.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("ageGate.under13.title")

                    Text("Based on the age range shared by your Apple Account or Family Sharing settings, Token AI cannot be used by accounts under 13.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    Text("A parent or guardian can manage Age Range for Apps in Settings. Token AI does not receive or store your exact birthdate.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 8)

                VStack(spacing: 12) {
                    Button {
                        Task { await recheckAgeRange() }
                    } label: {
                        HStack(spacing: 8) {
                            if ageAssurance.isChecking {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text("Recheck age range")
                                .font(.body.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .odInkProminent()
                    .controlSize(.large)
                    .disabled(ageAssurance.isChecking)
                    .accessibilityIdentifier("ageGate.under13.recheck")

                    #if os(iOS)
                    if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                        Button("Open Settings") {
                            openURL(settingsURL)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .accessibilityIdentifier("ageGate.under13.settings")
                    }
                    #endif

                    if let privacyURL = URL(string: LegalDocuments.privacyPolicyURL) {
                        Link("Privacy policy", destination: privacyURL)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.top, 4)
                            .accessibilityIdentifier("ageGate.under13.privacy")
                    }
                }
                .padding(.top, 8)

                Spacer()
            }
            .padding(24)
            .frame(maxWidth: 460)
        }
    }

    private func recheckAgeRange() async {
        await ageAssurance.requestManually {
            #if canImport(DeclaredAgeRange)
            do {
                let response = try await requestAgeRange(
                    ageGates: DeclaredAgeRangeService.standardAgeGates.0,
                    DeclaredAgeRangeService.standardAgeGates.1,
                    DeclaredAgeRangeService.standardAgeGates.2
                )
                return DeclaredAgeRangeService.interpret(response: response)
            } catch {
                return DeclaredAgeRangeService.interpret(error: error)
            }
            #else
            return .unavailable(.notAvailable)
            #endif
        }
    }
}
