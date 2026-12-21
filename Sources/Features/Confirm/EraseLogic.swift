import Foundation

// MARK: - Erase confirmation (SPEC §5.2, §8)

/// The "Erase <device>?" sheet: one simulator that is not running. Its apps and their data are deleted
/// for good and the device stays. The button stays locked until the checkbox is ticked; Cancel is the
/// default and the Erase button never is.
struct EraseModel {
    let item: CleanItem
    var acknowledged = false

    /// nil when the item cannot be erased (running, runtime missing, not a simulator).
    init?(item: CleanItem) {
        guard item.canErase else { return nil }
        self.item = item
    }

    var canConfirm: Bool { acknowledged }

    var title: String { L("Erase \(item.title)?") }

    var ackText: String { L("I understand the apps and data in this simulator are deleted permanently") }

    /// Names of the apps installed in it, as the scan read them.
    var apps: [String] { item.simulator?.installed ?? [] }

    /// What is lost, in the sheet's red column.
    var willBeLost: [String] {
        [apps.isEmpty ? L("Apps installed in this simulator, with their data") : L("\(apps.joined(separator: ", ")) and their data"),
         L("Test data, screenshots, the simulator's keychain and settings")]
    }

    /// What stays, in the sheet's green column.
    var notAffected: [String] {
        [L("The device itself: name, runtime and UDID, so Xcode and scripts still find it"),
         L("Code in your repos and the iOS runtime"),
         L("Other simulators")]
    }

    /// The request handed to the Executor.
    var request: CleanItem? { item.eraseRequest() }
}
