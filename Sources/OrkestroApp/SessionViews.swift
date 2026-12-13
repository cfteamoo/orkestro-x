#if os(macOS)
import AppKit
import OrkestroCore
import SwiftUI

/// Connecting screen shared by RDP, SSH and files: VPN step, server step, then the error.
struct ConnectingOverlay: View {
    let state: SessionState

    var body: some View {
        let vpnStep = VpnController.shared.steps[state.id]
        VStack(spacing: 14) {
            Text(L.t("session.connectingTo", state.node.name)).font(.title3.weight(.semibold))
            VStack(alignment: .leading, spacing: 8) {
                if let v = vpnStep {
                    step(L.t("session.vpnStep", v.name.vpnShown), done: v.done, active: !v.done && state.status == .connecting)
                }
                if state.serverStep || state.status == .error {
                    let host = state.node.host.isEmpty ? L.t("session.theServer") : state.node.host
                    step(state.retrying ? L.t("session.serverRetry", host) : L.t("session.serverStep", host),
                         done: state.status == .ready, active: state.status == .connecting)
                }
            }
            if state.status == .error {
                Text(state.error ?? L.t("session.failed"))
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                    .textSelection(.enabled)
                // The library's own words, small, for diagnosis (as on an ended session).
                if let d = state.details, !d.isEmpty {
                    Text(d).font(.system(size: 11)).foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                        .textSelection(.enabled)
                }
                HStack {
                    // A wrong password: "Reconnect" would only send it again (0.90).
                    if Sessions.shared.wrongPassword(state.id) {
                        Button(L.t("session.enterPassword")) { Sessions.shared.enterPassword(state.id) }
                            .keyboardShortcut(.defaultAction)
                        Button(L.t("session.reconnect")) { Sessions.shared.reconnect(state.id) }
                    } else {
                        Button(L.t("session.reconnect")) { Sessions.shared.reconnect(state.id) }
                            .keyboardShortcut(.defaultAction)
                    }
                    Button(L.t("session.close")) { AppModel.shared.close(tab: state.id) }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The strip's colour, as Home and an ended session.
        .background(DialogColors.page(AppModel.shared.tabColors), ignoresSafeAreaEdges: [])
    }

    private func step(_ text: String, done: Bool, active: Bool) -> some View {
        HStack(spacing: 8) {
            Group {
                if done {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                } else if active {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                }
            }
            .frame(width: 16)
            Text(text)
        }
    }
}

/// Username / password / domain asked once for a tab; not saved.
struct CredentialSheet: View {
    @Environment(AppModel.self) private var model
    let ask: CredentialAsk
    @State private var user = ""
    @State private var password = ""
    @State private var domain = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(ask.name).font(.headline)
            Form {
                TextField(L.t("prompt.username"), text: $user)
                SecureField(L.t("prompt.password"), text: $password)
                if ask.kind == .rdp { TextField(L.t("prompt.domain"), text: $domain) }
            }
            Text(L.t("prompt.note")).font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L.t("common.cancel")) { finish(nil) }.keyboardShortcut(.cancelAction)
                Button(L.t("prompt.connect")) { finish((user, password, domain)) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(user.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear {
            user = ask.username
            domain = ask.domain
        }
    }

    private func finish(_ v: (String, String, String)?) {
        model.credentialAnswered()
        ask.continuation.resume(returning: v.map { (user: $0.0, password: $0.1, domain: $0.2) })
    }
}

/// A new or changed server certificate / key.
struct TrustSheet: View {
    @Environment(AppModel.self) private var model
    let ask: TrustAsk

    var body: some View {
        let e = ask.entry
        let tls = e.kind == .tls
        let rememberKey: KeyboardShortcut? = ask.changed ? nil : .defaultAction
        VStack(alignment: .leading, spacing: 10) {
            Label(ask.changed ? L.t(tls ? "trust.changedCert" : "trust.changedKey") : L.t(tls ? "trust.newCert" : "trust.newKey"),
                  systemImage: ask.changed ? "exclamationmark.triangle.fill" : "questionmark.circle")
                .font(.headline)
                .foregroundStyle(ask.changed ? .orange : .primary)
            Text(ask.changed ? (tls ? L.t("trust.certRenewed") : L.t("trust.keyChanged")) : (tls ? whyUntrusted : L.t("trust.firstKey")))
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                GridRow { Text(L.t("trust.address")).foregroundStyle(.secondary); Text("\(e.host):\(e.port)") }
                if let t = e.keyType { GridRow { Text(L.t("trust.keyType")).foregroundStyle(.secondary); Text(t) } }
                if let s = e.subject { GridRow { Text(L.t("trust.issuedTo")).foregroundStyle(.secondary); Text(s) } }
                if let i = e.issuer { GridRow { Text(L.t("trust.issuedBy")).foregroundStyle(.secondary); Text(i) } }
                if let v = e.validTo { GridRow { Text(L.t("trust.validUntil")).foregroundStyle(.secondary); Text(v) } }
                if let p = ask.previous { GridRow { Text(L.t("trust.was")).foregroundStyle(.secondary); Text(p).font(.system(.caption, design: .monospaced)) } }
                GridRow {
                    Text(ask.changed ? L.t("trust.now") : L.t("trust.fingerprint")).foregroundStyle(.secondary)
                    Text(e.fingerprint).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
            }
            HStack {
                // A key or certificate that changed is the one case where this check protects:
                // Return must not accept it. Then Cancel is the default button (Return), and a
                // button that is not shown keeps Escape for it. A server seen for the first time:
                // as before, Return remembers it.
                Button(L.t("common.cancel")) { finish(.reject) }
                    .keyboardShortcut(ask.changed ? .defaultAction : .cancelAction)
                if ask.changed {
                    Button("") { finish(.reject) }
                        .keyboardShortcut(.cancelAction)
                        .opacity(0)
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                }
                Spacer()
                Button(L.t("trust.connect")) { finish(.once) }
                Button(ask.changed ? L.t("trust.connectRemember") : L.t("trust.remember")) { finish(.remember) }
                    .keyboardShortcut(rememberKey)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    /// Why a new certificate needs a look, as in Orkestro: issued by the server itself (usual
    /// for RDP) or by an authority macOS doesn't know, and whether its name fits the address.
    private var whyUntrusted: String {
        var parts = [L.t(ask.why.selfIssued ? "trust.selfSigned" : "trust.untrusted")]
        if ask.why.selfIssued && ask.why.rdp { parts.append(L.t("trust.windowsMakesIt")) }
        if ask.why.mismatch { parts.append(L.t("trust.mismatch")) }
        return parts.joined(separator: " ")
    }

    private func finish(_ a: TrustAnswer) {
        model.trustAnswered()
        ask.continuation.resume(returning: a)
    }
}
#endif
