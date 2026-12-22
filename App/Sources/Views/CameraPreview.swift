import AVFoundation
import SwiftUI
import UIKit

/// Kamera önizlemesi + marker çerçeveleri (UIKit katmanı: önizleme koordinat dönüşümü burada doğru yapılır).
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let markers: [SeenMarker]

    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.previewLayer.session = session
        v.previewLayer.videoGravity = .resizeAspect   // tüm kare görünsün (kurulum için)
        return v
    }

    func updateUIView(_ v: PreviewView, context: Context) {
        v.markers = markers
    }
}

final class PreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

    private let overlay = CAShapeLayer()
    private var labels: [Int: CATextLayer] = [:]

    var markers: [SeenMarker] = [] { didSet { redraw() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        overlay.strokeColor = UIColor.systemGreen.cgColor
        overlay.fillColor = UIColor.systemGreen.withAlphaComponent(0.15).cgColor
        overlay.lineWidth = 3
        layer.addSublayer(overlay)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        overlay.frame = bounds
        updateOrientation()
        redraw()
    }

    private func updateOrientation() {
        guard let conn = previewLayer.connection, conn.isVideoOrientationSupported,
              let io = window?.windowScene?.interfaceOrientation else { return }
        switch io {
        case .landscapeLeft: conn.videoOrientation = .landscapeLeft
        case .landscapeRight: conn.videoOrientation = .landscapeRight
        case .portraitUpsideDown: conn.videoOrientation = .portraitUpsideDown
        default: conn.videoOrientation = .portrait
        }
    }

    private func redraw() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let path = UIBezierPath()
        var seenIDs = Set<Int>()
        for m in markers {
            let pts = m.corners.map { previewLayer.layerPointConverted(fromCaptureDevicePoint: $0) }
            guard pts.count == 4 else { continue }
            path.move(to: pts[0])
            for p in pts.dropFirst() { path.addLine(to: p) }
            path.close()
            // üst kenarı (robotun önü) vurgula
            path.move(to: pts[0]); path.addLine(to: pts[1])

            seenIDs.insert(m.id)
            let label = labels[m.id] ?? {
                let l = CATextLayer()
                l.fontSize = 14
                l.contentsScale = UIScreen.main.scale
                l.foregroundColor = UIColor.white.cgColor
                l.backgroundColor = UIColor.black.withAlphaComponent(0.6).cgColor
                l.alignmentMode = .center
                l.string = Self.name(m.id)
                layer.addSublayer(l)
                labels[m.id] = l
                return l
            }()
            let cx = pts.map(\.x).reduce(0, +) / 4, cy = pts.map(\.y).reduce(0, +) / 4
            label.frame = CGRect(x: cx - 40, y: cy - 10, width: 80, height: 20)
            label.isHidden = false
        }
        for (id, l) in labels where !seenIDs.contains(id) { l.isHidden = true }
        overlay.path = path.cgPath
        CATransaction.commit()
    }

    private static func name(_ id: Int) -> String {
        switch id {
        case MarkerConfig.robotID: return "ROBOT"
        case MarkerConfig.boxID: return "BOX"
        case MarkerConfig.stationID: return "STATION"
        case MarkerConfig.floorID: return "FLOOR"
        default: return "#\(id)"
        }
    }
}
