import Foundation

/// Main loop of `rothwire-serverd`: watches the desired state, reconciles system
/// settings, supervises the WireGuard tunnel and publishes a status snapshot.
public final class DaemonEngine {
    public let paths: RothwirePaths
    public let tools: ToolPaths
    private let stateStore: StateStore
    public let statusStore: StatusStore
    private let runner: CommandRunning
    private let reconciler: Reconciler
    private let evaluator: CheckEvaluator
    private let supervisor: WireGuardSupervisor
    private let endpointProbe: PublicEndpointProbe
    public let checkInterval: TimeInterval
    private let reconcileInterval: TimeInterval
    /// How often the public/local IP and the reachability are probed.
    public var endpointRefreshInterval: TimeInterval = 300
    /// Retry interval while public or local IP could not be determined.
    public var endpointRetryInterval: TimeInterval = 60
    /// Refresh interval for a successful DynDNS update.
    public var dynDNSRefreshInterval: TimeInterval = 1800
    /// Retry interval after a failed DynDNS update.
    public var dynDNSRetryInterval: TimeInterval = 300

    private let startedAt = Date()
    private var stateData: Data?
    private var stateModDate: Date?
    private var state: DesiredState?
    private var stateError: String?
    private var lastReconcileAt: Date?
    private var lastCheckAt: Date?
    private var currentChecks: [CheckResult] = []
    private var events: [Event] = []
    private var latestReconcile: ReconcileInfo?
    private var cachedChecks: [String: (Date, CheckResult)] = [:]
    private var lastRuntime: WireGuardRuntime?
    private struct ProbeOutcome {
        var local: (interface: String, address: String)?
        var publicIP: String?
        var reachable: Bool?
        var detail: String?
        var port: Int
        var generation: Int
    }

    private let probeLock = NSLock()
    private var probeInFlight = false
    private var pendingProbeOutcome: ProbeOutcome?
    private var probePublicIP: String?
    private var probeLocal: (interface: String, address: String)?
    private var probeReachable: Bool?
    private var probeDetail: String?
    private var probeCheckedAt: Date?
    private var probeCheckedPort: Int?
    private var probeNextDue: Date?
    private var probePort: Int?
    private var probeGeneration = 0
    private struct DynDNSOutcome {
        var ip: String
        var ok: Bool
        var message: String
    }
    private var dynDNSInFlight = false
    private var pendingDynDNSOutcome: DynDNSOutcome?
    private var dynDNSLastAttempt: Date?
    private var dynDNSLastSuccess: Date?
    private var dynDNSLastIP: String?
    private var dynDNSLastOK: Bool?
    private var dynDNSLastMessage: String?
    private var lastResolvedEndpoint: String?
    private var stopped = false
    private let stopLock = NSLock()
    private let engineLock = NSLock()

    public init(
        paths: RothwirePaths,
        tools: ToolPaths? = nil,
        runner: CommandRunning = ProcessCommandRunner(),
        checkInterval: TimeInterval = 5,
        reconcileInterval: TimeInterval = 30
    ) {
        self.paths = paths
        let resolvedTools = tools ?? ToolPaths(directory: paths.toolsDirectory)
        self.tools = resolvedTools
        self.stateStore = StateStore(paths: paths)
        self.statusStore = StatusStore(paths: paths)
        self.runner = runner
        self.reconciler = Reconciler(paths: paths, tools: resolvedTools)
        self.evaluator = CheckEvaluator(paths: paths, tools: resolvedTools)
        self.supervisor = WireGuardSupervisor(paths: paths, tools: resolvedTools, runner: runner)
        self.endpointProbe = PublicEndpointProbe(runner: runner)
        self.checkInterval = max(1, checkInterval)
        self.reconcileInterval = max(5, reconcileInterval)
    }

    public func run() {
        while !isStopRequested() {
            tick()
            Thread.sleep(forTimeInterval: 0.5)
        }
        _ = supervisor.stop(reason: "Dienst beendet")
    }

    public func requestStop() {
        stopLock.lock()
        stopped = true
        stopLock.unlock()
    }

    private func isStopRequested() -> Bool {
        stopLock.lock()
        defer { stopLock.unlock() }
        return stopped
    }

    /// One iteration of the daemon loop (also used by tests).
    public func tick(now: Date = Date()) {
        engineLock.lock()
        defer { engineLock.unlock() }
        tickLocked(now: now)
    }

