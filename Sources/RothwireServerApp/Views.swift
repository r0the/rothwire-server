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
    case ssh
    case vnc
    case wireguard
    case peers
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ssh: return "SSH"
        case .vnc: return "VNC"
        case .wireguard: return "WireGuard"
        case .peers: return "Peers"
        case .settings: return "Einstellungen"
        }
    }

    var symbol: String {
        switch self {
        case .ssh: return "terminal"
        case .vnc: return "display"
        case .wireguard: return "lock.shield"
        case .peers: return "person.2"
        case .settings: return "gearshape"
        }
    }

    var subtitle: String {
        switch self {
        case .ssh: return "Remote Login im LAN und über WireGuard, nur mit Schlüssel."
        case .vnc: return "Bildschirmfreigabe im LAN und über WireGuard."
        case .wireguard: return "Server-Tunnel und Peer-Profile."
        case .peers: return "Geräte anlegen und Profile als QR-Code oder .conf exportieren."
        case .settings: return "Benutzer, WireGuard-Einstellungen, Dateien und Systemchecks."
        }
    }

    var feature: Feature? {
        switch self {
        case .ssh: return .ssh
        case .vnc: return .vnc
        case .wireguard: return .wireguard
        case .peers, .settings: return nil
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
                    SetupView()
                } else {
                    switch selection {
                    case .ssh:
                        FeaturePageView(page: .ssh, feature: .ssh)
                    case .vnc:
                        FeaturePageView(page: .vnc, feature: .vnc)
                    case .wireguard:
                        FeaturePageView(page: .wireguard, feature: .wireguard)
                    case .peers:
                        PeersView()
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
                    .frame(maxWidth: .infinity)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .glassButton(prominent: true)
            .disabled(model.state == nil)
        }
    }

    private func sidebarStatus(for page: AppPage) -> CheckState? {
        guard model.state != nil, let feature = page.feature else { return nil }
        guard model.state?.features[feature] == true else { return .disabled }
        guard model.daemonReachable else { return .warning }
        return model.featureChecks(feature).map(\.state).max() ?? .ok
    }
}

struct SidebarItem: View {
    let page: AppPage
    let selected: Bool
    let status: CheckState?
    let action: () -> Void

