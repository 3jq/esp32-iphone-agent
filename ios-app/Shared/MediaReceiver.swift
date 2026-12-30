import CryptoKit
import Foundation

/// A photo or video the panel offers. The messages are described in cli/internal/proto/media.go.
struct MediaOffer: Decodable, Equatable {
    var id: UInt32
    var name: String
    var type: String
    var size: Int64
    var sha256: String

    /// What iOS calls the types the panel sends.
    static let types = [
        "jpeg": "public.jpeg", "png": "public.png", "heic": "public.heic", "mp4": "public.mpeg-4", "mov": "com.apple.quicktime-movie",
    ]
    var isVideo: Bool { type == "mp4" || type == "mov" }

    func same(_ o: MediaOffer) -> Bool { id == o.id && size == o.size && sha256.lowercased() == o.sha256.lowercased() }
}

struct MediaAnswer: Codable, Equatable {
    var id: UInt32
    var state: String  // ready, got, saved, failed
    var at: Int64 = 0
    var code: String?
    var why: String?
}

struct MediaFailure: Equatable {
    enum Code: String {
        case photos  // not from here, or not without the person's permission: the app in front may be able to
        case space
        case type  // the iPhone does not take this file, however often it is sent
        case broken  // damaged on the way
        case gone  // withdrawn
    }
    var code: Code?  // nil: something else, see why
    var why: String
}

/// Whether this app may add to Photos, in the words of the protocol.
enum MediaAccess: String { case ok, ask, denied }

/// Where a finished file goes: Photos (PhotoLibrary), or a stand-in in the tests.
protocol MediaLibrary: AnyObject {
    var access: MediaAccess { get }
    /// Why this process cannot save although it may.
    var cannot: MediaFailure? { get }
    /// Takes the file away if it can. `done` is called on the queue.
    func save(_ file: URL, _ offer: MediaOffer, on queue: DispatchQueue, done: @escaping (MediaFailure?) -> Void)
}

/// Takes files from the panel, one at a time, piece by piece into a file of its own: the broadcast extension has little
/// memory. All of it happens on a queue of its own, so the picture never waits for the disk. It outlives the connection:
/// a file goes on where it was when the panel offers it again. A new process starts over.
final class MediaReceiver {
    /// Sends an answer over the connection that the message came on, if that is still there.
    typealias Answer = (Data) -> Void

    static let often: Int64 = 128 << 10  // MediaGot: the panel is told at least this often
    /// The panel sends at most 512 KB (MediaWindow) ahead. One that sends much more would fill the memory.
    static let most = 1 << 20
    /// Left free on the iPhone.
    static let reserve: Int64 = 200 << 20

    /// The file that is coming in, nil when none is any more. Called on any queue.
    var onChange: ((String?) -> Void)?
    /// Asks the person for the permission, then calls back on any queue. nil: this process cannot ask.
    var ask: ((@escaping () -> Void) -> Void)?

    private final class Incoming {
        let offer: MediaOffer
        let file: URL
        let handle: FileHandle
        var answer: Answer
        var hash = SHA256()
        var have: Int64 = 0
        var told: Int64 = 0
        var touched = Date()
        var saving = false

        init(_ offer: MediaOffer, in folder: URL, answer: @escaping Answer) throws {
            self.offer = offer
            self.answer = answer
            file = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(offer.type)
            try Data().write(to: file)
            handle = try FileHandle(forUpdating: file)
        }

        /// iOS may clear temporary files while the app sleeps. What is there needs no second reading: `hash` has it all.
        var intact: Bool {
            let there = try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber
            return there?.int64Value == have
        }
    }

    private let library: MediaLibrary
    private let folder: URL
    private let free: (URL) -> Int64
    private let keep: TimeInterval
    private let queue = DispatchQueue(label: "panel.media", qos: .utility)
    private var current: Incoming?
    private var asked: (offer: MediaOffer, answer: Answer)?  // waits for the person's permission
    private var saved: MediaOffer?  // the last one

