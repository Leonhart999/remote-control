import AVFoundation
import SwiftUI

/// Only the session queue configures, starts or stops capture. Preview layout and callbacks
/// stay on the main queue so cancellation can invalidate already queued detections.
struct PairingCamera: UIViewRepresentable {
    let onCode: (String) -> Void
    let onUnrelated: () -> Void
    let onFailure: () -> Void

    final class Preview: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let orientation = window?.windowScene?.interfaceOrientation,
                  let direction = AVCaptureVideoOrientation(rawValue: orientation.rawValue),
                  let connection = preview.connection, connection.isVideoOrientationSupported else { return }
            connection.videoOrientation = direction
        }
    }

    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "com.rc.ios.pairing-camera")
        private let owner: PairingCamera
        private var accepting = true
        private var observers: [NSObjectProtocol] = []

        init(_ owner: PairingCamera) { self.owner = owner }

        func start() {
            for name in [AVCaptureSession.runtimeErrorNotification, AVCaptureSession.wasInterruptedNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: session, queue: .main) { [weak self] _ in
                    self?.fail()
                })
            }
            queue.async { [self] in
                let output = AVCaptureMetadataOutput()
                guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                      let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else {
                    DispatchQueue.main.async { self.fail() }; return
                }
                session.addInput(input)
                guard session.canAddOutput(output) else { DispatchQueue.main.async { self.fail() }; return }
                session.addOutput(output)
                guard output.availableMetadataObjectTypes.contains(.qr) else { DispatchQueue.main.async { self.fail() }; return }
                output.setMetadataObjectsDelegate(self, queue: .main)
                output.metadataObjectTypes = [.qr]
                session.startRunning()
            }
        }

        private func fail() {
            guard accepting else { return }
            accepting = false
            owner.onFailure()
        }

        func stop() {
            accepting = false
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers.removeAll()
            queue.async { [session] in if session.isRunning { session.stopRunning() } }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard accepting, !objects.isEmpty else { return }
            for case let qr as AVMetadataMachineReadableCodeObject in objects {
                guard let raw = qr.stringValue, let code = PairingQR.candidate(raw) else { continue }
                accepting = false
                owner.onCode(code)
                return
            }
            owner.onUnrelated()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> Preview {
        let view = Preview()
        view.preview.videoGravity = .resizeAspectFill
        view.preview.session = context.coordinator.session
        context.coordinator.start()
        return view
    }
    func updateUIView(_ uiView: Preview, context: Context) {}
    static func dismantleUIView(_ uiView: Preview, coordinator: Coordinator) { coordinator.stop() }
}
