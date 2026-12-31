import SwiftUI
import AVFoundation
import UIKit

struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession
    /// Preview-only LUT id from phoneTargets.previewLUT — never applied to captured JPEG.
    var previewLUTId: String? = nil
    /// Active Creative Look. Shown as a tint only while no rendered frame is available,
    /// and for selfie looks, whose retouch is still-only.
    var creativeLook: CreativeLook? = nil
    /// Finder frames rendered with the look and grade the still will get.
    let livePreview: LivePreviewFeed
    /// Hold to compare: show the raw finder.
    var showsOriginal = false
    /// Called once with the live preview layer so the session can convert
    /// UI points → device points of interest (tap-to-focus, AO focus).
    var onPreviewLayer: ((AVCaptureVideoPreviewLayer) -> Void)? = nil

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.videoPreviewLayer.session = session
        view.videoPreviewLayer.videoGravity = .resizeAspectFill
        livePreview.onChange = { [weak view] image in view?.showLivePreview(image) }
        view.showsOriginal = showsOriginal
        view.showLivePreview(livePreview.image)
        view.applyPreviewLUT(previewLUTId)
        view.applyCreativeLook(creativeLook)
        onPreviewLayer?(view.videoPreviewLayer)
        #if DEBUG && targetEnvironment(simulator)
        SimCamera.shared?.attachFinder(to: view.videoPreviewLayer)
        #endif
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        uiView.videoPreviewLayer.session = session
        uiView.showsOriginal = showsOriginal
        uiView.applyPreviewLUT(previewLUTId)
        uiView.applyCreativeLook(creativeLook)
    }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var videoPreviewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        private var lutOverlay: UIView?
        private var lookOverlay: UIView?
        private var lookIsStillOnly = false
        private var livePreviewView: UIImageView?
        var showsOriginal = false {
            didSet { if showsOriginal != oldValue { updateLayerVisibility() } }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            lutOverlay?.frame = bounds
            lookOverlay?.frame = bounds
            livePreviewView?.frame = bounds
        }

        /// Show a rendered finder frame over the raw preview layer. Nil brings the raw layer back.
        func showLivePreview(_ image: UIImage?) {
            guard let image else {
                livePreviewView?.removeFromSuperview()
                livePreviewView = nil
                updateLayerVisibility()
                return
            }
            if let livePreviewView {
                livePreviewView.image = image
                return
            }
            let view = UIImageView(image: image)
            view.contentMode = .scaleAspectFill
            view.clipsToBounds = true
            view.isUserInteractionEnabled = false
            view.accessibilityIdentifier = "camera.livePreview"
            view.frame = bounds
            insertSubview(view, at: 0)
            livePreviewView = view
            updateLayerVisibility()
        }

        /// The rendered frame already contains the look, so the tint would double it.
        private func updateLayerVisibility() {
            livePreviewView?.isHidden = showsOriginal
            lookOverlay?.isHidden = livePreviewView != nil && !lookIsStillOnly
        }

        /// Thin preview-only LUT hook. Does NOT mutate capture pipeline / JPEG.
        func applyPreviewLUT(_ id: String?) {
            lutOverlay?.removeFromSuperview()
            lutOverlay = nil
            guard let id, !id.isEmpty else { return }
            let overlay = UIView()
            overlay.frame = bounds
            overlay.isUserInteractionEnabled = false
            overlay.alpha = 0.12
            overlay.backgroundColor = Self.lutTint(for: id)
            overlay.accessibilityIdentifier = "previewLUT"
            addSubview(overlay)
            lutOverlay = overlay
        }

        /// Tint stand-in for a look until (or unless) a rendered frame shows the real thing.
        /// monoInk uses colorBlendMode + white so the finder reads as B&W (not a gray wash).
        func applyCreativeLook(_ look: CreativeLook?) {
            lookOverlay?.removeFromSuperview()
            lookOverlay = nil
            lookIsStillOnly = look.map { CreativeLookCatalog.isSelfie($0.id) } ?? false
            guard let look, look.resolvedIntensity > 0, CreativeLookCatalog.isKnown(look.id) else { return }
            let overlay = UIView()
            overlay.frame = bounds
            overlay.isUserInteractionEnabled = false
            let intensity = CGFloat(look.resolvedIntensity)
            overlay.accessibilityIdentifier = "creativeLook"
            if look.id == "monoInk" {
                // color blend with white → desaturate preview (matches still monoInk bake).
                overlay.backgroundColor = .white
                overlay.layer.compositingFilter = "colorBlendMode"
                overlay.alpha = min(1, 0.55 + 0.45 * intensity)
            } else {
                overlay.alpha = 0.08 + 0.22 * intensity
                overlay.backgroundColor = Self.lookTint(for: look.id)
            }
            addSubview(overlay)
            lookOverlay = overlay
            updateLayerVisibility()
        }

        private static func lutTint(for id: String) -> UIColor {
            switch id.lowercased() {
            case "warm", "golden": return UIColor(red: 1.0, green: 0.75, blue: 0.4, alpha: 1)
            case "cool", "blue": return UIColor(red: 0.45, green: 0.65, blue: 1.0, alpha: 1)
            case "contrast", "punch": return UIColor(white: 0.2, alpha: 1)
            default: return UIColor(white: 0.5, alpha: 1)
            }
        }

        private static func lookTint(for id: String) -> UIColor {
            switch id {
            case "crispCool", "coolBlue": return UIColor(red: 0.45, green: 0.65, blue: 1.0, alpha: 1)
            case "warmGlow", "warmPop", "goldenHour": return UIColor(red: 1.0, green: 0.7, blue: 0.35, alpha: 1)
            case "editorialRed": return UIColor(red: 0.85, green: 0.25, blue: 0.3, alpha: 1)
            case "softVintage", "softDream": return UIColor(red: 0.9, green: 0.8, blue: 0.65, alpha: 1)
            case "monoInk", "filmGrain", "moodyFilm": return UIColor(white: 0.25, alpha: 1)
            case "tealOrange", "blockbuster": return UIColor(red: 0.2, green: 0.55, blue: 0.55, alpha: 1)
            case "loFiPunch": return UIColor(red: 0.7, green: 0.35, blue: 0.2, alpha: 1)
            // Selfie pack: neutral warm hint only — the retouch is still-only (no live retouch).
            case "selfieNatural", "selfieGlow", "selfieStudio", "selfieLowLight", "selfiePortrait":
                return UIColor(red: 1.0, green: 0.86, blue: 0.74, alpha: 1)
            default: return UIColor(white: 0.4, alpha: 1)
            }
        }
    }
}