    var body: some View {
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
                        .fill(selected ? Color.white.opacity(0.9) : checkColor(status))
                        .frame(width: 8, height: 8)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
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
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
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
                    Text("Schaltet SSH, Bildschirmfreigabe (VNC) und den WireGuard-Tunnel ein. Die App legt die Schlüssel an, schreibt die Konfiguration und der Hintergrunddienst prüft und repariert laufend. Einzelne Features lassen sich danach jederzeit wieder abschalten.")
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

// MARK: - Feature pages

struct FeaturePageView: View {
    @EnvironmentObject private var model: AppModel
    let page: AppPage
    let feature: Feature

    private var enabled: Bool { model.state?.features[feature] ?? false }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerCard
                if !enabled {
                    GlassPanel {
                        Label("Dieses Feature ist aus. Es wird nicht geprüft oder repariert.", systemImage: "power")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                checksContent
                if feature == .wireguard, let state = model.state {
                    wireguardInfoCard(state: state)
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
                    Text(enabled ? summaryText : "aus")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(enabled ? summaryColor : .secondary)
                }
            }
        }
    }

    private var pageChecks: [CheckResult] {
        guard let status = model.status, model.daemonReachable else { return [] }
        let checks = status.checks.filter { $0.feature == feature }
        return enabled ? checks.filter { $0.state != .disabled } : checks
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
                InfoRow(label: "Endpoint für Peers", value: model.endpointDisplay)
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

// MARK: - Peers

struct PeersView: View {
    @EnvironmentObject private var model: AppModel
    @State private var newName = ""
    @State private var selectedID: UUID?
    @State private var addError: String?

    var body: some View {
        Group {
            if let state = model.state {
                VStack(alignment: .leading, spacing: 16) {
                    PageHeaderCard(symbol: AppPage.peers.symbol, title: AppPage.peers.title, subtitle: AppPage.peers.subtitle, tint: .accentColor)
                    HStack(alignment: .top, spacing: 16) {
                        peerListPanel(state: state)
                            .frame(width: 260)
                        Group {
                            if let peer = state.peers.first(where: { $0.id == selectedID }) {
                                PeerDetailView(peer: peer)
                            } else {
                                GlassPanel(padding: 24) {
                                    VStack(spacing: 10) {
                                        Image(systemName: "person.crop.circle.badge.plus")
                                            .font(.system(size: 34))
                                            .foregroundStyle(.secondary)
                                        Text("Peer auswählen oder links einen neuen anlegen.")
                                            .foregroundStyle(.secondary)
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .padding(20)
            } else {
                SetupView()
            }
        }
        .onChange(of: model.state?.peers.count) { _, _ in
            if let id = selectedID, !(model.state?.peers.contains { $0.id == id } ?? false) {
                selectedID = nil
            }
        }
    }

    private func peerListPanel(state: DesiredState) -> some View {
        GlassPanel(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Geräte").font(.headline)
                    Spacer()
                    Text("\(state.peers.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if state.wireguard.endpoint.isEmpty, let resolved = model.resolvedEndpoint {
                    switch resolved.source {
                    case .publicIP:
                        Label(
                            "Profile verwenden die öffentliche IP \(resolved.host):\(resolved.port).",
                            systemImage: "globe"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    case .localIP:
                        Label(
                            "Öffentliche IP nicht erreichbar – Profile verwenden die lokale IP \(resolved.host):\(resolved.port). Im Router UDP \(resolved.port) auf diese Adresse weiterleiten und erneut prüfen.",
                            systemImage: "exclamationmark.triangle"
                        )
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    case .wireguardIP:
                        Label(
                            "Weder öffentliche noch lokale IP ermittelbar – Profile verwenden die WireGuard-IP \(resolved.host):\(resolved.port).",
                            systemImage: "exclamationmark.triangle"
                        )
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    case .manual:
                        EmptyView()
                    }
                }
                if state.peers.isEmpty {
                    Text("Noch keine Peers angelegt.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(state.peers) { peer in
                                Button {
                                    selectedID = peer.id
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "laptopcomputer")
                                            .font(.system(size: 14))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 20)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(peer.name)
                                                .font(.callout.weight(.medium))
                                                .foregroundStyle(.primary)
                                            Text("\(peer.address)/32")
                                                .font(.caption.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer(minLength: 0)
                                        if selectedID == peer.id {
                                            Image(systemName: "chevron.right")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background {
                                        if selectedID == peer.id {
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(Color.accentColor.opacity(0.22))
                                        }
                                    }
                                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 300)
                }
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

struct PeerDetailView: View {
    @EnvironmentObject private var model: AppModel
    let peer: Peer
    @State private var copied = false
    @State private var savedMessage: String?
    @State private var confirmDelete = false

    var body: some View {
        let conf = model.clientConf(for: peer)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GlassPanel {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .top, spacing: 16) {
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
                            VStack(alignment: .leading, spacing: 7) {
                                Text(peer.name).font(.title2.bold())
                                Text("Tunnel-Adresse: \(peer.address)/32")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                Text("Public Key: \(peer.publicKey)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                Text("Mit der offiziellen WireGuard-App per QR-Code importieren oder die .conf-Datei sichern.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        HStack(spacing: 8) {
                            Button {
                                copy(conf)
                            } label: {
                                Label(copied ? "Kopiert" : "Kopieren", systemImage: copied ? "checkmark" : "doc.on.doc")
                            }
                            .glassButton()
                            Button {
                                save(conf)
                            } label: {
                                Label("Sichern…", systemImage: "square.and.arrow.down")
                            }
                            .glassButton()
                            Button(role: .destructive) {
                                confirmDelete = true
                            } label: {
                                Label("Entfernen", systemImage: "trash")
                            }
                            .glassButton()
                            .tint(.red)
                        }
                        if let savedMessage {
                            Text(savedMessage).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                GlassPanel {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Konfiguration").font(.headline)
                        Text(conf)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.primary.opacity(0.06))
                            )
                    }
                }
            }
        }
        .confirmationDialog("Peer „\(peer.name)“ entfernen?", isPresented: $confirmDelete) {
            Button("Entfernen", role: .destructive) { model.removePeer(peer) }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Der Zugang für dieses Gerät wird ungültig.")
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
    }

    private func save(_ text: String) {
        let panel = NSSavePanel()
        panel.title = "WireGuard-Konfiguration sichern"
        panel.nameFieldStringValue = "\(peer.slug).conf"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                savedMessage = "Gesichert: \(url.path)"
            } catch {
                savedMessage = "Fehler: \(error.localizedDescription)"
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
                        Text("Leer lassen für automatische Ermittlung: Die öffentliche IP wird regelmässig ermittelt und von aussen geprüft (dafür muss der UDP-Port im Router manuell freigegeben sein). Ist sie erreichbar, verwenden Peer-Profile die öffentliche IP, sonst die lokale IP. Aktuell: \(model.endpointDisplay). Änderungen an Port oder Endpoint gelten sofort; Client-Profile danach neu exportieren.")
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
                    systemChecksSection
                    group("Dateien") {
                        InfoRow(label: "Zustand", value: model.paths.stateFileURL.path)
                        InfoRow(label: "Status", value: model.paths.statusFileURL.path)
                        if let daemon = model.status?.daemon {
                            InfoRow(label: "Hintergrunddienst", value: "Version \(daemon.version), PID \(daemon.pid)")
                        }
                        InfoRow(label: "App", value: "Version \(rothwireVersion)")
                    }
                    eventsSection
                }
            }
            .padding(20)
        }
        .onAppear { syncFromState() }
        .onChange(of: model.state) { _, _ in syncFromState() }
    }

    private var systemCheckGroups: [CategoryChecks] {
        guard let status = model.status, model.daemonReachable else { return [] }
        let active = status.checks.filter { $0.feature == nil && $0.state != .disabled }
        let ordered = ["macOS", "System"]
        let categories = ordered.filter { category in active.contains { $0.category == category } }
            + Array(Set(active.map(\.category)).subtracting(ordered)).sorted()
        return categories.map { category in
            CategoryChecks(id: category, checks: active.filter { $0.category == category })
        }
    }

    @ViewBuilder
    private var systemChecksSection: some View {
        if !systemCheckGroups.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Systemchecks").font(.headline).padding(.horizontal, 4)
                ForEach(systemCheckGroups) { group in
                    ChecksPanel(title: group.id, checks: group.checks)
                }
            }
        }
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
