import CoreMedia
import ReplayKit
import UIKit

/// iOS runs this while the screen is broadcast, whatever app is in front, and hands it every new picture.
final class SampleHandler: RPBroadcastSampleHandler {
    private let queue = DispatchQueue(label: "panel.broadcast")
    private lazy var visitor = Visitor(queue: queue)
    private var beat: DispatchSourceTimer?
    private var pairing: Pairing?
    private var report = Handover.Report(connected: false, text: "Connecting")
    private let media = MediaReceiver(library: PhotoLibrary(inExtension: true))
    private var over = false

    private let lock = NSLock()
    private var current: Streamer?
    /// Changed on the queue, read where iOS delivers the pictures.
    private var streamer: Streamer? {
        get { lock.lock(); defer { lock.unlock() }; return current }
        set { lock.lock(); defer { lock.unlock() }; current = newValue }
    }

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        queue.async { [self] in
            if let p = Handover.pairing { send(with: p) }
            visitor.onPairing = { [weak self] p in
                guard let self, !self.over else { return }
                guard let p else {
                    if self.streamer == nil { self.fail("Phone Panel and its broadcast do not recognize each other (\(Handover.keys.count)). Install it again.") }
                    return
                }
                guard p != self.pairing else { return }
                Handover.pairing = p
                self.send(with: p)
            }
            media.onChange = { [weak self] name in
                self?.queue.async {
                    guard let self, !self.over else { return }
                    self.report.saving = name
                    self.visitor.tell(self.report)
                }
            }
            visitor.start()
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 0.5, repeating: 2)
            t.setEventHandler { [weak self] in if let self { self.visitor.tell(self.report) } }
            t.resume()
            beat = t
            queue.asyncAfter(deadline: .now() + 5) { [weak self] in
                if let self, self.streamer == nil { self.fail("Open Phone Panel, scan the code from the panel, and tap Start there.") }
            }
        }
    }

    private func send(with p: Pairing) {
        streamer?.stop("paired again")
        pairing = p
        let s = Streamer(pairing: p, model: Self.model, system: UIDevice.current.systemVersion, media: media)
        s.onState = { [weak self, weak s] state in
            self?.queue.async {
                guard let self, let s, s === self.streamer else { return }
                switch state {
                case .connecting: self.say("Connecting")
                case .up: self.say("The panel shows this phone's screen", connected: true)
                case .failed(let why): self.say("Trying again: \(why)")
                case .refused(let why):  // with an old copy of the pairing, unless the app gives a newer one
                    self.queue.asyncAfter(deadline: .now() + 1) { if s === self.streamer { self.fail(why) } }
                }
            }
        }
        streamer = s
        s.start()
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with type: RPSampleBufferType) {
        guard type == .video, CMSampleBufferIsValid(sampleBuffer), let p = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        streamer?.picture(p)
    }

    override func broadcastFinished() {
        queue.sync { end("the broadcast was stopped") }
        Thread.sleep(forTimeInterval: 0.2)  // iOS ends the process once this returns: let the goodbye out
    }

    private func say(_ text: String, connected: Bool = false) {
        report = .init(connected: connected, text: text, saving: connected ? report.saving : nil)
        visitor.tell(report)
    }

    private func end(_ why: String) {
        over = true
        beat?.cancel()
        visitor.stop()
        streamer?.stop(why)
        streamer = nil
        media.stop()
    }

    /// Ends the broadcast; iOS shows the reason.
    private func fail(_ why: String) {
        guard !over else { return }
        end(why)
        finishBroadcastWithError(NSError(domain: "PhonePanel", code: 1, userInfo: [
            NSLocalizedDescriptionKey: why, NSLocalizedFailureReasonErrorKey: why,
        ]))
    }

    /// The model identifier, such as iPhone12,1.
    private static let model: String = {
        var u = utsname()
        uname(&u)
        return withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }()
}
