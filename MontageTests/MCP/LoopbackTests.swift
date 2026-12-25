import Foundation
import Network
import os
import Testing

struct LoopbackTests {
    private static func read(_ text: String, by size: Int = .max) throws -> LoopbackRequest? {
        var reader = LoopbackRequestReader()
        var rest = Data(text.utf8)[...]
        while !rest.isEmpty {
            if let request = try reader.append(Data(rest.prefix(size))) { return request }
            rest = rest.dropFirst(size)
        }
        return nil
    }

    @Test(arguments: [1, 7, .max])
    func splitting(size: Int) throws {
        let sized = try #require(try Self.read("POST /mcp?x=1 HTTP/1.1\r\nHost: localhost\r\nContent-Length: 3\r\n\r\nabc", by: size))
        #expect(sized.method == "POST" && sized.path == "/mcp")
        #expect(sized.header("host") == "localhost")
        #expect(sized.body == Data("abc".utf8))
        let head = "POST /mcp HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: Chunked\r\n\r\n"
        let chunked = try #require(try Self.read(head + "4;note=x\r\nab\r\n\r\nA\r\n0123456789\r\n0\r\nTrailer: x\r\n\r\n", by: size))
        #expect(chunked.body == Data("ab\r\n0123456789".utf8))
        #expect(try Self.read("GET / HTTP/1.0\r\n\r\n", by: size)?.method == "GET")
        #expect(try Self.read(head + "3\r\nabc\r\n0\r\n", by: size) == nil)
        #expect(try Self.read("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n", by: size)?.body.isEmpty == true)
    }

    @Test func refusals() throws {
        let chunked = "POST / HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\n\r\n"
        let limit = LoopbackRequestReader.bodyLimit
        for (text, failure) in [
            ("nonsense\r\n\r\n", LoopbackRequestReader.Failure.malformed),
            ("POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: -1\r\n\r\n", .malformed),
            ("GET / HTTP/1.1\r\n\r\n", .malformed),
            ("GET / HTTP/1.1\r\nHost: localhost\r\nhost: localhost\r\n\r\n", .malformed),
            ("GET / HTTP/2\r\nHost: localhost\r\n\r\n", .malformed),
            ("GET / HTTP/1.1\r\nHost: localhost\r\nX: a\nY: b\r\n\r\n", .malformed),
            ("GET / HTTP/1.1\r\nHost: localhost\r\nX: a\r\n b: c\r\n\r\n", .malformed),
            ("GET / HTTP/1.1\r\nHost : localhost\r\n\r\n", .malformed),
            ("POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 3\r\nTransfer-Encoding: chunked\r\n\r\n", .malformed),
            ("POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 3\r\nContent-Length: 3\r\n\r\nabc", .malformed),
            ("POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: \(limit + 1)\r\n\r\n", .tooLarge),
            ("POST / HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: gzip, chunked\r\n\r\n", .unsupportedEncoding),
            (chunked + "-1\r\n", .malformed), (chunked + "\r\n", .malformed), (chunked + "xyz\r\n", .malformed),
            (chunked + String(repeating: "f", count: 20) + "\r\n", .tooLarge), (chunked + "3\r\nabcd\r\n", .malformed),
            (chunked + String(limit + 1, radix: 16) + "\r\n", .tooLarge),
            (chunked + "3;" + String(repeating: "x", count: LoopbackRequestReader.chunkLineLimit) + "\r\n", .tooLarge),
            (chunked + String(repeating: "0", count: LoopbackRequestReader.chunkLineLimit + 2), .tooLarge),
            (chunked + "3\r\nabc\r\n" + String(limit - 2, radix: 16) + "\r\n", .tooLarge),
            ("GET / HTTP/1.1\r\nHost: localhost\r\nX: " + String(repeating: "x", count: LoopbackRequestReader.headerLimit), .tooLarge),
        ] {
            #expect(throws: failure) { try Self.read(text) }
        }
        let whole = String(repeating: "x", count: limit)
        #expect(try Self.read(chunked + String(limit, radix: 16) + "\r\n" + whole + "\r\n0\r\n\r\n")?.body.count == limit)
    }

