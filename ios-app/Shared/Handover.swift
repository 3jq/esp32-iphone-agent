import CryptoKit
import Foundation
import Network
import Security

/// How the app and its broadcast extension talk: over a connection that stays inside the phone. An App Group is the
/// usual way, but programs that install apps with a free Apple account can drop it (Sideloadly 0.80, 2026-12-30).
///
/// The app hands out the pairing while it is open, as it is when Start is tapped. The extension keeps a copy, so that
/// Control Center can start the broadcast later, and says how the broadcast is doing.
enum Handover {
    struct Report: Codable, Equatable {
        var connected: Bool
        var text: String
        var saving: String?  // the photo or video that is coming in
    }

    enum Side: UInt8 { case app = 0x41, ext = 0x45 }

    static let port: NWEndpoint.Port = 7411

    /// This half's own copy of the pairing.
    static var pairing: Pairing? {
        get { UserDefaults.standard.data(forKey: "pairing").flatMap { try? JSONDecoder().decode(Pairing.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "pairing") }
    }

    /// Any app on the phone can reach the port, so the messages are sealed with what only the two halves of one copy
    /// know. Two such things, and one that both have is enough: installers sign in their own ways (after Sideloadly 0.80
    /// the profiles in the two halves did not name the same team).
    static let keys: [SymmetricKey] = [
        team().map { key("team \($0)") },
        seal(ofApp: Bundle.main.bundleURL).map { key("app \($0)") },
    ].compactMap { $0 }

    static func key(_ secret: String) -> SymmetricKey {
        SymmetricKey(data: SHA256.hash(data: Data("phone-panel-handover-v2 \(secret)".utf8)))
    }

    /// The team that signed this half: iOS puts it in front of the group that a keychain item goes in.
    private static func team() -> String? {
        let item: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "phone-panel", kSecAttrAccount: "team"]
        SecItemAdd(item.merging([kSecValueData: Data(), kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock]) { $1 } as CFDictionary, nil)
        var found: CFTypeRef?
        guard SecItemCopyMatching(item.merging([kSecReturnAttributes: true]) { $1 } as CFDictionary, &found) == errSecSuccess,
            let group = (found as? [String: Any])?[kSecAttrAccessGroup as String] as? String
        else { return nil }
        return group.split(separator: ".").first.map(String.init)
    }

    /// A digest of the app's signature, new with every signing. The extension lies in the app: App.app/PlugIns/X.appex.
    static func seal(ofApp half: URL) -> String? {
        let app = half.pathExtension == "appex" ? half.deletingLastPathComponent().deletingLastPathComponent() : half
        return (try? Data(contentsOf: app.appendingPathComponent("_CodeSignature/CodeResources")))
            .map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
    }

    /// [u32 LE length][JSON: the value's JSON, sealed with each key]
    static func seal<T: Encodable>(_ value: T, from side: Side, _ keys: [SymmetricKey]) -> Data {
        let plain = try! JSONEncoder().encode(value)
        let sealed = try! JSONEncoder().encode(keys.map { try! AES.GCM.seal(plain, using: $0, authenticating: [side.rawValue]).combined! })
        return Data(le: UInt32(sealed.count)) + sealed
    }

    private static func open<T: Decodable>(_ d: Data, from side: Side, _ keys: [SymmetricKey]) -> T? {
        for sealed in (try? JSONDecoder().decode([Data].self, from: d)) ?? [] {
            for key in keys {
                if let box = try? AES.GCM.SealedBox(combined: sealed),
                    let plain = try? AES.GCM.open(box, using: key, authenticating: [side.rawValue])
                {
                    return try? JSONDecoder().decode(T.self, from: plain)
                }
            }
        }
        return nil
    }

    /// Reads until the connection ends. `got` nil: not sealed by the other half of this copy.
    static func read<T: Decodable>(
        _ c: NWConnection, from side: Side, _ keys: [SymmetricKey], got: @escaping (T?) -> Void, ended: @escaping () -> Void
    ) {
        c.receive(minimumIncompleteLength: 4, maximumLength: 4) { d, _, _, _ in
            guard let d, d.count == 4 else { return ended() }
            let n = Int(d.le32(0))
            guard n > 0, n <= 4096 else { return ended() }
            c.receive(minimumIncompleteLength: n, maximumLength: n) { d, _, _, _ in
                guard let d, d.count == n else { return ended() }
                got(open(d, from: side, keys))
                read(c, from: side, keys, got: got, ended: ended)
            }
        }
    }
}

