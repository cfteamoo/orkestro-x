#if os(macOS)
// Parts still being written (files, RDP, import/export). Kept compiling so the app builds;
// they are replaced one by one before 1.0. Nothing here is released as a finished feature.
import AppKit
import OrkestroCore
import SwiftUI

@MainActor
final class FilesSession {
    let state: SessionState
    let isSftp: Bool
    init(state: SessionState, sftp: Bool) {
        self.state = state
        isSftp = sftp
    }
    func connect(_ creds: Credentials, quickFail: Bool) async throws {
        throw ConnectError(message: "FTP/SFTP: not ready yet")
    }
    func close() {}
}

struct FilesTab: View {
    let tabId: String
    var body: some View {
        if let st = Sessions.shared.state(tabId) { ConnectingOverlay(state: st) }
    }
}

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

struct TransferCards: View {
    var body: some View { EmptyView() }
}

struct ImportFlow: Identifiable {
    let id = UUID()
}

struct ImportSheet: View {
    let flow: ImportFlow
    var body: some View { EmptyView() }
}

@MainActor
final class ImportExport {
    static let shared = ImportExport()
    enum Format { case rdm, share }
    func importFile() {}
    func export(format: Format, folderIds: [String]?) {}
}
#endif
