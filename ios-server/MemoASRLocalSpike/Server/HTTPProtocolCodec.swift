import Foundation
import Network

enum HTTPParseResult {
    case complete(HTTPParsedRequest)
    case incomplete
    case malformed(String)
}

struct HTTPParsedRequest {
    let method: String
    let path: String
    let query: [String: String]
    let body: Data
}

enum HTTPProtocolCodec {
    private static let headerTerminator = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n

    static func parseRequest(from data: Data, maxBodyBytes: Int) -> HTTPParseResult {
        guard let separatorRange = data.range(of: headerTerminator) else {
            return .incomplete
        }

        let headerData = data.subdata(in: data.startIndex..<separatorRange.lowerBound)
        guard let headerString = String(data: headerData, encoding: .utf8) else {
            return .malformed("invalid_header_encoding")
        }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            return .malformed("missing_request_line")
        }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            return .malformed("invalid_request_line")
        }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])

        var contentLength = 0
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if key == "content-length" {
                guard let len = Int(value), len >= 0, len <= maxBodyBytes else {
                    return .malformed("invalid_content_length")
                }
                contentLength = len
            }
        }

        let bodyStart = separatorRange.upperBound
        let availableBodyBytes = data.count - bodyStart
        if availableBodyBytes < contentLength {
            return .incomplete
        }

        let body = contentLength > 0
            ? data.subdata(in: bodyStart..<(bodyStart + contentLength))
            : Data()

        let components = URLComponents(string: "http://localhost" + rawTarget)
        let path = components?.path ?? rawTarget
        var query: [String: String] = [:]
        for item in components?.queryItems ?? [] {
            if let value = item.value {
                query[item.name] = value
            }
        }

        return .complete(HTTPParsedRequest(method: method, path: path, query: query, body: body))
    }

    static func sendJSON<T: Encodable>(
        status: Int,
        statusText: String,
        payload: T,
        on connection: NWConnection
    ) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let body = (try? encoder.encode(payload)) ?? Data("{\"ok\":false,\"error\":\"encode_failed\"}".utf8)
        sendRaw(
            status: status,
            statusText: statusText,
            contentType: "application/json; charset=utf-8",
            body: body,
            on: connection
        )
    }

    static func sendRaw(
        status: Int,
        statusText: String,
        contentType: String,
        body: Data,
        on connection: NWConnection
    ) {
        var header = "HTTP/1.1 \(status) \(statusText)\r\n"
        header += "Content-Type: \(contentType)\r\n"
        header += "Content-Length: \(body.count)\r\n"
        header += "Access-Control-Allow-Origin: *\r\n"
        header += "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n"
        header += "Access-Control-Allow-Headers: Content-Type\r\n"
        header += "Connection: close\r\n\r\n"

        var packet = Data(header.utf8)
        packet.append(body)

        connection.send(content: packet, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
