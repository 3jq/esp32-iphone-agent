import ReplayKit
import SwiftUI

/// iOS's own broadcast button, which an app cannot press by itself, under our label.
struct BroadcastButton: View {
    let title: String
    /// Where a finger went down on it, in the window.
    var touched: (CGPoint) -> Void = { _ in }

    /// Read from the installed extension: installers other than Xcode rename it, and some can leave it out.
    static let extensionID: String? = Bundle.main.builtInPlugInsURL
        .flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }?
        .first { $0.pathExtension == "appex" }
        .flatMap { Bundle(url: $0)?.bundleIdentifier }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14).fill(title == "Stop" ? Color.red : Color.accentColor)
            Text(title).font(.headline).foregroundStyle(.white)
            Picker(touched: touched)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
    }

    private struct Picker: UIViewRepresentable {
        let touched: (CGPoint) -> Void
        func makeUIView(context: Context) -> Holder { Holder() }
        func updateUIView(_ view: Holder, context: Context) { view.touched = touched }
    }

    final class Holder: UIView {
        var touched: (CGPoint) -> Void = { _ in }
        private let picker = RPSystemBroadcastPickerView(frame: .zero)

        override init(frame: CGRect) {
            super.init(frame: frame)
            picker.preferredExtension = BroadcastButton.extensionID
            picker.showsMicrophoneButton = false
            addSubview(picker)
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            picker.frame = bounds
            for case let b as UIButton in picker.subviews {  // the whole label presses it
                b.frame = picker.bounds
                b.setImage(nil, for: .normal)
                b.setImage(nil, for: .selected)
                b.addTarget(self, action: #selector(down(_:event:)), for: .touchDown)  // adding it again changes nothing
            }
        }

        @objc private func down(_ b: UIButton, event: UIEvent?) {
            if let t = event?.touches(for: b)?.first { touched(t.location(in: nil)) }
        }
    }
}
