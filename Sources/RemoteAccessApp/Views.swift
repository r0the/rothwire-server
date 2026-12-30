import AppKit
import RemoteAccessCore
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

struct ContentView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        TabView {
            OverviewView()
                .tabItem { Label("Übersicht", systemImage: "checklist") }
            PeersView()
                .tabItem { Label("Peers", systemImage: "person.2") }
            SettingsView()
                .tabItem { Label("Einstellungen", systemImage: "gearshape") }
        }
        .padding(14)
        .frame(minWidth: 780, minHeight: 580)
    }
}

// MARK: - Overview

struct BannerView: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.12))
        .foregroundStyle(color)
        .cornerRadius(8)
    }
}

struct OverviewView: View {
    @EnvironmentObject private var model: AppModel

    private let categoryOrder = ["SSH", "VNC", "WireGuard", "macOS", "System"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if let error = model.stateError {
                    BannerView(text: error, color: .red)
                }
                if let error = model.saveError {
                    BannerView(text: "Speichern fehlgeschlagen: \(error)", color: .red)
                }
                if !model.daemonReachable {
                    BannerView(
                        text: "Hintergrunddienst nicht erreichbar. Bitte das Paket installieren bzw. remote-accessd starten. Erwartete Statusdatei: \(model.paths.statusFileURL.path)",
                        color: .orange
                    )
                }
                if let state = model.state {
                    featureCards(state: state)
                    checksSection
                } else {
                    setupPrompt
                }
            }
            .padding(.bottom, 8)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: model.menuBarSymbol)
                .font(.system(size: 34))
                .foregroundStyle(model.daemonReachable ? checkColor(model.overallState) : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Remote Access").font(.title2.bold())
                Text(model.headline).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if model.state != nil {
                Button {
                    model.triggerReconcile()
                } label: {
                    Label("Jetzt prüfen & reparieren", systemImage: "arrow.clockwise")
                }
                .controlSize(.large)
            }
        }
    }

    private var setupPrompt: some View {
        VStack(spacing: 12) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text("Remote-Zugang einrichten").font(.title3.bold())
            Text("Schaltet SSH, Bildschirmfreigabe (VNC) und den WireGuard-Tunnel ein. Die App legt die Schlüssel an, schreibt die Konfiguration und der Hintergrunddienst prüft und repariert laufend. Einzelne Features lassen sich danach jederzeit wieder abschalten.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520)
            Button("Einrichten") {
                model.setupAll()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity)
        .padding(28)
    }

    private func featureCards(state: DesiredState) -> some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            FeatureCard(feature: .ssh, subtitle: "Remote Login im LAN und über WireGuard, nur mit Schlüssel")
            FeatureCard(feature: .vnc, subtitle: "Bildschirmfreigabe im LAN und über WireGuard")
            FeatureCard(feature: .wireguard, subtitle: "Server-Tunnel; Peer-Profile im Reiter „Peers“")
        }
    }

    @ViewBuilder
    private var checksSection: some View {
        if let status = model.status, model.daemonReachable {
            let active = status.checks.filter { $0.state != .disabled }
            let known = categoryOrder.filter { category in active.contains { $0.category == category } }
            let extra = Array(Set(active.map(\.category)).subtracting(categoryOrder)).sorted()
            let categories = known + extra
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Checks").font(.headline)
                    Spacer()
                    Text("\(status.errorCount) Fehler · \(status.warningCount) Warnungen").font(.caption).foregroundStyle(.secondary)
                }
                if active.isEmpty {
                    Text("Noch keine Checks – sobald der Hintergrunddienst den Zustand gelesen hat, erscheinen sie hier.")
                        .foregroundStyle(.secondary)
                }
                ForEach(categories, id: \.self) { category in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(category).font(.subheadline.bold()).foregroundStyle(.secondary)
                        ForEach(active.filter { $0.category == category }) { check in
                            CheckRow(check: check)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
                }
                eventsSection(status)
            }
        } else if model.state != nil {
            Text("Noch keine Checks – sobald der Hintergrunddienst läuft, erscheinen sie hier.")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func eventsSection(_ status: StatusSnapshot) -> some View {
        if !status.recentEvents.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Letzte Ereignisse").font(.subheadline.bold()).foregroundStyle(.secondary)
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
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        }
    }
}

private let eventTimeFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm:ss"
    return formatter
}()

struct FeatureCard: View {
    @EnvironmentObject private var model: AppModel
    let feature: Feature
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: model.binding(for: feature)) {
                Text(feature.title).font(.headline)
            }
            .toggleStyle(.switch)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                if let check = model.featureChecks(feature).first {
                    Image(systemName: checkSymbol(check.state)).foregroundStyle(checkColor(check.state))
                }
                Text(featureStatusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var featureStatusText: String {
        let state = model.featureState(feature)
        if state == .disabled { return "aus" }
        let checks = model.featureChecks(feature)
        let errors = checks.filter { $0.state == .error }.count
        let warnings = checks.filter { $0.state == .warning }.count
        if errors > 0 { return "\(errors) Fehler" }
        if warnings > 0 { return "\(warnings) Warnungen" }
        if checks.isEmpty { return model.daemonReachable ? "OK" : "Status unbekannt" }
        return "OK"
    }
}

