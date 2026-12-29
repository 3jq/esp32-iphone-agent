// Plays a moving test picture into the real encoder and connection, at an iPhone 11's size and 60 a second:
//     sender '<phonepanel://pair?…>' [seconds]
// The picture moves for the first two thirds and then stands still.
import CoreMedia
import CoreVideo
import Foundation

let key = String(repeating: "A", count: 43)
let good = Pairing(" phonepanel://pair?v=1&id=246f28aa6ad5&k=\(key)&h=mac.local,192.168.1.2&p=7410&n=My+phone%201\n")
precondition(good?.hosts == ["mac.local", "192.168.1.2"] && good?.port == 7410 && good?.key.count == 32 && good?.board == Data([0x24, 0x6f, 0x28, 0xaa, 0x6a, 0xd5]))
precondition(good?.name == "My phone 1")
for bad in ["", "https://pair?v=1", "phonepanel://pair?v=2&id=246f28aa6ad5&k=\(key)&h=a&p=1", "phonepanel://pair?v=1&id=246f&k=\(key)&h=a&p=1",
    "phonepanel://pair?v=1&id=246f28aa6ad5&k=AAAA&h=a&p=1", "phonepanel://pair?v=1&id=246f28aa6ad5&k=\(key)&h=&p=1",
    "phonepanel://pair?v=1&id=246f28aa6ad5&k=\(key)&h=a&p=0", "phonepanel://pair?v=1&id=zz6f28aa6ad5&k=\(key)&h=a&p=1"] {
    precondition(Pairing(bad) == nil, bad)
}
let entitled: [String: Any] = ["Name": "x", "Entitlements": ["com.apple.security.application-groups": ["group.a.TEAM"]]]
let profile = Data([0x30, 0x82, 0xff, 0]) + (try! PropertyListSerialization.data(fromPropertyList: entitled, format: .xml, options: 0)) + Data([0, 1, 2])
precondition(SharedState.groups(inProfile: profile) == ["group.a.TEAM"] && SharedState.groups(inProfile: Data([1, 2])) == [])

guard CommandLine.arguments.count > 1, let pairing = Pairing(CommandLine.arguments[1]) else {
    print("usage: sender '<pairing link>' [seconds]")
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

let streamer = Streamer(pairing: pairing, model: "iPhone12,1", system: "test")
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
