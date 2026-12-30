// Plays a moving test picture into the real encoder and connection, at an iPhone 11's size and 60 a second:
//     sender '<phonepanel://pair?…>' [seconds] [front]
// The picture moves for the first two thirds and then stands still. Photos and videos from the panel go into a folder;
// with "front" the broadcast says that it cannot save them, and the app in front, which is here too, takes them.
import CoreMedia
import CoreVideo
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)  // each line at once, into a file too
let key = String(repeating: "A", count: 43)
let good = Pairing(" phonepanel://pair?v=1&id=246f28aa6ad5&k=\(key)&h=mac.local,192.168.1.2&p=7410&n=My+phone%201\n")
precondition(good?.hosts == ["mac.local", "192.168.1.2"] && good?.port == 7410 && good?.key.count == 32 && good?.board == Data([0x24, 0x6f, 0x28, 0xaa, 0x6a, 0xd5]))
precondition(good?.name == "My phone 1")
for bad in ["", "https://pair?v=1", "phonepanel://pair?v=2&id=246f28aa6ad5&k=\(key)&h=a&p=1", "phonepanel://pair?v=1&id=246f&k=\(key)&h=a&p=1",
    "phonepanel://pair?v=1&id=246f28aa6ad5&k=AAAA&h=a&p=1", "phonepanel://pair?v=1&id=246f28aa6ad5&k=\(key)&h=&p=1",
    "phonepanel://pair?v=1&id=246f28aa6ad5&k=\(key)&h=a&p=0", "phonepanel://pair?v=1&id=zz6f28aa6ad5&k=\(key)&h=a&p=1"] {
    precondition(Pairing(bad) == nil, bad)
}
let app = FileManager.default.temporaryDirectory.appendingPathComponent("handover-\(getpid())/X.app")
try! FileManager.default.createDirectory(at: app.appendingPathComponent("_CodeSignature"), withIntermediateDirectories: true)
precondition(Handover.seal(ofApp: app) == nil)
try! Data("signed".utf8).write(to: app.appendingPathComponent("_CodeSignature/CodeResources"))
precondition(Handover.seal(ofApp: app)?.count == 64 && Handover.seal(ofApp: app.appendingPathComponent("PlugIns/B.appex")) == Handover.seal(ofApp: app))
try! FileManager.default.removeItem(at: app.deletingLastPathComponent())

// The app and its extension, both here.
func wait(_ what: String, _ done: () -> Bool) {
    let end = Date() + 8
    while !done() {
        precondition(Date() < end, "handover: \(what)")
        RunLoop.main.run(until: Date() + 0.02)
    }
}
do {
    let other = Pairing("phonepanel://pair?v=1&id=246f28aa6ad5&k=\(key)&h=b&p=1")
    let desk = Desk(keys: [Handover.key("one"), Handover.key("both")])
    let ext = Visitor(queue: .main, keys: [Handover.key("both"), Handover.key("another")])
    let stranger = Visitor(queue: .main, keys: [Handover.key("another")])
    var got: [Pairing?] = [], strange: [Pairing?] = []
    ext.onPairing = { got.append($0) }
    stranger.onPairing = { strange.append($0) }
    desk.pairing = nil
    ext.start()  // before the app is open
    RunLoop.main.run(until: Date() + 0.3)
    desk.open()
    RunLoop.main.run(until: Date() + 2.5)
    precondition(got.isEmpty, "a pairing before there is one")
    desk.pairing = good
    wait("the pairing after a scan") { got == [good] }
    ext.tell(.init(connected: true, text: "up"))
    wait("the extension's report") { desk.report == .init(connected: true, text: "up") }
    desk.pairing = other
    wait("a new pairing") { got == [good, other] }
    stranger.start()
    wait("another copy") { strange == [nil] }
    stranger.tell(.init(connected: false, text: "forged"))
    RunLoop.main.run(until: Date() + 0.3)
    precondition(desk.report?.text == "up", "believed another copy")
    stranger.stop()
    desk.close()
    precondition(desk.report == nil)
    desk.open()
    wait("the way back after the app was away") { desk.open(); return got.count == 3 }
    ext.tell(.init(connected: false, text: "again"))
    wait("a report after that") { desk.report?.text == "again" }
    ext.stop()
    wait("the end of the broadcast") { desk.report == nil }
    precondition(Handover.pairing == other, "the copy")
    desk.close()
    Handover.pairing = nil
    print("handover: ok")
}
testMedia()

