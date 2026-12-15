import Foundation

/// Pro Tools' own scripting interface (PTSL): gRPC on this Mac, port 31416, no permissions needed.
/// Used read-only, for what Accessibility can't see (track colours). Sent through /usr/bin/curl
/// because URLSession can't speak HTTP/2 without TLS.
enum ProToolsScripting {
    struct Track: Decodable {
        struct Attributes: Decodable { let is_inactive: String? }
        let name: String
        let type: String
        let color: String?
        let track_attributes: Attributes?

        /// Hue in degrees of "#AARRGGBB"; nil for greys.
        var hue: Double? {
            guard let color, let value = UInt32(color.dropFirst(), radix: 16) else { return nil }
            let r = Double(value >> 16 & 255) / 255, g = Double(value >> 8 & 255) / 255, b = Double(value & 255) / 255
            let top = max(r, g, b), delta = top - min(r, g, b)
            guard top > 0, delta / top >= 0.2 else { return nil }
            let h = top == r ? (g - b) / delta : top == g ? (b - r) / delta + 2 : (r - g) / delta + 4
            return h < 0 ? h * 60 + 360 : h * 60
        }
    }

    enum Session { case open(String), closed, unknown }

    /// Every aux track, hidden ones too, without the inactive ones. nil when Pro Tools doesn't answer.
    static func auxTracks() -> [Track]? {
        struct List: Decodable { let track_list: [Track]? }
        let body = #"{"pagination_request":{"limit":5000,"offset":0},"track_filter_list":[{"filter":"All","is_inverted":false}]}"#
        guard case .ok(let json) = request(3, body),
              let list = try? JSONDecoder().decode(List.self, from: json) else { return nil }
        return (list.track_list ?? []).filter {
            $0.type == "TT_Aux" && ($0.track_attributes?.is_inactive ?? "None") == "None"
        }
    }

    static func session() -> Session {
        switch request(42, "{}") {
        case .ok(let json):
            let name = (try? JSONSerialization.jsonObject(with: json) as? [String: Any])?["session_name"] as? String
            return name.flatMap { $0.isEmpty ? nil : .open($0) } ?? .unknown
        case .failed(let error): return error.contains("NoOpenedSession") ? .closed : .unknown
        case .noAnswer: return .unknown
        }
    }

    // MARK: gRPC

    private enum Reply { case ok(Data), failed(String), noAnswer }
    private static let lock = NSLock()
    private static var sessionID: String?

    private static func request(_ command: Int, _ body: String) -> Reply {
        lock.lock()
        defer { lock.unlock() }
        for _ in 0..<2 {
            if sessionID == nil {
                guard case .ok(let json) = send(70, #"{"company_name":"Pluginsert","application_name":"Pluginsert"}"#, id: nil),
                      let id = (try? JSONSerialization.jsonObject(with: json) as? [String: Any])?["session_id"] as? String
                else { return .noAnswer }
                sessionID = id
            }
            let reply = send(command, body, id: sessionID)
            if case .ok = reply { return reply }
            if case .failed(let error) = reply, error.contains("NoOpenedSession") { return reply }
            sessionID = nil   // Pro Tools was restarted: register again, once
        }
        return .noAnswer
    }

    private static func send(_ command: Int, _ body: String, id: String?) -> Reply {
        var header = Data([2 << 3]) + varint(command) + Data([3 << 3]) + varint(2025)
        if let id { header += text(4, id) }
        header += Data([5 << 3]) + varint(10)
        let message = Data([1 << 3 | 2]) + varint(header.count) + header + text(2, body)
        let size = UInt32(message.count)
        let frame = Data([0, UInt8(size >> 24 & 255), UInt8(size >> 16 & 255), UInt8(size >> 8 & 255), UInt8(size & 255)]) + message

        let curl = Process()
        curl.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        curl.arguments = ["-s", "-m", "4", "--noproxy", "*", "--http2-prior-knowledge", "-X", "POST",
                          "-H", "content-type: application/grpc", "-H", "te: trailers",
                          "--data-binary", "@-", "http://127.0.0.1:31416/ptsl.PTSL/SendGrpcRequest"]
        let input = Pipe(), output = Pipe()
        curl.standardInput = input
        curl.standardOutput = output
        curl.standardError = FileHandle.nullDevice
        guard (try? curl.run()) != nil else { return .noAnswer }
        try? input.fileHandleForWriting.write(contentsOf: frame)
        try? input.fileHandleForWriting.close()
        let reply = [UInt8](output.fileHandleForReading.readDataToEndOfFile())
        curl.waitUntilExit()
        guard curl.terminationStatus == 0, reply.count > 5 else { return .noAnswer }

        // Response: 1 = header, 2 = body JSON, 3 = error JSON.
        var i = 5
        func number() -> Int? {
            var n = 0, shift = 0
            while i < reply.count, shift < 63 {
                let b = Int(reply[i]); i += 1
                n |= (b & 127) << shift; shift += 7
                if b < 128 { return n }
            }
            return nil
        }
        var result: Data?
        var error = ""
        while i < reply.count, let key = number() {
            guard key & 7 == 2 else { if key & 7 == 0, number() != nil { continue } else { break } }
            guard let length = number(), length <= reply.count - i else { break }
            let part = Data(reply[i..<(i + length)])
            i += length
            if key >> 3 == 2 { result = part }
            if key >> 3 == 3 { error = String(decoding: part, as: UTF8.self) }
        }
        if !error.isEmpty { return .failed(error) }
        return result.map { .ok($0) } ?? .failed("empty")
    }

    private static func varint(_ value: Int) -> Data {
        var n = value, out = Data()
        while n > 127 { out.append(UInt8(n & 127 | 128)); n >>= 7 }
        out.append(UInt8(n))
        return out
    }

    private static func text(_ field: UInt8, _ value: String) -> Data {
        Data([field << 3 | 2]) + varint(value.utf8.count) + Data(value.utf8)
    }
}
