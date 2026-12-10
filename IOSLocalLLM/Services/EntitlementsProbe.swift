import Foundation

// MARK: - EntitlementsProbe
//
// Best-effort read of the entitlements baked into this process's own code
// signature and (when present) its embedded provisioning profile.
//
// WHY THIS EXISTS:
//   1. `PrivateCloudComputeLanguageModel` traps with a fatalError when the
//      running binary lacks `com.apple.developer.private-cloud-compute`, while
//      `availability` still reports the model as usable.
//   2. Sideloaded / re-signed IPAs often strip optional capabilities whose
//      keys are absent from the installer's provisioning profile (e.g.
//      Background GPU Access, Background Inference, Wi-Fi Aware, Side Button
//      Access, Sensitive Content Analysis, Declared Age Range, Time Sensitive
//      Notifications, Suggested Actions, Enhanced Security). Probing BOTH the
//      binary's CS_ENTITLEMENTS blob and the embedded provisioning profile
//      lets every subsystem gate cleanly and degrade gracefully without traps.
//
// The Security framework's `SecTaskCopyValueForEntitlement` is macOS-only, so
// the entitlements blob (`CS_ENTITLEMENTS`, magic `0xfade7171`) is read
// directly out of our own executable. Read-only, no private API, never throws:
// any failure yields an empty dictionary, i.e. "not provisioned" — the safe
// answer.

enum EntitlementsProbe {

    // MARK: - Entitlement Keys

    static let privateCloudKey = "com.apple.developer.private-cloud-compute"
    static let backgroundGPUKey = "com.apple.developer.background-tasks.continued-processing.gpu"
    static let backgroundInferenceKey = "com.apple.developer.background-tasks.continued-processing.inference"
    static let defaultDataProtectionKey = "com.apple.developer.default-data-protection"
    static let hardenedProcessKey = "com.apple.security.hardened-process"
    static let hardenedHeapKey = "com.apple.security.hardened-process.hardened-heap"
    static let hardenedDyldROKey = "com.apple.security.hardened-process.dyld-ro"
    static let sideButtonAccessKey = "com.apple.developer.side-button-access.allow"
    static let wifiAwareKey = "com.apple.developer.wifi-aware"
    static let sensitiveContentAnalysisKey = "com.apple.developer.sensitivecontentanalysis.client"
    static let declaredAgeRangeKey = "com.apple.developer.declared-age-range"
    static let suggestedActionsKey = "com.apple.developer.suggested-actions"
    static let timeSensitiveNotificationsKey = "com.apple.developer.usernotifications.time-sensitive"
    static let associatedDomainsKey = "com.apple.developer.associated-domains"
    static let appScopeBookmarksKey = "com.apple.security.files.bookmarks.app-scope"

    // Apple-managed request-only keys (optional; present only when provisioned).
    static let appComputeCategoryKey = "com.apple.developer.app-compute-category"
    static let carPlayVoiceConversationKey = "com.apple.developer.carplay-voice-based-conversation"
    static let multicastNetworkingKey = "com.apple.developer.networking.multicast"

    // MARK: - Raw Dictionaries

    /// Entitlements found in the current executable (empty when unreadable).
    static var current: [String: Any] { loaded }

    /// True when the bundle ships a provisioning profile.
    static var hasEmbeddedProfile: Bool { embeddedProfileData != nil }

    /// Entitlements granted by the embedded provisioning profile (empty when
    /// there is no profile, or when it cannot be read).
    static var profile: [String: Any] { loadedProfile }

    // MARK: - Generic Decision Rules (pure & testable)

    /// The decision rule, pure so every combination is testable without a
    /// signed build.
    ///
    /// - signature without the key → never usable;
    /// - signature with the key and **no** embedded profile → the signature is
    ///   the whole contract (ad-hoc / sideload installs that carry no profile,
    ///   or Mac Catalyst builds signed without an embedded mobileprovision);
    /// - signature with the key **and** a profile → the profile must grant it,
    ///   otherwise the system will not honour the capability.
    static func isGranted(
        signatureEntitled: Bool,
        hasEmbeddedProfile: Bool,
        profileEntitled: Bool
    ) -> Bool {
        guard signatureEntitled else { return false }
        guard hasEmbeddedProfile else { return true }
        return profileEntitled
    }

