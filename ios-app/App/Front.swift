import SwiftUI
import UIKit

/// Tells the panel that the app is on the screen. The board that presses Start sees nothing while no broadcast runs, so
/// the panel asks the app to make its whole screen Start, and the app says where the press landed.
final class Front: ObservableObject {
    /// The whole screen is Start.
    @Published private(set) var wide = false
    private var link: PanelLink?
    private var pairing: Pairing?
    private var live = false
    private var asked = 0

    /// While the app is on the screen; again and again is fine.
    func open(_ p: Pairing) {
        guard p != pairing else { return }
        close()
        pairing = p
        let screen = UIScreen.main.bounds.size
        let status: [String: Any] = [
            "model": UIDevice.current.identifier, "system": UIDevice.current.systemVersion,
            "w": Double(screen.width), "h": Double(screen.height),
        ]
        let l = PanelLink(pairing: p, status: try! JSONSerialization.data(withJSONObject: status), queue: .main, front: true)
        l.onWide = { [weak self] on in self?.widen(on) }
        l.onState = { [weak self] s in
            guard let self else { return }
            if s == .up { self.tell() } else { self.widen(false) }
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
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// Every second.
    func beat(live: Bool) {
        self.live = live
        if live, wide { wide = false }  // the same button would stop it
        tell()
    }

    func touched(_ at: CGPoint) {
        let screen = UIScreen.main.bounds.size
        tell(touch: [Double(at.x / screen.width), Double(at.y / screen.height)])
    }

    private func widen(_ on: Bool) {
        asked += 1
        let mine = asked
        wide = on && !live
        if on {
            tell()
            DispatchQueue.main.asyncAfter(deadline: .now() + 40) { [weak self] in  // the panel went away: a person needs the rest
                if let self, mine == self.asked { self.wide = false }
            }
        }
    }

    private func tell(touch: [Double]? = nil) {
        guard let link, link.state == .up else { return }
        // captured: true as soon as the broadcast runs, before its other half has said anything
        var m: [String: Any] = ["live": live, "wide": wide, "captured": UIScreen.main.isCaptured]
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
