import AVFoundation
import CoreGraphics
import UIKit

/// Analiz edilen kameranın AYNI karelerinden video kaydı (AVAssetWriter).
/// Ayrı bir movie-file çıkışı gerekmez; her iPhone'da önizleme + analiz + kayıt birlikte çalışır.
/// `append` kamera kuyruğundan, `start/stop` ana kuyruktan çağrılır; durum kilitle korunur.
final class VideoRecorder {
    private let lock = NSLock()
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var pendingURL: URL?
    private var transform: CGAffineTransform = .identity
    private var firstPTS: Double?

    /// Kaydın ilk karesinin sunum zamanı (host saati, s) — test t0 ile hizalama için.
    var firstFrameTime: Double? { lock.lock(); defer { lock.unlock() }; return firstPTS }

    var isRecording: Bool { lock.lock(); defer { lock.unlock() }; return writer != nil || pendingURL != nil }

    /// Bir sonraki karede kayda başla.
    func start(url: URL, transform: CGAffineTransform) {
        lock.lock()
        try? FileManager.default.removeItem(at: url)
        pendingURL = url
        self.transform = transform
        firstPTS = nil
        lock.unlock()
    }

    func append(_ sb: CMSampleBuffer) {
        lock.lock()
        defer { lock.unlock() }
        if writer == nil, let url = pendingURL {
            guard let fd = CMSampleBufferGetFormatDescription(sb) else { return }
            let dims = CMVideoFormatDescriptionGetDimensions(fd)
            guard let w = try? AVAssetWriter(outputURL: url, fileType: .mov) else { pendingURL = nil; return }
            let settings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: Int(dims.width),
                AVVideoHeightKey: Int(dims.height),
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 8_000_000],
            ]
            let i = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            i.expectsMediaDataInRealTime = true
            i.transform = transform
            guard w.canAdd(i) else { pendingURL = nil; return }
            w.add(i)
            let pts = CMSampleBufferGetPresentationTimeStamp(sb)
            guard w.startWriting() else { pendingURL = nil; return }
            w.startSession(atSourceTime: pts)
            writer = w
            input = i
            firstPTS = pts.seconds
            pendingURL = nil
        }
        guard let input, let writer, writer.status == .writing, input.isReadyForMoreMediaData else { return }
        input.append(sb)
    }

    /// Kaydı bitir; tamamlanınca dosya URL'si (başarısızsa nil) ana kuyrukta döner.
    func stop(_ completion: @escaping (URL?) -> Void) {
        lock.lock()
        let w = writer, i = input
        writer = nil; input = nil; pendingURL = nil
        lock.unlock()
        guard let w, let i else { DispatchQueue.main.async { completion(nil) }; return }
        i.markAsFinished()
        w.finishWriting {
            let url = w.status == .completed ? w.outputURL : nil
            DispatchQueue.main.async { completion(url) }
        }
    }

    /// Cihaz yönelimine göre video dönüşümü (sensör yatay; telefon dikse 90° döndür).
    static func transform(for orientation: UIInterfaceOrientation) -> CGAffineTransform {
        switch orientation {
        case .portrait: return CGAffineTransform(rotationAngle: .pi / 2)
        case .portraitUpsideDown: return CGAffineTransform(rotationAngle: -.pi / 2)
        case .landscapeLeft: return CGAffineTransform(rotationAngle: .pi)
        default: return .identity   // landscapeRight = sensörün doğal yönü
        }
    }
}
