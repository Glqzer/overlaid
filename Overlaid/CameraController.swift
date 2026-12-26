import AVFoundation
import Photos
import UIKit

/// Owns the capture session. Session and device work happens on `queue`;
/// published properties are only changed on the main thread.
final class CameraController: NSObject, ObservableObject, @unchecked Sendable {
    enum Status { case starting, running, denied, unavailable }

    @Published private(set) var status: Status = .starting
    @Published private(set) var device: AVCaptureDevice?
    @Published private(set) var zoom: CGFloat = 1
    @Published private(set) var zoomPresets: [CGFloat] = [1]
    @Published private(set) var hasFlash = false
    @Published private(set) var isCapturing = false
    @Published private(set) var lastPhoto: UIImage?
    @Published var flashOn = false
    @Published var errorMessage: String?

    let session = AVCaptureSession()
    weak var previewLayer: AVCaptureVideoPreviewLayer?

    private let queue = DispatchQueue(label: "camera.session")
    private let output = AVCapturePhotoOutput()

    // Only touched on `queue`.
    private var input: AVCaptureDeviceInput?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    /// The device zoom factor that corresponds to "1x" (2.0 when an ultra-wide is present).
    private var zoomBase: CGFloat = 1

    // MARK: Lifecycle

    override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(sessionFailed), name: AVCaptureSession.runtimeErrorNotification, object: session)
    }

    @objc private func sessionFailed(_ note: Notification) {
        // The system camera service restarted; bring the preview back.
        guard (note.userInfo?[AVCaptureSessionErrorKey] as? AVError)?.code == .mediaServicesWereReset else { return }
        start()
    }

    func start() {
        Task {
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                onMain { self.status = .denied }
                return
            }
            queue.async { [self] in
                if input == nil { useCamera(.back) }
                guard input != nil else {
                    onMain { self.status = .unavailable }
                    return
                }
                if !session.isRunning { session.startRunning() }
                onMain { self.status = .running }
            }
        }
    }

    func stop() {
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
        }
    }

    func flip() {
        queue.async { [self] in
            useCamera(input?.device.position == .front ? .back : .front)
        }
    }

    private func useCamera(_ position: AVCaptureDevice.Position) {
        let types: [AVCaptureDevice.DeviceType] = position == .back
            ? [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera]
            : [.builtInTrueDepthCamera, .builtInWideAngleCamera]
        guard let camera = types.lazy.compactMap({ AVCaptureDevice.default($0, for: .video, position: position) }).first,
              let newInput = try? AVCaptureDeviceInput(device: camera) else { return }

        session.beginConfiguration()
        session.sessionPreset = .photo // 4:3, the same shape as the viewfinder
        let oldInput = input
        if let oldInput { session.removeInput(oldInput) }
        guard session.canAddInput(newInput) else {
            if let oldInput { session.addInput(oldInput) }
            session.commitConfiguration()
            return
        }
        session.addInput(newInput)
        if !session.outputs.contains(output), session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()

        input = newInput
        rotation = AVCaptureDevice.RotationCoordinator(device: camera, previewLayer: nil)

        let switchOvers = camera.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) }
        let hasUltraWide = camera.constituentDevices.contains { $0.deviceType == .builtInUltraWideCamera }
        let base = hasUltraWide ? (switchOvers.first ?? 1) : 1
        zoomBase = base
        var presets: Set<CGFloat> = [1]
        if position == .back {
            presets.insert(2)
            if hasUltraWide { presets.insert(1 / base) }
            presets.formUnion(switchOvers.map { $0 / base })
        }
        setZoomOnQueue(1)

        let flash = camera.hasFlash
        onMain {
            self.device = camera
            self.zoomPresets = presets.sorted()
            self.hasFlash = flash
        }
    }

    // MARK: Zoom and focus

    /// `factor` is in display units, where 1 is the main lens.
    func setZoom(_ factor: CGFloat) {
        queue.async { self.setZoomOnQueue(factor) }
    }

    private func setZoomOnQueue(_ factor: CGFloat) {
        guard let camera = input?.device, (try? camera.lockForConfiguration()) != nil else { return }
        let upper = min(camera.maxAvailableVideoZoomFactor, zoomBase * 10)
        let value = min(max(factor * zoomBase, camera.minAvailableVideoZoomFactor), upper)
        camera.videoZoomFactor = value
        camera.unlockForConfiguration()
        let display = value / zoomBase
        onMain { self.zoom = display }
    }

    /// `point` is in the preview layer's coordinates.
    func focus(at point: CGPoint) {
        guard let target = previewLayer?.captureDevicePointConverted(fromLayerPoint: point) else { return }
        queue.async { [self] in
            guard let camera = input?.device, (try? camera.lockForConfiguration()) != nil else { return }
            if camera.isFocusPointOfInterestSupported, camera.isFocusModeSupported(.continuousAutoFocus) {
                camera.focusPointOfInterest = target
                camera.focusMode = .continuousAutoFocus
            }
            if camera.isExposurePointOfInterestSupported, camera.isExposureModeSupported(.continuousAutoExposure) {
                camera.exposurePointOfInterest = target
                camera.exposureMode = .continuousAutoExposure
            }
            camera.unlockForConfiguration()
        }
    }

    // MARK: Capture

    func capture() {
        guard status == .running, !isCapturing else { return }
        isCapturing = true
        let wantsFlash = flashOn
        queue.async { [self] in
            guard session.isRunning, let connection = output.connection(with: .video), connection.isActive else {
                onMain {
                    self.isCapturing = false
                    self.errorMessage = "The camera isn't ready yet. Try again in a moment."
                }
                return
            }
            if let angle = rotation?.videoRotationAngleForHorizonLevelCapture,
               connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
            // Save selfies mirrored, as previewed, so they match the overlay.
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = input?.device.position == .front
            }
            let settings = AVCapturePhotoSettings()
            if wantsFlash, output.supportedFlashModes.contains(.on) { settings.flashMode = .on }
            output.capturePhoto(with: settings, delegate: self)
        }
    }

    private func save(_ data: Data) async {
        let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard access == .authorized || access == .limited else {
            onMain { self.errorMessage = "Photo not saved. Allow Overlaid to add photos in Settings > Privacy & Security > Photos." }
            return
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
            }
            let full = UIImage(data: data)
            let ratio = full.map { min(1, 2048 / max($0.size.width, $0.size.height)) } ?? 1
            let shown = await full?.byPreparingThumbnail(
                ofSize: CGSize(width: full!.size.width * ratio, height: full!.size.height * ratio))
            onMain { self.lastPhoto = shown }
        } catch {
            onMain { self.errorMessage = "Photo not saved: \(error.localizedDescription)" }
        }
    }

    private func onMain(_ work: @escaping () -> Void) {
        DispatchQueue.main.async(execute: work)
    }
}

extension CameraController: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard error == nil, let data = photo.fileDataRepresentation() else { return }
        Task { await save(data) }
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        onMain {
            self.isCapturing = false
            if let error { self.errorMessage = "Couldn't take the photo: \(error.localizedDescription)" }
        }
    }
}
