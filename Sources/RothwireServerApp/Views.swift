import AppKit
import RothwireCore
import SwiftUI

func checkColor(_ state: CheckState) -> Color {
    switch state {
    case .ok: return .green
    case .info: return .blue
    case .warning: return .orange
    case .error: return .red
    case .disabled: return .gray
    }
}

func checkSymbol(_ state: CheckState) -> String {
    switch state {
    case .ok: return "checkmark.circle.fill"
    case .info: return "info.circle.fill"
    case .warning: return "exclamationmark.triangle.fill"
    case .error: return "xmark.octagon.fill"
    case .disabled: return "minus.circle"
    }
}

func stateText(_ state: CheckState) -> String {
    switch state {
    case .ok: return "OK"
    case .info: return "Hinweis"
    case .warning: return "Warnung"
    case .error: return "Fehler"
    case .disabled: return "aus"
    }
}

// MARK: - Navigation

enum AppPage: String, CaseIterable, Identifiable {
    case clients
    case wireguard
    case dyndns
    case ssh
    case vnc
    case opencode
    case system
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ssh: return "SSH"
        case .vnc: return "VNC"
        case .wireguard: return "WireGuard"
        case .clients: return "Clients"
        case .dyndns: return "DynDNS"
        case .opencode: return "OpenCode"
        case .system: return "System"
        case .settings: return "Einstellungen"
        }
    }

    var symbol: String {
        switch self {
        case .ssh: return "terminal"
        case .vnc: return "display"
        case .wireguard: return "lock.shield"
        case .clients: return "laptopcomputer.and.iphone"
        case .dyndns: return "network"
        case .opencode: return "chevron.left.forwardslash.chevron.right"
        case .system: return "gearshape.2"
        case .settings: return "gearshape"
        }
    }

    var subtitle: String {
        switch self {
        case .ssh: return "Remote Login im LAN und über WireGuard, nur mit Schlüssel."
        case .vnc: return "Bildschirmfreigabe im LAN und über WireGuard."
        case .wireguard: return "Server-Tunnel, Client-Profile und fremde WireGuard-Dienste."
        case .clients: return "Clients anlegen, Status überwachen und Konfigurationen als .conf sichern."
        case .dyndns: return "Hostname automatisch auf die aktuelle öffentliche IP aktualisieren."
        case .opencode: return "Überwachung des OpenCode-Servers auf diesem Mac."
        case .system: return "Systemchecks, Dateien und Versionen."
        case .settings: return "Benutzer und WireGuard-Einstellungen."
        }
    }

    var feature: Feature? {
        switch self {
        case .ssh: return .ssh
        case .vnc: return .vnc
        case .wireguard: return .wireguard
        case .opencode: return .opencode
        case .clients, .dyndns, .system, .settings: return nil
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @State private var selection: AppPage = .ssh

    var body: some View {
        ZStack {
            AppBackground()
            HStack(spacing: 14) {
                SidebarView(selection: $selection)
                detailView
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(14)
        }
        .frame(minWidth: 980, minHeight: 640)
    }

    private var hasBanners: Bool {
        model.stateError != nil || model.saveError != nil || (model.state != nil && !model.daemonReachable)
    }

    private var detailView: some View {
        VStack(spacing: 0) {
            if hasBanners {
                banners
                    .padding(.horizontal, 20)
                    .padding(.bottom, 4)
            }
            Group {
                if model.state == nil {
                    if model.stateError != nil {
                        StateErrorView()
                    } else {
                        SetupView()
                    }
                } else {
                    switch selection {
                    case .ssh:
                        FeaturePageView(page: .ssh, feature: .ssh)
                    case .vnc:
                        FeaturePageView(page: .vnc, feature: .vnc)
                    case .wireguard:
                        FeaturePageView(page: .wireguard, feature: .wireguard)
                    case .dyndns:
                        DynDNSView()
                    case .clients:
                        ClientsView()
                    case .opencode:
                        FeaturePageView(page: .opencode, feature: .opencode)
                    case .system:
                        SystemView()
                    case .settings:
                        SettingsView()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    @ViewBuilder
    private var banners: some View {
        VStack(spacing: 8) {
            if let error = model.stateError {
                BannerView(text: error, color: .red)
            }
            if let error = model.saveError {
                BannerView(text: "Speichern fehlgeschlagen: \(error)", color: .red)
            }
            if model.state != nil && !model.daemonReachable {
                BannerView(
                    text: "Hintergrunddienst nicht erreichbar. Bitte das Paket installieren bzw. rothwire-serverd starten. Erwartete Statusdatei: \(model.paths.statusFileURL.path)",
                    color: .orange
                )
            }
        }
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var selection: AppPage

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(AppPage.allCases) { page in
                        SidebarItem(
                            page: page,
                            selected: selection == page,
                            enabled: sidebarEnabled(for: page),
                            enabledChange: sidebarEnabledChange(for: page),
                            status: sidebarStatus(for: page)
                        ) {
                            selection = page
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
            Spacer(minLength: 0)
            footer
        }
        .padding(14)
        .frame(width: 228)
        .frame(maxHeight: .infinity, alignment: .top)
        .glassSurface(cornerRadius: 26)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: model.menuBarSymbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(model.daemonReachable ? checkColor(model.overallState) : .orange)
                .frame(width: 38, height: 38)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.accentColor.opacity(0.16))
                )
            VStack(alignment: .leading, spacing: 2) {
                Text("Rothwire Server").font(.headline)
                Text(model.headline)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 8) {
            if model.state != nil && !model.daemonReachable {
                Label("Dienst nicht erreichbar", systemImage: "bolt.horizontal.circle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button {
                model.triggerReconcile()
            } label: {
                Label("Jetzt prüfen & reparieren", systemImage: "arrow.clockwise")
                    .actionButtonLabel()
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(UniformGlassButtonStyle(prominent: true))
            .disabled(model.state == nil)
        }
    }

    private func sidebarEnabled(for page: AppPage) -> Bool? {
        guard let state = model.state else { return nil }
        if page == .dyndns { return state.dynDNS.enabled }
        guard let feature = page.feature else { return nil }
        return state.features[feature]
    }

    private func sidebarEnabledChange(for page: AppPage) -> ((Bool) -> Void)? {
        if page == .dyndns {
            return { enabled in model.setDynDNSEnabled(enabled) }
        }
        guard let feature = page.feature else { return nil }
        return { enabled in model.setFeature(feature, enabled) }
    }

    private func sidebarStatus(for page: AppPage) -> CheckState? {
        guard let state = model.state else { return nil }
        if page == .dyndns {
            guard state.dynDNS.enabled else { return .disabled }
            guard model.daemonReachable else { return .warning }
            return model.dyndnsChecks.map(\.state).max() ?? .ok
        }
        guard let feature = page.feature else { return nil }
        return model.featureState(feature)
    }
}

struct SidebarItem: View {
    let page: AppPage
    let selected: Bool
    let enabled: Bool?
    let enabledChange: ((Bool) -> Void)?
    let status: CheckState?
    let action: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 10) {
                    Image(systemName: page.symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 22)
                        .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.8))
                    Text(page.title)
                        .font(.callout.weight(selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Color.white : Color.primary)
                    Spacer(minLength: 4)
                    if let status {
                        Circle()
                            .fill(checkColor(status))
                            .frame(width: 8, height: 8)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)

            if let enabled, let enabledChange {
                Toggle(page.title, isOn: Binding(
                    get: { enabled },
                    set: enabledChange
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .padding(.trailing, 12)
            } else if let enabled {
                Text(enabled ? "an" : "aus")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(selected ? Color.white.opacity(0.85) : .secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.accentColor.opacity(0.85))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.25), lineWidth: 1)
                    )
            }
        }
    }
}

// MARK: - Setup

struct SetupView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack {
            Spacer()
            GlassPanel(cornerRadius: 26, padding: 28) {
                VStack(spacing: 14) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.system(size: 40, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("Remote-Zugang einrichten").font(.title2.bold())
                    Text("Schaltet SSH, Bildschirmfreigabe (VNC), den WireGuard-Tunnel und die OpenCode-Überwachung ein. Die App legt die Schlüssel an, schreibt die Konfiguration und der Hintergrunddienst prüft und repariert laufend. Einzelne Features lassen sich danach jederzeit wieder abschalten.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 480)
                    Button("Einrichten") {
                        model.setupAll()
                    }
                    .glassButton(prominent: true)
                    .controlSize(.large)
                }
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: 580)
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct StateErrorView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 36))
                .foregroundStyle(.orange)
            Text("Zustand konnte nicht geladen werden").font(.title2.bold())
            Text(model.stateError ?? "Unbekannter State-Fehler")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Erneut prüfen") {
                model.refreshAll()
            }
            .glassButton()
        }
        .padding(28)
        .frame(maxWidth: 580)
    }
}