    private func tickLocked(now: Date) {
        loadStateIfChanged(now: now)

        if let state {
            refreshEndpointIfDue(state: state, now: now)
            let resolved = WireGuardConfig.resolveEndpoint(
                settings: state.wireguard,
                info: currentEndpointInfo,
                dynDNS: state.dynDNS
            )
            let endpointKey = "\(resolved.host):\(resolved.port) (\(resolved.source.label))"
            if let lastResolvedEndpoint, lastResolvedEndpoint != endpointKey {
                addEvent("Peer-Endpoint: \(endpointKey)", now: now)
            }
            lastResolvedEndpoint = endpointKey

            refreshDynDNSIfDue(state: state, now: now)

            let wgOutcome = supervisor.tick(state: state)
            record(wgOutcome, now: now)

            let reconcileDue = lastReconcileAt == nil || now.timeIntervalSince(lastReconcileAt!) >= reconcileInterval
            if reconcileDue {
                let outcome = reconciler.reconcile(state: state, runner: runner)
                record(outcome, now: now)
                lastReconcileAt = now
                latestReconcile = ReconcileInfo(at: now, changes: outcome.changes, errors: outcome.errors)
                if !outcome.isEmpty {
                    lastCheckAt = nil
                }
            }
        }

        let checksDue = lastCheckAt == nil || now.timeIntervalSince(lastCheckAt!) >= checkInterval
        if checksDue {
            if let state {
                lastRuntime = supervisor.refreshRuntime()
                let fresh = evaluator.evaluate(
                    state: state,
                    runner: runner,
                    runtime: lastRuntime,
                    wireguardLastError: supervisor.lastError,
                    endpoint: currentEndpointInfo,
                    dyndns: currentDynDNSStatus(for: state),
                    isRoot: geteuid() == 0,
                    now: now
                )
                currentChecks = fresh.map { result in
                    if result.state == .disabled {
                        cachedChecks[result.id] = (now, result)
                        return result
                    }
                    let ttl = CheckEvaluator.cacheTTL(for: result.id)
                    if ttl > 0, let cached = cachedChecks[result.id],
                       cached.1.state != .disabled, now.timeIntervalSince(cached.0) < ttl {
                        return cached.1
                    }
                    cachedChecks[result.id] = (now, result)
                    return result
                }
            } else {
                currentChecks = []
                lastRuntime = nil
            }
            lastCheckAt = now
            writeStatus(now: now)
        }
    }

    // MARK: - Endpoint probe

    private var currentEndpointInfo: EndpointInfo? {
        guard probeCheckedAt != nil || probePublicIP != nil || probeLocal != nil else { return nil }
        return EndpointInfo(
            publicIP: probePublicIP,
            localIP: probeLocal?.address,
            interface: probeLocal?.interface,
            publicReachable: probeReachable,
            detail: probeDetail,
            checkedAt: probeCheckedAt,
            port: probeCheckedPort
        )
    }

