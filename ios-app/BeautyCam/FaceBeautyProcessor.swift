import CoreImage
import CoreImage.CIFilterBuiltins
import Vision
import UIKit

/// Real-time Face Beauty processor using Apple Vision + Core Image.
/// Applies skin smoothing, brightening/whitening, rosy tone, subtle sharpening,
/// and color filter presets on BOTH Front and Back cameras.
final class FaceBeautyProcessor {
    let context: CIContext

    private let faceRequest = VNDetectFaceRectanglesRequest()
    private var lastFaceBoxes: [CGRect] = []
    private var frameCounter: Int = 0
    private let detectionInterval = 3 // Detect faces every 3rd preview frame for smooth 60fps

    init() {
        if let metalDevice = MTLCreateSystemDefaultDevice() {
            self.context = CIContext(mtlDevice: metalDevice, options: [
                .workingColorSpace: CGColorSpaceCreateDeviceRGB(),
                .cacheIntermediates: false
            ])
        } else {
            self.context = CIContext(options: [
                .workingColorSpace: CGColorSpaceCreateDeviceRGB(),
                .cacheIntermediates: false
            ])
        }
    }

    /// Process a live preview frame or high-resolution captured photo.
    func process(image: CIImage, settings: BeautySettings, isStillCapture: Bool = false) -> CIImage {
        var output = image

        // 1. Face Beauty pipeline (Front & Back camera)
        if settings.isEnabled {
            let extent = image.extent

            if isStillCapture {
                lastFaceBoxes = detectFaces(in: image)
            } else {
                frameCounter += 1
                if frameCounter % detectionInterval == 0 {
                    lastFaceBoxes = detectFaces(in: image)
                }
            }

            // Skin smoothing (edge-preserving soft blend + subtle unsharp detail recovery)
            if settings.skinSmoothing > 0.01 {
                let smoothed = applySkinSmoothing(to: output, amount: settings.skinSmoothing)
                if !lastFaceBoxes.isEmpty {
                    let mask = makeFaceMask(for: lastFaceBoxes, extent: extent)
                    output = blend(foreground: smoothed, background: output, mask: mask)
                } else {
                    // Fallback subtle global smoothing so beauty still looks active if a face is briefly missed
                    output = blendWithOpacity(foreground: smoothed, background: output, opacity: settings.skinSmoothing * 0.45)
                }
            }

            // Whitening / Brightening (analogous to APK lut_whiteskin.png)
            if settings.whitening > 0.01 {
                let expose = CIFilter.exposureAdjust()
                expose.inputImage = output
                expose.ev = settings.whitening * 0.42
                if let exposed = expose.outputImage {
                    output = exposed.cropped(to: extent)
                }

                let controls = CIFilter.colorControls()
                controls.inputImage = output
                controls.brightness = settings.whitening * 0.05
                controls.contrast = 1.0 - (settings.whitening * 0.03)
                controls.saturation = 1.0 - (settings.whitening * 0.05)
                if let adjusted = controls.outputImage {
                    output = adjusted.cropped(to: extent)
                }
            }

            // Rosy / Ruddy tone (analogous to APK lut_ruddy.png)
            if settings.rosyTone > 0.01 {
                let temp = CIFilter.temperatureAndTint()
                temp.inputImage = output
                temp.neutral = CIVector(x: 6500, y: 0)
                temp.targetNeutral = CIVector(
                    x: 6500 - CGFloat(settings.rosyTone * 380),
                    y: CGFloat(settings.rosyTone * 8)
                )
                if let tinted = temp.outputImage {
                    output = tinted.cropped(to: extent)
                }
            }

            // Subtle detail sharpen so eyes, brows, and hair stay crisp
            if settings.detailSharpen > 0.01 {
                let sharpen = CIFilter.sharpenLuminance()
                sharpen.inputImage = output
                sharpen.sharpness = settings.detailSharpen * 0.55
                if let sharpened = sharpen.outputImage {
                    output = sharpened.cropped(to: extent)
                }
            }
        }

        // 2. Color Filter Presets
        if settings.filter != .normal {
            output = applyFilterPreset(settings.filter, to: output)
        }

        return output.cropped(to: image.extent)
    }

    private func detectFaces(in image: CIImage) -> [CGRect] {
        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        do {
            try handler.perform([faceRequest])
            let results = faceRequest.results ?? []
            let extent = image.extent
            return results.map { observation in
                let bb = observation.boundingBox
                return CGRect(
                    x: extent.origin.x + bb.origin.x * extent.width,
                    y: extent.origin.y + bb.origin.y * extent.height,
                    width: bb.size.width * extent.width,
                    height: bb.size.height * extent.height
                )
            }
        } catch {
            return []
        }
    }

