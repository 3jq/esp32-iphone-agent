import Foundation
import Network

/// Whether the panel's computer can be reached. Also what makes iOS ask for the local network: the broadcast
/// extension uses the app's permission and cannot ask itself.
final class Reach: ObservableObject {
    @Published private(set) var text = ""
    private var connections: [NWConnection] = []
    private var round = 0

    func check(_ p: Pairing) {
        round += 1
        let mine = round
        connections.forEach { $0.cancel() }
        text = "Looking for the panel"
        connections = p.hosts.map { host in
            let parameters = NWParameters.tcp
            parameters.prohibitedInterfaceTypes = [.cellular]
            let c = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: p.port)!, using: parameters)
            c.stateUpdateHandler = { [weak self] s in
                guard let self, mine == self.round, case .ready = s else { return }
                self.done("Ready. Tap Start, then Start Broadcast.")
            }
            c.start(queue: .main)
            return c
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self, mine == self.round else { return }
            self.done("The panel does not answer. Have it running on your computer and this phone on the same Wi-Fi, and allow "
                + "Local Network for Phone Panel in Settings, Privacy & Security.")
        }
    }

    private func done(_ t: String) {
        round += 1
        text = t
        connections.forEach { $0.cancel() }
        connections = []
    }
}
