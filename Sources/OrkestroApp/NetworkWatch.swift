#if os(macOS)
import Foundation
import SystemConfiguration

/// Tells when something about the network of this Mac changes: a VPN came up or went down
/// (whoever connected it), Wi-Fi or a cable, a service was added. macOS keeps this state in its
/// "dynamic store" and calls back; nothing runs in between.
final class NetworkWatch: @unchecked Sendable {
    private let onChange: @Sendable () -> Void
    private var store: SCDynamicStore?

    /// nil: macOS doesn't tell. `onChange` is called on the main queue, often several times for
    /// one change.
    init?(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
        var context = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                            retain: nil, release: nil, copyDescription: nil)
        let callback: SCDynamicStoreCallBack = { _, _, info in
            guard let info else { return }
            Unmanaged<NetworkWatch>.fromOpaque(info).takeUnretainedValue().onChange()
        }
        guard let s = SCDynamicStoreCreate(nil, "Orkestro" as CFString, callback, &context) else { return nil }
        // Every service with its addresses and its state (a VPN is one), and the list of them.
        let patterns = ["State:/Network/Service/.*", "State:/Network/Global/IPv4", "Setup:/Network/Service/[^/]+"]
        guard SCDynamicStoreSetNotificationKeys(s, nil, patterns as CFArray),
              SCDynamicStoreSetDispatchQueue(s, DispatchQueue.main) else { return nil }
        store = s
    }

    /// Has this Mac a network right now: an address and a way out, by IPv4 or IPv6?
    var online: Bool {
        guard let store else { return true }
        return ["IPv4", "IPv6"].contains { SCDynamicStoreCopyValue(store, "State:/Network/Global/\($0)" as CFString) != nil }
    }

    deinit {
        if let store { SCDynamicStoreSetDispatchQueue(store, nil) }
    }
}
#endif
