// The receiver of photos and videos against a stand-in for the panel and one for Photos.
import CryptoKit
import Foundation

/// Keeps what would go into Photos in a folder.
final class Album: MediaLibrary {
    var access = MediaAccess.ok
    var cannot: MediaFailure?
    var failure: MediaFailure?
    var slow: TimeInterval = 0
    let folder: URL
    private(set) var files: [(offer: MediaOffer, file: URL)] = []
    var onSaved: ((MediaOffer, URL) -> Void)?

    init(_ folder: URL) { self.folder = folder }

    func save(_ file: URL, _ offer: MediaOffer, on queue: DispatchQueue, done: @escaping (MediaFailure?) -> Void) {
        queue.asyncAfter(deadline: .now() + slow) { [self] in
            if let failure { return done(failure) }
            try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let to = folder.appendingPathComponent("\(files.count + 1)-\((offer.name as NSString).lastPathComponent)")
            try? FileManager.default.removeItem(at: to)
            try! FileManager.default.moveItem(at: file, to: to)
            files.append((offer, to))
            onSaved?(offer, to)
            done(nil)
        }
    }
}

/// One connection of the panel to the receiver.
final class TestPanel {
    let receiver: MediaReceiver
    private let lock = NSLock()
    private var heard: [MediaAnswer] = []
    private var read = 0

    init(_ r: MediaReceiver) { receiver = r }

    var all: [MediaAnswer] { lock.lock(); defer { lock.unlock() }; return heard }

    func say(_ kind: Character, _ body: Data) {
        receiver.take(kind, body) { [self] d in
            lock.lock()
            heard.append(try! JSONDecoder().decode(MediaAnswer.self, from: d))
            lock.unlock()
        }
    }

    func offer(_ id: UInt32, _ d: Data, name: String = "IMG_1.heic", type: String = "heic", size: Int64? = nil, sha: String? = nil) {
        let sum = sha ?? SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
        say("m", try! JSONSerialization.data(withJSONObject: ["id": id, "name": name, "type": type, "size": size ?? Int64(d.count), "sha256": sum] as [String: Any]))
    }

    func piece(_ id: UInt32, _ at: Int, _ d: Data) { say("d", Data(le: id) + Data(le: UInt32(at)) + Data(le: 0) + d) }

    /// Pieces of 32 KB, all at once: at most a window.
    func send(_ id: UInt32, _ d: Data, from: Int, to: Int) {
        for at in stride(from: from, to: to, by: 32 << 10) { piece(id, at, d[at..<min(at + 32 << 10, to)]) }
    }

    /// The next answer that is not "got".
    func next(_ what: String) -> MediaAnswer {
        let end = Date() + 8
        while true {
            lock.lock()
            while read < heard.count, heard[read].state == "got" { read += 1 }
            let a = read < heard.count ? heard[read] : nil
            if a != nil { read += 1 }
            lock.unlock()
            if let a { return a }
            precondition(Date() < end, "media: no answer: \(what)")
            Thread.sleep(forTimeInterval: 0.002)
        }
    }

    func expect(_ what: String, _ state: String, id: UInt32, at: Int? = nil, code: MediaFailure.Code? = nil) {
        let a = next(what)
        precondition(a.state == state && a.id == id && a.code == code?.rawValue && (at == nil || a.at == Int64(at!)), "media: \(what): \(a)")
        precondition(state != "failed" || a.why?.isEmpty == false, "media: \(what): no reason")
    }

    /// The whole file, never more than MediaWindow ahead of the last "got".
    func sendAll(_ id: UInt32, _ d: Data, from: Int = 0) {
        var at = from, told = from
        let end = Date() + 8
        while at < d.count {
            if let a = all.last(where: { $0.id == id && $0.state == "got" }) { told = max(told, Int(a.at)) }
            if at + 32 << 10 - told > 512 << 10 {
                precondition(Date() < end, "media: the window stays shut")
                Thread.sleep(forTimeInterval: 0.001)
                continue
            }
            piece(id, at, d[at..<min(at + 32 << 10, d.count)])
            at += 32 << 10
        }
    }
}

func noise(_ n: Int, _ seed: UInt8) -> Data {
    var x = UInt32(seed) + 1
    return Data((0..<n).map { _ in x = x &* 1_664_525 &+ 1_013_904_223; return UInt8(truncatingIfNeeded: x >> 16) })
}

