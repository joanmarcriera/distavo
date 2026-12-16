#if EDITION_DIRECT
import Foundation
import IOKit

/// This Mac's hardware UUID, for the per-Mac permission of day mode (`DayModeConsent`, docs/day-mode.md).
/// Read once; never stored or sent: the config keeps only a hash of it. nil when the registry does not
/// answer, and then day mode is not allowed.
enum MachineIdentity {
    static let hardwareID: String? = {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        let value = IORegistryEntryCreateCFProperty(service, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)
        return value?.takeRetainedValue() as? String
    }()
}
#endif