    private let lock = NSLock()
    private var waiting = 0  // bytes not written yet

    /// Deletes what an earlier run left. A file nobody goes on with is kept for a day.
    init(
        library: MediaLibrary, folder: URL = FileManager.default.temporaryDirectory.appendingPathComponent("media"),
        keep: TimeInterval = 24 * 3600, free: @escaping (URL) -> Int64 = MediaReceiver.free
    ) {
        self.library = library
        self.folder = folder
        self.keep = keep
        self.free = free
        queue.async { try? FileManager.default.removeItem(at: folder) }
    }

    var access: MediaAccess { library.access }

    /// A message from the panel: m, d or x. Returns at once.
    func take(_ kind: Character, _ body: Data, answer: @escaping Answer) {
        lock.lock()
        let full = kind == "d" && waiting > Self.most
        if !full { waiting += body.count }
        lock.unlock()
        guard !full else { return }  // the next piece does not fit then, and the panel hears that
        queue.async { [self] in
            switch kind {
            case "m": offered(body, answer)
            case "d": data(body)
            case "x": withdrawn(body)
            default: break
            }
            lock.lock()
            waiting -= body.count
            lock.unlock()
        }
    }

    /// Nothing more comes: deletes the part that is there.
    func stop() {
        queue.async { [self] in
            asked = nil
            drop()
        }
    }

    // MARK: On the queue

    private func offered(_ body: Data, _ answer: @escaping Answer) {
        guard let o = try? JSONDecoder().decode(MediaOffer.self, from: body) else {
            struct Only: Decodable { var id: UInt32 }
            if let o = try? JSONDecoder().decode(Only.self, from: body) {
                refuse(o.id, .init(code: .broken, why: "The app does not understand the panel's offer."), answer)
            }
            return
        }
        asked = nil
        if let s = saved, s.same(o) {  // the panel did not hear it before the connection was lost: not into Photos twice
            return say(.init(id: o.id, state: "saved", at: o.size), answer)
        }
        if let f = current, f.saving, f.offer.same(o) {  // all here; saved or failed follows
            f.answer = answer
            return say(.init(id: o.id, state: "ready", at: f.have), answer)
        }
        guard MediaOffer.types[o.type] != nil else {
            return refuse(o.id, .init(code: .type, why: "The app does not know files of the type \(o.type.prefix(20))."), answer)
        }
        guard o.size > 0, Data(hex: o.sha256)?.count == SHA256.byteCount else {
            return refuse(o.id, .init(code: .broken, why: "The app does not understand the panel's offer."), answer)
        }
        switch library.access {
        case .ok: break
        case .ask where ask != nil:
            asked = (o, answer)
            ask? { [weak self] in
                self?.queue.async {
                    guard let self, let (o, answer) = self.asked else { return }
                    self.asked = nil
                    if self.library.access == .ok { self.begin(o, answer) } else { self.refuse(o.id, Self.notAllowed, answer) }
                }
            }
            return
        default: return refuse(o.id, Self.notAllowed, answer)
        }
        begin(o, answer)
    }

    static let notAllowed = MediaFailure(code: .photos, why: "Phone Panel may not add to Photos on this iPhone yet.")

