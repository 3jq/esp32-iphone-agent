import SwiftUI

struct ContentView: View {
    @StateObject private var desk = Desk()
    @State private var left = false
    @State private var scanning = false
    @State private var scanned: Pairing?
    @StateObject private var reach = Reach()
    @StateObject private var front = Front()
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 24) {
            photos
            Spacer()
            Image(systemName: desk.report?.connected == true ? "checkmark.circle.fill" : "rectangle.on.rectangle")
                .font(.system(size: 56))
                .foregroundStyle(desk.report?.connected == true ? Color.green : Color.secondary)
                .accessibilityHidden(true)
            VStack(spacing: 8) {
                Text(title).font(.title2.bold())
                Text(detail).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            Spacer()
            if BroadcastButton.extensionID == nil {
                EmptyView()
            } else if desk.pairing == nil {
                Button("Scan the code") { scanning = true }.buttonStyle(Wide())
            } else {
                BroadcastButton(title: desk.report == nil ? "Start" : "Stop", touched: front.touched).frame(height: 54)
                Button("Scan another code") { scanning = true }
            }
        }
        .padding(24)
        .overlay {
            if front.wide {
                BroadcastButton(title: "The panel is starting the screen", touched: front.touched).ignoresSafeArea()
            }
        }
        .onReceive(tick) { _ in
            guard phase != .background else { return }
            desk.open()
            if let p = desk.pairing, BroadcastButton.extensionID != nil { front.open(p) }
            front.beat(live: desk.report != nil)
        }
        .onAppear {
            desk.open()
            if let p = desk.pairing { reach.check(p) }
        }
        .onChange(of: phase) { p in
            if p == .background {
                left = true
                front.close()
            }
            guard p == .active, left else { return }
            left = false
            desk.close()  // iOS may have taken the port meanwhile without saying so
            desk.open()
        }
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
            desk.pairing = p
            scanned = nil
            reach.check(p)
        }
    }

    /// At the very top, and gone while the whole screen is Start: the panel presses blindly, from the middle down.
    @ViewBuilder private var photos: some View {
        if desk.pairing != nil, !front.wide {
            Group {
                if let name = desk.report?.saving ?? front.saving {
                    Text(verbatim: "Saving \(name)").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                } else if front.photos == .ask {
                    Button("Allow saving to Photos") { front.askForPhotos() }
                } else if front.photos == .denied {
                    VStack(spacing: 4) {
                        Text("To get photos and videos from the panel, allow Photos for Phone Panel.").foregroundStyle(.secondary)
                        Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
                    }
                }
            }
            .font(.subheadline)
            .multilineTextAlignment(.center)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)  // it stays in the upper half
        }
    }

    private var title: String {
        if BroadcastButton.extensionID == nil { return "Installed incompletely" }
        guard let pairing = desk.pairing else { return "Connect to your panel" }
        if let live = desk.report { return live.connected ? "Live" : "Not connected yet" }
        return pairing.name
    }

    private var detail: String {
        if BroadcastButton.extensionID == nil {
            return "This copy was installed without its extension, which sends the screen. Install it again, and leave options that remove extensions off."
        }
        if desk.pairing == nil { return "In Phone Panel on your computer, choose the phone, click iPhone app, and scan the code it shows." }
        return desk.report?.text ?? reach.text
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
