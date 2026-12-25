import Foundation

struct LoopbackRequest: Sendable {
    struct Header: Equatable, Sendable {
        var name: String
        var value: String
    }

    var method: String
    var path: String
    var headers: [Header]
    var body = Data()
    /// HTTP/1.0 has no responses that come before the real one.
    var takesInterimResponses = true

    func header(_ name: String) -> String? {
        let values = headers.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }.map(\.value)
        return values.isEmpty ? nil : values.joined(separator: ", ")
    }
}

struct LoopbackResponse: Sendable {
    enum Body: Sendable {
        case data(Data)
        case stream(AsyncThrowingStream<Data, any Error>)
    }

    var status: Int
    var headers: [String: String] = [:]
    var body = Body.data(Data())

    /// The status line and headers. Every connection takes one request, so a
    /// stream needs no length: it ends when the connection does.
    var head: Data {
        let reason = HTTPURLResponse.localizedString(forStatusCode: status)
        var lines = ["HTTP/1.1 \(status) \(reason.allSatisfy(\.isASCII) ? reason : "Status")"]
        for (name, value) in headers.sorted(by: { $0.key < $1.key })
        where !["connection", "content-length"].contains(name.lowercased()) { lines.append("\(name): \(value)") }
        if case .data(let data) = body { lines.append("Content-Length: \(data.count)") }
        return Data((lines + ["Connection: close", "", ""]).joined(separator: "\r\n").utf8)
    }
}

/// Puts one request together from the pieces it arrives in.
struct LoopbackRequestReader {
    static let headerLimit = 32 * 1024
    static let bodyLimit = 8 * 1024 * 1024
    /// The longest a chunk's size and its notes may be.
    static let chunkLineLimit = 1024

    enum Failure: Error, Equatable {
        case malformed, tooLarge, unsupportedEncoding

        var response: LoopbackResponse {
            switch self {
            case .malformed: LoopbackResponse(status: 400)
            case .tooLarge: LoopbackResponse(status: 413)
            case .unsupportedEncoding: LoopbackResponse(status: 501)
            }
        }
    }

    private enum Part {
        case head
        case body(Int)
        case chunkSize
        case chunk(Int)
        case chunkEnd
        case trailer(Int)
    }

    private var buffer = Data()
    private var part = Part.head
    private var request = LoopbackRequest(method: "", path: "", headers: [])

    /// Takes in more of the request; gives it once all of it has arrived.
    mutating func append(_ data: Data) throws -> LoopbackRequest? {
        buffer.append(data)
        var index = buffer.startIndex
        while true {
            switch part {
            case .head:
                guard let end = buffer.firstRange(of: Data("\r\n\r\n".utf8)) else {
                    guard buffer.count <= Self.headerLimit else { throw Failure.tooLarge }
                    return nil
                }
                guard end.lowerBound - buffer.startIndex <= Self.headerLimit else { throw Failure.tooLarge }
                try readHead(buffer[..<end.lowerBound])
                index = end.upperBound
            case .body(let length):
                guard buffer.endIndex - index >= length else { return waiting(from: index) }
                request.body = Data(buffer[index..<(index + length)])
                return request
            case .chunkSize:
                guard let line = try line(from: &index, limit: Self.chunkLineLimit) else { return waiting(from: index) }
                let digits = line.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces)
                guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { throw Failure.malformed }
                guard let size = Int(digits, radix: 16), size <= Self.bodyLimit - request.body.count else { throw Failure.tooLarge }
                part = size == 0 ? .trailer(0) : .chunk(size)
            case .chunk(let size):
                let count = min(size, buffer.endIndex - index)
                request.body.append(buffer[index..<(index + count)])
                index += count
                part = count == size ? .chunkEnd : .chunk(size - count)
                if count < size { return waiting(from: index) }
            case .chunkEnd:
                guard let line = try line(from: &index, limit: 0) else { return waiting(from: index) }
                guard line.isEmpty else { throw Failure.malformed }
                part = .chunkSize
            case .trailer(let count):
                guard let line = try line(from: &index, limit: Self.headerLimit) else { return waiting(from: index) }
                if line.isEmpty { return request }
                guard count + line.utf8.count <= Self.headerLimit else { throw Failure.tooLarge }
                part = .trailer(count + line.utf8.count)
            }
        }
    }

    private mutating func waiting(from index: Data.Index) -> LoopbackRequest? {
        if index != buffer.startIndex { buffer = Data(buffer[index...]) }
        return nil
    }

    /// The next line, if all of it is here: at most `limit` bytes, besides its ending.
    private func line(from index: inout Data.Index, limit: Int) throws -> String? {
        let window = buffer[index...].prefix(limit + 2)
        guard let end = window.firstRange(of: Data("\r\n".utf8)) else {
            guard window.count < limit + 2 else { throw limit == 0 ? Failure.malformed : Failure.tooLarge }
            return nil
        }
        guard let line = String(data: buffer[index..<end.lowerBound], encoding: .utf8) else { throw Failure.malformed }
        index = end.upperBound
        return line
    }

    private mutating func readHead(_ data: Data) throws {
        guard let head = String(data: data, encoding: .utf8) else { throw Failure.malformed }
        let lines = head.components(separatedBy: "\r\n")
        guard !lines.contains(where: { $0.unicodeScalars.contains { $0 != "\t" && $0.properties.generalCategory == .control } }) else {
            throw Failure.malformed
        }
        let start = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard start.count == 3, ["HTTP/1.0", "HTTP/1.1"].contains(start[2]) else { throw Failure.malformed }
        let path = start[1].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0]
        request = LoopbackRequest(method: String(start[0]), path: String(path), headers: try lines.dropFirst().map { line in
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex,
                  !line[..<colon].contains(where: \.isWhitespace) else { throw Failure.malformed }
            return .init(name: String(line[..<colon]),
                         value: line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        })
        request.takesInterimResponses = start[2] == "HTTP/1.1"
        let hosts = request.headers.count { $0.name.caseInsensitiveCompare("Host") == .orderedSame }
        guard hosts == 1 || hosts == 0 && start[2] == "HTTP/1.0" else { throw Failure.malformed }
        if let encoding = request.header("Transfer-Encoding") {
            guard request.header("Content-Length") == nil else { throw Failure.malformed }
            guard encoding.lowercased() == "chunked" else { throw Failure.unsupportedEncoding }
            part = .chunkSize
        } else {
            let text = request.header("Content-Length") ?? "0"
            guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }) else { throw Failure.malformed }
            guard let length = Int(text), length <= Self.bodyLimit else { throw Failure.tooLarge }
            part = .body(length)
        }
    }
}
