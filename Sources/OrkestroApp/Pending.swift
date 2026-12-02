#if os(macOS)
// Parts still being written (RDP). Kept compiling so the app builds;
// they are replaced one by one before 1.0. Nothing here is released as a finished feature.
import AppKit
import OrkestroCore
import SwiftUI

@MainActor
final class RdpSession {
    let state: SessionState
    var showInfo = false
    init(state: SessionState) { self.state = state }
    func connect(_ creds: Credentials, quickFail: Bool) async throws {
        throw ConnectError(message: "RDP: not ready yet")
    }
    func sendCtrlAltDel() {}
    func close() {}
}

struct RdpTab: View {
    let tabId: String
    var body: some View {
        if let st = Sessions.shared.state(tabId) { ConnectingOverlay(state: st) }
    }
}

#endif
