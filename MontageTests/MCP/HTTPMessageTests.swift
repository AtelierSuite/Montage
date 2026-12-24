import Foundation
import Testing

struct HTTPMessageTests {
    private func parse(_ text: String) -> HTTPParse { HTTPParse(Data(text.utf8)) }

    @Test func readsARequestWithABody() {
        let parsed = parse("POST /mcp?x=1 HTTP/1.1\r\nHost: localhost\r\nCONTENT-LENGTH: 2\r\n\r\n{}")
        #expect(parsed == .request(HTTPRequest(
            method: "POST", path: "/mcp", headers: ["host": "localhost", "content-length": "2"], body: Data("{}".utf8)
        )))
    }

    @Test func waitsForTheRest() {
        let whole = Data("POST /mcp HTTP/1.1\r\nContent-Length: 5\r\n\r\nhello".utf8)
        for length in 0..<whole.count {
            #expect(HTTPParse(whole.prefix(length)) == .incomplete)
        }
    }

    @Test func joinsChunks() throws {
        let head = "POST /mcp HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n"
        #expect(parse(head + "3\r\nabc\r\nA;note=1\r\n0123456789") == .incomplete)
        guard case .request(let request) = parse(head + "3\r\nabc\r\nA;note=1\r\n0123456789\r\n0\r\n\r\n") else {
            Issue.record("Not a request")
            return
        }
        #expect(request.body == Data("abc0123456789".utf8))
        #expect(parse(head + "zz\r\nabc") == .invalid(status: 400))
        #expect(parse(head + "3\r\nabcdef\r\n") == .invalid(status: 400))
        #expect(parse(head + "FFFFFFF\r\n") == .invalid(status: 413))
    }

    @Test(arguments: [
        ("nonsense\r\n\r\n", 400),
        ("POST /mcp HTTP/1.1\r\nno colon\r\n\r\n", 400),
        ("POST /mcp HTTP/1.1\r\nContent-Length: -1\r\n\r\n", 400),
        ("POST /mcp HTTP/1.1\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\nab", 400),
        ("POST /mcp HTTP/1.1\r\nContent-Length: 1\r\nTransfer-Encoding: chunked\r\n\r\na", 400),
        ("POST /mcp HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n", 413),
        ("POST /mcp HTTP/1.1\r\nX: " + String(repeating: "x", count: 70_000), 431),
    ])
    func refuses(_ text: String, status: Int) {
        #expect(parse(text) == .invalid(status: status))
    }

    @Test func writesAResponse() {
        let response = HTTPResponse(json: ["ok": true])
        #expect(String(decoding: response.data, as: UTF8.self)
            == "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 11\r\nConnection: close\r\n\r\n{\"ok\":true}")
    }
}
