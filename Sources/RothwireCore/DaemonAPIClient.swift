import Foundation
import Darwin

public struct DaemonAPIClient {
    public let socketURL: URL

    public init(socketURL: URL = DaemonAPIServer.defaultSocketURL) {
        self.socketURL = socketURL
    }

    public func ping() throws {
        _ = try send(DaemonAPIRequest(operation: .ping))
    }

    public func getState() throws -> DaemonAPIState {
        let response = try send(DaemonAPIRequest(operation: .getState))
        guard let state = response.state else {
            throw DaemonAPIError.ioError("APIantwort ohne State")
        }
        return state
    }

    @discardableResult
    public func setState(
        _ state: DesiredState,
        expectedRevision: String?,
        createOnly: Bool = false,
        deferReconcile: Bool = false
    ) throws -> DaemonAPIState {
        let request = DaemonAPIRequest(
            operation: deferReconcile ? .setStateDeferred : .setState,
            state: state,
            expectedRevision: expectedRevision,
            createOnly: createOnly
        )
        let response = try send(request)
        guard let updated = response.state else {
            throw DaemonAPIError.ioError("APIantwort ohne aktualisierten State")
        }
        return updated
    }

    public func reconcile() throws {
        _ = try send(DaemonAPIRequest(operation: .reconcile))
    }

    private func send(_ request: DaemonAPIRequest) throws -> DaemonAPIResponse {
        let fd = socket(AF_UNIX, Int32(SOCK_STREAM), 0)
        guard fd >= 0 else {
            throw DaemonAPIError.unavailable("Socket konnte nicht erstellt werden")
        }
        defer { close(fd) }
        DaemonAPISocket.disableSIGPIPE(on: fd)
        try DaemonAPISocket.connectSocket(fd, to: socketURL)
        try DaemonAPISocket.writeFrame(request, to: fd)
        let response: DaemonAPIResponse = try DaemonAPISocket.readFrame(
            DaemonAPIResponse.self,
            from: fd
        )
        guard response.version == 1 else {
            throw DaemonAPIError.invalidRequest("Unbekannte Protokollversion")
        }
        guard response.ok else {
            throw error(from: response)
        }
        return response
    }

    private func error(from response: DaemonAPIResponse) -> DaemonAPIError {
        let message = response.error ?? "Unbekannter API-Fehler"
        switch response.errorCode {
        case "unauthorized": return .unauthorized(message)
        case "invalidRequest": return .invalidRequest(message)
        case "validationFailed": return .validationFailed(message)
        case "conflict": return .conflict(message)
        case "unavailable": return .unavailable(message)
        default: return .ioError(message)
        }
    }
}
