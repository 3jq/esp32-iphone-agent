import CryptoKit
import Foundation
import Network

/// The encrypted connection to the panel's computer. The protocol is described in cli/internal/proto/broadcast.go.
/// Everything here runs on `queue`.
final class PanelLink {
    enum State: Equatable {
        case connecting
        case up
        case failed(String)  // it keeps trying
        case refused(String)  // the panel does not know this phone: scan the code again
    }

    private let pairing: Pairing
    private let status: () -> Data
    private let queue: DispatchQueue
    private let front: Bool
    private var connection: NWConnection?
    private var attempt = 0
    private var sendKey: SymmetricKey?
    private var receiveKey: SymmetricKey?
    private var sent: UInt32 = 0
    private var received: UInt32 = 0
    private var heard = DispatchTime.now()
    private var stopped = false
    private var refusals = 0
    /// Bytes handed to the network that it has not taken yet.
    private(set) var waiting = 0
    private(set) var state = State.connecting

    var onState: ((State) -> Void)?
    /// The panel wants a keyframe: it asked, or the connection is new.
    var onKeyframe: (() -> Void)?
    /// The panel has the unit of this time.
    var onArrived: ((UInt32) -> Void)?
    /// The panel is about to press Start, or has done so (Front).
    var onWide: ((Bool) -> Void)?
    /// About a photo or video (MediaReceiver): m, d or x. The answer goes out as long as this connection lasts.
    var onMedia: ((Character, Data, @escaping MediaReceiver.Answer) -> Void)?

    /// status: JSON, asked for with each connection. front: the app itself while it is on the screen, not its broadcast.
    init(pairing: Pairing, status: @escaping () -> Data, queue: DispatchQueue, front: Bool = false) {
        self.front = front
        self.pairing = pairing
        self.status = status
        self.queue = queue
    }

    func start() { dial() }

    func stop(_ why: String) {
        stopped = true
        guard state == .up, let c = connection else { connection?.cancel(); return }
        send("e", Data(why.utf8)) { c.cancel() }
    }

    private func set(_ s: State) {
        guard s != state else { return }
        state = s
        onState?(s)
    }

