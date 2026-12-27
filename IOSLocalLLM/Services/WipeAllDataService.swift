import Foundation
import CoreSpotlight

// MARK: - WipeAllDataService
// Single button: clear every piece of user data the app has stored locally.
// Used for testing AND for privacy-conscious users who want to start over
// before, say, lending their device. Does NOT touch system caches owned by
// other components (e.g., MLX's HF hub cache lives in ~/Library/Caches and
// we wipe it too).
//
// Returns a Receipt of what was wiped so the UI can show a confirmation.

@MainActor
enum WipeAllDataService {

    struct Receipt {
        var modelsDeleted: Int = 0
        var bytesFreed: Int64 = 0
        var conversationsDeleted: Int = 0
        var snippetsDeleted: Int = 0
        var memoriesDeleted: Int = 0
        var settingsCleared: Bool = false
        var keychainItemsCleared: Int = 0
    }

    static func wipeAll() -> Receipt {
        var r = Receipt()
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]

        // 0. Stop transfers first. A background download that outlived the
        // wipe wrote its model back and resumed after relaunch. Dropping the
        // jobs is synchronous; the cancel then stops the network tasks.
        BackgroundDownloadCoordinator.shared.abandon(matching: NSHomeDirectory())
        Task { await BackgroundDownloadCoordinator.shared.cancelTasks(matching: NSHomeDirectory()) }

        // 1. Models (HF + FastVLM + Voice + GGUF, plus the Edge0 and Whisper
        // folders the runtimes also load user-placed weights from)
        for sub in ["HFModels", "FastVLMModels", "LLMModels", "VoiceModels", "GGUFModels",
                    "Edge0Models", "WhisperModels", "Drafters"] {
            let url = docs.appendingPathComponent(sub, isDirectory: true)
            r.bytesFreed += dirSize(at: url)
            if fm.fileExists(atPath: url.path) {
                let count = (try? fm.contentsOfDirectory(atPath: url.path).count) ?? 0
                r.modelsDeleted += count
                try? fm.removeItem(at: url)
            }
        }

        // 2. MLX HubApi cache. swift-transformers' HubApi defaults its
        // downloadBase to Documents/huggingface — NOT Caches/huggingface
        // as an earlier comment in this file claimed. The previous version
        // of this code wiped the wrong path entirely, leaving the actual
        // MLX downloads behind. Now we wipe both for belt-and-suspenders
        // (some HubApi setups in older swift-transformers releases did use
        // Caches/, so a real install in the wild could have leftover files
        // in either place).
        let hubRoots = [
            docs.appendingPathComponent("huggingface", isDirectory: true),
            caches.appendingPathComponent("huggingface", isDirectory: true),
        ]
        for root in hubRoots where fm.fileExists(atPath: root.path) {
            r.bytesFreed += dirSize(at: root)
            try? fm.removeItem(at: root)
        }

        // 2b. Apple Core AI resource packs live in Application Support, not
        // Documents/Hub. Without this, "Wipe all" left the largest and most
        // privacy-sensitive new model tree behind.
        let coreAIRoot = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CoreAIModels", isDirectory: true)
        if fm.fileExists(atPath: coreAIRoot.path) {
            r.bytesFreed += dirSize(at: coreAIRoot)
            r.modelsDeleted += (try? fm.contentsOfDirectory(atPath: coreAIRoot.path).count) ?? 0
            try? fm.removeItem(at: coreAIRoot)
        }

        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // Clear in-memory crash state and synchronously drain Diagnostics' diskQueue
        // BEFORE removing Application Support/Diagnostics so no async log write
        // can race and recreate the directory.
        CrashReporter.shared.clearInMemoryCrash()
        Diagnostics.shared.clearSync()
        WebActivityLogger.shared.clear()
        for sub in ["KnowledgeBase", "Registry", CodingWorkspaceVault.directoryName,
                    "ClassifierModels", "Diagnostics", "Recovery", "WebActivity"] {
            let url = support.appendingPathComponent(sub, isDirectory: true)
            if fm.fileExists(atPath: url.path) {
                r.bytesFreed += dirSize(at: url)
                try? fm.removeItem(at: url)
            }
        }
        let pendingIndexQueue = support
            .appendingPathComponent("LocalAI", isDirectory: true)
            .appendingPathComponent("PendingIndexQueue.json")
        if fm.fileExists(atPath: pendingIndexQueue.path) {
            if let size = (try? fm.attributesOfItem(atPath: pendingIndexQueue.path)[.size]) as? Int64 {
                r.bytesFreed += size
            }
            try? fm.removeItem(at: pendingIndexQueue)
        }
        KnowledgeBaseService.shared.wipeFromDisk()
        try? fm.removeItem(at: fm.temporaryDirectory.appendingPathComponent("CodingExports", isDirectory: true))
        // Remove exported conversation backup JSONs staged in tmp/ (e.g.
        // "Token AI chats.json", "conversations-backup*.json", or single-chat "<title>.json").
        if let tmpEntries = try? fm.contentsOfDirectory(at: fm.temporaryDirectory, includingPropertiesForKeys: [.fileSizeKey]) {
            for item in tmpEntries where item.pathExtension.lowercased() == "json" {
                if let size = (try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) {
                    r.bytesFreed += size
                }
                try? fm.removeItem(at: item)
            }
        }
        // Generated images are user content even though they live in Caches.
        let generatedImages = caches.appendingPathComponent("OnDeviceGeneratedImages", isDirectory: true)
        r.bytesFreed += dirSize(at: generatedImages)
        try? fm.removeItem(at: generatedImages)
        CoreAIClassifierHost.workbench.clearSavedTasks()
        ClassifierModelStore.shared.refresh()
        InstalledModelRegistry.shared.wipe()
        PersonaStore.shared.resetForWipe()

