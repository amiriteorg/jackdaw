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
    /// Holds the last frame, blurred, over the picture while the camera changes under it; nil
    /// shows the live picture.
    var cover: Cover?
    var reduceMotion = false

    /// A mode change blurs the last frame fully and carries it to the new frame's shape, the
    /// way Camera does; a lens change blurs it only lightly, for as long as the swap takes.
    enum Cover: Equatable { case mode, lens }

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
            fitSnapshot()
        }

        // MARK: Cover

        private var coverView: UIView?
        private var snapshot: UIView?
        private var snapshotSize: CGSize = .zero
        private var blur: UIVisualEffectView?
        private var blurAnimator: UIViewPropertyAnimator?
        private var currentCover: Cover?
        private var reduceMotion = false

        override func willMove(toWindow newWindow: UIWindow?) {
            super.willMove(toWindow: newWindow)
            // A held (paused) animator must be stopped before it is let go.
            if newWindow == nil {
                blurAnimator?.stopAnimation(true)
                blurAnimator = nil
            }
        }

        func setCover(_ cover: Cover?, reduceMotion: Bool) {
            self.reduceMotion = reduceMotion
            guard cover != currentCover else { return }
            let previous = currentCover
            currentCover = cover
            guard let cover else { uncover(); return }
            // Already covered for a mode change: a lens change under it changes nothing.
            if previous != nil, coverView != nil { return }
            let container = UIView(frame: bounds)
            container.isUserInteractionEnabled = false
            container.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            // The frame on screen now, held while the camera changes under it.
            if let still = snapshotView(afterScreenUpdates: false) {
                still.frame = bounds
                container.addSubview(still)
                snapshot = still
                snapshotSize = bounds.size
            }
            let blur = UIVisualEffectView(effect: nil)
            blur.frame = container.bounds
            blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(blur)
            addSubview(container)
            coverView = container
            self.blur = blur
            // The blur comes in as an animation held at the strength wanted: full for a mode,
            // about a third for a lens, which only needs to soften the swap.
            let duration = reduceMotion ? 0.18 : cover == .lens ? 0.36 : 0.25
            let animator = UIViewPropertyAnimator(duration: duration, curve: .linear) {
                blur.effect = UIBlurEffect(style: .systemUltraThinMaterialDark)
            }
            animator.pausesOnCompletion = true
            animator.startAnimation()
            if cover == .lens {
                DispatchQueue.main.asyncAfter(deadline: .now() + duration * 0.35) { [weak animator] in
                    animator?.pauseAnimation()
                }
            }
            blurAnimator = animator
        }

        private func uncover() {
            guard let container = coverView else { return }
            blurAnimator?.stopAnimation(true)
            blurAnimator = nil
            coverView = nil
            let blur = self.blur, still = snapshot
            self.blur = nil
            snapshot = nil
            UIView.animate(withDuration: reduceMotion ? 0.18 : 0.3, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                blur?.effect = nil
                still?.alpha = 0
            } completion: { _ in
                container.removeFromSuperview()
            }
        }

        /// The held frame fills the picture's new shape (a mode change from 4:3 to 16:9), as
        /// the picture's frame changes; with Reduce Motion it is set, not moved.
        private func fitSnapshot() {
            guard let snapshot, snapshotSize.width > 0, snapshotSize.height > 0, bounds.width > 0 else { return }
            let scale = max(bounds.width / snapshotSize.width, bounds.height / snapshotSize.height)
            let target = CGAffineTransform(scaleX: scale, y: scale)
            let centre = CGPoint(x: bounds.midX, y: bounds.midY)
            guard snapshot.transform != target || snapshot.center != centre else { return }
            let place = {
                snapshot.bounds = CGRect(origin: .zero, size: self.snapshotSize)
                snapshot.center = centre
                snapshot.transform = target
            }
            if reduceMotion {
                place()
            } else {
                // Motion.media: a 0.45 s spring without bounce.
                UIView.animate(withDuration: 0.45, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0,
                               options: [.beginFromCurrentState], animations: place)
            }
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
        view.setCover(cover, reduceMotion: reduceMotion)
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