func testMedia() {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("media-\(getpid())")
    defer { try? FileManager.default.removeItem(at: base) }
    let inbox = base.appendingPathComponent("inbox")
    func left() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: inbox.path).count) ?? 0 }
    func settle(_ what: String, _ ok: () -> Bool) {
        let end = Date() + 8
        while !ok() { precondition(Date() < end, "media: \(what)"); Thread.sleep(forTimeInterval: 0.005) }
    }
    var room: Int64 = 1 << 40
    let album = Album(base.appendingPathComponent("album"))
    func fresh(keep: TimeInterval = 100) -> MediaReceiver { MediaReceiver(library: album, folder: inbox, keep: keep, free: { _ in room }) }
    let a = noise(1_300_001, 1), b = noise(200_000, 2)

    // Leftovers of an earlier run go away.
    try! FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
    try! a.write(to: inbox.appendingPathComponent("old.mov"))
    let r = fresh()
    settle("leftovers") { left() == 0 }
    let names = NSMutableArray()
    r.onChange = { names.add($0 ?? "-") }

    // A whole file, and the panel hears of it at least every 128 KB.
    var p = TestPanel(r)
    p.offer(1, a)
    p.expect("a file", "ready", id: 1, at: 0)
    p.sendAll(1, a)
    p.expect("a file", "saved", id: 1, at: a.count)
    precondition(try! Data(contentsOf: album.files[0].file) == a && album.files[0].offer.name == "IMG_1.heic" && left() == 0, "media: the file")
    let steps = p.all.filter { $0.state == "got" }.map(\.at)
    precondition(steps.last == Int64(a.count) && zip([0] + steps, steps).allSatisfy { $1 > $0 && $1 - $0 <= 128 << 10 }, "media: got \(steps)")
    precondition(names == ["IMG_1.heic", "-"], "media: names \(names)")

    // The panel did not hear "saved" and offers it again: not into Photos twice. As another file it does go in again.
    p = TestPanel(r)
    p.offer(1, a)
    p.expect("again", "saved", id: 1, at: a.count)
    precondition(album.files.count == 1)
    p.offer(2, a)
    p.expect("the same as another file", "ready", id: 2, at: 0)

    // The connection is lost in the middle; it goes on over the next one, which gets all the answers.
    p.send(2, a, from: 0, to: 416 << 10)
    settle("the first part") { p.all.last?.at == 384 << 10 }
    let before = p.all.count
    let q = TestPanel(r)
    q.offer(2, a)
    q.expect("going on", "ready", id: 2, at: 416 << 10)
    q.sendAll(2, a, from: 416 << 10)
    q.expect("going on", "saved", id: 2)
    precondition(try! Data(contentsOf: album.files[1].file) == a && p.all.count == before, "media: after going on")

    // iOS cleared the temporary files meanwhile: from the start.
    p = TestPanel(r)
    p.offer(20, a)
    p.expect("before the clearing", "ready", id: 20, at: 0)
    p.send(20, a, from: 0, to: 256 << 10)
    settle("before the clearing") { p.all.last?.at == 256 << 10 }
    for f in try! FileManager.default.contentsOfDirectory(atPath: inbox.path) { try! FileManager.default.removeItem(at: inbox.appendingPathComponent(f)) }
    p.offer(20, a)
    p.expect("after the clearing", "ready", id: 20, at: 0)

    // Not the same file under the same number: from the start.
    p = TestPanel(r)
    p.offer(3, a)
    p.expect("first", "ready", id: 3, at: 0)
    p.send(3, a, from: 0, to: 96 << 10)
    p.offer(3, b)
    p.expect("another under its number", "ready", id: 3, at: 0)
    precondition(left() == 1, "media: the first one's part is still there")
    p.sendAll(3, b)
    p.expect("another under its number", "saved", id: 3)

    // Damaged, and sent again from the start.
    p.offer(4, b, sha: String(repeating: "0a", count: 32))
    p.expect("damaged", "ready", id: 4, at: 0)
    p.sendAll(4, b)
    p.expect("damaged", "failed", id: 4, code: .broken)
    precondition(left() == 0 && album.files.count == 3)
    p.offer(4, b)
    p.expect("damaged, again", "ready", id: 4, at: 0)

    // Pieces that do not fit.
    p.piece(4, 100, b.prefix(100))
    p.expect("a gap", "failed", id: 4, code: .broken)
    p.piece(4, 0, b.prefix(100))  // still on its way: nothing
    p.offer(5, b.prefix(10))
    p.expect("a small one", "ready", id: 5, at: 0)
    p.piece(5, 0, b.prefix(11))
    p.expect("more than its size", "failed", id: 5, code: .broken)
    p.say("d", Data([1, 2]))
    p.say("x", Data([1]))
    p.say("m", Data("{".utf8))

    // Withdrawn.
    p.offer(6, a)
    p.expect("before it is withdrawn", "ready", id: 6, at: 0)
    p.send(6, a, from: 0, to: 64 << 10)
    p.say("x", Data(le: 77))
    p.say("x", Data(le: 6))
    p.expect("withdrawn", "failed", id: 6, at: 64 << 10, code: .gone)
    p.send(6, a, from: 64 << 10, to: 128 << 10)
    settle("withdrawn") { left() == 0 }

    // Two in a row: the second one counts.
    p.offer(7, a)
    p.offer(8, b, name: "../../b.mov", type: "mov")
    p.expect("two in a row", "ready", id: 7, at: 0)
    p.expect("two in a row", "ready", id: 8, at: 0)
    p.send(7, a, from: 0, to: 32 << 10)
    p.sendAll(8, b)
    p.expect("two in a row", "saved", id: 8)
    precondition(left() == 0 && album.files.last?.offer.isVideo == true)

    // What it does not take.
    p.offer(9, b, type: "webp")
    p.expect("a type", "failed", id: 9, code: .type)
    p.offer(9, b, size: 0)
    p.expect("nothing in it", "failed", id: 9, code: .broken)
    p.offer(9, b, sha: "abc")
    p.expect("no digest", "failed", id: 9, code: .broken)
    p.say("m", Data(#"{"id":9,"name":5}"#.utf8))
    p.expect("half an offer", "failed", id: 9, code: .broken)
    room = MediaReceiver.reserve + Int64(b.count) - 1
    p.offer(9, b)
    p.expect("too large", "failed", id: 9, code: .space)
    room += 1
    p.offer(9, b)
    p.expect("just small enough", "ready", id: 9, at: 0)
    room = 1 << 40

    // The panel goes on while Photos is slow, and one that is being saved is not sent again.
    album.slow = 0.3
    p.sendAll(9, b)
    settle("the last piece") { p.all.last?.at == Int64(b.count) }
    p.offer(9, b)
    p.expect("being saved", "ready", id: 9, at: b.count)
    p.offer(10, a)
    p.expect("the next one meanwhile", "ready", id: 10, at: 0)
    p.expect("being saved", "saved", id: 9)
    album.slow = 0
    p.sendAll(10, a)
    p.expect("the next one", "saved", id: 10)

    // Photos does not take it, or cannot be used from here.
    album.failure = .init(code: .type, why: "Resource validation failed")
    p.offer(11, b)
    p.expect("Photos refuses", "ready", id: 11, at: 0)
    p.sendAll(11, b)
    p.expect("Photos refuses", "failed", id: 11, code: .type)
    precondition(left() == 0)
    album.failure = nil
    album.cannot = .init(code: .photos, why: "not from here")
    p.offer(12, b)
    p.expect("not from here", "failed", id: 12, code: .photos)
    album.cannot = nil

    // The permission: asked for once an offer needs it, by whoever can.
    album.access = .ask
    p.offer(13, b)
    p.expect("nobody can ask", "failed", id: 13, code: .photos)
    var answered: (() -> Void)?
    r.ask = { answered = $0 }
    p.offer(13, b)
    settle("the question") { answered != nil }
    Thread.sleep(forTimeInterval: 0.05)
    precondition(p.all.last?.state == "failed", "media: went on without the answer")
    album.access = .ok
    answered!()
    p.expect("allowed", "ready", id: 13, at: 0)
    album.access = .ask
    answered = nil
    p.offer(14, b)
    settle("the question") { answered != nil }
    p.say("x", Data(le: 14))
    p.expect("withdrawn before the answer", "failed", id: 14, code: .gone)
    answered!()
    answered = nil
    p.offer(15, b)
    settle("the question") { answered != nil }
    album.access = .denied
    answered!()
    p.expect("not allowed", "failed", id: 15, code: .photos)
    album.access = .ok

    // A panel that does not wait for "got", while the disk is slow: the memory stays small, and the file fails.
    p.offer(16, a)
    p.expect("before the flood", "ready", id: 16, at: 0)
    let gate = DispatchSemaphore(value: 0)
    r.onChange = { _ in gate.wait() }  // holds the queue
    p.offer(17, a + a + a)
    p.send(17, a + a + a, from: 0, to: 2 * a.count)
    r.onChange = nil
    for _ in 0..<4 { gate.signal() }
    p.expect("the flood", "ready", id: 17, at: 0)
    settle("the flood") { (p.all.last?.at ?? 0) >= 1 << 20 }
    p.piece(17, 2 * a.count, b)
    p.expect("the flood", "failed", id: 17, code: .broken)
    precondition(p.all.last!.at < 1200 << 10, "media: kept \(p.all.last!.at) bytes of the flood")
    p.offer(18, b)
    p.expect("after the flood", "ready", id: 18, at: 0)
    p.sendAll(18, b)
    p.expect("after the flood", "saved", id: 18)

    // Nobody goes on with it: deleted after its time, and at the end.
    let short = fresh(keep: 0.4)
    p = TestPanel(short)
    p.offer(1, a)
    p.expect("a short life", "ready", id: 1, at: 0)
    p.send(1, a, from: 0, to: 64 << 10)
    settle("a short life") { left() == 1 }
    settle("its end") { left() == 0 }
    p.offer(1, a)
    p.expect("after its end", "ready", id: 1, at: 0)
    short.stop()
    settle("the end") { left() == 0 }
    print("media: ok, \(album.files.count) files")
}