        // 3. Conversations (Application Support/Conversations + legacy Documents)
        let conv = ConversationStore.defaultFileURL
        let legacyConv = docs.appendingPathComponent("conversations.json")
        for pathURL in [conv, legacyConv] {
            if let data = try? Data(contentsOf: pathURL),
               let arr = try? JSONSerialization.jsonObject(with: data) as? [Any] {
                r.conversationsDeleted += arr.count
            }
        }
        // Clear the in-memory store first (and retire its pending and
        // in-flight saves). Otherwise a save finishing after the delete, or a
        // later flush() on scene-phase background, would rewrite
        // conversations.json AND re-index the wiped chats into Spotlight.
        ConversationStore.shared.clearAllForWipe()
        try? fm.removeItem(at: conv)
        try? fm.removeItem(at: legacyConv)
        // Copies set aside because they couldn't be read are chats too.
        for dir in [ConversationStore.defaultDirectoryURL, docs] {
            for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            where name.hasPrefix(ConversationStore.unreadableCopyPrefix) {
                try? fm.removeItem(at: dir.appendingPathComponent(name))
            }
        }

        // 4. Snippets, memory, benchmark history, metrickit entries
        let defaults = UserDefaults.standard
        // These MUST be the keys the owning stores actually write. Three of
        // them used to be a never-written `ioslocalllm.*` spelling, so the
        // wipe reported success while saved snippets, personal memory facts
        // and the recent-prompt history all stayed on disk — a privacy defect,
        // not just dead code. Reference the stores' own constants where they
        // exist so the two cannot drift apart again.
        let keysToWipe = [
            SnippetStore.storageKey,
            MemoryStore.storageKey,
            BenchmarkService.storageKey,
            MetricKitHandler.storageKey,
            // Composer recents. Written by @AppStorage in KeyboardToolbar and
            // StudioComposer, which hold the literal, so it stays a literal
            // here too — kept adjacent to the other keys for reviewability.
            "recentPromptsBlob",
            "ioslocalllm.webtool.settings.v1",
            "ioslocalllm.webtool.activity.v1",
            "lensCustomPrompt",
            "jsonSchemaHint",
            "chat.lastConversationID",
            "ioslocalllm.macros.v1",
            "ioslocalllm.qualityeval.history.v1",
            "lora.adapters.v1",
            "lora.activeAdapterID",
            "lora.activeAdapterIDs",
        ]
        // Snippet / memory counts (best-effort)
        if let snipData = defaults.data(forKey: SnippetStore.storageKey),
           let snips = try? JSONSerialization.jsonObject(with: snipData) as? [Any] {
            r.snippetsDeleted = snips.count
        }
        if let memData = defaults.data(forKey: MemoryStore.storageKey),
           let mems = try? JSONSerialization.jsonObject(with: memData) as? [Any] {
            r.memoriesDeleted = mems.count
        }
        // Clear the loaded copies too. Removing only the keys left the facts
        // in memory: they were still injected into the next prompt, and the
        // next edit persisted them again.
        MemoryStore.shared.clearAll()
        SnippetStore.shared.resetToStarter()
        BenchmarkService.shared.clearHistory()
        WebActivityLogger.shared.clear()
        WebToolService.shared.resetForWipe()
        SecurityScopedBookmarkStore.shared.removeAll()
        for k in keysToWipe { defaults.removeObject(forKey: k) }
        // Remove all dynamic answer-card checklist state keys.
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("answer.cards.checklist.") {
            defaults.removeObject(forKey: key)
        }

