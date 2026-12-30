import Foundation

/// Main loop of `rothwire-serverd`: watches the desired state, reconciles system
/// settings, supervises the WireGuard tunnel and publishes a status snapshot.
public final class DaemonEngine {
    public let paths: RothwirePaths
    public let tools: ToolPaths
    public let stateStore: StateStore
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
    private var probePublicIP: String?
    private var probeLocal: (interface: String, address: String)?
    private var probeReachable: Bool?
    private var probeDetail: String?
    private var probeCheckedAt: Date?
    private var probeNextDue: Date?
    private var probePort: Int?
    private var lastResolvedEndpoint: String?
    private var stopped = false
    private let stopLock = NSLock()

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
        loadStateIfChanged(now: now)

        if let state {
            refreshEndpointIfDue(state: state, now: now)
            let resolved = WireGuardConfig.resolveEndpoint(settings: state.wireguard, info: currentEndpointInfo)
            let endpointKey = "\(resolved.host):\(resolved.port) (\(resolved.source.label))"
            if let lastResolvedEndpoint, lastResolvedEndpoint != endpointKey {
                addEvent("Peer-Endpoint: \(endpointKey)", now: now)
            }
            lastResolvedEndpoint = endpointKey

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
            checkedAt: probeCheckedAt
        )
    }

    /// Probes public IP, local IP and reachability of the WireGuard port through
    /// the public IP. Runs only when WireGuard is enabled and the interval elapsed
    /// (or the UDP port changed).
    private func refreshEndpointIfDue(state: DesiredState, now: Date) {
        guard state.features.wireguard else { return }
        let portChanged = probePort != nil && probePort != state.wireguard.listenPort
        let due: Bool
        if probeCheckedAt == nil || portChanged {
            due = true
        } else if let probeNextDue {
            due = now >= probeNextDue
        } else {
            due = true
        }
        guard due else { return }

        let local = endpointProbe.localIPv4()
        let publicIP = endpointProbe.publicIPv4()
        probeLocal = local
        probePublicIP = publicIP
        probePort = state.wireguard.listenPort
        probeCheckedAt = now
        if let publicIP, let local {
            let outcome = endpointProbe.probePublicReachability(
                publicIP: publicIP,
                port: state.wireguard.listenPort,
                interface: local.interface
            )
            probeReachable = outcome.reachable
            probeDetail = outcome.detail
            probeNextDue = now.addingTimeInterval(endpointRefreshInterval)
        } else if publicIP == nil {
            probeReachable = nil
            probeDetail = "öffentliche IP nicht ermittelbar"
            probeNextDue = now.addingTimeInterval(endpointRetryInterval)
        } else {
            probeReachable = nil
            probeDetail = "lokale IP nicht ermittelbar"
            probeNextDue = now.addingTimeInterval(endpointRetryInterval)
        }
    }

    // MARK: - State loading

    private func loadStateIfChanged(now: Date) {
        let fm = FileManager.default
        let url = paths.stateFileURL
        guard let data = fm.contents(atPath: url.path) else {
            if state != nil || stateData != nil {
                state = nil
                stateData = nil
                stateModDate = nil
                stateError = nil
                addEvent("Zustandsdatei entfernt – alle Features aus", now: now)
                lastReconcileAt = nil
                lastCheckAt = nil
                cachedChecks.removeAll()
            }
            return
        }
        let modDate = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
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
            stateError = error.localizedDescription
            addEvent("Zustand ungültig: \(error.localizedDescription)", now: now, isError: true)
        }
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
            endpoint: state == nil ? nil : currentEndpointInfo
        )
        do {
            try statusStore.save(snapshot)
        } catch {
            fputs("rothwire-serverd: could not write status: \(error.localizedDescription)\n", stderr)
        }
    }
}

public extension CheckEvaluator {
    /// Checks that are expensive (e.g. `system_profiler`) are re-run less often.
    static func cacheTTL(for checkID: String) -> TimeInterval {
        checkID == "vnc.display" ? 120 : 0
    }
}
