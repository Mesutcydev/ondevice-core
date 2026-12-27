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
        return extractEntitlements(from: data)
    }

    /// Reads the `CS_ENTITLEMENTS` blob from a Mach-O or fat binary. Prefers
    /// the current CPU architecture slice when parsing universal binaries, and
    /// decodes the blob length using the endianness matching the matched magic.
    static func extractEntitlements(from data: Data) -> [String: Any] {
        if let slice = preferredFatSliceRange(in: data),
           let plist = extractEntitlements(in: data[slice]) {
            return plist
        }
        return extractEntitlements(in: data[data.startIndex..<data.endIndex]) ?? [:]
    }

    private static func extractEntitlements(in slice: Data.SubSequence) -> [String: Any]? {
        // Code-signing blobs are big-endian (`0xfade7171`); reversed magic
        // (`0x7171defa`) carries a little-endian length.
        let magics: [(bytes: Data, bigEndian: Bool)] = [
            (Data([0xfa, 0xde, 0x71, 0x71]), true),
            (Data([0x71, 0x71, 0xde, 0xfa]), false),
        ]
        for (magic, bigEndian) in magics {
            var searchStart = slice.startIndex
            while let match = slice.range(of: magic, options: [], in: searchStart..<slice.endIndex) {
                guard let headerEnd = slice.index(match.lowerBound, offsetBy: 8, limitedBy: slice.endIndex) else {
                    break
                }
                let rawLength = readUInt32(slice, at: match.upperBound, bigEndian: bigEndian)
                let length = Int(rawLength)

                // Blob length includes the 8-byte header; sanity-bound it before slicing.
                if length > 8, length <= 1 << 20,
                   let blobEnd = slice.index(match.lowerBound, offsetBy: length, limitedBy: slice.endIndex) {
                    let payload = slice[headerEnd..<blobEnd]
                    if let plist = try? PropertyListSerialization.propertyList(
                        from: payload, options: [], format: nil
                    ) as? [String: Any], !plist.isEmpty {
                        return plist
                    }
                }
                searchStart = match.upperBound
            }
        }
        return nil
    }

    /// Locates the current architecture's slice in a Mach-O universal binary.
    private static func preferredFatSliceRange(in data: Data) -> Range<Data.Index>? {
        guard data.count >= 8 else { return nil }
        let headerMagic = readUInt32(data[data.startIndex..<data.endIndex], at: data.startIndex, bigEndian: true)
        let isFat32 = headerMagic == 0xcafebabe
        let isFat64 = headerMagic == 0xcafebabf
        guard isFat32 || isFat64 else { return nil }

        let nfatArch = Int(readUInt32(data[data.startIndex..<data.endIndex], at: data.index(data.startIndex, offsetBy: 4), bigEndian: true))
        guard nfatArch > 0, nfatArch <= 16 else { return nil }

        #if arch(arm64)
        let preferredCPUType: UInt32 = 0x0100_000c // CPU_TYPE_ARM64
        #elseif arch(x86_64)
        let preferredCPUType: UInt32 = 0x0100_0007 // CPU_TYPE_X86_64
        #else
        let preferredCPUType: UInt32 = 0x0100_000c
        #endif

        let entrySize = isFat64 ? 32 : 20
        var fallback: Range<Data.Index>?
        for i in 0..<nfatArch {
            let entryStartOffset = 8 + i * entrySize
            guard entryStartOffset + entrySize <= data.count else { break }
            let entryStart = data.index(data.startIndex, offsetBy: entryStartOffset)
            let cpuType = readUInt32(data[data.startIndex..<data.endIndex], at: entryStart, bigEndian: true)
            let sliceOffset: UInt64
            let sliceSize: UInt64
            if isFat64 {
                sliceOffset = readUInt64(data, at: data.index(entryStart, offsetBy: 8), bigEndian: true)
                sliceSize = readUInt64(data, at: data.index(entryStart, offsetBy: 16), bigEndian: true)
            } else {
                sliceOffset = UInt64(readUInt32(data[data.startIndex..<data.endIndex], at: data.index(entryStart, offsetBy: 8), bigEndian: true))
                sliceSize = UInt64(readUInt32(data[data.startIndex..<data.endIndex], at: data.index(entryStart, offsetBy: 12), bigEndian: true))
            }
            guard sliceSize > 0,
                  sliceOffset <= UInt64(data.count),
                  sliceSize <= UInt64(data.count) - sliceOffset else { continue }
            let start = data.index(data.startIndex, offsetBy: Int(sliceOffset))
            let end = data.index(start, offsetBy: Int(sliceSize))
            let range = start..<end
            if cpuType == preferredCPUType {
                return range
            }
            if fallback == nil {
                fallback = range
            }
        }
        return fallback
    }

    private static func readUInt32(_ bytes: Data.SubSequence, at offset: Data.Index, bigEndian: Bool) -> UInt32 {
        let b0 = UInt32(bytes[offset])
        let b1 = UInt32(bytes[bytes.index(offset, offsetBy: 1)])
        let b2 = UInt32(bytes[bytes.index(offset, offsetBy: 2)])
        let b3 = UInt32(bytes[bytes.index(offset, offsetBy: 3)])
        return bigEndian
            ? (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
            : b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
    }

    private static func readUInt64(_ bytes: Data, at offset: Data.Index, bigEndian: Bool) -> UInt64 {
        let hi = UInt64(readUInt32(bytes[bytes.startIndex..<bytes.endIndex], at: offset, bigEndian: bigEndian))
        let lo = UInt64(readUInt32(bytes[bytes.startIndex..<bytes.endIndex], at: bytes.index(offset, offsetBy: 4), bigEndian: bigEndian))
        return bigEndian ? (hi << 32) | lo : hi | (lo << 32)
    }
}