    /// Sends each part, a while apart, and gives everything that comes back before the connection closes.
    private static func exchange(_ text: String..., port: UInt16) async throws -> String {
        let connection = NWConnection(host: "127.0.0.1", port: try #require(NWEndpoint.Port(rawValue: port)), using: .tcp)
        connection.start(queue: .global())
        defer { connection.cancel() }
        for (index, part) in text.enumerated() where !part.isEmpty {
            if index > 0 { try await Task.sleep(for: .milliseconds(600)) }
            connection.send(content: Data(part.utf8), completion: .idempotent)
        }
        var reply = Data()
        while true {
            let (data, isOver) = await withCheckedContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                    continuation.resume(returning: (data, isComplete || error != nil))
                }
            }
            reply.append(data ?? Data())
            if isOver { return String(decoding: reply, as: UTF8.self) }
        }
    }

    private static func echo(patience: Duration = .seconds(15)) async throws -> (LoopbackHTTPListener, UInt16) {
        let listener = try LoopbackHTTPListener(port: 0, patience: patience) { request in
            guard request.path == "/stream" else { return LoopbackResponse(status: 200, body: .data(request.body)) }
            return LoopbackResponse(status: 200, body: .stream(AsyncThrowingStream { stream in
                for part in ["one ", "two"] { stream.yield(Data(part.utf8)) }
                stream.finish()
            }))
        }
        try await listener.start()
        return (listener, try #require(listener.port))
    }

    @Test func answering() async throws {
        let (listener, port) = try await Self.echo()
        let sized = try await Self.exchange("POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 2\r\n\r\nhi", port: port)
        #expect(sized.hasPrefix("HTTP/1.1 200 ") && sized.contains("Content-Length: 2\r\n") && sized.hasSuffix("\r\n\r\nhi"))
        let chunked = try await Self.exchange(
            "POST / HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nhi\r\n0\r\n\r\n", port: port)
        #expect(chunked.hasSuffix("\r\n\r\nhi"))
        let streamed = try await Self.exchange("GET /stream HTTP/1.1\r\nHost: localhost\r\n\r\n", port: port)
        #expect(streamed.hasSuffix("\r\n\r\none two") && !streamed.contains("Content-Length"))
        #expect(try await Self.exchange("nonsense\r\n\r\n", port: port).hasPrefix("HTTP/1.1 400 "))
        await listener.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func idling() async throws {
        let (listener, port) = try await Self.echo(patience: .seconds(1))
        try await withThrowingTaskGroup(of: String.self) { group in
            for index in 0..<LoopbackHTTPListener.connectionLimit {
                group.addTask { try await Self.exchange(index.isMultiple(of: 2) ? "" : "POST / HTTP/1.1\r\nHost: localhost\r\n", port: port) }
            }
            for try await reply in group { #expect(reply.isEmpty) }
        }
        #expect(try await Self.exchange("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n", port: port).hasPrefix("HTTP/1.1 200 "))
        await listener.stop()
    }

    private static func open(_ text: String = "", port: UInt16) async throws -> NWConnection {
        let connection = NWConnection(host: "127.0.0.1", port: try #require(NWEndpoint.Port(rawValue: port)), using: .tcp)
        let (states, change) = AsyncStream<NWConnection.State>.makeStream()
        connection.stateUpdateHandler = { change.yield($0) }
        connection.start(queue: .global())
        #expect(await states.contains(.ready))
        if !text.isEmpty { connection.send(content: Data(text.utf8), completion: .idempotent) }
        return connection
    }

    @Test(.timeLimit(.minutes(1))) func takesOnlySoManyConnections() async throws {
        let (listener, port) = try await Self.echo()
        var held: [NWConnection] = []
        for _ in 0..<LoopbackHTTPListener.connectionLimit { held.append(try await Self.open(port: port)) }
        let get = "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"
        #expect(try await Self.exchange(get, port: port).isEmpty)
        held.removeLast().cancel()
        var reply = ""
        while reply.isEmpty { reply = try await Self.exchange(get, port: port) }
        #expect(reply.hasPrefix("HTTP/1.1 200 "))
        held.forEach { $0.cancel() }
        await listener.stop()
    }

    /// A listener whose answers take as long as `pause`, and what became of each.
    private static func slow(_ pause: Duration) async throws -> (LoopbackHTTPListener, UInt16, AsyncStream<String>) {
        let (events, event) = AsyncStream<String>.makeStream()
        let listener = try LoopbackHTTPListener(port: 0) { _ in
            event.yield("began")
            do {
                try await Task.sleep(for: pause)
                event.yield("finished")
            } catch {
                event.yield("cancelled")
            }
            return LoopbackResponse(status: 200, body: .data(Data("done".utf8)))
        }
        try await listener.start()
        return (listener, try #require(listener.port), events)
    }

    private static let post = "POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 2\r\n\r\nhi"

    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func cancelsWorkForAClientThatLeaves(abruptly: Bool) async throws {
        let (listener, port, events) = try await Self.slow(.seconds(50))
        var event = events.makeAsyncIterator()
        let connection = try await Self.open(Self.post, port: port)
        #expect(await event.next() == "began")
        if abruptly { connection.forceCancel() } else { connection.cancel() }
        #expect(await event.next() == "cancelled")
        await listener.stop()
    }

    @Test(.timeLimit(.minutes(1))) func stoppingCancelsWork() async throws {
        let (listener, port, events) = try await Self.slow(.seconds(50))
        var event = events.makeAsyncIterator()
        let connection = try await Self.open(Self.post, port: port)
        #expect(await event.next() == "began")
        await listener.stop()
        #expect(await event.next() == "cancelled")
        connection.cancel()
    }

    @Test(.timeLimit(.minutes(1)), arguments: ["1.1", "1.0"], [true, false])
    func answersAClientDoneSending(version: String, isSlow: Bool) async throws {
        let (listener, port, _) = try await Self.slow(.milliseconds(isSlow ? 2500 : 100))
        let connection = try await Self.open(port: port)
        connection.send(content: Data(Self.post.replacingOccurrences(of: "1.1", with: version).utf8),
                        contentContext: .finalMessage, isComplete: true, completion: .idempotent)
        var reply = ""
        while true {
            let (data, isOver) = await withCheckedContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                    continuation.resume(returning: (data, isComplete || error != nil))
                }
            }
            reply += String(decoding: data ?? Data(), as: UTF8.self)
            if isOver { break }
        }
        #expect(reply.contains("HTTP/1.1 200 ") && reply.hasSuffix("\r\n\r\ndone"))
        #expect(reply.hasPrefix("HTTP/1.1 102 ") == (version == "1.1" && isSlow))
        connection.cancel()
        await listener.stop()
    }

    @Test func portInUse() async throws {
        let (first, port) = try await Self.echo()
        let failures = OSAllocatedUnfairLock(initialState: 0)
        let make = {
            try LoopbackHTTPListener(port: port, onFailure: { _ in failures.withLock { $0 += 1 } },
                                     handler: { _ in LoopbackResponse(status: 200) })
        }
        let second = try make()
        let error = await #expect(throws: NWError.self) { try await second.start() }
        #expect(error == .posix(.EADDRINUSE))
        await second.stop()
        await first.stop()
        let third = try make()
        try await third.start()
        await third.stop()
        #expect(failures.withLock { $0 } == 0)
    }

    @Test(.timeLimit(.minutes(1))) func slowRequestsAreHeardOut() async throws {
        let (listener, port) = try await Self.echo(patience: .seconds(1))
        let reply = try await Self.exchange("POST / HTTP/1.1\r\nHost: localhost\r\n", "Content-Length: 4\r\n\r\n", "ab", "cd", port: port)
        #expect(reply.hasSuffix("\r\n\r\nabcd"))
        await listener.stop()
    }

    @Test(.timeLimit(.minutes(1))) func stoppingBeforeStartingReturns() async throws {
        let listener = try LoopbackHTTPListener(port: 0) { _ in LoopbackResponse(status: 200) }
        await listener.stop()
    }
}
