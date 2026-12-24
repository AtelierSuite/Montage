import Foundation

struct HTTPRequest: Equatable, Sendable {
    var method: String
    var path: String
    /// Keyed by lowercased name.
    var headers: [String: String] = [:]
    var body = Data()
}

struct HTTPResponse: Equatable, Sendable {
    var status: Int
    var headers: [String: String] = [:]
    var body = Data()

    init(status: Int, headers: [String: String] = [:]) {
        self.status = status
        self.headers = headers
    }

    init(status: Int = 200, json: JSON, headers: [String: String] = [:]) {
        self.init(status: status, headers: headers.merging(["Content-Type": "application/json"]) { $1 })
        body = json.data
    }

    var data: Data {
        var head = "HTTP/1.1 \(status) \(Self.reasons[status] ?? "Error")\r\n"
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) { head += "\(name): \(value)\r\n" }
        head += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + body
    }

    private static let reasons = [
        200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
        405: "Method Not Allowed", 413: "Content Too Large", 431: "Request Header Fields Too Large",
    ]
}

/// What the bytes received so far on a connection make.
enum HTTPParse: Equatable {
    case incomplete
    case invalid(status: Int)
    case request(HTTPRequest)

    static let maximumHeaderSize = 64 * 1024
    static let maximumBodySize = 8 * 1024 * 1024

    init(_ data: Data) {
        let data = Data(data)
        guard let headerEnd = data.firstRange(of: Data("\r\n\r\n".utf8)) else {
            self = data.count > Self.maximumHeaderSize ? .invalid(status: 431) : .incomplete
            return
        }
        guard headerEnd.lowerBound <= Self.maximumHeaderSize else {
            self = .invalid(status: 431)
            return
        }
        let lines = String(decoding: data[..<headerEnd.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let start = lines[0].split(separator: " ")
        guard start.count == 3, start[2].hasPrefix("HTTP/1.") else {
            self = .invalid(status: 400)
            return
        }
        var request = HTTPRequest(method: String(start[0]), path: String(start[1].prefix { $0 != "?" }))
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else {
                self = .invalid(status: 400)
                return
            }
            let name = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            // Two lengths, or a length and chunks, could be read two ways.
            guard request.headers[name] == nil || !["content-length", "transfer-encoding"].contains(name) else {
                self = .invalid(status: 400)
                return
            }
            request.headers[name] = value
        }

        let rest = data[headerEnd.upperBound...]
        if let encoding = request.headers["transfer-encoding"] {
            guard encoding.lowercased() == "chunked", request.headers["content-length"] == nil else {
                self = .invalid(status: 400)
                return
            }
            self = Self.chunked(rest, of: request)
            return
        }
        guard let length = Int(request.headers["content-length"] ?? "0"), length >= 0 else {
            self = .invalid(status: 400)
            return
        }
        guard length <= Self.maximumBodySize else {
            self = .invalid(status: 413)
            return
        }
        guard rest.count >= length else {
            self = .incomplete
            return
        }
        request.body = Data(rest.prefix(length))
        self = .request(request)
    }

    private static func chunked(_ data: Data, of request: HTTPRequest) -> HTTPParse {
        let newline = Data("\r\n".utf8)
        var request = request
        var rest = data
        while true {
            guard let lineEnd = rest.firstRange(of: newline) else {
                return rest.count > maximumHeaderSize ? .invalid(status: 400) : .incomplete
            }
            let size = String(decoding: rest[..<lineEnd.lowerBound], as: UTF8.self)
                .prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces)
            guard let count = Int(size, radix: 16), count >= 0 else { return .invalid(status: 400) }
            guard count <= maximumBodySize - request.body.count else { return .invalid(status: 413) }
            rest = rest[lineEnd.upperBound...]
            if count == 0 { return .request(request) }
            guard rest.count >= count + newline.count else { return .incomplete }
            request.body += rest.prefix(count)
            rest = rest.dropFirst(count)
            guard rest.starts(with: newline) else { return .invalid(status: 400) }
            rest = rest.dropFirst(newline.count)
        }
    }
}