    private func begin(_ o: MediaOffer, _ answer: @escaping Answer) {
        if let f = library.cannot { return refuse(o.id, f, answer) }
        if let f = current, !f.offer.same(o) || !f.intact { drop() }
        let left = free(folder.deletingLastPathComponent()), more = o.size - (current?.have ?? 0)
        guard left - Self.reserve >= more else {
            drop()
            let size = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            return refuse(o.id, .init(code: .space, why: "The iPhone has \(size(left)) free, and the file needs \(size(more)) with some to spare."), answer)
        }
        if let f = current {
            f.answer = answer
        } else {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let f = try Incoming(o, in: folder, answer: answer)
                current = f
                expire(f, in: keep)
            } catch { return refuse(o.id, .init(why: error.localizedDescription), answer) }
        }
        guard let f = current else { return }
        f.touched = Date()
        f.told = f.have
        onChange?(o.name)
        say(.init(id: o.id, state: "ready", at: f.have), answer)
    }

    private func data(_ d: Data) {
        // Not for the current file: on its way when that one failed or was withdrawn.
        guard d.count > 12, let f = current, !f.saving, d.le32(0) == f.offer.id else { return }
        let at = UInt64(d.le32(4)) | UInt64(d.le32(8)) << 32, bytes = d.dropFirst(12)
        guard at == UInt64(f.have), Int64(bytes.count) <= f.offer.size - f.have else {
            return fail(f, .init(code: .broken, why: "A piece of the file is missing."))
        }
        do { try f.handle.write(contentsOf: bytes) } catch {
            return fail(f, .init(code: free(folder) < Self.reserve ? .space : nil, why: error.localizedDescription))
        }
        f.hash.update(data: bytes)
        f.have += Int64(bytes.count)
        f.touched = Date()
        if f.have - f.told >= Self.often || f.have == f.offer.size {
            f.told = f.have
            say(.init(id: f.offer.id, state: "got", at: f.have), f.answer)
        }
        if f.have == f.offer.size { finish(f) }
    }

    private func withdrawn(_ d: Data) {
        guard d.count == 4 else { return }
        let id = d.le32(0), gone = MediaFailure(code: .gone, why: "Withdrawn.")
        if let a = asked, a.offer.id == id {
            asked = nil
            refuse(id, gone, a.answer)
        } else if let f = current, !f.saving, f.offer.id == id {  // while it is being saved: how that ends is the answer
            fail(f, gone)
        }
    }

    private func finish(_ f: Incoming) {
        guard f.hash.finalize().elementsEqual(Data(hex: f.offer.sha256) ?? Data()) else {
            return fail(f, .init(code: .broken, why: "The file arrived damaged."))
        }
        f.saving = true
        try? f.handle.close()  // Photos does not take over a file that is open
        library.save(f.file, f.offer, on: queue) { [self] failure in
            if let failure { return fail(f, failure) }
            saved = f.offer
            forget(f)
            say(.init(id: f.offer.id, state: "saved", at: f.have), f.answer)
        }
    }

    private func fail(_ f: Incoming, _ why: MediaFailure) {
        forget(f)
        refuse(f.offer.id, why, f.answer, at: f.have)
    }

    private func drop() {
        guard let f = current else { return }
        guard f.saving else { return forget(f) }
        current = nil  // it still goes into Photos
        onChange?(nil)
    }

    private func forget(_ f: Incoming) {
        try? f.handle.close()
        try? FileManager.default.removeItem(at: f.file)
        guard f === current else { return }  // the panel has gone on to the next one
        current = nil
        onChange?(nil)
    }

    private func expire(_ f: Incoming, in time: TimeInterval) {
        queue.asyncAfter(wallDeadline: .now() + time) { [weak self, weak f] in
            guard let self, let f, f === self.current, !f.saving else { return }
            let left = self.keep + f.touched.timeIntervalSinceNow
            if left > 0 { self.expire(f, in: left) } else { self.forget(f) }
        }
    }

    private func refuse(_ id: UInt32, _ f: MediaFailure, _ answer: Answer, at: Int64 = 0) {
        say(.init(id: id, state: "failed", at: at, code: f.code?.rawValue, why: f.why), answer)
    }

    private func say(_ a: MediaAnswer, _ answer: Answer) { answer(try! JSONEncoder().encode(a)) }

    /// What a volume has left, with what iOS would clear for something the person asked for.
    static func free(_ on: URL) -> Int64 {
        let fresh = URL(fileURLWithPath: on.path)  // a URL remembers its first answer
        guard let v = try? fresh.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        else { return .max }  // then writing tells
        return max(v.volumeAvailableCapacityForImportantUsage ?? 0, Int64(v.volumeAvailableCapacity ?? 0))
    }
}
