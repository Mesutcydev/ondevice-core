import Foundation
#if canImport(UIKit)
import UIKit
#endif

// MARK: - SystemSnapshot
//
// A point-in-time picture of the environment — app/OS/device + the live
// memory and thermal state that actually decide whether on-device inference
// survives. Used as the header of an exported diagnostics bundle and shown
// live in DiagnosticsView.

enum SystemSnapshot {

    static func appVersion() -> String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }

    static func deviceModelIdentifier() -> String {
        var sys = utsname()
        uname(&sys)
        let mirror = Mirror(reflecting: sys.machine)
        let id = mirror.children.compactMap { ($0.value as? Int8).flatMap { $0 == 0 ? nil : Character(UnicodeScalar(UInt8($0))) } }
        return String(id)
    }

    static func osVersion() -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    static func thermalState() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    static func lowPowerMode() -> Bool {
        ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    /// Live memory figures (bytes). Reuses MemoryAdvisor so the numbers match
    /// the safety gate that refuses oversized model loads.
    static func memory() -> (available: Int64, total: Int64, usedFootprint: Int64) {
        (MemoryAdvisor.processAvailableMemory,
         MemoryAdvisor.deviceTotalRAM,
         MemoryAdvisor.deviceTotalRAM - MemoryAdvisor.nonResidentRAMEstimate)
    }

    /// Admission ceiling that actually applies on this device class and
    /// entitlement state: 12 GB+ iPhones get the raised ceiling only when
    /// `increased-memory-limit` is present in both signature and profile;
    /// <=8 GB iPhones stay capped at `maximumIPhoneProcessCeiling`, and Macs /
    /// iPads use their physical headroom (`totalRAM - 1.5 GB`).
    static nonisolated func admissionCeiling(
        totalRAM: Int64,
        isPhone: Bool,
        hasIncreasedMemoryEntitlement: Bool
    ) -> Int64 {
        let ceiling = MemoryAdvisor.clampedProcessCeiling(
            candidate: totalRAM,
            totalRAM: totalRAM,
            isPhone: isPhone
        )
        if isPhone && !hasIncreasedMemoryEntitlement {
            return min(ceiling, MemoryAdvisor.maximumIPhoneProcessCeiling)
        }
        return ceiling
    }

    /// Multi-line header for an exported diagnostics bundle.
    static func header() -> String {
        let mem = memory()
        var lines: [String] = []
        lines.append("=== Token AI diagnostics ===")
        lines.append("exported: \(Diagnostics.timestampFormatter.string(from: Date()))")
        lines.append("app: \(appVersion())")
        lines.append("device: \(deviceModelIdentifier()) · iOS \(osVersion())")
        lines.append("memory: \(mem.available.formattedBytes) avail of \(mem.total.formattedBytes) total")
        // Print both the admission ceiling that applies on this device class
        // and the instantaneous kernel headroom + footprint.
        let memoryKey = "com.apple.developer.kernel.increased-memory-limit"
        let signed = (EntitlementsProbe.current[memoryKey] as? Bool) == true
        let profiled = (EntitlementsProbe.profile[memoryKey] as? Bool) == true
        let isPhone: Bool
        #if os(iOS) && !targetEnvironment(macCatalyst)
        isPhone = UIDevice.current.userInterfaceIdiom == .phone
        #else
        isPhone = false
        #endif
        let ceiling = admissionCeiling(
            totalRAM: mem.total,
            isPhone: isPhone,
            hasIncreasedMemoryEntitlement: EntitlementsProbe.isBoolEntitled(memoryKey)
        )
        lines.append("app memory limit: admission ceiling \(ceiling.formattedBytes) · instantaneous \(mem.available.formattedBytes) available (footprint \(MemoryAdvisor.physFootprint.formattedBytes)) · increased-memory-limit: signature \(signed ? "yes" : "no"), profile \(profiled ? "yes" : "no")")
        lines.append("thermal: \(thermalState()) · low-power: \(lowPowerMode())")
        return lines.joined(separator: "\n")
    }
}