// MARK: - Feature pages

struct FeaturePageView: View {
    @EnvironmentObject private var model: AppModel
    let page: AppPage
    let feature: Feature

    private var enabled: Bool { model.state?.features[feature] ?? false }
    private var checksWhileDisabled: Bool { feature == .ssh || feature == .vnc }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerCard
                if !enabled {
                    GlassPanel {
                        Label(checksWhileDisabled
                              ? "Dieses Feature ist aus. Dienst und Port werden weiterhin geprüft und bei Bedarf deaktiviert."
                              : "Dieses Feature ist aus. Es wird nicht geprüft oder repariert.", systemImage: "power")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                checksContent
                if feature == .wireguard, let state = model.state {
                    wireguardInfoCard(state: state)
                }
                if feature == .opencode {
                    opencodeInfoCard
                }
            }
            .padding(20)
        }
    }

    private var headerCard: some View {
        GlassPanel {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: page.symbol)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(checkColor(model.featureState(feature)))
                    .frame(width: 44, height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(checkColor(model.featureState(feature)).opacity(0.16))
                    )
                VStack(alignment: .leading, spacing: 4) {
                    Text(page.title).font(.largeTitle.bold())
                    Text(page.subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 6) {
                    Toggle("Aktiv", isOn: model.binding(for: feature))
                        .toggleStyle(.switch)
                        .labelsHidden()
                    Text(enabled || checksWhileDisabled ? summaryText : "aus")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(enabled || checksWhileDisabled ? summaryColor : .secondary)
                }
            }
        }
    }

    private var pageChecks: [CheckResult] {
        guard let status = model.status, model.daemonReachable else { return [] }
        // Per-client checks are shown in the clients list and client dialog instead.
        let checks = status.checks.filter { $0.feature == feature && !$0.id.hasPrefix("wg.peer.") }
        return enabled ? checks.filter { $0.state != .disabled } : checks
    }

    private var opencodeInfoCard: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 10) {
                Text("OpenCode-Dienst").font(.headline)
                InfoRow(label: "Standard-URL", value: model.opencodeServiceURL, monospaced: true)
                InfoRow(label: "LaunchAgent", value: model.opencodeLaunchAgentPath, monospaced: true)
                Text("Rothwire überwacht den OpenCode-Hintergrunddienst (launchd-Label \(OpenCode.serviceLabel)) und ändert ihn nicht. Der Port ist der dokumentierte Standardport 49374 (macOS); die Konfigurationsdatei von OpenCode wird nicht gelesen.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var checksContent: some View {
        if model.daemonReachable, model.status != nil {
            if enabled && pageChecks.isEmpty {
                GlassPanel {
                    Text("Noch keine Checks – sobald der Hintergrunddienst den Zustand gelesen hat, erscheinen sie hier.")
                        .foregroundStyle(.secondary)
                }
            } else if !pageChecks.isEmpty {
                ChecksPanel(title: "Checks", checks: pageChecks)
            }
        } else {
            GlassPanel {
                Label("Noch keine Checks – sobald der Hintergrunddienst läuft, erscheinen sie hier.", systemImage: "clock")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func wireguardInfoCard(state: DesiredState) -> some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 10) {
                Text("Tunnel").font(.headline)
                InfoRow(label: "Tunnel-Netz", value: state.wireguard.address)
                InfoRow(label: "UDP-Port", value: String(state.wireguard.listenPort))
                InfoRow(label: "Endpoint für Clients", value: model.endpointDisplay)
                InfoRow(label: "Öffentliche IP", value: model.status?.endpoint?.publicIP ?? "–")
                InfoRow(label: "Server-Public-Key", value: model.serverPublicKey, monospaced: true)
            }
        }
    }

    private var summaryText: String {
        guard model.daemonReachable else { return "Status unbekannt" }
        let checks = model.featureChecks(feature)
        if checks.isEmpty { return "OK" }
        let errors = checks.filter { $0.state == .error }.count
        let warnings = checks.filter { $0.state == .warning }.count
        let info = checks.filter { $0.state == .info }.count
        if errors > 0 { return "\(errors) Fehler" }
        if warnings > 0 { return "\(warnings) Warnungen" }
        if info > 0 { return "\(info) Hinweise" }
        return "OK"
    }

    private var summaryColor: Color {
        guard model.daemonReachable else { return .secondary }
        return checkColor(model.featureChecks(feature).map(\.state).max() ?? .ok)
    }
}

