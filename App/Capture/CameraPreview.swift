import AVFoundation
import SwiftUI

/// The live viewfinder. Gestures are handled in UIKit so touch points convert exactly
/// into the sensor's coordinates:
/// - tap: focus and meter there (continues tracking);
/// - long press: focus and meter there and hold (AE/AF lock);
/// - vertical drag: exposure compensation;
/// - pinch: zoom.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    var showGrid = false
    var onFocus: ((_ devicePoint: CGPoint, _ viewPoint: CGPoint, _ lock: Bool) -> Void)?
    var onExposureDrag: ((_ delta: CGFloat) -> Void)?
    /// Pinch scale since the pinch began; `ended` on the last call.
    var onPinch: ((_ scale: CGFloat, _ ended: Bool) -> Void)?

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        let grid = GridLayer()

        override init(frame: CGRect) {
            super.init(frame: frame)
            grid.contentsScale = UIScreen.main.scale
            layer.addSublayer(grid)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            grid.frame = previewLayer.layerRectConverted(fromMetadataOutputRect: CGRect(x: 0, y: 0, width: 1, height: 1))
            grid.setNeedsDisplay()
        }
    }

    /// Rule-of-thirds lines over the actual image area.
    final class GridLayer: CALayer {
        override init() { super.init(); needsDisplayOnBoundsChange = true }
        override init(layer: Any) { super.init(layer: layer) }
        required init?(coder: NSCoder) { fatalError() }

        override func draw(in context: CGContext) {
            context.setStrokeColor(UIColor.white.withAlphaComponent(0.28).cgColor)
            context.setLineWidth(1 / contentsScale)
            for i in 1...2 {
                let x = bounds.width * CGFloat(i) / 3, y = bounds.height * CGFloat(i) / 3
                context.move(to: CGPoint(x: x, y: 0)); context.addLine(to: CGPoint(x: x, y: bounds.height))
                context.move(to: CGPoint(x: 0, y: y)); context.addLine(to: CGPoint(x: bounds.width, y: y))
            }
            context.strokePath()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// One preview layer for the session's life. Attaching a session to a new preview layer
    /// makes AVFoundation rebuild and restart the capture graph synchronously on the main
    /// thread (seen in a trace: `_buildAndRunGraph` under `setSession:` in makeUIView), which
    /// stalled every return from the dictaphone. The view is reused instead, with its
    /// gestures bound to the new coordinator.
    @MainActor private static var reusable: PreviewView?

    func makeUIView(context: Context) -> PreviewView {
        let view: PreviewView
        if let cached = Self.reusable, cached.previewLayer.session === session {
            cached.removeFromSuperview()
            cached.gestureRecognizers?.forEach(cached.removeGestureRecognizer)
            view = cached
        } else {
            view = PreviewView()
            view.previewLayer.session = session
            Self.reusable = view
        }
        view.previewLayer.videoGravity = .resizeAspect
        view.backgroundColor = .black
        let coordinator = context.coordinator
        coordinator.view = view
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped(_:)))
        let hold = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.held(_:)))
        hold.minimumPressDuration = 0.5
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.panned(_:)))
        pan.maximumNumberOfTouches = 1
        let pinch = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.pinched(_:)))
        [tap, hold, pan, pinch].forEach(view.addGestureRecognizer)
        view.isAccessibilityElement = true
        view.accessibilityLabel = "Viewfinder"
        view.accessibilityHint = "Tap to focus. Touch and hold to lock focus and exposure. Drag up or down to adjust exposure. Pinch to zoom."
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {
        context.coordinator.parent = self
        view.grid.isHidden = !showGrid
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: CameraPreview?
        weak var view: PreviewView?
        private var lastY: CGFloat = 0

        private func report(_ point: CGPoint, lock: Bool) {
            guard let view else { return }
            #if DEBUG
            // The stand-in camera has no device to convert to; the view's own fraction will do.
            if CameraController.isFake, view.bounds.width > 0, view.bounds.height > 0 {
                parent?.onFocus?(CGPoint(x: point.x / view.bounds.width, y: point.y / view.bounds.height), point, lock)
                return
            }
            #endif
            let device = view.previewLayer.captureDevicePointConverted(fromLayerPoint: point)
            guard (0...1).contains(device.x), (0...1).contains(device.y) else { return }
            parent?.onFocus?(device, point, lock)
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            report(gesture.location(in: view), lock: false)
        }

        @objc func held(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began else { return }
            report(gesture.location(in: view), lock: true)
        }

        @objc func pinched(_ gesture: UIPinchGestureRecognizer) {
            switch gesture.state {
            case .began, .changed: parent?.onPinch?(gesture.scale, false)
            case .ended, .cancelled, .failed: parent?.onPinch?(gesture.scale, true)
            default: break
            }
        }

        @objc func panned(_ gesture: UIPanGestureRecognizer) {
            let y = gesture.translation(in: view).y
            switch gesture.state {
            case .began: lastY = 0
            case .changed:
                parent?.onExposureDrag?(-(y - lastY))
                lastY = y
            default: break
            }
        }
    }
}