    /// Pure evaluator for Boolean entitlements across a signature dict and an
    /// optional provisioning-profile Entitlements dict.
    static func isBoolEntitled(
        _ key: String,
        in signature: [String: Any],
        hasEmbeddedProfile: Bool,
        profile: [String: Any]
    ) -> Bool {
        isGranted(
            signatureEntitled: (signature[key] as? Bool) == true,
            hasEmbeddedProfile: hasEmbeddedProfile,
            profileEntitled: (profile[key] as? Bool) == true
        )
    }

    /// Pure evaluator for array-of-strings entitlements (e.g. `wifi-aware`,
    /// `sensitivecontentanalysis.client`, `associated-domains`,
    /// `app-compute-category`). Profiles may grant either an array containing
    /// the requested element or a wildcard `"*"` string / `["*"]`.
    static func isArrayEntitled(
        _ key: String,
        containing value: String,
        in signature: [String: Any],
        hasEmbeddedProfile: Bool,
        profile: [String: Any]
    ) -> Bool {
        let sigHas = (signature[key] as? [String])?.contains(value) == true
        let profGrants: Bool
        if let profileArray = profile[key] as? [String] {
            profGrants = profileArray.contains(value) || profileArray.contains("*")
        } else if let profileWildcard = profile[key] as? String {
            profGrants = profileWildcard == "*" || profileWildcard == value
        } else {
            profGrants = false
        }
        return isGranted(
            signatureEntitled: sigHas,
            hasEmbeddedProfile: hasEmbeddedProfile,
            profileEntitled: profGrants
        )
    }

    /// Pure evaluator for string entitlements (e.g. `default-data-protection`).
    static func stringEntitlement(
        _ key: String,
        in signature: [String: Any],
        hasEmbeddedProfile: Bool,
        profile: [String: Any]
    ) -> String? {
        guard let sigValue = signature[key] as? String, !sigValue.isEmpty else {
            return nil
        }
        guard hasEmbeddedProfile else { return sigValue }
        if let profValue = profile[key] as? String,
           profValue == sigValue || profValue == "*" {
            return sigValue
        }
        return nil
    }

    // MARK: - Live Process Queries

    static func isBoolEntitled(_ key: String) -> Bool {
        isBoolEntitled(
            key,
            in: loaded,
            hasEmbeddedProfile: hasEmbeddedProfile,
            profile: loadedProfile
        )
    }

    static func isArrayEntitled(_ key: String, containing value: String) -> Bool {
        isArrayEntitled(
            key,
            containing: value,
            in: loaded,
            hasEmbeddedProfile: hasEmbeddedProfile,
            profile: loadedProfile
        )
    }

    static func stringEntitlement(_ key: String) -> String? {
        stringEntitlement(
            key,
            in: loaded,
            hasEmbeddedProfile: hasEmbeddedProfile,
            profile: loadedProfile
        )
    }

    // MARK: - Private Cloud Compute (preserved API)

    /// True when this process's signature carries the PCC entitlement.
    static var signatureHasPrivateCloud: Bool {
        (loaded[privateCloudKey] as? Bool) == true
    }

    /// True when the embedded provisioning profile (if any) grants it.
    static var profileGrantsPrivateCloud: Bool {
        (profile[privateCloudKey] as? Bool) == true
    }

    /// The effective answer: may this process use Private Cloud Compute?
    static var isPrivateCloudUsable: Bool {
        isGranted(
            signatureEntitled: signatureHasPrivateCloud,
            hasEmbeddedProfile: hasEmbeddedProfile,
            profileEntitled: profileGrantsPrivateCloud
        )
    }

