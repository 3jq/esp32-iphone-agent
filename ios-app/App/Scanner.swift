import AVFoundation
import SwiftUI

/// The camera, until `found` accepts a code.
struct Scanner: View {
    let found: (String) -> Bool
    @State private var problem: String?

    var body: some View {
        ZStack(alignment: .bottom) {
            Camera(found: { if !found($0) { problem = "That is not a code from the panel." } }, failed: { problem = $0 })
                .ignoresSafeArea()
            Text(problem ?? "Point the camera at the code on your computer")
                .multilineTextAlignment(.center)
                .padding()
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                .padding(24)
        }
    }

    private struct Camera: UIViewControllerRepresentable {
        let found: (String) -> Void
        let failed: (String) -> Void
        func makeUIViewController(context: Context) -> Controller { Controller(found: found, failed: failed) }
        func updateUIViewController(_ c: Controller, context: Context) {}
    }

    final class Controller: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        private let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "camera")
        private let found: (String) -> Void
        private let failed: (String) -> Void
        private var preview: AVCaptureVideoPreviewLayer?

        init(found: @escaping (String) -> Void, failed: @escaping (String) -> Void) {
            self.found = found
            self.failed = failed
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            AVCaptureDevice.requestAccess(for: .video) { ok in
                DispatchQueue.main.async { [weak self] in
                    ok ? self?.open() : self?.failed("Allow the camera for Phone Panel in Settings, then try again.")
                }
            }
        }

        private func open() {
            let output = AVCaptureMetadataOutput()
            guard let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera),
                session.canAddInput(input), session.canAddOutput(output)
            else { return failed("The camera is not available.") }
            session.addInput(input)
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            layer.frame = view.bounds
            view.layer.addSublayer(layer)
            preview = layer
            queue.async { [session] in session.startRunning() }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            preview?.frame = view.bounds
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            queue.async { [session] in session.stopRunning() }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
            if let text = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue { found(text) }
        }
    }
}
