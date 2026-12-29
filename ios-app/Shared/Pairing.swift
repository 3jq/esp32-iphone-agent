import Foundation

/// What the panel's QR code holds: `phonepanel://pair?v=1&id=<board>&k=<key>&h=<host>,<host>&p=<port>&n=<name>`.
struct Pairing: Codable, Equatable {
    var board: Data  // 6 bytes
    var key: Data  // 32 bytes
    var hosts: [String]
    var port: UInt16
    var name: String

    init?(_ text: String) {
        guard let c = URLComponents(
            string: text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "+", with: "%20")),  // the panel's spaces
            c.scheme?.lowercased() == "phonepanel", c.host == "pair"
        else { return nil }
        var q: [String: String] = [:]
        for i in c.queryItems ?? [] { q[i.name] = i.value ?? "" }
        guard q["v"] == "1", let board = Data(hex: q["id"] ?? ""), board.count == 6,
            let key = Data(base64URL: q["k"] ?? ""), key.count == 32, let port = UInt16(q["p"] ?? ""), port > 0
        else { return nil }
        let hosts = (q["h"] ?? "").split(separator: ",").map(String.init)
        guard !hosts.isEmpty, hosts.count <= 8 else { return nil }
        self.board = board
        self.key = key
        self.hosts = hosts
        self.port = port
        name = q["n"].flatMap { $0.isEmpty ? nil : $0 } ?? "Phone Panel"
    }
}

extension Data {
    init?(hex: String) {
        let c = Array(hex.utf8)
        guard c.count % 2 == 0 else { return nil }
        var out = Data(capacity: c.count / 2)
        for i in stride(from: 0, to: c.count, by: 2) {
            guard let b = UInt8(String(decoding: c[i...i + 1], as: UTF8.self), radix: 16) else { return nil }
            out.append(b)
        }
        self = out
    }

    init?(base64URL: String) {
        var s = base64URL.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        self.init(base64Encoded: s)
    }

    init(le v: UInt32) { self = Swift.withUnsafeBytes(of: v.littleEndian) { Data($0) } }

    /// The u32 LE at an offset from the start.
    func le32(_ at: Int) -> UInt32 {
        (0..<4).reduce(0) { $0 | UInt32(self[startIndex + at + $1]) << (8 * UInt32($1)) }
    }
}
