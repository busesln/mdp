import AVFoundation
import CoreMedia
import simd

/// Arka kamera: önizleme + kare analizi (ve P4'te aynı karelerden video kaydı).
/// Kareler analiz kuyruğunda `onFrame` ile verilir; geç kalan kareler atılır (canlı gecikme düşük kalsın).
final class CameraController: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    struct Intrinsics {
        var fx: Double, fy: Double, cx: Double, cy: Double
    }

    enum SetupError: Error { case noCamera, notAuthorized, configurationFailed }

    let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "mdp.camera.frames", qos: .userInteractive)
    private var fallbackIntrinsics: Intrinsics?
    private var configured = false

    /// (piksel tamponu, sunum zamanı [s, host saati], iç parametreler, tam örnek tampon)
    var onFrame: ((CVPixelBuffer, Double, Intrinsics, CMSampleBuffer) -> Void)?

    static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }

    func configure() throws {
        guard !configured else { return }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            throw SetupError.noCamera
        }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = session.canSetSessionPreset(.hd1920x1080) ? .hd1920x1080 : .high

        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw SetupError.configurationFailed }
        session.addInput(input)

        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else { throw SetupError.configurationFailed }
        session.addOutput(output)

        if let conn = output.connection(with: .video) {
            if conn.isVideoStabilizationSupported { conn.preferredVideoStabilizationMode = .off }  // geometriyi bozar
            if conn.isCameraIntrinsicMatrixDeliverySupported { conn.isCameraIntrinsicMatrixDeliveryEnabled = true }
        }

        try device.lockForConfiguration()
        if device.isGeometricDistortionCorrectionSupported { device.isGeometricDistortionCorrectionEnabled = true }
        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
        device.unlockForConfiguration()

        // Yedek iç parametreler: yatay görüş açısından (intrinsic matris gelmezse).
        let dims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        let w = Double(dims.width), h = Double(dims.height)
        let fov = Double(device.activeFormat.videoFieldOfView) * .pi / 180
        let f = (w / 2) / tan(fov / 2)
        fallbackIntrinsics = Intrinsics(fx: f, fy: f, cx: w / 2, cy: h / 2)
        configured = true
    }

    func start() { queue.async { [session] in if !session.isRunning { session.startRunning() } } }
    func stop() { queue.async { [session] in if session.isRunning { session.stopRunning() } } }

    /// Odak/pozlamayı mevcut değerde kilitle (kurulum bitince: ışık değişimi markerları kaybettirmesin).
    func lockFocusAndExposure(_ lock: Bool) {
        guard let device = (session.inputs.first as? AVCaptureDeviceInput)?.device,
              (try? device.lockForConfiguration()) != nil else { return }
        if lock {
            if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
            if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
        } else {
            if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
        }
        device.unlockForConfiguration()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let t = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        var k = fallbackIntrinsics ?? Intrinsics(fx: 1500, fy: 1500, cx: Double(CVPixelBufferGetWidth(pb)) / 2,
                                                  cy: Double(CVPixelBufferGetHeight(pb)) / 2)
        if let data = CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix,
                                      attachmentModeOut: nil) as? Data,
           data.count >= MemoryLayout<matrix_float3x3>.size {
            let m = data.withUnsafeBytes { $0.loadUnaligned(as: matrix_float3x3.self) }
            // sütun öncelikli: columns.0.x = fx, columns.1.y = fy, columns.2 = (cx, cy, 1)
            k = Intrinsics(fx: Double(m.columns.0.x), fy: Double(m.columns.1.y),
                           cx: Double(m.columns.2.x), cy: Double(m.columns.2.y))
        }
        onFrame?(pb, t, k, sampleBuffer)
    }
}
