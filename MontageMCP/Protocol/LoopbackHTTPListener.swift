import Foundation
import Network
import os

/// Takes HTTP requests from programs on this Mac alone, one per connection.
final class LoopbackHTTPListener: Sendable {
    typealias Handler = @Sendable (LoopbackRequest) async -> LoopbackResponse

    private struct Client {
        var connection: NWConnection
        var task: Task<Void, Never>
    }

    private struct State {
        var clients: [ObjectIdentifier: Client] = [:]
        var start: CheckedContinuation<Void, any Error>?
        var stops: [CheckedContinuation<Void, Never>] = []
        var isStarted = false
        var isCancelled = false
        var isStopped = false
    }

    static let connectionLimit = 32
    /// How often a client that has closed its side is tried, to see whether it's still there.
    private static let probeInterval = Duration.seconds(1)

    private let listener: NWListener
    private let handler: Handler
    private let onFailure: @Sendable (any Error) -> Void
    /// How long to wait for each part of a request to arrive, and of a response to be taken.
    private let patience: Duration
    private let queue = DispatchQueue(label: "com.tsubuzaki.Montage.mcp")
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(port: UInt16, patience: Duration = .seconds(15), onFailure: @escaping @Sendable (any Error) -> Void = { _ in },
         handler: @escaping Handler) throws {
        guard let port = NWEndpoint.Port(rawValue: port) else { throw POSIXError(.EINVAL) }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters)
        self.patience = patience
        self.handler = handler
        self.onFailure = onFailure
    }

    var port: UInt16? { listener.port?.rawValue }

    /// Returns once connections are being taken, or throws, such as when
    /// another program has the port.
    func start() async throws {
        listener.stateUpdateHandler = { [weak self] in self?.listenerDidChange(to: $0) }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            accept(connection)
        }
        try await withCheckedThrowingContinuation { continuation in
            state.withLock { ($0.start, $0.isStarted) = (continuation, true) }
            listener.start(queue: queue)
        }
    }

    /// Returns once the port has been let go.
    func stop() async {
        close()
        await withCheckedContinuation { continuation in
            let isCancelled = state.withLock { state in
                // One never started won't say it was cancelled.
                let isOver = state.isCancelled || !state.isStarted
                if !isOver { state.stops.append(continuation) }
                return isOver
            }
            if isCancelled { continuation.resume() }
        }
    }

    private func close() {
        let clients = state.withLock { state in
            state.isStopped = true
            defer { state.clients = [:] }
            return Array(state.clients.values)
        }
        listener.cancel()
        for client in clients {
            client.task.cancel()
            client.connection.cancel()
        }
    }

    private func listenerDidChange(to newState: NWListener.State) {
        let result: Result<Void, any Error>
        switch newState {
        case .ready: result = .success(())
        case .failed(let error), .waiting(let error): result = .failure(error)
        case .cancelled:
            result = .failure(CancellationError())
            let stops = state.withLock { state in
                state.isCancelled = true
                defer { state.stops = [] }
                return state.stops
            }
            stops.forEach { $0.resume() }
        default: return
        }
        let (start, wasStopped) = state.withLock { state in
            defer { state.start = nil }
            return (state.start, state.isStopped)
        }
        // Closing marks it stopped, so the cancellation that follows isn't taken for a failure of its own.
        if case .failure = result { close() }
        if let start {
            start.resume(with: result)
        } else if case .failure(let error) = result, !wasStopped {
            onFailure(error)
        }
    }

    // MARK: - Connections

    private func accept(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        let isAccepted = state.withLock { state in
            guard !state.isStopped, state.clients.count < Self.connectionLimit else { return false }
            state.clients[id] = Client(connection: connection, task: Task {
                try? await serve(connection)
                connection.cancel()
                self.state.withLock { $0.clients[id] = nil }
            })
            return true
        }
        guard isAccepted else { return connection.cancel() }
        connection.start(queue: queue)
    }

    /// Stops the work on a request whose client has gone.
    private func abandon(_ connection: NWConnection) {
        state.withLock { $0.clients[ObjectIdentifier(connection)]?.task }?.cancel()
    }

    private func serve(_ connection: NWConnection) async throws {
        let response: LoopbackResponse
        do {
            guard let request = try await request(from: connection) else { return }
            response = await answer(request, from: connection)
        } catch let failure as LoopbackRequestReader.Failure {
            response = failure.response
        }
        // Nobody is there to send it to.
        try Task.checkCancellation()
        switch response.body {
        case .data(let data):
            try await limited(connection) { try await Self.send(response.head + data, over: connection) }
        case .stream(let parts):
            try await limited(connection) { try await Self.send(response.head, over: connection) }
            for try await part in parts {
                try await limited(connection) { try await Self.send(part, over: connection) }
            }
        }
    }

    /// Has the request handled, unless the client goes away first.
    private func answer(_ request: LoopbackRequest, from connection: NWConnection) async -> LoopbackResponse {
        let (closings, closing) = AsyncStream<Void>.makeStream()
        watch(connection) { closing.yield() }
        // A client that has gone looks the same as one that has only finished sending, until something is sent to it.
        let probe = Task {
            for await _ in closings where request.takesInterimResponses {
                do {
                    while true {
                        // First, as some clients take it for the answer, and most answers are ready by then.
                        try await Task.sleep(for: Self.probeInterval)
                        try await limited(connection) {
                            try await Self.send(Data("HTTP/1.1 102 Processing\r\n\r\n".utf8), over: connection)
                        }
                    }
                } catch is CancellationError {
                    return
                } catch {
                    return abandon(connection)
                }
            }
        }
        let response = await handler(request)
        probe.cancel()
        // The last of what it sends mustn't end up inside the response.
        await probe.value
        return response
    }

    /// Notices the client closing its side, or the connection breaking, for as long as it's open.
    private func watch(_ connection: NWConnection, onClosing: @escaping @Sendable () -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] _, _, isComplete, error in
            if error != nil {
                self?.abandon(connection)
            } else if isComplete {
                onClosing()
            } else {
                self?.watch(connection, onClosing: onClosing)
            }
        }
    }

    /// Cancels the connection, and so whatever waits on it, if `body` takes too long.
    private func limited<T: Sendable>(_ connection: NWConnection, _ body: () async throws -> T) async throws -> T {
        let deadline = Task { [patience] in
            guard (try? await Task.sleep(for: patience)) != nil else { return }
            connection.cancel()
        }
        defer { deadline.cancel() }
        return try await body()
    }

    private func request(from connection: NWConnection) async throws -> LoopbackRequest? {
        var reader = LoopbackRequestReader()
        while let data = try await limited(connection, { try await Self.receive(from: connection) }) {
            if let request = try reader.append(data) { return request }
        }
        return nil
    }

    private static func receive(from connection: NWConnection) async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { data, _, _, error in
                if let error { return continuation.resume(throwing: error) }
                continuation.resume(returning: data?.isEmpty == false ? data : nil)
            }
        }
    }

    private static func send(_ data: Data, over connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }
}
