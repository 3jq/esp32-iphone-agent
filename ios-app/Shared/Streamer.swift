import CoreMedia
import Foundation

/// The screen's pictures in, the panel's connection out. A slow network costs pictures and sharpness, never delay:
/// while the panel has not said that earlier pictures arrived, new ones are skipped before they are encoded, so the
/// ones sent still decode. When that happens a lot, the bit rate goes down until it stops.
final class Streamer {
    struct Quality {
        var longest = 1280
        var bitrate = 6_000_000
        var least = 800_000
    }

    /// How long a picture may be on its way before new ones wait for it, in ms.
    static let late: UInt32 = 150

    let queue = DispatchQueue(label: "panel.stream", qos: .userInteractive)
    private let link: PanelLink
    private let quality: Quality
    private var encoder: ScreenEncoder?
    private var source = (0, 0)
    private var last: CVPixelBuffer?
    private var lastTS: UInt32 = 0
    private var sentAt = DispatchTime.now()
    private var sharp = true  // the last picture was sent again once the screen stood still
    private var owed = false  // the newest picture was skipped
    private var wantKey = true
    private var up = false
    private var timer: DispatchSourceTimer?
    private var onTheWay: [(ts: UInt32, bytes: Int)] = []  // given to the encoder, and the panel has not said that it has them
    private var inside = 0  // of those, still in the encoder
    private var nudges = 0
    private var keyTS: UInt32?  // the keyframe asked of the encoder
    private(set) var bitrate: Int
    private var window = (made: 0, skipped: 0, arrived: 0, ticks: 0, calm: 0)
    private(set) var pictures = 0
    private(set) var skipped = 0
    private(set) var flushed = 0

    var onState: ((PanelLink.State) -> Void)?

    /// media: takes photos and videos over the same connection.
    init(pairing: Pairing, model: String, system: String, quality: Quality = Quality(), media: MediaReceiver? = nil) {
        self.quality = quality
        bitrate = quality.bitrate
        link = PanelLink(pairing: pairing, status: {
            var s: [String: Any] = ["model": model, "system": system, "front": true]  // the app of this version tells when it is in front
            if let media {
                s["media"] = 1
                s["photos"] = media.access.rawValue
            }
            return try! JSONSerialization.data(withJSONObject: s)
        }, queue: queue)
        link.onMedia = { media?.take($0, $1, answer: $2) }
        link.onState = { [weak self] s in
            self?.up = s == .up
            self?.onTheWay = []
            self?.onState?(s)
        }
        link.onArrived = { [weak self] ts in
            guard let self else { return }
            while let u = self.onTheWay.first, Int32(bitPattern: u.ts &- ts) <= 0 {
                self.window.arrived += u.bytes
                self.onTheWay.removeFirst()
            }
            if self.owed, !self.behind, let p = self.last { self.encode(p) }  // the newest one skipped, at once
        }
        link.onKeyframe = { [weak self] in
            guard let self else { return }
            self.wantKey = true
            self.again()
        }
    }

    func start() {
        queue.async { [self] in
            link.start()
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: .milliseconds(100), leeway: .milliseconds(20))
            t.setEventHandler { [weak self] in self?.idle() }
            t.resume()
            timer = t
        }
    }

    func stop(_ why: String) {
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            link.stop(why)
            encoder?.close()
            encoder = nil
            last = nil
        }
    }

    /// A new picture of the screen. Returns at once.
    func picture(_ p: CVPixelBuffer) {
        queue.async { [self] in
            last = p
            sharp = false
            nudges = 0
            guard up else { return }
            window.made += 1
            if behind {
                skipped += 1
                window.skipped += 1
                owed = true
                return
            }
            encode(p)
        }
    }

    private var behind: Bool {
        guard let oldest = onTheWay.first else { return false }
        return Int32(bitPattern: now() &- oldest.ts) > Int32(Self.late) || inside > 4
            || onTheWay.reduce(0) { $0 + $1.bytes } * 8 > bitrate / 5  // more than the network takes in 0.2 s
    }

    private func now() -> UInt32 {
        UInt32(truncatingIfNeeded: Int64(CMClockGetTime(CMClockGetHostTimeClock()).seconds * 1000))
    }

    private func encode(_ p: CVPixelBuffer) {
        let size = (CVPixelBufferGetWidth(p), CVPixelBufferGetHeight(p))
        if encoder == nil || size != source {
            source = size
            encoder?.close()
            encoder = ScreenEncoder(sourceWidth: size.0, sourceHeight: size.1, longest: quality.longest, bitrate: quality.bitrate) {
                [weak self] ts, unit in self?.queue.async { self?.encoded(ts, unit) }
            }
            inside = 0
            encoder?.bitrate = bitrate
            wantKey = true
        }
        let ts = stamp()
        lastTS = ts
        owed = false
        onTheWay.append((ts, 0))
        if wantKey { keyTS = ts }
        inside += 1
        sentAt = .now()
        encoder?.encode(p, ts: ts, key: wantKey)
        wantKey = false
    }

    /// Always rising: the panel drops repeats.
    private func stamp() -> UInt32 {
        let t = now()
        return Int32(bitPattern: t &- lastTS) > 0 ? t : lastTS &+ 1
    }

    private func again() {
        if up, let p = last { encode(p) }
    }

    /// Ten times a second: sharpen a still screen once, and say that it is still.
    private func idle() {
        guard up else { return }
        adapt()
        let quiet = Double(DispatchTime.now().uptimeNanoseconds - sentAt.uptimeNanoseconds) / 1e9
        if inside > 0, quiet > 0.1 {
            // Some encoders keep the last picture until the next one comes, which waits for this one. The same picture
            // again pushes it out. Flushing does too, but costs a keyframe: only once the screen stands still.
            nudges += 1
            if nudges < 4, let p = last { return encode(p) }
            flushed += 1
            encoder?.flush()
        }
        guard quiet > 0.25, onTheWay.isEmpty || quiet > 2 else { return }
        if !sharp, let p = last {
            sharp = true
            encode(p)
        } else {
            link.send("t", Data(le: stamp()))
        }
    }

    /// Twice a second: fewer bits when pictures had to be skipped, more again after two calm seconds.
    private func adapt() {
        window.ticks += 1
        guard window.ticks >= 5 else { return }
        let (made, missed, arrived) = (window.made, window.skipped, window.arrived * 16)
        window = (0, 0, 0, 0, missed == 0 ? window.calm + 1 : 0)
        if made >= 3, missed * 8 > made {  // to what the network took, if that is less
            bitrate = max(quality.least, min(bitrate * 7 / 10, max(arrived, bitrate / 5) * 8 / 10))
        } else if window.calm >= 4, bitrate < quality.bitrate {
            bitrate = min(quality.bitrate, bitrate * 6 / 5)
            window.calm = 3
        }
        encoder?.bitrate = bitrate
    }

    private func encoded(_ ts: UInt32, _ unit: ScreenEncoder.Unit?) {
        inside = max(0, inside - 1)
        guard let u = unit else {  // dropped before it was encoded: what follows still decodes
            onTheWay.removeAll { $0.ts == ts }
            if ts == keyTS { wantKey = true }
            sharp = false
            return
        }
        guard up else { return }
        if let i = onTheWay.firstIndex(where: { $0.ts == ts }) { onTheWay[i].bytes = u.data.count }
        pictures += 1
        if let c = u.config { link.send("v", Data([8]) + Data(le: u.ts) + c) }
        link.send("v", Data([u.key ? 4 : 0]) + Data(le: u.ts) + u.data)
    }
}