// MARK: - Checks

struct ChecksPanel: View {
    let title: String
    let checks: [CheckResult]

    private var summary: String {
        if checks.allSatisfy({ $0.state == .disabled }) { return "aus" }
        let errors = checks.filter { $0.state == .error }.count
        let warnings = checks.filter { $0.state == .warning }.count
        let info = checks.filter { $0.state == .info }.count
        var parts: [String] = []
        if errors > 0 { parts.append("\(errors) Fehler") }
        if warnings > 0 { parts.append("\(warnings) Warnungen") }
        if info > 0 { parts.append("\(info) Hinweise") }
        if parts.isEmpty { parts.append("OK") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.headline)
                    Spacer()
                    Text(summary).font(.caption).foregroundStyle(.secondary)
                }
                VStack(spacing: 0) {
                    ForEach(checks.indices, id: \.self) { index in
                        CheckRow(check: checks[index])
                        if index < checks.count - 1 {
                            Divider().opacity(0.25)
                        }
                    }
                }
            }
        }
    }
}

struct CheckRow: View {
    let check: CheckResult

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: checkSymbol(check.state))
                .foregroundStyle(checkColor(check.state))
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 18)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(check.title).fontWeight(.medium)
                    Spacer(minLength: 12)
                    Text(check.actual)
                        .font(.callout)
                        .foregroundStyle(check.state == .ok ? Color.secondary : checkColor(check.state))
                        .multilineTextAlignment(.trailing)
                }
                if let hint = check.hint, check.state != .ok, !hint.isEmpty {
                    Text(hint)
                        .font(.caption)
                        .foregroundStyle(check.state == .error ? Color.red : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Soll: \(check.desired)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 5)
    }
}

