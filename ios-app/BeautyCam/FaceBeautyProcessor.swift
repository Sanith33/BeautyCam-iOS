import CoreImage
import CoreImage.CIFilterBuiltins
import Vision
import UIKit

/// Detected face geometry in CIImage pixel coordinates.
private struct DetectedFace {
    let boundingBox: CGRect
    let leftEyeCenter: CGPoint?
    let rightEyeCenter: CGPoint?
    let leftCheekCenter: CGPoint?
    let rightCheekCenter: CGPoint?
    let chinCenter: CGPoint?
}

/// Real-time Face Beauty processor using Apple Vision landmarks + Core Image (Metal)
/// + real 512x512 LUT filters extracted from base.apk.
/// Works identically on BOTH Front and Back cameras.
final class FaceBeautyProcessor {
    let context: CIContext

    private let rectRequest = VNDetectFaceRectanglesRequest()
    private let landmarkRequest = VNDetectFaceLandmarksRequest()
    private var lastFaces: [DetectedFace] = []
    private var frameCounter: Int = 0
    private let detectionInterval = 3

    init() {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        if let metalDevice = MTLCreateSystemDefaultDevice() {
            self.context = CIContext(mtlDevice: metalDevice, options: [
                .workingColorSpace: colorSpace,
                .outputColorSpace: colorSpace,
                .cacheIntermediates: false
            ])
        } else {
            self.context = CIContext(options: [
                .workingColorSpace: colorSpace,
                .outputColorSpace: colorSpace,
                .cacheIntermediates: false
            ])
        }
    }

    /// Process a live preview frame or high-resolution captured photo.
    func process(image: CIImage, settings: BeautySettings, isStillCapture: Bool = false) -> CIImage {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite else { return image }

        var output = image

        // 1. Face Beauty pipeline (Front & Back camera)
        if settings.isEnabled {
            let needsLandmarks = settings.eyeEnlarge > 0.01 || settings.faceSlim > 0.01

            if isStillCapture {
                lastFaces = detectFaces(in: image, withLandmarks: needsLandmarks)
            } else {
                frameCounter += 1
                if frameCounter % detectionInterval == 0 {
                    lastFaces = detectFaces(in: image, withLandmarks: needsLandmarks)
                }
            }

            // 1a. Subtle Face Slimming & Eye Enlargement (geometry reshape)
            if needsLandmarks && !lastFaces.isEmpty {
                output = applyFaceReshape(to: output, faces: lastFaces, settings: settings, extent: extent)
            }

            // 1a-ii. Face Blemish Removal (median filter removes isolated spots/acne without smearing edges)
            if settings.blemishRemoval > 0.01 {
                let cleaned = applyBlemishRemoval(to: output, amount: settings.blemishRemoval, extent: extent)
                if !lastFaces.isEmpty {
                    let mask = makeFaceMask(for: lastFaces.map(\.boundingBox), extent: extent)
                    output = blend(foreground: cleaned, background: output, mask: mask, extent: extent)
                } else {
                    output = blendWithOpacity(
                        foreground: cleaned,
                        background: output,
                        opacity: settings.blemishRemoval * 0.45,
                        extent: extent
                    )
                }
            }

            // 1b. Skin Smoothing (soft radial face-masked bilateral-style blend)
            if settings.skinSmoothing > 0.01 {
                let smoothed = applySkinSmoothing(to: output, amount: settings.skinSmoothing, extent: extent)
                if !lastFaces.isEmpty {
                    let mask = makeFaceMask(for: lastFaces.map(\.boundingBox), extent: extent)
                    output = blend(foreground: smoothed, background: output, mask: mask, extent: extent)
                } else {
                    output = blendWithOpacity(
                        foreground: smoothed,
                        background: output,
                        opacity: settings.skinSmoothing * 0.42,
                        extent: extent
                    )
                }
            }

            // 1c. Whitening / Brightening (clear, luminous skin tone)
            if settings.whitening > 0.01 {
                let expose = CIFilter.exposureAdjust()
                expose.inputImage = output
                expose.ev = settings.whitening * 0.40
                if let exposed = expose.outputImage?.cropped(to: extent) {
                    output = exposed
                }

                let controls = CIFilter.colorControls()
                controls.inputImage = output
                controls.brightness = settings.whitening * 0.04
                controls.contrast = 1.0 - (settings.whitening * 0.02)
                controls.saturation = 1.0 - (settings.whitening * 0.04)
                if let adjusted = controls.outputImage?.cropped(to: extent) {
                    output = adjusted
                }
            }

            // 1d. Rosy / Ruddy Tone (healthy warm blush glow)
            if settings.rosyTone > 0.01 {
                let temp = CIFilter.temperatureAndTint()
                temp.inputImage = output
                temp.neutral = CIVector(x: 6500, y: 0)
                temp.targetNeutral = CIVector(
                    x: 6500 - CGFloat(settings.rosyTone * 380),
                    y: CGFloat(settings.rosyTone * 9)
                )
                if let tinted = temp.outputImage?.cropped(to: extent) {
                    output = tinted
                }
            }

            // 1e. Subtle Detail Preservation (keeps eyes, eyelashes, brows, and hair sharp)
            if settings.detailSharpen > 0.01 {
                let sharpen = CIFilter.sharpenLuminance()
                sharpen.inputImage = output
                sharpen.sharpness = settings.detailSharpen * 0.55
                if let sharpened = sharpen.outputImage?.cropped(to: extent) {
                    output = sharpened
                }
            }
        }

        // 2. Real APK 512x512 3D LUT Color Filter
        if let lutName = settings.filter.lutResourceName {
            output = LUTLoader.shared.applyLUT(named: lutName, to: output, intensity: settings.filterIntensity)
        }

        return output.cropped(to: extent)
    }

