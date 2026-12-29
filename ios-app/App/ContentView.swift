import SwiftUI

struct ContentView: View {
    @State private var pairing = SharedState.pairing
    @State private var report = SharedState.report
    @State private var scanning = false
    @State private var scanned: Pairing?
    @StateObject private var reach = Reach()
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    /// The extension reports every 2 s; an older report is from a broadcast that has ended.
    private var live: SharedState.Report? {
        report.flatMap { Date().timeIntervalSince($0.at) < 6 ? $0 : nil }
    }

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: live?.connected == true ? "rectangle.inset.filled.on.rectangle" : "rectangle.on.rectangle")
                .font(.system(size: 56))
                .foregroundStyle(live?.connected == true ? Color.green : Color.secondary)
                .accessibilityHidden(true)
            VStack(spacing: 8) {
                Text(title).font(.title2.bold())
                Text(detail).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            Spacer()
            if !SharedState.works {
                EmptyView()
            } else if pairing == nil {
                Button("Scan the code") { scanning = true }.buttonStyle(Wide())
            } else {
                BroadcastButton(title: live == nil ? "Start" : "Stop").frame(height: 54)
                Button("Scan another code") { scanning = true }
            }
        }
        .padding(24)
        .onReceive(tick) { _ in report = SharedState.report }
        .onAppear { if let pairing { reach.check(pairing) } }
        .sheet(isPresented: $scanning) {
            Scanner { text in
                guard let p = Pairing(text) else { return false }
                scanned = p
                scanning = false
                return true
            }
        }
        .onChange(of: scanned) { p in
            guard let p else { return }
            SharedState.pairing = p
            pairing = SharedState.pairing
            scanned = nil
            reach.check(p)
        }
    }

    private var title: String {
        if !SharedState.works { return "Installed incompletely" }
        guard let pairing else { return "Connect to your panel" }
        if let live { return live.connected ? "Live" : "Not connected yet" }
        return pairing.name
    }

    private var detail: String {
        if !SharedState.works {
            return "This copy was signed without its App Group, so the screen broadcast cannot work. Install it again, keeping its extension and App Group."
        }
        if pairing == nil { return "In Phone Panel on your computer, choose the phone, click iPhone app, and scan the code it shows." }
        if let live { return live.text }
        return reach.text
    }
}

struct Wide: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(Color.accentColor.opacity(configuration.isPressed ? 0.7 : 1), in: RoundedRectangle(cornerRadius: 14))
            .foregroundStyle(.white)
    }
}