// MARK: - Clients

struct ClientsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var newName = ""
    @State private var addError: String?
    @State private var selectedPeer: Peer?

    var body: some View {
        Group {
            if let state = model.state {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        PageHeaderCard(symbol: AppPage.clients.symbol, title: AppPage.clients.title, subtitle: AppPage.clients.subtitle, tint: .accentColor)
                        endpointNotice(state: state)
                        clientList(state: state)
                        addClientPanel
                    }
                    .padding(20)
                }
                .sheet(item: $selectedPeer) { peer in
                    ClientDetailSheet(peer: peer)
                        .environmentObject(model)
                }
                .onChange(of: model.state?.peers.count) { _, _ in
                    if let selected = selectedPeer, !(model.state?.peers.contains { $0.id == selected.id } ?? false) {
                        selectedPeer = nil
                    }
                }
            } else {
                SetupView()
            }
        }
    }

    @ViewBuilder
    private func endpointNotice(state: DesiredState) -> some View {
        if let resolved = model.resolvedEndpoint {
            // Build the address as a plain string so the port never gets localized
            // thousands separators.
            let address = "\(resolved.host):\(resolved.port)"
            switch resolved.source {
            case .dyndns:
                Label("Client-Profile verwenden den DynDNS-Hostnamen \(address).", systemImage: "globe")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            case .publicIP:
                Label("Client-Profile verwenden die öffentliche IP \(address).", systemImage: "globe")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            case .localIP:
                Label("Öffentliche IP nicht erreichbar – Client-Profile verwenden die lokale IP \(address). Im Router UDP \(String(resolved.port)) auf diese Adresse weiterleiten und erneut prüfen.", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            case .wireguardIP:
                Label("Weder öffentliche noch lokale IP ermittelbar – Client-Profile verwenden die WireGuard-IP \(address).", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            case .manual:
                EmptyView()
            }
        }
    }

    private func clientList(state: DesiredState) -> some View {
        GlassPanel(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Clients").font(.headline)
                    Spacer()
                    Text("\(state.peers.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if state.peers.isEmpty {
                    Text("Noch keine Clients angelegt.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(state.peers.enumerated()), id: \.element.id) { index, peer in
                            ClientRow(peer: peer, check: model.peerCheck(for: peer)) {
                                selectedPeer = peer
                            }
                            if index < state.peers.count - 1 {
                                Divider().opacity(0.25)
                            }
                        }
                    }
                }
            }
        }
    }

    private var addClientPanel: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 8) {
                Text("Neuer Client").font(.headline)
                HStack(spacing: 8) {
                    TextField("Name (z. B. iPhone)", text: $newName)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { addPeer() }
                    Button("Hinzufügen") { addPeer() }
                        .glassButton()
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let addError {
                    Text(addError).font(.caption).foregroundStyle(.red)
                }
            }
        }
    }

    private func addPeer() {
        if let error = model.addPeer(name: newName) {
            addError = error
        } else {
            addError = nil
            newName = ""
        }
    }
}

