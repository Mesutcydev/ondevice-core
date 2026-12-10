import Foundation
#if canImport(WiFiAware) && os(iOS) && !targetEnvironment(macCatalyst)
import WiFiAware
#endif

// MARK: - WiFiAwareCapability
//
// Runtime availability and configuration check for Wi-Fi Aware peer-to-peer
// discovery/transport (`com.apple.developer.wifi-aware` + `WiFiAwareServices`
// in Info.plist). Allows the local bridge / API surface to discover whether
// router-free P2P Wi-Fi is available on the current device and build without
// trapping on unentitled sideloads or Mac Catalyst.

enum WiFiAwareCapability {

    /// Matches both `NSBonjourServices` and `WiFiAwareServices` in Info.plist.
    static let serviceName = "_localllm._tcp"

    struct Status: Equatable, Sendable {
        let publishEntitled: Bool
        let subscribeEntitled: Bool
        let hardwareSupported: Bool
        let maxConnectableDevices: Int

        var canPublish: Bool { publishEntitled && hardwareSupported }
        var canSubscribe: Bool { subscribeEntitled && hardwareSupported }
        var isAvailable: Bool { canPublish || canSubscribe }
    }

    static var status: Status {
        let publishEntitled = EntitlementsProbe.isWiFiAwarePublishUsable
        let subscribeEntitled = EntitlementsProbe.isWiFiAwareSubscribeUsable
        guard publishEntitled || subscribeEntitled else {
            return Status(
                publishEntitled: false,
                subscribeEntitled: false,
                hardwareSupported: false,
                maxConnectableDevices: 0
            )
        }
        #if canImport(WiFiAware) && os(iOS) && !targetEnvironment(macCatalyst)
        let supported = WACapabilities.supportedFeatures.contains(.wifiAware)
        let maxDevices = supported ? WACapabilities.maximumConnectableDevices : 0
        #else
        let supported = false
        let maxDevices = 0
        #endif
        return Status(
            publishEntitled: publishEntitled,
            subscribeEntitled: subscribeEntitled,
            hardwareSupported: supported,
            maxConnectableDevices: maxDevices
        )
    }
}
