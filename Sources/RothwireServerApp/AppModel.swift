import Foundation
import RothwireCore
import SwiftUI

private struct StatePollResult: Sendable {
    let state: DaemonAPIState?
    let errorMessage: String?
}

@MainActor
final class AppModel: ObservableObject {
    @Published var state: DesiredState?
    @Published var stateError: String?
    @Published var status: StatusSnapshot?
    @Published var saveError: String?
    @Published var language: AppLanguage

    let paths = RothwirePaths.default()
    private var timer: Timer?
    private var stateRevision: String?
    private var stateExists = false
    private var apiReachable = false
    private var stateRequestInFlight = false
    private var consecutiveAPIFailures = 0
    private var hasLoadedAPIState = false
    private var pendingCandidate: DesiredState?
    private var pendingFeatures: [Feature] = []
    private var toggleSaveInFlight = false

    private var apiClient: DaemonAPIClient { DaemonAPIClient() }
    private var statusStore: StatusStore { StatusStore(paths: paths) }

    init() {
        if let saved = UserDefaults.standard.string(forKey: "RothwireServerAppLanguage"),
           let savedLanguage = AppLanguage(rawValue: saved) {
            language = savedLanguage
        } else {
            language = .system
        }
        state = nil
        refreshStatus()
        loadStateFromDisk()
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshAll() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    var localizer: AppLocalizer {
        AppLocalizer(language: language)
    }

    func text(_ source: String, _ arguments: String...) -> String {
        localizer.text(source, arguments: arguments)
    }

    func localized(_ source: String) -> String {
        localizer.text(source)
    }

    func localizedCheck(_ check: CheckResult) -> CheckResult {
        localizer.check(check)
    }

    func setLanguage(_ language: AppLanguage) {
        self.language = language
        UserDefaults.standard.set(language.rawValue, forKey: "RothwireServerAppLanguage")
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

    var accessDenied: Bool {
        stateError?.hasPrefix("Zugriff verweigert:") == true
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
        if accessDenied { return text("Zugriff verweigert") }
        if stateError != nil { return text("Zustand fehlerhaft – Details unten") }
        if state == nil { return text("Noch nicht eingerichtet") }
        if !daemonReachable { return text("Hintergrunddienst nicht erreichbar") }
        guard let status else { return text("Status wird geladen …") }
        let age = max(0, Int(Date().timeIntervalSince(status.generatedAt)))
        let base: String
        switch status.overallState {
        case .error:
            base = text("%@ Fehler, %@ Warnungen", String(status.errorCount), String(status.warningCount))
        case .warning:
            base = text("%@ Warnungen", String(status.warningCount))
        case .info:
            base = text("Alles eingerichtet, mit Hinweisen")
        case .ok, .disabled:
            base = text("Alles OK")
        }
        return text("%@ – zuletzt geprüft vor %@ s", base, String(age))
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
        return "\(resolved.host):\(resolved.port) (\(resolved.source.localizedLabel(for: language)))"
    }

    // MARK: - Polling

    func refreshAll() {
        refreshStatus()
        loadStateFromDisk()
    }

    private func refreshStatus() {
        status = statusStore.load()
        // Deferred reconciles publish a new snapshot asynchronously. Keep the
        // optimistic preview until the snapshot has the saved state revision.
        guard !toggleSaveInFlight, pendingCandidate != nil else { return }
        guard let currentRevision = stateRevision, status?.stateRevision == currentRevision else { return }
        pendingCandidate = nil
        pendingFeatures.removeAll()
    }

    private func loadStateFromDisk() {
        guard !stateRequestInFlight else { return }
        stateRequestInFlight = true
        Task { @MainActor [weak self] in
            // Socket I/O must never run on the UI thread. A single slow daemon
            // tick therefore cannot freeze page navigation or cause a visible
            // API outage on every polling interval.
            let result = await Task.detached(priority: .utility) {
                do {
                    let state = try DaemonAPIClient().getState()
                    return StatePollResult(state: state, errorMessage: nil)
                } catch {
                    return StatePollResult(state: nil, errorMessage: error.localizedDescription)
                }
            }.value
            guard let self else { return }
            self.stateRequestInFlight = false
            self.applyStatePollResult(result)
        }
    }

    private func applyStatePollResult(_ result: StatePollResult) {
        guard let apiState = result.state else {
            consecutiveAPIFailures += 1
            // Keep the last known good state through short-lived socket
            // timeouts. Only repeated failures (or the initial connection)
            // should switch the UI to the unavailable state.
            if !hasLoadedAPIState || consecutiveAPIFailures >= 3 {
                apiReachable = false
                stateError = result.errorMessage
            }
            return
        }
        consecutiveAPIFailures = 0
        hasLoadedAPIState = true
        apiReachable = true
        // A polling response must not undo an optimistic toggle while its
        // compare-and-swap save is still running.
        guard !toggleSaveInFlight, pendingCandidate == nil else { return }
        state = apiState.state
        stateRevision = apiState.revision
        stateExists = apiState.exists
        stateError = apiState.error
    }

    @discardableResult
    private func saveCandidate(_ candidate: DesiredState) -> DaemonAPIState? {
        guard apiReachable else {
            saveError = "Daemon-API nicht verfügbar"
            return nil
        }
        do {
            let updated = try apiClient.setState(
                candidate,
                expectedRevision: stateRevision,
                createOnly: !stateExists
            )
            self.state = updated.state
            stateRevision = updated.revision
            stateExists = updated.exists
            saveError = nil
            refreshStatus()
            return updated
        } catch {
            saveError = error.localizedDescription
            loadStateFromDisk()
            return nil
        }
    }

    /// Saves toggle changes without blocking the switch. If another toggle
    /// arrives while a request is running, only the latest candidate is saved
    /// next, using the revision returned by the previous request.
    private func queueToggleSave(_ candidate: DesiredState) {
        pendingCandidate = candidate
        guard !toggleSaveInFlight else { return }
        toggleSaveInFlight = true
        performToggleSave(candidate)
    }

    private func performToggleSave(_ candidate: DesiredState) {
        guard apiReachable else {
            toggleSaveInFlight = false
            pendingCandidate = nil
            pendingFeatures.removeAll()
            saveError = "Daemon-API nicht verfügbar"
            loadStateFromDisk()
            return
        }
        let expectedRevision = stateRevision
        let createOnly = !stateExists
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .utility) {
                do {
                    let updated = try DaemonAPIClient().setState(
                        candidate,
                        expectedRevision: expectedRevision,
                        createOnly: createOnly,
                        deferReconcile: true
                    )
                    return StatePollResult(state: updated, errorMessage: nil)
                } catch {
                    return StatePollResult(state: nil, errorMessage: error.localizedDescription)
                }
            }.value
            guard let self else { return }
            self.toggleSaveInFlight = false
            guard let updated = result.state else {
                self.pendingCandidate = nil
                self.pendingFeatures.removeAll()
                self.saveError = result.errorMessage
                self.loadStateFromDisk()
                return
            }
            self.consecutiveAPIFailures = 0
            self.hasLoadedAPIState = true
            self.apiReachable = true
            self.stateRevision = updated.revision
            self.stateExists = updated.exists
            self.saveError = nil
            if let pending = self.pendingCandidate, pending != candidate {
                self.queueToggleSave(pending)
                return
            }
            if self.state != updated.state {
                self.state = updated.state
            }
            self.refreshStatus()
        }
    }