struct ClientRow: View {
    let peer: Peer
    let check: CheckResult?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "laptopcomputer")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(peer.name)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                    Text("\(peer.address)/32")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                if let check {
                    HStack(spacing: 6) {
                        Image(systemName: checkSymbol(check.state))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(checkColor(check.state))
                        Text(check.actual)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                            .lineLimit(2)
                    }
                }
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("Details anzeigen")
    }
}

/// Client details. The QR code encodes the configuration including the client's
/// private key; the plain-text configuration is never shown.
struct ClientDetailSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let peer: Peer
    @State private var savedMessage: String?
    @State private var confirmDelete = false

    var body: some View {
        let conf = model.clientConf(for: peer)
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 18) {
                if let image = QRCode.image(from: conf) {
                    Image(nsImage: image)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 170, height: 170)
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color.white)
                        )
                }
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(peer.name).font(.title2.bold())
                        Text("Mit der offiziellen WireGuard-App per QR-Code importieren oder die .conf-Datei sichern.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    GlassPanel {
                        VStack(alignment: .leading, spacing: 8) {
                            InfoRow(label: "Tunnel-Adresse", value: "\(peer.address)/32", monospaced: true)
                            InfoRow(label: "Public Key", value: peer.publicKey, monospaced: true)
                            InfoRow(label: "Erstellt", value: clientDateFormatter.string(from: peer.createdAt))
                            InfoRow(label: "Endpoint", value: model.endpointDisplay)
                        }
                    }
                    GlassPanel {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Status").font(.headline)
                            if let check = model.peerCheck(for: peer) {
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: checkSymbol(check.state))
                                        .foregroundStyle(checkColor(check.state))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(check.actual).font(.callout)
                                        if let hint = check.hint, check.state != .ok {
                                            Text(hint)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                }
                            } else {
                                Text("Kein Status verfügbar (Hintergrunddienst nicht erreichbar).")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let savedMessage {
                Text(savedMessage).font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Button {
                    saveConfiguration()
                } label: {
                    Label("Konfiguration sichern…", systemImage: "square.and.arrow.down")
                        .actionButtonLabel(width: ActionButtonMetrics.dialogWidth)
                }
                .buttonStyle(UniformGlassButtonStyle(prominent: true))
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Label("Entfernen", systemImage: "trash")
                        .actionButtonLabel(width: ActionButtonMetrics.dialogWidth)
                }
                .buttonStyle(UniformGlassButtonStyle(tint: .red))
                Spacer(minLength: 0)
                Button {
                    dismiss()
                } label: {
                    Label("Schliessen", systemImage: "xmark")
                        .actionButtonLabel(width: ActionButtonMetrics.dialogWidth)
                }
                .buttonStyle(UniformGlassButtonStyle())
            }
            Text("QR-Code und Konfiguration enthalten den privaten Schlüssel des Clients – nicht weitergeben. Der Klartext der Konfiguration wird nicht angezeigt; „Konfiguration sichern…“ schreibt die .conf-Datei.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(22)
        .frame(width: 700)
        .confirmationDialog("Client „\(peer.name)“ entfernen?", isPresented: $confirmDelete) {
            Button("Entfernen", role: .destructive) {
                if model.removePeer(peer) {
                    dismiss()
                }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Der Zugang für dieses Gerät wird ungültig.")
        }
    }

    private func saveConfiguration() {
        let conf = model.clientConf(for: peer)
        let panel = NSSavePanel()
        panel.title = "WireGuard-Konfiguration sichern"
        panel.nameFieldStringValue = "\(peer.slug).conf"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try SecureFileWriter.write(data: Data(conf.utf8), to: url)
                savedMessage = "Gesichert: \(url.path)"
            } catch {
                savedMessage = "Fehler: \(error.localizedDescription)"
            }
        }
    }
}

