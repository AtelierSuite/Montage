import Foundation
import Network
import Synchronization

/// Answers HTTP requests from this computer only, one to a connection.
final class HTTPServer: Sendable {
    typealias Handler = @Sendable (HTTPRequest) async -> HTTPResponse

    private let listener: NWListener
    private let handler: Handler
    private let queue = DispatchQueue(label: "com.tsubuzaki.Montage.mcp")
    private let connections = Mutex<[ObjectIdentifier: NWConnection]>([:])

    init(port: UInt16, handler: @escaping Handler) throws {
        guard let port = NWEndpoint.Port(rawValue: port) else { throw NWError.posix(.EINVAL) }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        listener = try NWListener(using: parameters)
        self.handler = handler
    }

    var port: UInt16? { listener.port?.rawValue }

    func start(onStateChange: @escaping @Sendable (NWListener.State) -> Void) {
        listener.stateUpdateHandler = onStateChange
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        listener.start(queue: queue)
    }

    func stop() {
        listener.cancel()
        let open = connections.withLock { connections in
            defer { connections.removeAll() }
            return Array(connections.values)
        }
        open.forEach { $0.cancel() }
    }

    private func accept(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        connections.withLock { $0[id] = connection }
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed: connection.cancel()
            case .cancelled: self?.connections.withLock { $0[id] = nil }
            default: break
            }
        }
        connection.start(queue: queue)
        receive(on: connection, after: Data())
    }

    private func receive(on connection: NWConnection, after received: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, error == nil else { return connection.cancel() }
            let received = received + (data ?? Data())
            switch HTTPParse(received) {
            case .incomplete:
                if isComplete { connection.cancel() } else { self.receive(on: connection, after: received) }
            case .invalid(let status):
                self.send(HTTPResponse(status: status), on: connection)
            case .request(let request):
                Task { self.send(await self.handler(request), on: connection) }
            }
        }
    }

    private func send(_ response: HTTPResponse, on connection: NWConnection) {
        connection.send(content: response.data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