    private func dial() {
        guard !stopped else { return }
        let host = pairing.hosts[attempt % pairing.hosts.count]
        attempt += 1
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 4
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.prohibitedInterfaceTypes = [.cellular]
        parameters.serviceClass = .interactiveVideo
        let c = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: pairing.port)!, using: parameters)
        connection = c
        sent = 0
        received = 0
        waiting = 0
        sendKey = nil
        c.stateUpdateHandler = { [weak self, weak c] s in
            guard let self, let c, c === self.connection else { return }
            switch s {
            case .ready: self.hello(c)
            case .failed(let e): self.lost(c, e.localizedDescription)
            case .waiting(let e): self.lost(c, "\(host) is not reachable: \(e.localizedDescription)")
            default: break
            }
        }
        c.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 6) { [weak self, weak c] in
            guard let self, let c, c === self.connection, self.sendKey == nil else { return }
            self.lost(c, "\(host) does not answer")
        }
    }

    private func lost(_ c: NWConnection, _ why: String, refused: Bool = false) {
        guard c === connection else { return }
        connection = nil
        sendKey = nil
        c.stateUpdateHandler = nil
        c.cancel()
        guard !stopped else { return }
        refusals = refused ? refusals + 1 : 0
        set(refusals >= pairing.hosts.count ? .refused(why) : .failed(why))  // one address may be another computer's by now
        queue.asyncAfter(deadline: .now() + (refused ? 5 : 1)) { [weak self] in
            guard let self, self.connection == nil else { return }
            self.dial()
        }
    }

    // MARK: Handshake

    private func hello(_ c: NWConnection) {
        let nonce = Data((0..<16).map { _ in UInt8.random(in: 0...255) })  // SystemRandomNumberGenerator: a CSPRNG
        write(c, Data([0x31, front ? 2 : 1]) + pairing.board + nonce)
        read(c) { [weak self] f in
            guard let self else { return }
            guard f.first == 0xB1, f.count == 33 else {
                if f.first == 0xE0 { return self.lost(c, String(decoding: f.dropFirst(), as: UTF8.self), refused: true) }
                return self.lost(c, "that is not the panel")
            }
            let theirs = Data(f[1..<17]), proof = Data(f[17..<33]), k = SymmetricKey(data: self.pairing.key)
            let mac = HMAC<SHA256>.authenticationCode(for: Data("broadcast-welcome".utf8) + nonce + theirs, using: k)
            guard Self.same(Data(mac.prefix(16)), proof) else {
                return self.lost(c, "this is not the panel the phone was paired with", refused: true)
            }
            let okm = HKDF<SHA256>.deriveKey(
                inputKeyMaterial: k, salt: nonce + theirs, info: Data("phone-panel-broadcast-v1".utf8), outputByteCount: 32
            ).withUnsafeBytes { Data($0) }
            self.sendKey = SymmetricKey(data: okm.prefix(16))
            self.receiveKey = SymmetricKey(data: okm.suffix(16))
            self.heard = .now()
            self.send("s", self.status())
            self.listen(c)
            self.watch(c)
            self.refusals = 0
            self.set(.up)
            self.onKeyframe?()
        }
    }

    private static func same(_ a: Data, _ b: Data) -> Bool {
        a.count == b.count && zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    // MARK: Messages

    private func nonce(_ stream: Character, _ n: UInt32) -> AES.GCM.Nonce {
        try! AES.GCM.Nonce(data: Data([stream.asciiValue!, 0, 0, 0, 0, 0, 0, 0]) + Data(le: n))
    }

    func send(_ kind: Character, _ body: Data, done: (() -> Void)? = nil) {
        guard let c = connection, let k = sendKey else { done?(); return }
        sent += 1
        let head = Data([0x10]) + Data(le: sent)
        guard let box = try? AES.GCM.seal(Data([kind.asciiValue!]) + body, using: k, nonce: nonce("A", sent), authenticating: head)
        else { return lost(c, "encryption failed") }
        write(c, head + box.ciphertext + box.tag, done: done)
    }

    private func write(_ c: NWConnection, _ frame: Data, done: (() -> Void)? = nil) {
        let record = Data(le: UInt32(frame.count)) + frame
        waiting += record.count
        c.send(content: record, completion: .contentProcessed { [weak self, weak c] e in
            guard let self, let c else { return }
            if c === self.connection { self.waiting -= record.count }
            done?()
            if let e { self.lost(c, e.localizedDescription) }
        })
    }

    private func read(_ c: NWConnection, most: Int = 4096, _ then: @escaping (Data) -> Void) {
        c.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] d, _, _, e in
            guard let self, c === self.connection else { return }
            guard let d, d.count == 4 else { return self.lost(c, e?.localizedDescription ?? "the panel closed the connection") }
            let n = Int(d.le32(0))
            guard n > 0, n <= most else { return self.lost(c, "bad answer from the panel") }
            c.receive(minimumIncompleteLength: n, maximumLength: n) { [weak self] d, _, _, e in
                guard let self, c === self.connection else { return }
                guard let d, d.count == n else { return self.lost(c, e?.localizedDescription ?? "the panel closed the connection") }
                then(Data(d))
            }
        }
    }

    private func listen(_ c: NWConnection) {
        read(c, most: 64 << 10) { [weak self] f in  // a piece of a file has 32 KB
            guard let self, let k = self.receiveKey else { return }
            let head = Data(f.prefix(5))
            guard f.count >= 22, f[0] == 0x10, head.le32(1) == self.received + 1,
                let box = try? AES.GCM.SealedBox(
                    nonce: self.nonce("P", self.received + 1), ciphertext: f[5..<(f.count - 16)], tag: f.suffix(16)),
                let plain = try? AES.GCM.open(box, using: k, authenticating: head), let kind = plain.first
            else { return self.lost(c, "a message from the panel did not authenticate") }
            self.received += 1
            self.heard = .now()
            let what = Character(UnicodeScalar(kind))
            switch what {
            case "k": self.onKeyframe?()
            case "a": if plain.count == 5 { self.onArrived?(plain.le32(1)) }
            case "g": self.onWide?(plain.count == 2 && plain.last == 1)
            case "m", "d", "x":
                self.onMedia?(what, Data(plain.dropFirst())) { [weak self, weak c] answer in
                    self?.queue.async {
                        if let self, let c, c === self.connection { self.send("m", answer) }
                    }
                }
            case "e": return self.lost(c, String(decoding: plain.dropFirst(), as: UTF8.self))
            default: break  // a ping
            }
            self.listen(c)
        }
    }

    /// The panel pings every 2 s: nothing for long is a dead connection (the Mac asleep, another network).
    private func watch(_ c: NWConnection) {
        queue.asyncAfter(deadline: .now() + 2) { [weak self, weak c] in
            guard let self, let c, c === self.connection else { return }
            if DispatchTime.now().uptimeNanoseconds - self.heard.uptimeNanoseconds > 7_000_000_000 {
                return self.lost(c, "the panel went quiet")
            }
            self.watch(c)
        }
    }
}