/// The app's end, on the main queue.
final class Desk: ObservableObject {
    /// What the extension said last; nil when no broadcast runs.
    @Published private(set) var report: Handover.Report?
    @Published var pairing = Handover.pairing {
        didSet {
            Handover.pairing = pairing
            visitors.forEach(give)
        }
    }
    private let keys: [SymmetricKey]
    private var listener: NWListener?
    private var visitors: [NWConnection] = []

    init(keys: [SymmetricKey] = Handover.keys) { self.keys = keys }

    /// Does nothing while it is open. iOS can take the port while the app is in the background.
    func open() {
        guard listener == nil else { return }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: Handover.port)
        guard let l = try? NWListener(using: parameters) else { return }
        l.stateUpdateHandler = { [weak self, weak l] s in
            switch s {
            case .failed, .waiting:
                l?.cancel()
                if let self, self.listener === l { self.listener = nil }  // the next open() tries again
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] c in self?.welcome(c) }
        l.start(queue: .main)
        listener = l
    }

    func close() {
        listener?.cancel()
        listener = nil
        visitors.forEach { $0.cancel() }
        visitors = []
        report = nil
    }

    private func welcome(_ c: NWConnection) {
        visitors.append(c)
        c.start(queue: .main)
        give(c)
        Handover.read(c, from: .ext, keys) { [weak self] (r: Handover.Report?) in
            if let self, let r, self.visitors.contains(where: { $0 === c }) { self.report = r }
        } ended: { [weak self] in
            c.cancel()
            guard let self, self.visitors.contains(where: { $0 === c }) else { return }
            self.visitors.removeAll { $0 === c }
            if self.visitors.isEmpty { self.report = nil }
        }
    }

    private func give(_ c: NWConnection) {
        if let pairing { c.send(content: Handover.seal(pairing, from: .app, keys), completion: .idempotent) }
    }
}

/// The extension's end. It keeps trying: the app may be opened at any time while the broadcast runs.
final class Visitor {
    /// The app's pairing, on each connection and when it changes. nil: from another copy.
    var onPairing: ((Pairing?) -> Void)?
    private let keys: [SymmetricKey]
    private let queue: DispatchQueue
    private var connection: NWConnection?
    private var ready = false
    private var sending = false
    private var stopped = false

    /// Everything, `onPairing` too, happens on the queue; call from it.
    init(queue: DispatchQueue, keys: [SymmetricKey] = Handover.keys) {
        self.queue = queue
        self.keys = keys
    }

    func start() {
        guard !stopped else { return }
        let parameters = NWParameters.tcp
        parameters.preferNoProxies = true
        let c = NWConnection(host: .ipv4(.loopback), port: Handover.port, using: parameters)
        connection = c
        c.stateUpdateHandler = { [weak self, weak c] s in
            guard let self, let c, c === self.connection else { return }
            switch s {
            case .ready: self.ready = true
            case .waiting, .failed: self.again(c)  // the app is not open
            default: break
            }
        }
        c.start(queue: queue)
        Handover.read(c, from: .app, keys) { [weak self] (p: Pairing?) in
            if let self, !self.stopped { self.onPairing?(p) }
        } ended: { [weak self, weak c] in
            if let self, let c { self.again(c) }
        }
    }

    func stop() {
        stopped = true
        connection?.cancel()
        connection = nil
    }

    /// Dropped while the app does not read: it is behind other apps, and the next one says it all again.
    func tell(_ r: Handover.Report) {
        guard ready, !sending, let c = connection else { return }
        sending = true
        c.send(content: Handover.seal(r, from: .ext, keys), completion: .contentProcessed { [weak self, weak c] _ in
            if let self, c === self.connection { self.sending = false }
        })
    }

    private func again(_ c: NWConnection) {
        guard c === connection else { return }
        c.cancel()
        connection = nil
        ready = false
        sending = false
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in self?.start() }
    }
}
