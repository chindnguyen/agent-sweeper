import Foundation
import IOKit.ps

/// Tells whether the Mac runs on battery, and calls back when the power source changes
/// (`IOPSNotificationCreateRunLoopSource`). Battery mode (SPEC §15.5) only reads this.
final class PowerSourceWatcher {
    private var source: CFRunLoopSource?
    private let onChange: (Bool) -> Void

    init(onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
    }

    static func isOnBattery() -> Bool {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() else { return false }
        return (type as String) == kIOPSBatteryPowerValue
    }

    /// Starts watching on the main run loop and reports the current source once.
    func start() {
        guard source == nil else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let me = Unmanaged<PowerSourceWatcher>.fromOpaque(context).takeUnretainedValue()
            me.onChange(PowerSourceWatcher.isOnBattery())
        }, context)?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode) }
        onChange(Self.isOnBattery())
    }

    deinit {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode) }
    }
}