    // MARK: - Typed Capability Gates

    static var isBackgroundGPUUsable: Bool {
        isBoolEntitled(backgroundGPUKey)
    }

    static var isBackgroundInferenceUsable: Bool {
        isBoolEntitled(backgroundInferenceKey)
    }

    static var defaultDataProtection: String? {
        stringEntitlement(defaultDataProtectionKey)
    }

    static var isHardenedProcessEnabled: Bool {
        isBoolEntitled(hardenedProcessKey)
    }

    static var isSideButtonAccessUsable: Bool {
        isBoolEntitled(sideButtonAccessKey)
    }

    static var isWiFiAwarePublishUsable: Bool {
        isArrayEntitled(wifiAwareKey, containing: "Publish")
    }

    static var isWiFiAwareSubscribeUsable: Bool {
        isArrayEntitled(wifiAwareKey, containing: "Subscribe")
    }

    static var isSensitiveContentAnalysisUsable: Bool {
        isArrayEntitled(sensitiveContentAnalysisKey, containing: "analysis")
    }

    static var isDeclaredAgeRangeUsable: Bool {
        isBoolEntitled(declaredAgeRangeKey)
    }

    static var isSuggestedActionsUsable: Bool {
        isBoolEntitled(suggestedActionsKey)
    }

    static var isTimeSensitiveNotificationsUsable: Bool {
        isBoolEntitled(timeSensitiveNotificationsKey)
    }

    static var isAppScopeBookmarksUsable: Bool {
        isBoolEntitled(appScopeBookmarksKey)
    }

    static var isHighPerformanceHeadroomUsable: Bool {
        isArrayEntitled(appComputeCategoryKey, containing: "high")
    }

    static var isCarPlayVoiceConversationUsable: Bool {
        isBoolEntitled(carPlayVoiceConversationKey)
    }

    static var isMulticastNetworkingUsable: Bool {
        isBoolEntitled(multicastNetworkingKey)
    }

    static var associatedDomains: [String] {
        guard let domains = loaded[associatedDomainsKey] as? [String] else { return [] }
        return domains.filter { isArrayEntitled(associatedDomainsKey, containing: $0) }
    }

    // MARK: - Diagnostics

    /// Diagnostic line for Settings → Diagnostics: what the probe saw for PCC.
    static var detectionSummary: String {
        if loaded.isEmpty { return "could not read this build's entitlements" }
        if !signatureHasPrivateCloud {
            return "no Private Cloud Compute entitlement in this build"
        }
        if !hasEmbeddedProfile {
            return "Private Cloud Compute entitlement present (entitlements only)"
        }
        return profileGrantsPrivateCloud
            ? "Private Cloud Compute entitlement present (profile grants it)"
            : "provisioning profile does not grant Private Cloud Compute"
    }

    /// Compact summary of all probed capabilities for Settings → Diagnostics.
    static var capabilitiesDiagnosticLines: [String] {
        [
            "Private Cloud Compute: \(isPrivateCloudUsable ? "granted" : "unavailable")",
            "Background GPU: \(isBackgroundGPUUsable ? "granted" : "unavailable")",
            "Background Inference (ANE): \(isBackgroundInferenceUsable ? "granted" : "unavailable")",
            "Enhanced Security (runtime): \(isHardenedProcessEnabled ? "enabled" : "off")",
            "Default Data Protection: \(defaultDataProtection ?? "default")",
            "Side Button Access: \(isSideButtonAccessUsable ? "granted" : "unavailable")",
            "Wi-Fi Aware: pub=\(isWiFiAwarePublishUsable) sub=\(isWiFiAwareSubscribeUsable)",
            "Sensitive Content Analysis: \(isSensitiveContentAnalysisUsable ? "granted" : "unavailable")",
            "Declared Age Range: \(isDeclaredAgeRangeUsable ? "granted" : "unavailable")",
            "Suggested Actions: \(isSuggestedActionsUsable ? "granted" : "unavailable")",
            "Time Sensitive Notifications: \(isTimeSensitiveNotificationsUsable ? "granted" : "unavailable")",
            "Associated Domains: \(associatedDomains.isEmpty ? "none" : associatedDomains.joined(separator: ", "))",
            "App-Scope Bookmarks (Mac): \(isAppScopeBookmarksUsable ? "granted" : "unavailable")",
        ]
    }

