import AppIntents
import SwiftUI
import WidgetKit

#if os(iOS) && !targetEnvironment(macCatalyst)
// Control Center, Lock Screen and Action button shortcuts. The widget extension
// draws them; the system opens the app and runs the action there, so the app
// says at launch what each one does.

struct NewChatControlIntent: AppIntent {
    static let title: LocalizedStringResource = "New chat"
    static let openAppWhenRun = true
    /// Siri and Shortcuts already offer the app's own intents.
    static let isDiscoverable = false
    @MainActor static var action: () -> Void = {}

    @MainActor func perform() async throws -> some IntentResult {
        Self.action()
        return .result()
    }
}

struct VoiceControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Voice conversation"
    static let openAppWhenRun = true
    static let isDiscoverable = false
    @MainActor static var action: () -> Void = {}

    @MainActor func perform() async throws -> some IntentResult {
        Self.action()
        return .result()
    }
}

struct NewChatControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.token.TokenAI.control.newChat") {
            ControlWidgetButton(action: NewChatControlIntent()) {
                Label("New chat", systemImage: "square.and.pencil")
            }
        }
        .displayName("New chat")
    }
}

struct VoiceControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.token.TokenAI.control.voice") {
            ControlWidgetButton(action: VoiceControlIntent()) {
                Label("Voice conversation", systemImage: "waveform")
            }
        }
        .displayName("Voice conversation")
    }
}
#endif
