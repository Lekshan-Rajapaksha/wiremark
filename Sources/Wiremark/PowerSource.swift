import Foundation
import IOKit.ps

@MainActor
final class PowerSourceObserver {
    private var source: CFRunLoopSource?
    private let changed: (Bool) -> Void

    init(changed: @escaping (Bool) -> Void) {
        self.changed = changed
    }

    func start() -> Bool {
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let handle = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            MainActor.assumeIsolated {
                let observer = Unmanaged<PowerSourceObserver>.fromOpaque(context).takeUnretainedValue()
                observer.changed(PowerSourceObserver.onBattery)
            }
        }, context) {
            let runLoopSource = handle.takeRetainedValue()
            CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            source = runLoopSource
        }
        return Self.onBattery
    }

    func stop() {
        guard let source else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        self.source = nil
    }

    private static var onBattery: Bool {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() else { return false }
        return type as String != kIOPSACPowerValue
    }
}
