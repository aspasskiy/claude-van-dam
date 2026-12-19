import Foundation
import IOKit.pwr_mgt
import SwapCore

/// What "Keep awake" keeps on.
enum KeepAwakeMode: String, CaseIterable {
    /// PreventUserIdleSystemSleep (`caffeinate -i`): the display still sleeps
    /// and locks on its normal schedule.
    case system
    /// PreventUserIdleDisplaySleep (`caffeinate -d`): the display stays on,
    /// which also keeps the system from idle sleep.
    case display

    var label: String {
        switch self {
        case .system: return "Can Turn Off"
        case .display: return "Stays On"
        }
    }

    fileprivate var assertionType: String {
        switch self {
        case .system: return kIOPMAssertionTypePreventUserIdleSystemSleep
        case .display: return kIOPMAssertionTypePreventUserIdleDisplaySleep
        }
    }

    fileprivate var assertionName: String {
        switch self {
        case .system: return "\(AppInfo.name) keep awake (display may sleep)"
        case .display: return "\(AppInfo.name) keep awake (display stays on)"
        }
    }
}

/// "Keep awake": holds one power assertion of the chosen mode. Closing the lid
/// still sleeps the Mac in either mode.
final class KeepAwake {
    private var assertion: IOPMAssertionID = 0
    private var heldMode: KeepAwakeMode?

    var isActive: Bool { assertion != 0 }

    /// `mode` nil releases the assertion; a different mode replaces it.
    func set(_ mode: KeepAwakeMode?) {
        guard mode != heldMode else { return }
        if assertion != 0 {
            IOPMAssertionRelease(assertion)
            assertion = 0
            heldMode = nil
        }
        guard let mode else { return }
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            mode.assertionType as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            mode.assertionName as CFString,
            &id
        )
        if result == kIOReturnSuccess {
            assertion = id
            heldMode = mode
        }
    }

    deinit { set(nil) }
}
