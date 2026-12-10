import Foundation
import SwiftUI
#if canImport(SuggestedActions)
import SuggestedActions
#endif

// MARK: - SuggestedActionsCapability
//
// Entitlement-gated bridge to Apple's iOS 27 / macOS 27 `SuggestedActions`
// framework (`com.apple.developer.suggested-actions`), allowing chat UI
// surfaces to display contextual system action chips when entitled.

enum SuggestedActionsCapability {

    static var isUsable: Bool {
        #if canImport(SuggestedActions)
        return EntitlementsProbe.isSuggestedActionsUsable
        #else
        return false
        #endif
    }

    #if canImport(SuggestedActions)
    static func makeMessage(
        id: UUID,
        date: Date,
        body: String,
        senderName: String,
        senderHandle: String,
        isUser: Bool
    ) -> SuggestedActionsMessage {
        let sender = SuggestedActionsMessage.Participant(
            name: senderName,
            handle: senderHandle,
            isUser: isUser
        )
        let recipient = SuggestedActionsMessage.Participant(
            name: isUser ? "Token AI" : "You",
            handle: isUser ? "assistant@local" : "user@local",
            isUser: !isUser
        )
        return SuggestedActionsMessage(
            id: id,
            date: date,
            subject: nil,
            body: AttributedString(body),
            sender: sender,
            recipients: [recipient]
        )
    }

    @MainActor
    @ViewBuilder
    static func viewIfUsable(
        id: UUID,
        date: Date,
        body: String,
        isUser: Bool
    ) -> some View {
        if isUsable {
            SuggestedActionsView(
                message: makeMessage(
                    id: id,
                    date: date,
                    body: body,
                    senderName: isUser ? "You" : "Token AI",
                    senderHandle: isUser ? "user@local" : "assistant@local",
                    isUser: isUser
                )
            )
        }
    }
    #endif
}