guard CommandLine.arguments.count > 1, let pairing = Pairing(CommandLine.arguments[1]) else {
    print("usage: sender '<pairing link>' [seconds] [front]")
    exit(2)
}
let seconds = CommandLine.arguments.count > 2 ? Double(CommandLine.arguments[2]) ?? 12 : 12
let w = 828, h = 1792
var pool: CVPixelBufferPool?
CVPixelBufferPoolCreate(nil, nil, [
    kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
    kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
] as CFDictionary, &pool)

// A list that scrolls, like a page of text: rows of blocks on white.
let page: [UInt8] = {
    var p = [UInt8](repeating: 245, count: w * h * 2)
    var seed: UInt32 = 1
    func rnd(_ n: Int) -> Int { seed = seed &* 1_664_525 &+ 1_013_904_223; return Int(seed >> 8) % n }
    for row in stride(from: 20, to: h * 2 - 40, by: 36) {
        var x = 40
        while x < w - 80 {
            let len = 20 + rnd(90), shade = UInt8(20 + rnd(80))
            for y in row..<row + 18 where y % 3 != 0 { for i in x..<min(x + len, w - 40) where i % 7 > 1 { p[y * w + i] = shade } }
            x += len + 14
        }
    }
    return p
}()

func picture(_ scroll: Int) -> CVPixelBuffer {
    var b: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, pool!, &b)
    let b1 = b!
    CVPixelBufferLockBaseAddress(b1, [])
    let y = CVPixelBufferGetBaseAddressOfPlane(b1, 0)!, stride = CVPixelBufferGetBytesPerRowOfPlane(b1, 0)
    page.withUnsafeBytes { src in
        for r in 0..<h { memcpy(y + r * stride, src.baseAddress! + ((r + scroll) % (h * 2)) * w, w) }
    }
    memset(CVPixelBufferGetBaseAddressOfPlane(b1, 1)!, 128, CVPixelBufferGetBytesPerRowOfPlane(b1, 1) * h / 2)
    CVPixelBufferUnlockBaseAddress(b1, [])
    return b1
}

let inFront = CommandLine.arguments.dropFirst(3).first == "front"
let photos = FileManager.default.temporaryDirectory.appendingPathComponent("sender-photos-\(getpid())")
func receiver(_ who: String, cannot: MediaFailure? = nil) -> MediaReceiver {
    let album = Album(photos.appendingPathComponent(who))
    album.cannot = cannot
    album.onSaved = { print("\(who) saved \($0.name): \($1.path)") }
    return MediaReceiver(library: album, folder: photos.appendingPathComponent("\(who)-inbox"))
}
let front = !inFront ? nil : {
    let media = receiver("front"), queue = DispatchQueue(label: "front")
    let link = PanelLink(pairing: pairing, status: {
        Data(#"{"model":"iPhone12,1","system":"test","w":414,"h":896,"media":1,"photos":"ok"}"#.utf8)
    }, queue: queue, front: true)
    link.onMedia = { media.take($0, $1, answer: $2) }
    link.onState = { print("front:", $0) }
    link.start()
    let beat = DispatchSource.makeTimerSource(queue: queue)
    beat.schedule(deadline: .now(), repeating: 1)
    beat.setEventHandler { link.send("f", Data(#"{"live":true,"wide":false,"photos":"ok"}"#.utf8)) }
    beat.resume()
    return beat
}()
let streamer = Streamer(
    pairing: pairing, model: "iPhone12,1", system: "test",
    media: receiver("broadcast", cannot: inFront ? .init(code: .photos, why: "Not from the broadcast.") : nil))
streamer.onState = { print("link:", $0) }
streamer.start()
let begin = DispatchTime.now(), frames = Int(seconds * 40)
for i in 0..<frames {
    streamer.picture(picture(i * 14))
    let next = begin + .microseconds(16_667 * (i + 1))
    let left = Double(next.uptimeNanoseconds) - Double(DispatchTime.now().uptimeNanoseconds)
    if left > 0 { Thread.sleep(forTimeInterval: left / 1e9) }
}
Thread.sleep(forTimeInterval: seconds / 3)
streamer.queue.sync { print("made \(frames), sent \(streamer.pictures), skipped \(streamer.skipped), flushed \(streamer.flushed), last bit rate \(streamer.bitrate / 1000) kbit/s") }
streamer.stop("test over")
Thread.sleep(forTimeInterval: 0.3)