    /// Probes public IP, local IP and reachability of the WireGuard port through
    /// the public IP. Runs only when WireGuard is enabled and the interval elapsed
    /// (or the UDP port changed). The probe itself runs on a background queue so
    /// status updates and checks never stall while curl/tcpdump are running.
    private func refreshEndpointIfDue(state: DesiredState, now: Date) {
        guard state.features.wireguard else {
            probeLock.lock()
            probeGeneration += 1
            pendingProbeOutcome = nil
            probeReachable = nil
            probeCheckedAt = nil
            probeCheckedPort = nil
            probeNextDue = nil
            probeLock.unlock()
            return
        }
        let port = state.wireguard.listenPort

        probeLock.lock()
        let portChanged = probePort != nil && probePort != port
        if portChanged {
            probeReachable = nil
            probeCheckedAt = nil
            probeCheckedPort = nil
            probeNextDue = nil
            probePort = port
        }
        // Apply a finished background probe only if it belongs to the current
        // port and generation.
        if let outcome = pendingProbeOutcome {
            pendingProbeOutcome = nil
            if outcome.generation == probeGeneration && outcome.port == port {
                probeLocal = outcome.local
                probePublicIP = outcome.publicIP
                probeReachable = outcome.reachable
                probeDetail = outcome.detail
                probeCheckedAt = now
                probeCheckedPort = outcome.port
                let succeeded = outcome.publicIP != nil && outcome.local != nil
                probeNextDue = now.addingTimeInterval(succeeded ? endpointRefreshInterval : endpointRetryInterval)
            } else {
                probeReachable = nil
                probeCheckedAt = nil
                probeCheckedPort = nil
            }
        }
        let due = !probeInFlight
            && (probeCheckedAt == nil || portChanged || (probeNextDue.map { now >= $0 } ?? true))
        var generation = probeGeneration
        if due {
            probeInFlight = true
            probePort = port
            probeGeneration += 1
            generation = probeGeneration
        }
        probeLock.unlock()
        guard due else { return }

        let probe = endpointProbe
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let local = probe.localIPv4()
            let publicIP = probe.publicIPv4()
            var reachable: Bool?
            var detail: String?
            if let publicIP, let local {
                let result = probe.probePublicReachability(
                    publicIP: publicIP,
                    port: port,
                    interface: local.interface,
                    localIP: local.address
                )
                reachable = result.reachable
                detail = result.detail
            } else if publicIP == nil {
                detail = "öffentliche IP nicht ermittelbar"
            } else {
                detail = "lokale IP nicht ermittelbar"
            }
            let outcome = ProbeOutcome(
                local: local,
                publicIP: publicIP,
                reachable: reachable,
                detail: detail,
                port: port,
                generation: generation
            )
            guard let self else { return }
            self.probeLock.lock()
            self.pendingProbeOutcome = outcome
            self.probeInFlight = false
            self.probeLock.unlock()
        }
    }

    private func currentDynDNSStatus(for state: DesiredState) -> DynDNSStatus? {
        guard state.dynDNS.enabled else { return nil }
        return DynDNSStatus(
            hostname: state.dynDNS.trimmedHostname,
            lastAttemptAt: dynDNSLastAttempt,
            lastSuccessAt: dynDNSLastSuccess,
            ip: dynDNSLastIP,
            ok: dynDNSLastOK,
            message: dynDNSLastMessage
        )
    }

    /// Updates the configured DynDNS hostname when the public IP changed, the
    /// refresh interval elapsed or the last attempt failed. Runs off the main loop.
    private func refreshDynDNSIfDue(state: DesiredState, now: Date) {
        let settings = state.dynDNS
        guard state.features.wireguard, settings.enabled, settings.validationError == nil else { return }
        guard let publicIP = probePublicIP else { return }

        var appliedOK: Bool?
        var appliedIP: String?
        var appliedMessage: String?
        var previousOK: Bool?
        var previousIP: String?

        probeLock.lock()
        if let outcome = pendingDynDNSOutcome {
            pendingDynDNSOutcome = nil
            previousOK = dynDNSLastOK
            previousIP = dynDNSLastIP
            dynDNSLastAttempt = now
            dynDNSLastOK = outcome.ok
            dynDNSLastMessage = outcome.message
            dynDNSLastIP = outcome.ip
            if outcome.ok { dynDNSLastSuccess = now }
            appliedOK = outcome.ok
            appliedIP = outcome.ip
            appliedMessage = outcome.message
        }
        let due: Bool
        if dynDNSInFlight {
            due = false
        } else if let lastAttempt = dynDNSLastAttempt {
            if dynDNSLastIP != publicIP {
                due = true
            } else {
                let interval = dynDNSLastOK == false ? dynDNSRetryInterval : dynDNSRefreshInterval
                due = now.timeIntervalSince(lastAttempt) >= interval
            }
        } else {
            due = true
        }
        if due { dynDNSInFlight = true }
        probeLock.unlock()

        if let appliedOK {
            if appliedOK {
                if previousOK != true || previousIP != appliedIP {
                    addEvent("DynDNS aktualisiert: \(settings.trimmedHostname) → \(appliedIP ?? "?")", now: now)
                }
            } else if previousOK != false || previousIP != appliedIP {
                addEvent("DynDNS-Update fehlgeschlagen: \(appliedMessage ?? "unbekannter Fehler")", now: now, isError: true)
            }
        }
        guard due else { return }

        let updater = DynDNSUpdater(runner: runner)
        let settingsCopy = settings
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = updater.update(settings: settingsCopy, ip: publicIP)
            let outcome = DynDNSOutcome(ip: publicIP, ok: result.ok, message: result.message)
            guard let self else { return }
            self.probeLock.lock()
            self.pendingDynDNSOutcome = outcome
            self.dynDNSInFlight = false
            self.probeLock.unlock()
        }
    }

    // MARK: - Daemon API

    /// Reads the atomically written state file without waiting for a running
    /// engine tick. Polling clients must remain responsive while checks or
    /// reconciles are executing; writes still use the engine lock below.
    public func apiGetState() -> DaemonAPIState {
        let url = paths.stateFileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            return DaemonAPIState(state: nil, revision: nil, exists: false)
        }
        do {
            let data = try Data(contentsOf: url)
            let decoded = try StateStore.decode(data)
            let valid = try decoded.validated()
            return DaemonAPIState(
                state: valid,
                revision: StateStore.revision(for: data),
                exists: true
            )
        } catch {
            return DaemonAPIState(
                state: nil,
                revision: nil,
                exists: true,
                error: error.localizedDescription
            )
        }
    }

    /// Used while holding engineLock for compare-and-swap writes.
    private func apiGetStateLocked() -> DaemonAPIState {
        loadStateIfChanged(now: Date())
        let exists = FileManager.default.fileExists(atPath: paths.stateFileURL.path)
        let revision = stateData.map { StateStore.revision(for: $0) }
        return DaemonAPIState(state: state, revision: revision, exists: exists, error: stateError)
    }

    @discardableResult
    public func apiSetState(
        _ candidate: DesiredState,
        expectedRevision: String?,
        createOnly: Bool,
        deferReconcile: Bool = false
    ) throws -> DaemonAPIState {
        engineLock.lock()
        defer { engineLock.unlock() }
        guard !isStopRequested() else {
            throw DaemonAPIError.unavailable("Der Dienst wird beendet")
        }
        let current = apiGetStateLocked()
        if createOnly {
            guard !current.exists else {
                throw DaemonAPIError.conflict("Der Zustand existiert bereits")
            }
        } else {
            guard current.exists, current.revision == expectedRevision else {
                throw DaemonAPIError.conflict("Der Zustand wurde zwischenzeitlich geändert")
            }
        }
        let valid: DesiredState
        do {
            valid = try candidate.validated()
        } catch {
            throw DaemonAPIError.validationFailed(error.localizedDescription)
        }
        let data = try StateStore.encode(valid)
        try stateStore.save(valid)
        state = valid
        stateData = data
        stateModDate = (try? FileManager.default.attributesOfItem(atPath: paths.stateFileURL.path))?[.modificationDate] as? Date
        stateError = nil
        lastReconcileAt = nil
        lastCheckAt = nil
        cachedChecks.removeAll()
        addEvent("Zustand über API aktualisiert", now: Date())
        if deferReconcile {
            // The state is already durable. Run the expensive reconcile and
            // checks in the background so this API response cannot time out.
            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.tick()
            }
        } else {
            // Preserve the synchronous behavior for CLI and existing clients.
            tickLocked(now: Date())
        }
        return DaemonAPIState(
            state: valid,
            revision: StateStore.revision(for: data),
            exists: true
        )
    }

    public func apiReconcile() {
        engineLock.lock()
        lastReconcileAt = nil
        lastCheckAt = nil
        engineLock.unlock()
        tick()
    }

    public func apiHandle(_ request: DaemonAPIRequest) -> DaemonAPIResponse {
        guard request.version == 1 else {
            return apiFailure(.invalidRequest("Unbekannte Protokollversion"))
        }
        do {
            switch request.operation {
            case .ping:
                return DaemonAPIResponse(ok: true)
            case .getState:
                return DaemonAPIResponse(ok: true, state: apiGetState())
            case .setState, .setStateDeferred:
                guard let candidate = request.state else {
                    throw DaemonAPIError.invalidRequest("State fehlt")
                }
                let updated = try apiSetState(
                    candidate,
                    expectedRevision: request.expectedRevision,
                    createOnly: request.createOnly,
                    deferReconcile: request.operation == .setStateDeferred
                )
                return DaemonAPIResponse(ok: true, state: updated)
            case .reconcile:
                apiReconcile()
                return DaemonAPIResponse(ok: true)
            }
        } catch let error as DaemonAPIError {
            return apiFailure(error)
        } catch {
            return apiFailure(.ioError(error.localizedDescription))
        }
    }

    private func apiFailure(_ error: DaemonAPIError) -> DaemonAPIResponse {
        DaemonAPIResponse(
            ok: false,
            errorCode: error.code,
            error: error.errorDescription
        )
    }

    // MARK: - State loading

    private func loadStateIfChanged(now: Date) {
        let fm = FileManager.default
        let url = paths.stateFileURL
        guard fm.fileExists(atPath: url.path) else {
            let hadState = state != nil || stateData != nil || stateError != nil
            if hadState {
                let previous = state
                state = nil
                stateData = nil
                stateModDate = nil
                stateError = nil
                lastReconcileAt = nil
                lastCheckAt = nil
                cachedChecks.removeAll()
                addEvent("Zustandsdatei entfernt – alle Features deaktiviert", now: now)
                applyDisabledState(now: now, previous: previous)
            }
            return
        }
        let modDate = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        do {
            let data = try Data(contentsOf: url)
            let isNew = data != stateData || modDate != stateModDate
            guard isNew else { return }
            stateData = data
            stateModDate = modDate
            do {
                let decoded = try StateStore.decode(data)
                let valid = try decoded.validated()
                state = valid
                stateError = nil
                lastReconcileAt = nil
                lastCheckAt = nil
                cachedChecks.removeAll()
                addEvent("Zustand geladen (SSH \(onOff(valid.features.ssh)), VNC \(onOff(valid.features.vnc)), WireGuard \(onOff(valid.features.wireguard)))", now: now)
            } catch {
                let previous = state
                state = nil
                stateError = error.localizedDescription
                addEvent("Zustand ungültig – alle Features deaktiviert: \(error.localizedDescription)", now: now, isError: true)
                applyDisabledState(now: now, previous: previous)
            }
        } catch {
            // A temporary read/permission error is reported without discarding
            // the last known good state. A confirmed missing file is handled above.
            stateError = "Zustandsdatei nicht lesbar: \(error.localizedDescription)"
            addEvent(stateError!, now: now, isError: true)
        }
    }

    /// Applies an explicit all-off state when the desired state cannot be used.
    private func applyDisabledState(now: Date, previous: DesiredState?) {
        var disabled = previous ?? DesiredState(
            features: FeatureFlags(),
            users: [],
            wireguard: WireGuardSettings(privateKey: ""),
            peers: []
        )
        disabled.features = FeatureFlags()
        disabled.dynDNS.enabled = false

        let wireGuardOutcome = supervisor.tick(state: disabled)
        record(wireGuardOutcome, now: now)
        let outcome = reconciler.reconcile(state: disabled, runner: runner)
        record(outcome, now: now)
        lastReconcileAt = now
        latestReconcile = ReconcileInfo(
            at: now,
            changes: wireGuardOutcome.changes + outcome.changes,
            errors: wireGuardOutcome.errors + outcome.errors
        )
        lastRuntime = supervisor.refreshRuntime()
        currentChecks = evaluator.evaluate(
            state: disabled,
            runner: runner,
            runtime: lastRuntime,
            wireguardLastError: supervisor.lastError,
            endpoint: nil,
            dyndns: nil,
            isRoot: geteuid() == 0,
            now: now
        )
        lastCheckAt = now
        lastResolvedEndpoint = nil
        cachedChecks.removeAll()
        writeStatus(now: now)
    }

    private func onOff(_ value: Bool) -> String { value ? "an" : "aus" }

    // MARK: - Events and status

    private func record(_ outcome: ReconcileOutcome, now: Date) {
        for change in outcome.changes {
            addEvent(change, now: now)
        }
        for error in outcome.errors {
            addEvent(error, now: now, isError: true)
        }
    }

    private func addEvent(_ message: String, now: Date = Date(), isError: Bool = false) {
        if let last = events.last, last.message == message, now.timeIntervalSince(last.at) < 20 {
            return
        }
        events.append(Event(at: now, message: message, isError: isError))
        if events.count > 100 {
            events.removeFirst(events.count - 100)
        }
    }

    private func writeStatus(now: Date) {
        let snapshot = StatusSnapshot(
            generatedAt: now,
            daemon: DaemonInfo(
                version: rothwireVersion,
                pid: getpid(),
                startedAt: startedAt,
                checkInterval: checkInterval
            ),
            stateLoaded: state != nil,
            stateError: stateError,
            checks: currentChecks,
            recentEvents: Array(events.suffix(25).reversed()),
            latestReconcile: latestReconcile,
            wireguard: lastRuntime,
            endpoint: state == nil ? nil : currentEndpointInfo,
            dyndns: state.map { currentDynDNSStatus(for: $0) } ?? nil,
            stateRevision: stateData.map { StateStore.revision(for: $0) }
        )
        do {
            try statusStore.save(snapshot)
        } catch {
            let message = AppLocalizer(language: .english).text(error.localizedDescription)
            fputs("rothwire-serverd: could not write status: \(message)\n", stderr)
        }
    }
}

public extension CheckEvaluator {
    /// Checks that are expensive (e.g. `system_profiler`) are re-run less often.
    static func cacheTTL(for checkID: String) -> TimeInterval {
        checkID == "vnc.display" ? 120 : 0
    }
}