    private func applySkinSmoothing(to image: CIImage, amount: Float) -> CIImage {
        let extent = image.extent
        let radius = Double(amount) * (extent.width > 1600 ? 10.0 : 5.5)

        let blur = CIFilter.gaussianBlur()
        blur.inputImage = image.clampedToExtent()
        blur.radius = Float(radius)
        guard let blurred = blur.outputImage?.cropped(to: extent) else {
            return image
        }

        return blendWithOpacity(foreground: blurred, background: image, opacity: min(0.72, amount * 0.68))
    }

    private func makeFaceMask(for boxes: [CGRect], extent: CGRect) -> CIImage {
        var maskImage = CIImage(color: .black).cropped(to: extent)

        for box in boxes {
            // Slightly expand face box and create a soft radial oval mask
            let expanded = box.insetBy(dx: -box.width * 0.12, dy: -box.height * 0.18)
            let center = CGPoint(x: expanded.midX, y: expanded.midY)
            let radius = max(expanded.width, expanded.height) * 0.52

            let radial = CIFilter.radialGradient()
            radial.center = center
            radial.radius0 = Float(radius * 0.55)
            radial.radius1 = Float(radius * 1.15)
            radial.color0 = CIColor.white
            radial.color1 = CIColor.black

            if let gradient = radial.outputImage?.cropped(to: extent) {
                let lighten = CIFilter.lightenBlendMode()
                lighten.inputImage = gradient
                lighten.backgroundImage = maskImage
                if let combined = lighten.outputImage?.cropped(to: extent) {
                    maskImage = combined
                }
            }
        }

        return maskImage
    }

    private func blend(foreground: CIImage, background: CIImage, mask: CIImage) -> CIImage {
        let filter = CIFilter.blendWithMask()
        filter.inputImage = foreground
        filter.backgroundImage = background
        filter.maskImage = mask
        return filter.outputImage?.cropped(to: background.extent) ?? background
    }

    private func blendWithOpacity(foreground: CIImage, background: CIImage, opacity: Float) -> CIImage {
        let alpha = CIColor(red: CGFloat(opacity), green: CGFloat(opacity), blue: CGFloat(opacity), alpha: 1.0)
        let mask = CIImage(color: alpha).cropped(to: background.extent)
        return blend(foreground: foreground, background: background, mask: mask)
    }

    private func applyFilterPreset(_ preset: CameraFilterPreset, to image: CIImage) -> CIImage {
        let extent = image.extent
        switch preset {
        case .normal:
            return image
        case .portrait:
            let controls = CIFilter.colorControls()
            controls.inputImage = image
            controls.saturation = 1.08
            controls.contrast = 1.04
            controls.brightness = 0.03
            return controls.outputImage?.cropped(to: extent) ?? image
        case .mint:
            let temp = CIFilter.temperatureAndTint()
            temp.inputImage = image
            temp.neutral = CIVector(x: 6500, y: 0)
            temp.targetNeutral = CIVector(x: 7400, y: -12)
            return temp.outputImage?.cropped(to: extent) ?? image
        case .grapefruit:
            let temp = CIFilter.temperatureAndTint()
            temp.inputImage = image
            temp.neutral = CIVector(x: 6500, y: 0)
            temp.targetNeutral = CIVector(x: 5900, y: 14)
            return temp.outputImage?.cropped(to: extent) ?? image
        case .sunset:
            let temp = CIFilter.temperatureAndTint()
            temp.inputImage = image
            temp.neutral = CIVector(x: 6500, y: 0)
            temp.targetNeutral = CIVector(x: 5200, y: 8)
            return temp.outputImage?.cropped(to: extent) ?? image
        case .champagne:
            let sepia = CIFilter.sepiaTone()
            sepia.inputImage = image
            sepia.intensity = 0.22
            return sepia.outputImage?.cropped(to: extent) ?? image
        case .retro:
            let instant = CIFilter.photoEffectInstant()
            instant.inputImage = image
            return instant.outputImage?.cropped(to: extent) ?? image
        case .fog:
            let fade = CIFilter.photoEffectFade()
            fade.inputImage = image
            return fade.outputImage?.cropped(to: extent) ?? image
        case .snow:
            let controls = CIFilter.colorControls()
            controls.inputImage = image
            controls.saturation = 0.78
            controls.brightness = 0.08
            controls.contrast = 1.06
            return controls.outputImage?.cropped(to: extent) ?? image
        case .night:
            let controls = CIFilter.colorControls()
            controls.inputImage = image
            controls.contrast = 1.15
            controls.saturation = 1.12
            controls.brightness = 0.02
            return controls.outputImage?.cropped(to: extent) ?? image
        }
    }
}
