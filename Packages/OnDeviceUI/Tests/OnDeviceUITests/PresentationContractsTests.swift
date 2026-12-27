import Testing
import Foundation
import SwiftUI
import UIKit
@testable import OnDeviceUI

@MainActor
struct PresentationContractsTests {
    @Test func unifiedModelKeepsBothWorkspaceRolesInOneLibraryEntry() {
        let model = ODModel(
            id: "bonsai",
            name: "Ternary Bonsai 27B",
            metadata: "2-bit",
            kind: .language,
            supportedKinds: [.language, .vision]
        )
        #expect(model.supportedKinds.contains(.language))
        #expect(model.supportedKinds.contains(.vision))
        #expect(model.workspaceLabel == "Assistant · Lens")
        #expect(ODModel(id: "text", name: "Text", metadata: "", kind: .language)
            .supportedKinds == [.language])
    }

    @Test func dflash2BadgeIdentifiesTargetsAndDraftersOnly() {
        let target = ODModel(id: "lfm3", name: "LFM3 1.7B", metadata: "", kind: .language, badges: ["DFlash2", "Thinking"])
        let drafter = ODModel(id: "drafter", name: "DFlash2 Drafter", metadata: "", kind: .utility, badges: ["DFlash2 Drafter", "Vision"])
        let plain = ODModel(id: "plain", name: "Other", metadata: "", kind: .language, badges: ["Fast", "Recommended"])
        #expect(target.dflash2Badge == "DFlash2")
        #expect(drafter.dflash2Badge == "DFlash2 Drafter")
        #expect(plain.dflash2Badge == nil)
    }

    @Test func declaredRolesRemainVisibleWhenTheirRuntimeIsUnavailable() {
        let model = ODModel(
            id: "bonsai-2",
            name: "Bonsai 2",
            metadata: "2-bit",
            kind: .vision,
            supportedKinds: [],
            declaredKinds: [.language, .vision],
            isSelectable: false,
            unavailableReason: "Loader unavailable"
        )
        #expect(model.declaredKinds == [.language, .vision])
        #expect(model.supportedKinds.isEmpty)
        #expect(model.workspaceLabel == "Assistant · Lens")
        #expect(!model.isSelectable)
    }

    @Test func downloadProgressRejectsNonfiniteValuesAndClampsOvershoot() {
        func model(_ progress: Double) -> ODModel {
            ODModel(id: "model", name: "Model", metadata: "", kind: .language,
                    downloadStatus: "Downloading", downloadProgress: progress)
        }
        #expect(model(.nan).downloadProgress == nil)
        #expect(model(.infinity).downloadProgress == nil)
        #expect(model(-0.2).downloadProgress == 0)
        #expect(model(1.2).downloadProgress == 1)
    }

    @Test func imageCatalogEntryTracksTransferAndRecovery() {
        func image(installed: Bool = false, progress: Double? = nil, error: String? = nil) -> ODModel {
            ODImageModelLibrary.entry(id: "review/image", name: "Image model", subtitle: "Fixture",
                sizeLabel: "~4 GB", estimatedMemoryBytes: 2_000, isInstalled: installed,
                downloadProgress: progress, downloadError: error)
        }
        let available = image()
        #expect(available.kind == .image && !available.isInstalled && available.isLibraryEntry)
        #expect(available.supportedKinds == [.image] && available.availableCommands == [.details, .download])
        let active = image(progress: 0.42)
        #expect(active.id == available.id && active.downloadStatus == "Downloading" && active.downloadProgress == 0.42)
        #expect(active.availableCommands == [.details, .cancelDownload])
        let failed = image(error: "Connection lost")
        #expect(failed.downloadStatus == "Download failed" && failed.downloadDetail == "Connection lost")
        #expect(failed.availableCommands == [.details, .download, .cancelDownload])
        let installed = image(installed: true)
        #expect(installed.isInstalled && installed.downloadStatus == nil && installed.availableCommands == [.details, .delete])
    }

    @Test func installedAndSelectedDoesNotMeanLoaded() throws {
        let store = ODStore(appearanceDefaults: nil)
        store.models = [ODModel(id: "a", name: "A", metadata: "", kind: .language, isInstalled: true)]
        store.selectedModelID = "a"
        store.modelPhase = .ready
        #expect(!store.isReady)
        #expect(!store.phase(for: store.models[0]).isReady)
        store.loadedModelID = "other"
        #expect(!store.isReady)
        store.loadedModelID = "a"
        #expect(store.isReady)
        store.modelPhase = .preparing(step: "Loading")
        #expect(!store.isReady)
        store.modelPhase = .failed(message: "No memory")
        #expect(!store.isReady)
    }

    @Test func composerHeightBudgetFollowsContentRows() {
        // One body line (22 pt) and a 44-pt action row.
        let empty = ODLayout.composerPanelHeight(textNaturalHeight: 22, footerNaturalHeight: 44)
        #expect(empty == 98)
        let attached = ODLayout.composerPanelHeight(textNaturalHeight: 22, footerNaturalHeight: 44, attachmentStripHeight: 44)
        #expect(attached == 146)
        // A second line grows the card by exactly one line.
        #expect(ODLayout.composerPanelHeight(textNaturalHeight: 44, footerNaturalHeight: 44) == empty + 22)
        // The send circle sits concentrically in the corner.
        let sendGap = ODLayout.composerSideInset + (ODLayout.minimumHit - ODLayout.composerSendDiameter) / 2
        #expect(ODLayout.composerCorner == ODLayout.composerSendDiameter / 2 + sendGap)
        #expect(ODLayout.composerCorner == 30)
        #expect(ODLayout.composerInputStackGap == 4)
        #expect(ODLayout.composerSideInset + ODLayout.textAdditionalHorizontalInset == 20)
        #expect(ODLayout.conversationRowInset == 8)
    }

    @Test func modelFaceSplitsOnlyAParameterToken() {
        let ornith = ODPresentation.modelFace(displayName: "Ornith 1.5 9B")
        #expect(ornith.title == "Ornith 1.5")
        #expect(ornith.size == "9B")
        #expect(ornith.accessibleName == "Ornith 1.5 9B")
        let hyphenated = ODPresentation.modelFace(displayName: "Qwen3-4B")
        #expect(hyphenated.title == "Qwen3")
        #expect(hyphenated.size == "4B")
        let dated = ODPresentation.modelFace(displayName: "Qwen3-4B 2507")
        #expect(dated.title == "Qwen3-4B 2507")
        #expect(dated.size == nil)
        let quantized = ODPresentation.modelFace(displayName: "Ornith 1.0 9B", metadata: "4-bit · ~5.6 GB")
        #expect(quantized.title == "Ornith 1.0")
        #expect(quantized.size == "9B")
        let fromMetadata = ODPresentation.modelFace(displayName: "Local model", metadata: "9B · Q5_K_M")
        #expect(fromMetadata.title == "Local model")
        #expect(fromMetadata.size == "9B")
        let plain = ODPresentation.modelFace(displayName: "Phi-3.5 Mini")
        #expect(plain.title == "Phi-3.5 Mini")
        #expect(plain.size == nil)
    }

    @Test func keyboardClearanceMatchesTheToolbarInsteadOfAConstant() {
        #expect(ODComposerKeyboardClearance.nextLift(current: 0, dockBottom: 800, buttonTop: 776) == 24)
        #expect(ODComposerKeyboardClearance.nextLift(current: 24, dockBottom: 776, buttonTop: 776) == 24)
        #expect(ODComposerKeyboardClearance.nextLift(current: 24, dockBottom: 770, buttonTop: 776) == 18)
        #expect(ODComposerKeyboardClearance.nextLift(current: 24, dockBottom: 800, buttonTop: 400) == nil)
    }

    @Test func submissionIsAnIntentUntilHostAcceptsIt() {
        let store = ODStore(appearanceDefaults: nil)
        let original = "  first line\nsecond line  "
        store.composerText = original
        store.draftAttachments = [.init(id: "file-1", name: "notes.txt", kind: .file)]
        var receivedText: String?
        var receivedIDs: [String] = []
        store.onAction = { action in
            if case let .sendMessageWithAttachments(text, attachmentIDs) = action {
                receivedText = text; receivedIDs = attachmentIDs
            }
        }
        store.send(.sendMessageWithAttachments(text: original, attachmentIDs: ["file-1"]))
        #expect(receivedText == original)
        #expect(receivedIDs == ["file-1"])
        #expect(store.composerText == original)
        #expect(store.draftAttachments.map(\.id) == ["file-1"])
        store.send(.removeAttachment("file-1"))
        #expect(store.draftAttachments.count == 1)
    }

    @Test func nextImageDraftDoesNotRelabelResult() {
        let store = ODStore(appearanceDefaults: nil)
        store.imageResultPrompt = "A lake"
        store.imageResultURL = URL(fileURLWithPath: "/tmp/fixture.png")
        store.imagePrompt = "A mountain"
        #expect(store.imageResultPrompt == "A lake")
        #expect(store.imageResultURL?.lastPathComponent == "fixture.png")
    }

    @Test func previewAndMinimizeDoNotSelectOrEndSession() {
        let store = ODStore(appearanceDefaults: nil)
        store.selectedVoiceID = "chosen"
        store.voicePreviewID = "preview"
        store.voiceSessionActive = true
        store.voiceSessionPresented = true
        store.voiceSessionPresented = false
        #expect(store.selectedVoiceID == "chosen")
        #expect(store.voiceSessionActive)
    }

    @Test func appearanceRestoresWithoutWritingHostDefaults() throws {
        let key = "ondevice-ui-tests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let store = ODStore(appearanceDefaults: defaults)
        #expect(store.appearance == .system)
        store.appearance = .dark
        #expect(ODStore(appearanceDefaults: defaults).appearance == .dark)
        store.appearance = .oled
        #expect(ODStore(appearanceDefaults: defaults).appearance == .oled)
        #expect(store.appearance.colorScheme == .dark)
        store.appearance = .system
        #expect(ODStore(appearanceDefaults: defaults).appearance == .system)
    }

    @Test func conversationSearchPreservesPinnedGroupsAndHostOrder() {
        let conversations: [ODRecentConversation] = [
            .init(id: "a", title: "Swift notes", subtitle: "Draft", dateLabel: "Today", isPinned: true),
            .init(id: "b", title: "A plan", subtitle: "SWIFT review", dateLabel: "Today"),
            .init(id: "c", title: "Reading", subtitle: "Book list", dateLabel: "Yesterday")
        ]
        let all = ODConversationGroups(conversations: conversations)
        #expect(all.pinned.map(\.id) == ["a"])
        #expect(all.recent.map(\.id) == ["b", "c"])
        let filtered = ODConversationGroups(conversations: conversations, query: "  swift  ")
        #expect(filtered.pinned.map(\.id) == ["a"])
        #expect(filtered.recent.map(\.id) == ["b"])
        #expect(ODConversationGroups(conversations: conversations, query: "absent").recent.isEmpty)
        // An earlier turn the preview doesn't show still finds its chat.
        let transcript = ODConversationGroups(conversations: conversations, query: "tolstoy", transcriptMatches: ["c"])
        #expect(transcript.recent.map(\.id) == ["c"])
        #expect(all.sections.map(\.title) == ["Recents"])
    }

    @Test func recentChatsGroupByAgeOutsideSearch() throws {
        let calendar = Calendar.current
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 1)))
        let chats = [-1, 0, 1, 2, 7, 8, 30, 31].map { days in
            ODRecentConversation(id: "\(days)", title: "Chat", subtitle: "", dateLabel: "",
                                 updatedAt: calendar.date(byAdding: .day, value: -days, to: now))
        }
        let sections = ODConversationGroups(conversations: chats, now: now).sections
        #expect(sections.map(\.title) == ["Today", "Yesterday", "Previous 7 days", "Previous 30 days", "Older"])
        #expect(sections.map { $0.conversations.map(\.id) } == [["-1", "0"], ["1"], ["2", "7"], ["8", "30"], ["31"]])
        #expect(ODConversationGroups(conversations: chats, query: "chat", now: now).sections.map(\.title) == ["Recents"])
    }

    @Test func leavingAReplyAsksFirstAndRenameIgnoresEmptyNames() {
        let store = ODStore()
        var opened = 0, renamed: [String] = []
        store.onAction = { if case .renameConversation(_, let title) = $0 { renamed.append(title) } }
        store.leaveCurrentReply { opened += 1 }
        store.isResponding = true
        store.leaveCurrentReply { opened += 1 }
        #expect(opened == 1 && store.replyStopConfirmationPresented)
        store.confirmReplyStop(); store.confirmReplyStop()
        #expect(opened == 2)
        let chat = ODRecentConversation(id: "a", title: "Old", subtitle: "", dateLabel: "")
        for name in ["  ", "Old", " New name "] {
            store.beginRename(chat); store.renameText = name; store.commitRename()
        }
        #expect(renamed == ["New name"] && store.renameTarget == nil)
    }

    @Test func guidanceTipsPersistDismissalAndResetCleanly() throws {
        let suite = "ondevice-ui-tips-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = ODStore(appearanceDefaults: nil, tipsDefaults: defaults)
        for tip in ODTipID.allCases {
            #expect(store.isTipVisible(tip))
            #expect(!store.isTipDismissed(tip))
        }

        store.dismissTip(.models)
        store.dismissTip(.gettingStarted)
        #expect(store.isTipDismissed(.models))
        #expect(store.isTipDismissed(.gettingStarted))
        #expect(store.isTipVisible(.lens))

        let reloaded = ODStore(appearanceDefaults: nil, tipsDefaults: defaults)
        #expect(reloaded.isTipDismissed(.models))
        #expect(reloaded.isTipDismissed(.gettingStarted))
        #expect(reloaded.isTipVisible(.lens))

        reloaded.resetAllTips()
        for tip in ODTipID.allCases {
            #expect(reloaded.isTipVisible(tip))
        }
        #expect(ODStore(appearanceDefaults: nil, tipsDefaults: defaults).isTipVisible(.models))
    }

    @Test func openingUserGuideNeverInterruptsLiveVoiceSession() {
        var openedTopic: String?? = nil
        let store = ODStore(appearanceDefaults: nil, tipsDefaults: nil) { action in
            if case let .openUserGuide(topic) = action {
                openedTopic = .some(topic)
            }
        }
        store.voiceSessionActive = true
        store.send(.openUserGuide(topic: "lens"))
        #expect(!store.interruptionConfirmationPresented)
        #expect(openedTopic == .some("lens"))
    }

    @Test func everyWorkspaceAndModelKindProvidesGuidanceCopy() {
        for tab in ODTab.allCases {
            #expect(!tab.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        for kind in ODModelKind.allCases {
            #expect(!kind.usageHint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @Test func drawerDragTracksOneToOneAndRubberBandsPastOpenEdge() {
        let width: CGFloat = 300
        // LTR 1:1 tracking inside [0, 1]
        #expect(ODDrawerPhysics.dragProgress(startProgress: 0, translation: 150, width: width, direction: 1) == 0.5)
        // Clamps cleanly at the closed bezel edge
        #expect(ODDrawerPhysics.dragProgress(startProgress: 0.2, translation: -200, width: width, direction: 1) == 0)
        // Progressive rubber-banding past fully open, bounded by maxOvershootProgress
        let slightOver = ODDrawerPhysics.dragProgress(startProgress: 1, translation: 40, width: width, direction: 1)
        let farOver = ODDrawerPhysics.dragProgress(startProgress: 1, translation: 400, width: width, direction: 1)
        #expect(slightOver > 1 && slightOver < farOver)
        #expect(farOver <= 1 + ODDrawerPhysics.maxOvershootProgress)
        // RTL mirrors drag direction seamlessly
        #expect(ODDrawerPhysics.dragProgress(startProgress: 0, translation: -150, width: width, direction: -1) == 0.5)
        #expect(ODDrawerPhysics.dragProgress(startProgress: 1, translation: 150, width: width, direction: -1) == 0.5)
    }

    @Test func drawerFlickProjectionAndVelocityHandoffMatchIntent() {
        let width: CGFloat = 300
        // Quick flick right from small progress opens the drawer
        #expect(ODDrawerPhysics.shouldOpen(currentProgress: 0.15, velocity: 1200, width: width, direction: 1))
        // Quick flick left from near-open closes the drawer
        #expect(!ODDrawerPhysics.shouldOpen(currentProgress: 0.85, velocity: -1200, width: width, direction: 1))
        // Slow release without velocity snaps to nearest edge
        #expect(!ODDrawerPhysics.shouldOpen(currentProgress: 0.45, velocity: 0, width: width, direction: 1))
        #expect(ODDrawerPhysics.shouldOpen(currentProgress: 0.55, velocity: 0, width: width, direction: 1))
        // RTL flick left opens; flick right closes
        #expect(ODDrawerPhysics.shouldOpen(currentProgress: 0.15, velocity: -1200, width: width, direction: -1))
        #expect(!ODDrawerPhysics.shouldOpen(currentProgress: 0.85, velocity: 1200, width: width, direction: -1))

        // Positive velocity toward target yields positive normalized spring velocity
        let openVelocity = ODDrawerPhysics.normalizedInitialVelocity(
            velocity: 900, currentProgress: 0.25, targetProgress: 1.0, width: width, direction: 1
        )
        #expect(openVelocity > 0 && openVelocity <= ODDrawerPhysics.maxNormalizedVelocity)
        let closeVelocity = ODDrawerPhysics.normalizedInitialVelocity(
            velocity: -900, currentProgress: 0.75, targetProgress: 0.0, width: width, direction: 1
        )
        #expect(closeVelocity > 0 && closeVelocity <= ODDrawerPhysics.maxNormalizedVelocity)
    }

    @Test func drawerMidFlightSamplingAndMotionControllerStayContinuous() {
        let mid = ODDrawerPhysics.sampledProgress(from: 0, to: 1, initialVelocity: 0, elapsed: 0.12)
        #expect(mid > 0.1 && mid < 0.95)
        let settled = ODDrawerPhysics.sampledProgress(from: 0, to: 1, initialVelocity: 0, elapsed: 1.5)
        #expect(settled == 1)

        let motion = ODDrawerMotion()
        motion.snap(to: false)
        #expect(!motion.isVisuallyActive)
        motion.beginDrag()
        motion.updateDrag(translation: 180, width: 300, direction: 1)
        #expect(motion.isDragging)
        #expect(abs(motion.progress - 0.6) < 0.001)
        var committed: Bool?
        motion.endDrag(velocity: 600, width: 300, direction: 1, reduceMotion: false) { committed = $0 }
        #expect(committed == true)
        #expect(!motion.isDragging)
        #expect(motion.progress == 1)
    }

    @Test func workbenchMountsPanRecognizerAndTogglesDrawerWithoutCrashing() async {
        let store = ODStore.demo()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        let host = UIHostingController(rootView: OnDeviceWorkbench(store: store))
        window.rootViewController = host
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        defer { window.isHidden = true }

        // Open and close drawer via store (hamburger tap & dismiss)
        store.conversationsPresented = true
        try? await Task.sleep(for: .milliseconds(80))
        window.layoutIfNeeded()
        #expect(store.conversationsPresented)

        store.conversationsPresented = false
        try? await Task.sleep(for: .milliseconds(80))
        window.layoutIfNeeded()
        #expect(!store.conversationsPresented)

        // Verify stationary UIPanGestureRecognizer is installed in the hosted view tree
        func findPanRecognizers(in view: UIView) -> [UIPanGestureRecognizer] {
            var result = (view.gestureRecognizers ?? []).compactMap { $0 as? UIPanGestureRecognizer }
            for subview in view.subviews { result.append(contentsOf: findPanRecognizers(in: subview)) }
            return result
        }
        let pans = findPanRecognizers(in: host.view)
        #expect(pans.contains { $0.maximumNumberOfTouches == 1 && $0.delegate != nil })
    }

    @Test func everyModelBrandAssetResolvesFromModuleBundle() {
        for brand in ODModelBrand.allCases {
            if let assetName = brand.assetName {
                let image = UIImage(named: assetName, in: .module, with: nil)
                #expect(image != nil, "Missing or invalid asset \(assetName) for \(brand.rawValue)")
            } else {
                #expect(brand == .apple)
            }
        }
    }

    @Test func modelBrandResolvesModelFamilyBeforePackagingOrg() {
        // Model-family names beat packaging/quantizer orgs (mlx-community, unsloth, Core AI)
        #expect(ODModelBrand.resolve(vendor: "mlxCommunity", name: "Qwen3-4B 2507", identifier: "mlx-community/Qwen3-4B-Instruct-2507-4bit") == .qwen)
        #expect(ODModelBrand.resolve(vendor: "generic", name: "Qwen4 35B A3B (UD-IQ1_S)", identifier: "unsloth/Qwen4-35B-A3B-GGUF") == .qwen)
        #expect(ODModelBrand.resolve(vendor: "Core AI", name: "Qwen3 0.6B · Official iOS", identifier: "mlboydaisuke/qwen3-0.6b-CoreAI-official") == .qwen)
        #expect(ODModelBrand.resolve(vendor: "mlxCommunity", name: "Llama 3.1 8B", identifier: "mlx-community/Llama-3.1-8B-Instruct-4bit") == .meta)
        #expect(ODModelBrand.resolve(vendor: "mlxCommunity", name: "Gemma 2 2B", identifier: "mlx-community/gemma-2-2b-it-4bit") == .gemma)
        #expect(ODModelBrand.resolve(vendor: "mlxCommunity", name: "Phi-3.5 Mini", identifier: "mlx-community/Phi-3.5-mini-instruct-4bit") == .microsoft)
        #expect(ODModelBrand.resolve(vendor: "Core AI", name: "LFM2.5 1.2B Instruct", identifier: "mlboydaisuke/LFM2.5-1.2B-CoreAI") == .liquid)
        #expect(ODModelBrand.resolve(vendor: "Core AI", name: "Granite 4.0-H 1B", identifier: "mlboydaisuke/granite-4.0-h-CoreAI") == .ibm)
        #expect(ODModelBrand.resolve(vendor: "Core AI", name: "Nemotron 3 Nano 4B", identifier: "mlboydaisuke/Nemotron-3-Nano-4B-CoreAI") == .nvidia)
        #expect(ODModelBrand.resolve(vendor: "Core AI", name: "Youtu LLM 2B", identifier: "mlboydaisuke/Youtu-LLM-2B-CoreAI") == .tencent)
        #expect(ODModelBrand.resolve(vendor: "ggmlOrg", name: "SmolVLM2 500M", identifier: "ggml-org/SmolVLM2-500M-Video-Instruct-GGUF") == .huggingFace)
        #expect(ODModelBrand.resolve(vendor: nil, name: "SDXL Turbo", identifier: "sdxl-turbo") == .stability)
        #expect(ODModelBrand.resolve(vendor: "apple", name: "Apple Private Cloud", identifier: "apple-private-cloud") == .apple)

        // API aggregator sub-models resolve to their underlying model brand, falling back to aggregator
        #expect(ODModelBrand.resolve(vendor: "openRouter", name: "Claude Sonnet 4", identifier: "anthropic/claude-sonnet-4") == .claude)
        #expect(ODModelBrand.resolve(vendor: "openRouter", name: "GPT-4o", identifier: "openai/gpt-4o") == .openai)
        #expect(ODModelBrand.resolve(vendor: "openRouter", name: "DeepSeek R1", identifier: "deepseek/deepseek-r1") == .deepseek)
        #expect(ODModelBrand.resolve(vendor: "openRouter", name: "Gemini 2.5 Pro", identifier: "google/gemini-2.5-pro") == .gemini)
        #expect(ODModelBrand.resolve(vendor: "openRouter", name: "Grok 3", identifier: "x-ai/grok-3") == .grok)
        #expect(ODModelBrand.resolve(vendor: "openRouterFree", name: "OpenRouter Free", identifier: "openrouter/free") == .openRouter)
        #expect(ODModelBrand.resolve(vendor: "kimiCode", name: "Kimi K2", identifier: "kimi-k2") == .kimi)
        #expect(ODModelBrand.resolve(vendor: "longCat", name: "LongCat", identifier: "longcat-flash") == .longCat)

        // Unknown / custom models return nil so callers use category fallback icons
        #expect(ODModelBrand.resolve(vendor: "custom", name: "My Local Fine-tune", identifier: "local/custom-7b") == nil)

        // Vendor token fallback keeps Anthropic's own mark distinct from Claude's
        #expect(ODModelBrand.resolve(vendor: "anthropic", name: "Messages API", identifier: "claude-fallback") == .claude)
        #expect(ODModelBrand.resolve(vendor: "anthropic", name: "Messages API", identifier: "generic-model") == .anthropic)

        // Every case maps to a unique non-empty asset name (apple renders via SF Symbol)
        var seen = Set<String>()
        for brand in ODModelBrand.allCases {
            if let assetName = brand.assetName {
                #expect(seen.insert(assetName).inserted, "Duplicate asset \(assetName)")
            } else {
                #expect(brand == .apple)
            }
        }
    }

    @Test func scanLocalModelsDispatchesWithoutInterruptingVoice() {
        let store = ODStore(appearanceDefaults: nil)
        #expect(!store.modelScanInProgress)
        var received: [String] = []
        store.onAction = { action in
            if case .scanLocalModels = action { received.append("scanLocalModels") }
        }
        store.voiceSessionActive = true
        store.send(.scanLocalModels)
        #expect(received == ["scanLocalModels"])
        #expect(!store.interruptionConfirmationPresented)
    }

}