private let clientDateFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    return formatter
}()

// MARK: - DynDNS

struct DynDNSView: View {
    @EnvironmentObject private var model: AppModel
    @State private var enabled = false
    @State private var hostname = ""
    @State private var updateURL = ""
    @State private var username = ""
    @State private var password = ""
    @State private var message: String?
    @State private var messageIsError = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageHeaderCard(symbol: AppPage.dyndns.symbol, title: AppPage.dyndns.title, subtitle: AppPage.dyndns.subtitle, tint: .accentColor)
                GlassPanel {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle("DynDNS aktiv", isOn: $enabled)
                            .toggleStyle(.switch)
                        field("Hostname") {
                            TextField("z. B. mac.example.com", text: $hostname)
                                .textFieldStyle(.roundedBorder)
                        }
                        field("Update-URL") {
                            TextField("https://dynupdate.example.com/nic/update", text: $updateURL)
                                .textFieldStyle(.roundedBorder)
                        }
                        field("Benutzername") {
                            TextField("", text: $username)
                                .textFieldStyle(.roundedBorder)
                        }
                        field("Passwort") {
                            SecureField("", text: $password)
                                .textFieldStyle(.roundedBorder)
                        }
                        HStack(spacing: 10) {
                            Button("Übernehmen") { apply() }
                                .glassButton(prominent: true)
                            if let message {
                                Text(message)
                                    .font(.callout)
                                    .foregroundStyle(messageIsError ? .red : .secondary)
                            }
                        }
                        Text("Ohne Platzhalter wird die Update-URL nach DynDNS2-Protokoll mit den Parametern hostname und myip aufgerufen, Anmeldung per Basic-Auth. Alternativ {hostname} und {ip} in der URL verwenden. Ist DynDNS aktiv, verwenden Client-Profile den Hostnamen als Endpoint. Aktuell: \(model.endpointDisplay).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                checksContent
            }
            .padding(20)
        }
        .onAppear { syncFromState() }
        .onChange(of: model.state) { _, _ in syncFromState() }
    }

    @ViewBuilder
    private var checksContent: some View {
        if model.daemonReachable, model.status != nil {
            if !model.dyndnsChecks.isEmpty {
                ChecksPanel(title: "Checks", checks: model.dyndnsChecks)
            } else if !enabled {
                GlassPanel {
                    Label("DynDNS ist aus. Nach dem Aktivieren erscheinen hier die Checks.", systemImage: "power")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else {
                GlassPanel {
                    Text("Noch keine Checks – sobald der Hintergrunddienst den Zustand gelesen hat, erscheinen sie hier.")
                        .foregroundStyle(.secondary)
                }
            }
        } else {
            GlassPanel {
                Label("Noch keine Checks – sobald der Hintergrunddienst läuft, erscheinen sie hier.", systemImage: "clock")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func syncFromState() {
        guard let state = model.state else { return }
        enabled = state.dynDNS.enabled
        hostname = state.dynDNS.hostname
        updateURL = state.dynDNS.updateURL
        username = state.dynDNS.username
        password = state.dynDNS.password
    }

    private func apply() {
        if let error = model.applyDynDNS(
            enabled: enabled,
            updateURL: updateURL,
            username: username,
            password: password,
            hostname: hostname
        ) {
            message = error
            messageIsError = true
        } else {
            message = "Gespeichert – der Dienst wendet die Änderungen an."
            messageIsError = false
        }
    }

    @ViewBuilder
    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            content()
        }
    }
}

// MARK: - System

struct SystemView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageHeaderCard(symbol: AppPage.system.symbol, title: AppPage.system.title, subtitle: AppPage.system.subtitle, tint: .accentColor)
                SystemChecksSection()
                GlassPanel {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Dateien").font(.headline)
                        InfoRow(label: "Zustand", value: model.paths.stateFileURL.path)
                        InfoRow(label: "Status", value: model.paths.statusFileURL.path)
                        if let daemon = model.status?.daemon {
                            InfoRow(label: "Hintergrunddienst", value: "Version \(daemon.version), PID \(daemon.pid)")
                        }
                        InfoRow(label: "App", value: "Version \(rothwireVersion)")
                    }
                }
            }
            .padding(20)
        }
    }
}

struct SystemChecksSection: View {
    @EnvironmentObject private var model: AppModel