struct CheckRow: View {
    let check: CheckResult

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: checkSymbol(check.state))
                .foregroundStyle(checkColor(check.state))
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
        .padding(.vertical, 3)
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
                HStack(alignment: .top, spacing: 14) {
                    sidebar(state: state)
                    Divider()
                    if let peer = state.peers.first(where: { $0.id == selectedID }) {
                        PeerDetailView(peer: peer)
                    } else {
                        Text("Peer auswählen oder links einen neuen anlegen.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            } else {
                Text("Zuerst auf der Übersicht „Einrichten“ wählen.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: model.state?.peers.count) { _, _ in
            if let id = selectedID, !(model.state?.peers.contains { $0.id == id } ?? false) {
                selectedID = nil
            }
        }
    }

    private func sidebar(state: DesiredState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Peers").font(.headline)
            if state.wireguard.endpoint.isEmpty {
                Label("Endpoint fehlt noch – in den Einstellungen setzen, sonst enthalten Client-Profile nur den Platzhalter 192.0.2.1.", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            List(selection: $selectedID) {
                ForEach(state.peers) { peer in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(peer.name)
                        Text("\(peer.address)/32")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .tag(peer.id)
                }
            }
            .frame(minHeight: 280)
            HStack {
                TextField("Name (z. B. iPhone)", text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { addPeer() }
                Button("Hinzufügen") { addPeer() }
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let addError {
                Text(addError).font(.caption).foregroundStyle(.red)
            }
        }
        .frame(minWidth: 250, maxWidth: 290)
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
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 16) {
                    if let image = QRCode.image(from: conf) {
                        Image(nsImage: image)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 190, height: 190)
                            .padding(6)
                            .background(Color.white)
                            .cornerRadius(6)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(peer.name).font(.title3.bold())
                        Text("Tunnel-Adresse: \(peer.address)/32")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Text("Public Key: \(peer.publicKey)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        Text("Mit der offiziellen WireGuard-App per QR-Code importieren oder die .conf-Datei sichern.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Button {
                                copy(conf)
                            } label: {
                                Label(copied ? "Kopiert" : "Kopieren", systemImage: copied ? "checkmark" : "doc.on.doc")
                            }
                            Button {
                                save(conf)
                            } label: {
                                Label("Sichern…", systemImage: "square.and.arrow.down")
                            }
                            Button(role: .destructive) {
                                confirmDelete = true
                            } label: {
                                Label("Entfernen", systemImage: "trash")
                            }
                        }
                        if let savedMessage {
                            Text(savedMessage).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Text(conf)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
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
            VStack(alignment: .leading, spacing: 14) {
                if model.state == nil {
                    Text("Zuerst auf der Übersicht „Einrichten“ wählen.")
                        .foregroundStyle(.secondary)
                } else {
                    group("Benutzer") {
                        Text("Benutzer mit Zugriff auf SSH und Bildschirmfreigabe (kommagetrennt).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("z. B. wintermute, stefan", text: $usersText)
                            .textFieldStyle(.roundedBorder)
                    }
                    group("WireGuard") {
                        labeled("Endpoint (Hostname oder IP für Peer-Profile)") {
                            TextField("z. B. rocinante.example", text: $endpoint)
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
                        Text("Änderungen an Port oder Endpoint gelten sofort; Client-Profile danach neu exportieren.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 10) {
                        Button("Übernehmen") { apply() }
                            .buttonStyle(.borderedProminent)
                        if let message {
                            Text(message)
                                .font(.callout)
                                .foregroundStyle(messageIsError ? .red : .secondary)
                        }
                    }
                    group("Dateien") {
                        infoRow("Zustand", model.paths.stateFileURL.path)
                        infoRow("Status", model.paths.statusFileURL.path)
                        if let daemon = model.status?.daemon {
                            infoRow("Hintergrunddienst", "Version \(daemon.version), PID \(daemon.pid)")
                        }
                        infoRow("App", "Version \(remoteAccessVersion)")
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .onAppear { syncFromState() }
        .onChange(of: model.state) { _, _ in syncFromState() }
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
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
    }

    @ViewBuilder
    private func labeled<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            content()
        }
    }

    @ViewBuilder
    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label).font(.caption).foregroundStyle(.secondary).frame(width: 130, alignment: .leading)
            Text(value).font(.caption.monospaced()).textSelection(.enabled)
        }
    }
}