    @discardableResult
    func save() -> Bool {
        guard let state else {
            saveError = "Kein Zustand geladen."
            return false
        }
        return saveCandidate(state) != nil
    }

    // MARK: - Actions

    func setupAll() {
        if state == nil {
            guard apiReachable, !stateExists, stateError == nil else {
                saveError = "Der vorhandene Zustand konnte nicht sicher gelesen werden"
                return
            }
            let initial = DesiredState.initial(currentUser: NSUserName(), enableAll: true)
            _ = saveCandidate(initial)
            return
        }
        var candidate = state!
        candidate.features = FeatureFlags(ssh: true, vnc: true, wireguard: true, opencode: true)
        if candidate.users.isEmpty {
            candidate.users = [NSUserName()]
        }
        _ = saveCandidate(candidate)
    }

    func setFeature(_ feature: Feature, _ enabled: Bool) {
        guard var candidate = state else { return }
        candidate.features[feature] = enabled
        // Update the published state first so the switch responds immediately.
        state = candidate
        if !pendingFeatures.contains(feature) {
            pendingFeatures.append(feature)
        }
        queueToggleSave(candidate)
    }

    func setDynDNSEnabled(_ enabled: Bool) {
        guard var candidate = state else { return }
        candidate.dynDNS.enabled = enabled
        state = candidate
        queueToggleSave(candidate)
    }

    func binding(for feature: Feature) -> Binding<Bool> {
        Binding(
            get: { self.state?.features[feature] ?? false },
            set: { self.setFeature(feature, $0) }
        )
    }

    func featureChecks(_ feature: Feature) -> [CheckResult] {
        checksForDisplay(feature, includeDisabled: false)
    }

    func checksForPage(_ feature: Feature) -> [CheckResult] {
        checksForDisplay(feature, includeDisabled: true)
    }

    private func checksForDisplay(_ feature: Feature, includeDisabled: Bool) -> [CheckResult] {
        guard let status, daemonReachable else { return [] }
        // Per-client checks are shown on the clients page, not on the WireGuard page.
        var checks = status.checks.filter {
            $0.feature == feature && !$0.id.hasPrefix("wg.peer.")
        }
        let enabled = state?.features[feature] ?? false
        // Desired values always follow the current toggle synchronously.
        checks = CheckEvaluator.desiredFeatureState(
            checks: checks,
            feature: feature,
            enabled: enabled
        )
        if pendingFeatures.contains(feature), pendingCandidate != nil {
            // Actual values remain explicitly pending until the daemon's
            // revision-matched snapshot arrives.
            checks = CheckEvaluator.previewFeatureState(
                checks: checks,
                feature: feature,
                enabled: enabled
            )
        }
        if !includeDisabled {
            checks = checks.filter { $0.state != .disabled }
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
            refreshStatus()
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
        guard saveCandidate(state) != nil else {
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
        guard saveCandidate(state) != nil else {
            return saveError ?? "Speichern fehlgeschlagen."
        }
        return nil
    }

    func addPeer(name: String) -> String? {
        guard var current = state else { return "Zuerst einrichten." }
        do {
            _ = try current.addPeer(name: name)
            guard saveCandidate(current) != nil else {
                return saveError ?? "Speichern fehlgeschlagen."
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    @discardableResult
    func removePeer(_ peer: Peer) -> Bool {
        guard var current = state else { return false }
        current.removePeer(id: peer.id)
        return saveCandidate(current) != nil
    }

    func clientConf(for peer: Peer) -> String {
        guard let state else { return "" }
        return WireGuardConfig.renderClientConf(state, peer: peer, endpoint: resolvedEndpoint)
    }
}