    private var groups: [CategoryChecks] {
        guard let status = model.status, model.daemonReachable else { return [] }
        let active = status.checks.filter { $0.feature == nil && $0.state != .disabled && $0.category != "DynDNS" }
        let ordered = ["macOS", "System"]
        let categories = ordered.filter { category in active.contains { $0.category == category } }
            + Array(Set(active.map(\.category)).subtracting(ordered)).sorted()
        return categories.map { category in
            CategoryChecks(id: category, checks: active.filter { $0.category == category })
        }
    }

    var body: some View {
        if !groups.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Systemchecks").font(.headline).padding(.horizontal, 4)
                ForEach(groups) { group in
                    ChecksPanel(title: group.id, checks: group.checks)
                }
            }
        }
    }
}

// MARK: - Settings

private struct CategoryChecks: Identifiable {
    let id: String
    let checks: [CheckResult]
}

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var usersText = ""
    @State private var endpoint = ""
    @State private var portText = ""
    @State private var dns = ""
    @State private var message: String?
    @State private var messageIsError = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageHeaderCard(symbol: AppPage.settings.symbol, title: AppPage.settings.title, subtitle: AppPage.settings.subtitle, tint: .accentColor)
                if model.state == nil {
                    GlassPanel {
                        Text("Zuerst „Einrichten“ wählen.")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    group("Benutzer") {
                        Text("Benutzer mit Zugriff auf SSH und Bildschirmfreigabe (kommagetrennt).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("z. B. alice, bob", text: $usersText)
                            .textFieldStyle(.roundedBorder)
                    }
                    group("WireGuard") {
                        labeled("Endpoint (manuell, optional)") {
                            TextField("Automatisch: öffentliche IP, sonst lokale IP", text: $endpoint)
                                .textFieldStyle(.roundedBorder)
                        }
                        labeled("UDP-Port") {
                            TextField("51820", text: $portText)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 120)
                        }
                        labeled("DNS für Clients (optional)") {
                            TextField("", text: $dns)
                                .textFieldStyle(.roundedBorder)
                        }
                        Text("Tunnel-Netz: \(model.state?.wireguard.address ?? "–") · Server-Public-Key: \(model.serverPublicKey)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        Text("Leer lassen für automatische Ermittlung: Die öffentliche IP wird regelmässig ermittelt und von aussen geprüft (dafür muss der UDP-Port im Router manuell freigegeben sein). Ist sie erreichbar, verwenden Client-Profile die öffentliche IP, sonst die lokale IP. Ist DynDNS aktiv (eigene Seite), hat der DynDNS-Hostname Vorrang. Aktuell: \(model.endpointDisplay). Änderungen an Port oder Endpoint gelten sofort; Client-Profile danach neu exportieren.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 10) {
                        Button("Übernehmen") { apply() }
                            .glassButton(prominent: true)
                        if let message {
                            Text(message)
                                .font(.callout)
                                .foregroundStyle(messageIsError ? .red : .secondary)
                        }
                    }
                    eventsSection
                }
            }
            .padding(20)
        }
        .onAppear { syncFromState() }
        .onChange(of: model.state) { _, _ in syncFromState() }
    }

    @ViewBuilder
    private var eventsSection: some View {
        if let status = model.status, model.daemonReachable, !status.recentEvents.isEmpty {
            GlassPanel {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Letzte Ereignisse").font(.headline)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(status.recentEvents.prefix(10)) { event in
                            HStack(alignment: .top, spacing: 8) {
                                Text(eventTimeFormatter.string(from: event.at))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Text(event.message)
                                    .font(.caption)
                                    .foregroundStyle(event.isError ? .red : .primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
        }
    }

    private func syncFromState() {
        guard let state = model.state else { return }
        usersText = state.users.joined(separator: ", ")
        endpoint = state.wireguard.endpoint
        portText = String(state.wireguard.listenPort)
        dns = state.wireguard.dns
    }

    private func apply() {
        if let error = model.applySettings(users: usersText, endpoint: endpoint, port: portText, dns: dns) {
            message = error
            messageIsError = true
        } else {
            message = "Gespeichert – der Dienst wendet die Änderungen an."
            messageIsError = false
        }
    }

    @ViewBuilder
    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.headline)
                content()
            }
        }
    }

    @ViewBuilder
    private func labeled<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            content()
        }
    }
}

private let eventTimeFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm:ss"
    return formatter
}()