    private func detectFaces(in image: CIImage, withLandmarks: Bool) -> [DetectedFace] {
        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        let extent = image.extent

        do {
            if withLandmarks {
                try handler.perform([landmarkRequest])
                let results = landmarkRequest.results ?? []
                return results.map { observation in
                    let bb = observation.boundingBox
                    let faceRect = CGRect(
                        x: extent.origin.x + bb.origin.x * extent.width,
                        y: extent.origin.y + bb.origin.y * extent.height,
                        width: bb.size.width * extent.width,
                        height: bb.size.height * extent.height
                    )
                    let leftEye = centroid(of: observation.landmarks?.leftEye, in: faceRect)
                    let rightEye = centroid(of: observation.landmarks?.rightEye, in: faceRect)
                    let leftCheek = CGPoint(x: faceRect.minX + faceRect.width * 0.14, y: faceRect.minY + faceRect.height * 0.34)
                    let rightCheek = CGPoint(x: faceRect.maxX - faceRect.width * 0.14, y: faceRect.minY + faceRect.height * 0.34)
                    let chin = CGPoint(x: faceRect.midX, y: faceRect.minY + faceRect.height * 0.08)
                    return DetectedFace(
                        boundingBox: faceRect,
                        leftEyeCenter: leftEye,
                        rightEyeCenter: rightEye,
                        leftCheekCenter: leftCheek,
                        rightCheekCenter: rightCheek,
                        chinCenter: chin
                    )
                }
            } else {
                try handler.perform([rectRequest])
                let results = rectRequest.results ?? []
                return results.map { observation in
                    let bb = observation.boundingBox
                    let faceRect = CGRect(
                        x: extent.origin.x + bb.origin.x * extent.width,
                        y: extent.origin.y + bb.origin.y * extent.height,
                        width: bb.size.width * extent.width,
                        height: bb.size.height * extent.height
                    )
                    return DetectedFace(
                        boundingBox: faceRect,
                        leftEyeCenter: nil,
                        rightEyeCenter: nil,
                        leftCheekCenter: nil,
                        rightCheekCenter: nil,
                        chinCenter: nil
                    )
                }
            }
        } catch {
            return []
        }
    }

    private func centroid(of region: VNFaceLandmarkRegion2D?, in faceRect: CGRect) -> CGPoint? {
        guard let points = region?.normalizedPoints, !points.isEmpty else { return nil }
        var sumX: CGFloat = 0
        var sumY: CGFloat = 0
        for pt in points {
            sumX += pt.x
            sumY += pt.y
        }
        let avgX = sumX / CGFloat(points.count)
        let avgY = sumY / CGFloat(points.count)
        return CGPoint(
            x: faceRect.origin.x + avgX * faceRect.width,
            y: faceRect.origin.y + avgY * faceRect.height
        )
    }

