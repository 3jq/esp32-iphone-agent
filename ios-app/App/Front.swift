import SwiftUI
import UIKit

/// Tells the panel that the app is on the screen. The board that presses Start sees nothing while no broadcast runs, so
/// the panel asks the app to make its whole screen Start, and the app says where the press landed.
///
/// It also takes photos and videos, and asks for the permission to save them, for the broadcast extension too. iOS shows
/// that question in the middle of the screen, where the panel presses Start Broadcast without seeing anything. So the two
/// exclude each other: no question while the panel may be about to press, and no full-screen Start while there is one,
/// without which the panel does not press.
final class Front: ObservableObject {
    /// The whole screen is Start.
    @Published private(set) var wide = false
    @Published private(set) var photos = MediaAccess.ok
    /// The photo or video that is coming in here; the extension's own are in its report.
    @Published private(set) var saving: String?
    private var link: PanelLink?
    private var pairing: Pairing?
    private var live = false
    private var asked = 0
    private let library = PhotoLibrary()
    private let media: MediaReceiver
    private var asking = false  // iOS's question about Photos is on the screen
    private var offers: [() -> Void] = []  // wait for its answer
    private var calm = Date.distantPast  // until then the panel may press Start

    init() {
        media = MediaReceiver(library: library)
        media.ask = { [weak self] then in
            DispatchQueue.main.async {
                self?.offers.append(then)
                self?.look()
            }
        }
        media.onChange = { [weak self] name in DispatchQueue.main.async { self?.saving = name } }
    }

    /// While the app is on the screen; again and again is fine.
    func open(_ p: Pairing) {
        guard p != pairing else { return }
        close()
        pairing = p
        let screen = UIScreen.main.bounds.size
        let l = PanelLink(pairing: p, status: { [library] in
            try! JSONSerialization.data(withJSONObject: [
                "model": UIDevice.current.identifier, "system": UIDevice.current.systemVersion,
                "w": Double(screen.width), "h": Double(screen.height), "media": 1, "photos": library.access.rawValue,
            ] as [String: Any])
        }, queue: .main, front: true)
        l.onWide = { [weak self] on in self?.widen(on) }
        l.onMedia = { [media] in media.take($0, $1, answer: $2) }
        l.onState = { [weak self] s in
            guard let self else { return }
            if s == .up {
                self.startMayCome(within: 12)  // the panel opens the app to press Start
                self.tell()
            } else {
                self.widen(false)
                self.pause()
            }
        }
        link = l
        l.start()
        UIApplication.shared.isIdleTimerDisabled = true  // a locked phone can only be helped by hand
    }

    func close() {
        link?.stop("the app is not on the screen")
        link = nil
        pairing = nil
        wide = false
        pause()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// Every second.
    func beat(live: Bool) {
        if live, !self.live { calm = min(calm, Date() + 3) }  // it runs, and the panel leaves it alone
        let ended = self.live && !live
        self.live = live
        if ended { startMayCome(within: 40) }  // the panel starts it again, after half a minute at most
        if live, wide { wide = false }  // the same button would stop it
        look()
        tell()
    }

    func touched(_ at: CGPoint) {
        startMayCome(within: 25)
        let screen = UIScreen.main.bounds.size
        tell(touch: [Double(at.x / screen.width), Double(at.y / screen.height)])
    }

    private func widen(_ on: Bool) {
        asked += 1
        let mine = asked
        if on || wide { startMayCome(within: 25) }  // between its presses
        wide = on && !live && !asking
        if on {
            tell()
            DispatchQueue.main.asyncAfter(deadline: .now() + 40) { [weak self] in  // the panel went away: a person needs the rest
                if let self, mine == self.asked { self.wide = false }
            }
        }
    }

    // MARK: Photos and videos

    /// The person's button. Otherwise the first file asks.
    func askForPhotos() {
        guard !asking, !wide else { return }
        asking = true
        PhotoLibrary.ask { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.asking = false
                self.answered()  // whatever iOS says now: it is not asked again for the same file
                self.look()
                self.tell()
            }
        }
    }

    private func look() {
        let now = library.access
        if now != photos { photos = now }
        if now != .ask {
            answered()
        } else if !offers.isEmpty, Date() >= calm {
            askForPhotos()
        }
    }

    private func answered() {
        offers.forEach { $0() }
        offers = []
    }

    private func startMayCome(within seconds: TimeInterval) {
        if !live { calm = max(calm, Date() + seconds) }
    }

    /// The connection is gone: the panel offers its file again over the next one.
    private func pause() {
        offers = []
        saving = nil
    }

    private func tell(touch: [Double]? = nil) {
        guard let link, link.state == .up else { return }
        // captured: true as soon as the broadcast runs, before its other half has said anything
        var m: [String: Any] = ["live": live, "wide": wide, "captured": UIScreen.main.isCaptured, "photos": photos.rawValue]
        if let touch { m["touch"] = touch }
        link.send("f", try! JSONSerialization.data(withJSONObject: m))
    }
}

extension UIDevice {
    /// Such as iPhone12,1.
    var identifier: String {
        var u = utsname()
        uname(&u)
        return withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
