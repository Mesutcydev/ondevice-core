import SwiftUI
#if canImport(DeclaredAgeRange)
import DeclaredAgeRange
#endif

struct ParentalControlsView: View {
    @ObservedObject var controls: ParentalControlManager
    @ObservedObject var ageAssurance: AgeAssuranceManager
    @Environment(\.scenePhase) private var scenePhase
    #if canImport(DeclaredAgeRange)
    @Environment(\.requestAgeRange) private var requestAgeRange
    #endif
    @State private var currentPIN = ""
    @State private var newPIN = ""
    @State private var confirmation = ""
    @State private var message: String?
    private enum PINField: Hashable { case current, new, confirmation }
    @FocusState private var focusedPIN: PINField?

    @MainActor
    init(controls: ParentalControlManager? = nil, ageAssurance: AgeAssuranceManager? = nil) {
        self.controls = controls ?? .shared
        self.ageAssurance = ageAssurance ?? .shared
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Parental controls", value: controls.isEnabled ? String(localized: "On") : String(localized: "Off"))
                LabeledContent("Image generation", value: controls.blocksImageGeneration ? String(localized: "Restricted") : String(localized: "Allowed"))
                    .accessibilityIdentifier("parent.images.status")
            } footer: {
                Text("The restriction applies to Image Studio and image requests made through chat tools. It does not filter generated content or control other apps. Use Screen Time for device-wide restrictions.")
            }

            Section {
                LabeledContent("Declared age range", value: ageAssurance.statusSummary)
                    .accessibilityIdentifier("parent.ageRange.status")
                if ageAssurance.hasSystemCommunicationLimits {
                    LabeledContent("Communication limits", value: String(localized: "Active"))
                        .accessibilityIdentifier("parent.ageRange.communicationLimits")
                }
                if controls.systemBlocksImageGeneration, let reason = ageAssurance.imageGenerationRestriction {
                    Label(reason, systemImage: "lock.shield")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("parent.ageRange.restriction")
                }
                if ageAssurance.isEntitled {
                    Button {
                        Task { await checkAgeRange() }
                    } label: {
                        HStack {
                            Text("Check age range")
                            if ageAssurance.isChecking {
                                Spacer()
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                    }
                    .disabled(ageAssurance.isChecking)
                    .accessibilityIdentifier("parent.ageRange.check")
                }
            } header: {
                Text("System age assurance")
            } footer: {
                Text("Token AI uses Apple’s Declared Age Range API to receive only an age bracket (<13, 13–15, 16–17, or 18+) without storing birthdates. System protections take precedence over the in-app parent PIN.")
            }

            if controls.storageUnavailable {
                Section {
                    Text(ParentalControlManager.Failure.storageUnavailable.localizedDescription)
                    Button("Retry secure storage") { controls.reload() }
                }
            } else {
                if controls.isEnabled {
                    Section("Parent PIN") {
                        SecureField("Current six-digit PIN", text: $currentPIN)
                            .focused($focusedPIN, equals: .current)
                            .keyboardType(.numberPad)
                            .accessibilityIdentifier("parent.pin.current")
                        Button(controls.pinBlocksImageGeneration ? "Allow image generation" : "Restrict image generation") {
                            perform { try controls.setImageRestriction(!controls.pinBlocksImageGeneration, pin: currentPIN) }
                        }
                        .accessibilityIdentifier("parent.images.change")
                        Button("Turn off parental controls", role: .destructive) {
                            perform { try controls.remove(pin: currentPIN) }
                        }
                        .accessibilityIdentifier("parent.remove")
                    }
                }
                Section {
                    SecureField("New six-digit PIN", text: $newPIN)
                        .focused($focusedPIN, equals: .new)
                        .keyboardType(.numberPad)
                        .accessibilityIdentifier("parent.pin.new")
                    SecureField("Confirm new PIN", text: $confirmation)
                        .focused($focusedPIN, equals: .confirmation)
                        .keyboardType(.numberPad)
                        .accessibilityIdentifier("parent.pin.confirm")
                    Button(controls.isEnabled ? "Change PIN" : "Enable parental controls") {
                        perform {
                            if controls.isEnabled {
                                try controls.changePIN(current: currentPIN, new: newPIN, confirmation: confirmation)
                            } else {
                                try controls.configure(pin: newPIN, confirmation: confirmation)
                            }
                        }
                    }
                    .accessibilityIdentifier("parent.save")
                } header: {
                    Text(controls.isEnabled ? "Change parent PIN" : "Set parent PIN")
                } footer: {
                    Text("Keep this PIN private. Changing or removing restrictions requires it. There is no in-app PIN reset. Controls stay in secure storage when app data is cleared.")
                }
            }
            if let message {
                Section { Text(message).accessibilityIdentifier("parent.message") }
            }
        }
        .navigationTitle("Parental controls")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await ageAssurance.refreshEligibility()
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Button("Hide keyboard", systemImage: "keyboard.chevron.compact.down") { focusedPIN = nil }
                    .labelStyle(.iconOnly)
                    .accessibilityLabel("Hide keyboard")
                Spacer()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { clearPINs() }
            else { controls.reload() }
        }
        .onDisappear { clearPINs() }
    }

    private func checkAgeRange() async {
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

    private func perform(_ action: () throws -> Void) {
        do {
            try action()
            message = String(localized: "Parental controls updated.")
            clearPINs()
        } catch {
            message = error.localizedDescription
            currentPIN = ""
        }
    }

    private func clearPINs() {
        focusedPIN = nil
        currentPIN = ""
        newPIN = ""
        confirmation = ""
    }
}
