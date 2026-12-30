import Foundation

public enum DaemonAPIOperation: String, Codable, Sendable {
    case ping
    case getState
    case setState
    case setStateDeferred
    case reconcile
}

public struct DaemonAPIState: Codable, Equatable, Sendable {
    public var state: DesiredState?
    public var revision: String?
    public var exists: Bool
    public var error: String?

    public init(state: DesiredState?, revision: String?, exists: Bool, error: String? = nil) {
        self.state = state
        self.revision = revision
        self.exists = exists
        self.error = error
    }
}

public struct DaemonAPIRequest: Codable, Sendable {
    public var version: Int
    public var operation: DaemonAPIOperation
    public var state: DesiredState?
    public var expectedRevision: String?
    public var createOnly: Bool

    public init(
        version: Int = 1,
        operation: DaemonAPIOperation,
        state: DesiredState? = nil,
        expectedRevision: String? = nil,
        createOnly: Bool = false
    ) {
        self.version = version
        self.operation = operation
        self.state = state
        self.expectedRevision = expectedRevision
        self.createOnly = createOnly
    }
}

public struct DaemonAPIResponse: Codable, Sendable {
    public var version: Int
    public var ok: Bool
    public var errorCode: String?
    public var error: String?
    public var state: DaemonAPIState?

    public init(
        version: Int = 1,
        ok: Bool,
        errorCode: String? = nil,
        error: String? = nil,
        state: DaemonAPIState? = nil
    ) {
        self.version = version
        self.ok = ok
        self.errorCode = errorCode
        self.error = error
        self.state = state
    }
}

public enum DaemonAPIError: LocalizedError, Equatable {
    case unauthorized(String)
    case invalidRequest(String)
    case validationFailed(String)
    case conflict(String)
    case unavailable(String)
    case ioError(String)

    public var errorDescription: String? {
        switch self {
        case .unauthorized(let message): return "Zugriff verweigert: \(message)"
        case .invalidRequest(let message): return "Ungültige API-Anfrage: \(message)"
        case .validationFailed(let message): return "Zustand ungültig: \(message)"
        case .conflict(let message): return "State-Konflikt: \(message)"
        case .unavailable(let message): return "Daemon-API nicht verfügbar: \(message)"
        case .ioError(let message): return "API-Fehler: \(message)"
        }
    }

    public var code: String {
        switch self {
        case .unauthorized: return "unauthorized"
        case .invalidRequest: return "invalidRequest"
        case .validationFailed: return "validationFailed"
        case .conflict: return "conflict"
        case .unavailable: return "unavailable"
        case .ioError: return "ioError"
        }
    }
}