        // 5. Reset onboarding + model-pick + network/consent flags so the next
        //    launch feels like a fresh install.
        let settingsKeys = [
            "hasSeenOnboarding",
            "hasPickedAssistantModel",
            "voiceConversationModelID",
            "assistantModelID",
            "CoreAI.installedVersion",
            "cameraVisualModelID",
            "sttProvider",
            "userPersonas.v1",
            "activePersonaID",
            "knowledgeBase.enabled",
            "localAPIEnabled",
            "localAPICORSOrigins",
            "localAPIIncludePeerToPeer",
            "allowInsecureBridgePairing",
            "applePCCPrivacyConsentVersion",
        ]
        for k in settingsKeys { defaults.removeObject(forKey: k) }
        r.settingsCleared = true

        // 6. CoreSpotlight index. Chats were indexed (title + first ~200 chars
        //    of the first message). Deleting conversations.json does NOT remove
        //    them from system Spotlight, so wiped chats stayed searchable from
        //    the home screen — defeating the privacy purpose of this button.
        CSSearchableIndex.default().deleteAllSearchableItems { _ in }

        // 7. App Group staged share files (SharedImages / SharedText) the share
        //    extension wrote but the app may not have consumed — otherwise this
        //    user content survives a full wipe.
        if let group = fm.containerURL(forSecurityApplicationGroupIdentifier: AppBridge.appGroupID) {
            for sub in ["SharedImages", "SharedText", ShareInbox.directoryName] {
                let url = group.appendingPathComponent(sub, isDirectory: true)
                r.bytesFreed += dirSize(at: url)
                try? fm.removeItem(at: url)
            }
        }

        // 8. Keychain credentials — HF token, web search API keys, Local API
        //    bearer key, Mac Bridge pairing tokens & TLS identity. These
        //    survive a file-only wipe unless cleared here.
        if HFTokenStore.shared.clear() { r.keychainItemsCleared += 1 }
        let webKeysBefore = ["brave.apiKey", "tavily.apiKey", "exa.apiKey", LocalAPIKeyStore.account]
            .filter { KeychainStore.has(account: $0) }.count
        KeychainStore.deleteAll()
        // Stop Local API and clear its bearer key without writing a fresh key
        // back to Keychain; a new key is generated lazily when re-enabled.
        LocalAPIManager.shared.clearKeyForWipe()
        Task { await LocalAPIManager.shared.stop() }
        r.keychainItemsCleared += webKeysBefore
        let apiKeysBefore = APIProviderStore.shared.providers.filter { APIProviderStore.shared.hasKey(for: $0.id) }.count
        do {
            try APIProviderStore.shared.removeAll()
            r.keychainItemsCleared += apiKeysBefore
        } catch {
            ToastCenter.shared.error("API keys could not be cleared", detail: "Try clearing app data again while the device is unlocked.")
        }
        let bridgeClients = BridgePairingStore.shared.clients().count
        let hadBridgeIdentity = BridgeIdentity.shared.identity != nil || !BridgeIdentity.shared.fingerprint.isEmpty
        do { try GitHubDraftProtection.deleteKey() }
        catch { ToastCenter.shared.error("Repository encryption key could not be cleared", detail: "Try clearing app data again while the device is unlocked.") }
        let hadGitHubConnection = GitHubConnectionStore.shared.account != nil
        do {
            try GitHubConnectionStore.shared.disconnect()
            if hadGitHubConnection { r.keychainItemsCleared += 1 }
        } catch {
            ToastCenter.shared.error("GitHub token could not be cleared", detail: "Try clearing app data again while the device is unlocked.")
        }
        let mcpCredentialsBefore = MCPServerStore.shared.servers.filter { MCPServerStore.shared.hasCredentials(for: $0.id) }.count
        do {
            try MCPServerStore.shared.removeAll()
            r.keychainItemsCleared += mcpCredentialsBefore
        } catch {
            ToastCenter.shared.error("MCP credentials could not be cleared", detail: "Try clearing app data again while the device is unlocked.")
        }
        BridgePairingStore.shared.deleteAll()
        BridgeIdentity.shared.resetIdentity()
        BridgeManager.shared.resetForWipe()
        r.keychainItemsCleared += bridgeClients + (hadBridgeIdentity ? 1 : 0)

        // Notify views and stores (chat, MacroStore, ModelQualityEval, etc.)
        // after persistence has been wiped so they discard in-memory copies.
        NotificationCenter.default.post(name: .onDeviceDataWiped, object: nil)

        // Refresh in-memory caches that mirror disk state
        ModelDownloadCenter.shared.refreshAllStates()
        CoreAIModelStore.shared.refresh()

        return r
    }

    /// Allocated size of a directory in bytes, or 0 on failure.
    private static func dirSize(at url: URL) -> Int64 {
        (try? FileManager.default.allocatedSizeOfDirectory(at: url)) ?? 0
    }
}

extension Notification.Name {
    /// Posted after `WipeAllDataService` clears stored data, so views holding
    /// in-memory copies discard them instead of writing them back.
    static let onDeviceDataWiped = Notification.Name("onDeviceDataWiped")
}
