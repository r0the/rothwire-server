import Foundation
import RothwireCore
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    @Published var state: DesiredState?
    @Published var stateError: String?
    @Published var status: StatusSnapshot?
    @Published var saveError: String?

    let paths = RothwirePaths.default()
    private var timer: Timer?
    private var stateRevision: String?
    private var stateExists = false
    private var apiReachable = false

    private var apiClient: DaemonAPIClient { DaemonAPIClient() }
    private var statusStore: StatusStore { StatusStore(paths: paths) }

    init() {
        state = nil
        refreshStatus()
        loadStateFromDisk()
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshAll() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    // MARK: - Derived state

    var daemonReachable: Bool {
        guard apiReachable, let status else { return false }
        let allowance = max(20, status.daemon.checkInterval * 3)
        return Date().timeIntervalSince(status.generatedAt) < allowance
    }

    var overallState: CheckState {
        guard daemonReachable, let status else { return .warning }
        return status.overallState
    }

    var menuBarSymbol: String {
        if !daemonReachable { return "questionmark.circle" }
        switch overallState {
        case .error: return "exclamationmark.triangle.fill"
        case .warning: return "exclamationmark.circle"
        case .info, .ok, .disabled: return "checkmark.shield"
        }
    }

    var headline: String {
        if stateError != nil { return "Zustand fehlerhaft – Details unten" }
        if state == nil { return "Noch nicht eingerichtet" }
        if !daemonReachable { return "Hintergrunddienst nicht erreichbar" }
        guard let status else { return "Status wird geladen …" }
        let age = max(0, Int(Date().timeIntervalSince(status.generatedAt)))
        let base: String
        switch status.overallState {
        case .error: base = "\(status.errorCount) Fehler, \(status.warningCount) Warnungen"
        case .warning: base = "\(status.warningCount) Warnungen"
        case .info: base = "Alles eingerichtet, mit Hinweisen"
        case .ok, .disabled: base = "Alles OK"
        }
        return "\(base) – zuletzt geprüft vor \(age) s"
    }

    var serverPublicKey: String {
        guard let key = state?.wireguard.privateKey else { return "–" }
        return WireGuardKey.publicKey(fromPrivateKey: key) ?? "–"
    }

    /// Endpoint used in peer profiles: manual, public IP (when reachable) or local IP.
    var resolvedEndpoint: ResolvedEndpoint? {
        guard let state else { return nil }
        return WireGuardConfig.resolveEndpoint(
            settings: state.wireguard,
            info: status?.endpoint,
            dynDNS: state.dynDNS
        )
    }

    var endpointDisplay: String {
        guard let resolved = resolvedEndpoint else { return "–" }
        return "\(resolved.host):\(resolved.port) (\(resolved.source.label))"
    }

    // MARK: - Polling

    func refreshAll() {
        refreshStatus()
        loadStateFromDisk()
    }

    private func refreshStatus() {
        status = statusStore.load()
    }

    private func loadStateFromDisk() {
        do {
            let result = try apiClient.getState()
            state = result.state
            stateRevision = result.revision
            stateExists = result.exists
            apiReachable = true
            stateError = result.error
        } catch {
            apiReachable = false
            stateError = error.localizedDescription
        }
    }

    @discardableResult
    func save() -> Bool {
        guard let state, apiReachable else {
            saveError = "Daemon-API nicht verfügbar"
            return false
        }
        do {
            let updated = try apiClient.setState(
                state,
                expectedRevision: stateRevision,
                createOnly: !stateExists
            )
            self.state = updated.state
            stateRevision = updated.revision
            stateExists = updated.exists
            saveError = nil
            return true
        } catch {
            saveError = error.localizedDescription
            return false
        }
    }

    // MARK: - Actions

    func setupAll() {
        if state == nil {
            guard apiReachable, !stateExists, stateError == nil else {
                saveError = "Der vorhandene Zustand konnte nicht sicher gelesen werden"
                return
            }
            state = DesiredState.initial(currentUser: NSUserName(), enableAll: true)
        } else {
            state?.features = FeatureFlags(ssh: true, vnc: true, wireguard: true, opencode: true)
        }
        if state?.users.isEmpty == true {
            state?.users = [NSUserName()]
        }
        save()
    }

    func setFeature(_ feature: Feature, _ enabled: Bool) {
        state?.features[feature] = enabled
        save()
    }

    func binding(for feature: Feature) -> Binding<Bool> {
        Binding(
            get: { self.state?.features[feature] ?? false },
            set: { self.setFeature(feature, $0) }
        )
    }

    func featureChecks(_ feature: Feature) -> [CheckResult] {
        guard let status, daemonReachable else { return [] }
        let checks = status.checks(for: feature)
        // Per-client checks are shown on the clients page, not on the WireGuard page.
        if feature == .wireguard {
            return checks.filter { !$0.id.hasPrefix("wg.peer.") }
        }
        return checks
    }

    func peerCheck(for peer: Peer) -> CheckResult? {
        guard let status, daemonReachable else { return nil }
        return status.check(id: "wg.peer.\(peer.id.uuidString)")
    }

    var dyndnsEnabled: Bool {
        state?.dynDNS.enabled ?? false
    }

    var dyndnsChecks: [CheckResult] {
        guard let status, daemonReachable else { return [] }
        return status.checks.filter { $0.category == "DynDNS" && $0.state != .disabled }
    }

    // MARK: - OpenCode

    var opencodeServiceURL: String {
        OpenCode.defaultURLString
    }

    var opencodeLaunchAgentPath: String {
        OpenCode.launchAgentURL(home: paths.userHomeDirectory).path
    }

    func featureState(_ feature: Feature) -> CheckState {
        guard let state else { return .disabled }
        let enabled = state.features[feature]
        // SSH and VNC also verify that their services and ports are off.
        guard enabled || feature == .ssh || feature == .vnc else { return .disabled }
        guard daemonReachable else { return .warning }
        let checks = featureChecks(feature)
        return checks.map(\.state).max() ?? .disabled
    }

    /// Asks the daemon to re-run checks and repairs immediately.
    func triggerReconcile() {
        guard state != nil else { return }
        do {
            try apiClient.reconcile()
            apiReachable = true
            saveError = nil
        } catch {
            apiReachable = false
            saveError = error.localizedDescription
        }
    }

    func applySettings(users: String, endpoint: String, port: String, dns: String) -> String? {
        guard var state else { return "Kein Zustand geladen." }
        let parsedUsers = DesiredState.sanitizedUsers(users.split(separator: ",").map { String($0) })
        guard !parsedUsers.isEmpty else { return "Mindestens einen gültigen Benutzernamen angeben." }
        guard let portNumber = Int(port.trimmingCharacters(in: .whitespaces)), (1...65535).contains(portNumber) else {
            return "Ungültiger UDP-Port (1–65535)."
        }
        let trimmedEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedEndpoint.isEmpty && !WireGuardConfig.isValidEndpointHost(trimmedEndpoint) {
            return "Ungültiger Endpoint: nur Hostname oder IP, ohne Port und Schema."
        }
        state.users = parsedUsers
        state.wireguard.endpoint = trimmedEndpoint
        state.wireguard.listenPort = portNumber
        state.wireguard.dns = dns.trimmingCharacters(in: .whitespacesAndNewlines)
        self.state = state
        guard save() else {
            return saveError ?? "Speichern fehlgeschlagen."
        }
        return nil
    }

    func applyDynDNS(
        enabled: Bool,
        updateURL: String,
        username: String,
        password: String,
        hostname: String
    ) -> String? {
        guard var state else { return "Kein Zustand geladen." }
        let dynDNS = DynDNSSettings(
            enabled: enabled,
            updateURL: updateURL.trimmingCharacters(in: .whitespacesAndNewlines),
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password,
            hostname: hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        if let problem = dynDNS.validationError {
            return "DynDNS: \(problem)"
        }
        state.dynDNS = dynDNS
        self.state = state
        guard save() else {
            return saveError ?? "Speichern fehlgeschlagen."
        }
        return nil
    }

    func addPeer(name: String) -> String? {
        guard var current = state else { return "Zuerst einrichten." }
        do {
            let peer = try current.addPeer(name: name)
            state = current
            guard save() else { return saveError ?? "Speichern fehlgeschlagen." }
            _ = peer
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func removePeer(_ peer: Peer) {
        state?.removePeer(id: peer.id)
        save()
    }

    func clientConf(for peer: Peer) -> String {
        guard let state else { return "" }
        return WireGuardConfig.renderClientConf(state, peer: peer, endpoint: resolvedEndpoint)
    }
}
