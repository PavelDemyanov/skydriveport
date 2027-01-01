import SwiftUI
@preconcurrency import AVFoundation
import CallCore

struct Scanner: UIViewControllerRepresentable {
    let found: (String) -> Void
    let failure: (String) -> Void
    func makeUIViewController(context: Context) -> ScanCamera {
        let c = ScanCamera()
        c.found = found
        c.failure = failure
        return c
    }
    func updateUIViewController(_ uiViewController: ScanCamera,context:Context) {}
    static func dismantleUIViewController(_ uiViewController: ScanCamera, coordinator: ()) { uiViewController.stop() }
}
final class ScanCamera: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var found: ((String)->Void)?
    var failure: ((String)->Void)?
    private let session = AVCaptureSession()
    private let work = DispatchQueue(label:"skyport.qr")
    private var done = false
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var rotationObserver: NSKeyValueObservation?
    private lazy var preview = AVCaptureVideoPreviewLayer(session:session)
    override func viewDidLoad() {
        super.viewDidLoad()
        preview.videoGravity = .resizeAspectFill
        view.layer.insertSublayer(preview,at:0)
        Task { [weak self] in
            let granted = await AVCaptureDevice.requestAccess(for:.video)
            guard let self, !done else { return }
            guard granted, let device = AVCaptureDevice.default(for:.video),
                  let input = try? AVCaptureDeviceInput(device:device), session.canAddInput(input) else {
                failure?("Разрешите доступ к камере в настройках iPhone."); return
            }
            session.addInput(input)
            let rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: preview)
            self.rotation = rotation
            rotationObserver = rotation.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor in self?.alignPreview() }
            }
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { failure?("Камера недоступна."); return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self,queue:.main)
            output.metadataObjectTypes = [.qr]
            work.async { [session] in session.startRunning() }
        }
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview.frame = view.bounds
        alignPreview()
    }
    private func alignPreview() {
        guard !done, let angle = rotation?.videoRotationAngleForHorizonLevelPreview,
              let connection = preview.connection, connection.isVideoRotationAngleSupported(angle),
              connection.videoRotationAngle != angle else { return }
        connection.videoRotationAngle = angle
    }
    func stop() {
        done = true
        rotationObserver = nil
        rotation = nil
        work.async { [session] in session.stopRunning() }
    }
    func metadataOutput(_ output: AVCaptureMetadataOutput,didOutput metadataObjects:[AVMetadataObject],
                        from connection:AVCaptureConnection) {
        guard !done, let code = metadataObjects.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first(where: { $0.hasPrefix("skyport:") }) else { return }
        stop()
        found?(code)
    }
}