    private func applyFaceReshape(to image: CIImage, faces: [DetectedFace], settings: BeautySettings, extent: CGRect) -> CIImage {
        var result = image

        for face in faces {
            let faceSize = min(face.boundingBox.width, face.boundingBox.height)
            guard faceSize > 20 else { continue }

            // Eye Enlarge (subtle natural bump distortion centered on each eye)
            if settings.eyeEnlarge > 0.01 {
                let eyeRadius = Float(faceSize * 0.16)
                let eyeScale = settings.eyeEnlarge * 0.28
                for eyeCenter in [face.leftEyeCenter, face.rightEyeCenter].compactMap({ $0 }) {
                    let bump = CIFilter.bumpDistortion()
                    bump.inputImage = result.clampedToExtent()
                    bump.center = eyeCenter
                    bump.radius = eyeRadius
                    bump.scale = eyeScale
                    if let out = bump.outputImage?.cropped(to: extent) {
                        result = out
                    }
                }
            }

            // Face Slim (subtle contour pinch on lower jawline/cheeks)
            if settings.faceSlim > 0.01 {
                let cheekRadius = Float(faceSize * 0.34)
                let cheekScale = settings.faceSlim * 0.22
                for cheekCenter in [face.leftCheekCenter, face.rightCheekCenter].compactMap({ $0 }) {
                    let pinch = CIFilter.pinchDistortion()
                    pinch.inputImage = result.clampedToExtent()
                    pinch.center = cheekCenter
                    pinch.radius = cheekRadius
                    pinch.scale = cheekScale
                    if let out = pinch.outputImage?.cropped(to: extent) {
                        result = out
                    }
                }
            }
        }

        return result.cropped(to: extent)
    }

    private func applyBlemishRemoval(to image: CIImage, amount: Float, extent: CGRect) -> CIImage {
        let median = CIFilter.median()
        median.inputImage = image.clampedToExtent()
        guard let medianOut = median.outputImage?.cropped(to: extent) else {
            return image
        }

        // Light bilateral-like blend so blemishes vanish while keeping natural pores
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = medianOut.clampedToExtent()
        blur.radius = extent.width > 1600 ? 2.2 : 1.0
        let softened = blur.outputImage?.cropped(to: extent) ?? medianOut

        return blendWithOpacity(
            foreground: softened,
            background: image,
            opacity: min(0.88, amount * 0.85),
            extent: extent
        )
    }

    private func applySkinSmoothing(to image: CIImage, amount: Float, extent: CGRect) -> CIImage {
        let radius = Double(amount) * (extent.width > 1600 ? 11.0 : 5.5)

        let blur = CIFilter.gaussianBlur()
        blur.inputImage = image.clampedToExtent()
        blur.radius = Float(radius)
        guard let blurred = blur.outputImage?.cropped(to: extent) else {
            return image
        }

        return blendWithOpacity(
            foreground: blurred,
            background: image,
            opacity: min(0.74, amount * 0.68),
            extent: extent
        )
    }

    private func makeFaceMask(for boxes: [CGRect], extent: CGRect) -> CIImage {
        var maskImage = CIImage(color: .black).cropped(to: extent)

        for box in boxes {
            let expanded = box.insetBy(dx: -box.width * 0.12, dy: -box.height * 0.18)
            let center = CGPoint(x: expanded.midX, y: expanded.midY)
            let radius = max(expanded.width, expanded.height) * 0.52

            let radial = CIFilter.radialGradient()
            radial.center = center
            radial.radius0 = Float(radius * 0.52)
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

    private func blend(foreground: CIImage, background: CIImage, mask: CIImage, extent: CGRect) -> CIImage {
        let filter = CIFilter.blendWithMask()
        filter.inputImage = foreground
        filter.backgroundImage = background
        filter.maskImage = mask
        return filter.outputImage?.cropped(to: extent) ?? background
    }

    private func blendWithOpacity(foreground: CIImage, background: CIImage, opacity: Float, extent: CGRect) -> CIImage {
        let alpha = CIColor(red: CGFloat(opacity), green: CGFloat(opacity), blue: CGFloat(opacity), alpha: 1.0)
        let mask = CIImage(color: alpha).cropped(to: extent)
        return blend(foreground: foreground, background: background, mask: mask, extent: extent)
    }
}
