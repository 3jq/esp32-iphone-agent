import CoreMedia
import ReplayKit
import UIKit

/// iOS runs this while the screen is broadcast, whatever app is in front, and hands it every new picture.
final class SampleHandler: RPBroadcastSampleHandler {
    private var streamer: Streamer?
    private var beat: DispatchSourceTimer?
    private var connected = false
    private var text = "Connecting"

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        guard SharedState.works else { return fail("Phone Panel was installed without its App Group. Install it again.") }
        guard let pairing = SharedState.pairing else {
            return fail("Open Phone Panel and scan the code from the panel first.")
        }
        let s = Streamer(pairing: pairing, model: Self.model, system: UIDevice.current.systemVersion)
        s.onState = { [weak self] state in  // on the streamer's queue, as the timer below
            guard let self else { return }
            self.connected = state == .up
            switch state {
            case .connecting: self.text = "Connecting"
            case .up: self.text = "The panel shows this phone's screen"
            case .failed(let why): self.text = "Trying again: \(why)"
            case .refused(let why): self.fail(why)
            }
            self.report()
        }
        let t = DispatchSource.makeTimerSource(queue: s.queue)
        t.schedule(deadline: .now(), repeating: 2)
        t.setEventHandler { [weak self] in self?.report() }
        t.resume()
        beat = t
        streamer = s
        s.start()
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with type: RPSampleBufferType) {
        guard type == .video, CMSampleBufferIsValid(sampleBuffer), let p = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        streamer?.picture(p)
    }

    override func broadcastFinished() {
        beat?.cancel()
        streamer?.stop("the broadcast was stopped")
        SharedState.report = nil
        Thread.sleep(forTimeInterval: 0.2)  // iOS ends the process once this returns: let the goodbye out
    }

    private func report() {
        SharedState.report = .init(connected: connected, text: text, at: Date())
    }

    /// Ends the broadcast; iOS shows the reason.
    private func fail(_ why: String) {
        beat?.cancel()
        SharedState.report = .init(connected: false, text: why, at: Date())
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