    // MARK: - Reading

    private static let loaded: [String: Any] = read()

    private static let embeddedProfileData: Data? = {
        #if targetEnvironment(macCatalyst)
        let catalystURL = Bundle.main.bundleURL.appendingPathComponent("Contents/embedded.provisionprofile")
        if let data = try? Data(contentsOf: catalystURL, options: .mappedIfSafe) {
            return data
        }
        #endif
        guard let url = Bundle.main.url(
            forResource: "embedded",
            withExtension: "mobileprovision"
        ) else { return nil }
        return try? Data(contentsOf: url, options: .mappedIfSafe)
    }()

    private static let loadedProfile: [String: Any] = {
        guard let data = embeddedProfileData,
              let plist = provisioningProfilePlist(in: data),
              let entitlements = plist["Entitlements"] as? [String: Any] else {
            return [:]
        }
        return entitlements
    }()

    /// A provisioning profile is a CMS blob wrapping an XML plist. There is no
    /// public API to decode it without invoking the whole CMS stack, so the
    /// plist is sliced out by its own delimiters; anything that does not parse
    /// yields `nil`, which callers read as "does not grant".
    static func provisioningProfilePlist(in data: Data) -> [String: Any]? {
        guard let xmlStart = data.range(of: Data("<?xml".utf8)),
              let xmlEnd = data.range(
                of: Data("</plist>".utf8),
                options: [],
                in: xmlStart.lowerBound..<data.endIndex
              ) else { return nil }
        let slice = data[xmlStart.lowerBound..<xmlEnd.upperBound]
        return try? PropertyListSerialization.propertyList(
            from: slice,
            options: [],
            format: nil
        ) as? [String: Any]
    }

    private static func read() -> [String: Any] {
        guard let executable = Bundle.main.executableURL,
              let data = try? Data(contentsOf: executable, options: .mappedIfSafe) else {
            return [:]
        }

        // Code-signing blobs are big-endian; some producers have been seen
        // writing the reversed order, so both are tried. Search the mapped
        // Data directly via `range(of:in:)` to avoid copying tens of MB of
        // executable pages into a dirty heap `[UInt8]` buffer.
        for magic in [Data([0xfa, 0xde, 0x71, 0x71]), Data([0x71, 0x71, 0xde, 0xfa])] {
            var searchStart = data.startIndex
            while let match = data.range(of: magic, options: [], in: searchStart..<data.endIndex) {
                let headerEnd = data.index(match.lowerBound, offsetBy: 8, limitedBy: data.endIndex)
                guard let headerEnd else { break }

                let lenOffset = match.upperBound
                let length = Int(
                    UInt32(data[lenOffset]) << 24
                    | UInt32(data[data.index(lenOffset, offsetBy: 1)]) << 16
                    | UInt32(data[data.index(lenOffset, offsetBy: 2)]) << 8
                    | UInt32(data[data.index(lenOffset, offsetBy: 3)])
                )

                // Blob length includes the 8-byte header; sanity-bound it before
                // slicing.
                if length > 8, length <= 1 << 20,
                   let blobEnd = data.index(match.lowerBound, offsetBy: length, limitedBy: data.endIndex) {
                    let payload = data[headerEnd..<blobEnd]
                    if let plist = try? PropertyListSerialization.propertyList(
                        from: payload, options: [], format: nil
                    ) as? [String: Any], !plist.isEmpty {
                        return plist
                    }
                }
                searchStart = match.upperBound
            }
        }
        return [:]
    }
}
