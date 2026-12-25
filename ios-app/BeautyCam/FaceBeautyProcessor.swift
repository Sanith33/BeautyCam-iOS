import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Metal
import simd
import Vision

/// Real-time Face Beauty processor powered by custom Metal compute shaders,
/// Apple Vision face landmarks, real pixel-accurate Person Segmentation matte
/// (for Monochrome BG, Studio/Stereo/Loop Lighting & DSLR Bokeh Blur),
/// and 18 real 512x512 LUT color filters extracted from base.apk.
final class FaceBeautyProcessor {
    let context: CIContext
    private let metalEngine: BeautyMetalEngine?
    private let landmarkRequest = VNDetectFaceLandmarksRequest()
    private let fastSegRequest: VNGeneratePersonSegmentationRequest = {
        let req = VNGeneratePersonSegmentationRequest()
        req.qualityLevel = .fast
        req.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return req
    }()
    private let accurateSegRequest: VNGeneratePersonSegmentationRequest = {
        let req = VNGeneratePersonSegmentationRequest()
        req.qualityLevel = .accurate
        req.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return req
    }()

    private var lastFaces: [MetalFaceUniform] = []
    private var lastPersonMask: CIImage?
    private var lastImageSize: CGSize = .zero
    private var frameCounter: Int = 0
    private let detectionInterval = 2

    init() {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        self.metalEngine = BeautyMetalEngine()
        if let device = metalEngine?.device ?? MTLCreateSystemDefaultDevice() {
            self.context = CIContext(mtlDevice: device, options: [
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

    func process(image: CIImage, settings: BeautySettings, isStillCapture: Bool = false) -> CIImage {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite else { return image }

        var output = image
        var activePersonMask: CIImage? = nil

        if settings.isEnabled {
            let needsDetect = isStillCapture
                || lastFaces.isEmpty
                || (lastImageSize != extent.size)
                || (frameCounter % detectionInterval == 0)

            let needsSeg = settings.bokehBlur > 0.01
                || settings.portraitLight == .monochromeBG
                || settings.portraitLight == .studio
                || settings.portraitLight == .stereo
                || settings.portraitLight == .loop

            frameCounter += 1

            if needsDetect {
                lastFaces = detectFaceUniforms(in: image)
                lastImageSize = extent.size
            }

            if needsSeg {
                if isStillCapture || lastPersonMask == nil || (frameCounter % detectionInterval == 0) {
                    lastPersonMask = detectPersonMask(in: image, accurate: isStillCapture)
                }
                activePersonMask = lastPersonMask
            } else {
                lastPersonMask = nil
            }

            // 1. Metal Face Beauty + Under-Eye + Teeth + Fair Skin Tone + 6 Vivo Portrait Lights
            if let engine = metalEngine {
                let params = MetalBeautyParams(
                    width: Float(extent.width),
                    height: Float(extent.height),
                    faceCount: Int32(min(lastFaces.count, 4)),
                    isEnabled: settings.isEnabled ? 1.0 : 0.0,
                    smoothAmount: settings.skinSmoothing,
                    blemishAmount: settings.blemishRemoval,
                    skinToneAmount: settings.skinTone,
                    whitenAmount: settings.whitening,
                    rosyAmount: settings.rosyTone,
                    underEyeAmount: settings.underEye,
                    teethWhitenAmount: settings.teethWhiten,
                    thinFaceAmount: settings.thinFace,
                    faceReshapeAmount: settings.faceReshape,
                    jawAmount: settings.jaw,
                    eyeEnlargeAmount: settings.eyeEnlarge,
                    noseSlimAmount: settings.noseSlim,
                    detailAmount: settings.detailSharpen,
                    portraitLightMode: settings.portraitLight.rawValue,
                    hasPersonMask: activePersonMask != nil ? 1 : 0,
                    pad0: 0
                )

                if let beautyOut = engine.process(
                    ciImage: output,
                    ciContext: context,
                    faces: lastFaces,
                    params: params,
                    personMask: activePersonMask
                ) {
                    output = beautyOut
                }
            }

            // 2. Real DSLR Portrait Bokeh Blur using pixel-accurate person matte
            if settings.bokehBlur > 0.01, let mask = activePersonMask {
                output = applyBokehBlur(to: output, personMask: mask, amount: settings.bokehBlur, extent: extent)
            }
        }

        // 3. Real APK 512x512 3D LUT Color Filter
        if let lutName = settings.filter.lutResourceName {
            output = LUTLoader.shared.applyLUT(named: lutName, to: output, intensity: settings.filterIntensity)
        }

        return output.cropped(to: extent)
    }

    /// Center-crops a CIImage to the requested portrait aspect ratio (4:3, 16:9, 1:1, or Full).
    func cropToAspectRatio(_ image: CIImage, ratio: PhotoAspectRatio) -> CIImage {
        guard let targetWOverH = ratio.portraitWidthOverHeight else { return image }
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return image }

        let currentRatio = extent.width / extent.height
        let cropRect: CGRect
        if currentRatio > targetWOverH {
            let newWidth = extent.height * targetWOverH
            let xOffset = extent.origin.x + (extent.width - newWidth) * 0.5
            cropRect = CGRect(x: xOffset, y: extent.origin.y, width: newWidth, height: extent.height)
        } else {
            let newHeight = extent.width / targetWOverH
            let yOffset = extent.origin.y + (extent.height - newHeight) * 0.5
            cropRect = CGRect(x: extent.origin.x, y: yOffset, width: extent.width, height: newHeight)
        }

        return image
            .cropped(to: cropRect.integral)
            .transformed(by: CGAffineTransform(translationX: -cropRect.integral.origin.x, y: -cropRect.integral.origin.y))
    }

    private func applyBokehBlur(to image: CIImage, personMask: CIImage, amount: Float, extent: CGRect) -> CIImage {
        let mExt = personMask.extent
        guard mExt.width > 0, mExt.height > 0 else { return image }

        // Scale segmentation matte cleanly to image extent
        let scaleX = extent.width / mExt.width
        let scaleY = extent.height / mExt.height
        let scaledMask = personMask
            .transformed(by: CGAffineTransform(translationX: -mExt.origin.x, y: -mExt.origin.y))
            .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
            .transformed(by: CGAffineTransform(translationX: extent.origin.x, y: extent.origin.y))
            .cropped(to: extent)

        // Smooth edge feathering so hair strands blend naturally with background bokeh
        let blurRadius = Float(amount) * (extent.width > 1600 ? 28.0 : 14.0)
        let bgBlur = CIFilter.gaussianBlur()
        bgBlur.inputImage = image.clampedToExtent()
        bgBlur.radius = blurRadius
        guard let blurredBG = bgBlur.outputImage?.cropped(to: extent) else { return image }

        let blend = CIFilter.blendWithMask()
        blend.inputImage = image
        blend.backgroundImage = blurredBG
        blend.maskImage = scaledMask
        return blend.outputImage?.cropped(to: extent) ?? image
    }

    private func detectPersonMask(in image: CIImage, accurate: Bool) -> CIImage? {
        let req = accurate ? accurateSegRequest : fastSegRequest
        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        do {
            try handler.perform([req])
            guard let buffer = req.results?.first?.pixelBuffer else { return nil }
            return CIImage(cvPixelBuffer: buffer)
        } catch {
            return lastPersonMask
        }
    }

    private func detectFaceUniforms(in image: CIImage) -> [MetalFaceUniform] {
        let extent = image.extent
        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        do {
            try handler.perform([landmarkRequest])
        } catch {
            return lastFaces
        }

        guard let observations = landmarkRequest.results, !observations.isEmpty else {
            return []
        }

        return observations.prefix(4).map { obs in
            let bb = obs.boundingBox
            let faceRect = CGRect(
                x: bb.origin.x * extent.width,
                y: bb.origin.y * extent.height,
                width: bb.size.width * extent.width,
                height: bb.size.height * extent.height
            )
            let faceCenter = SIMD2<Float>(Float(faceRect.midX), Float(faceRect.midY))
            let faceSize = SIMD2<Float>(Float(faceRect.width), Float(faceRect.height))

            let landmarks = obs.landmarks
            let leftEyePt = centroid(of: landmarks?.leftEye, in: faceRect)
            let rightEyePt = centroid(of: landmarks?.rightEye, in: faceRect)
            let leftBrowPt = centroid(of: landmarks?.leftEyebrow, in: faceRect)
            let rightBrowPt = centroid(of: landmarks?.rightEyebrow, in: faceRect)
            let lipsPt = centroid(of: landmarks?.outerLips ?? landmarks?.innerLips, in: faceRect)
            let nosePt = centroid(of: landmarks?.nose, in: faceRect)

            var faceRight = SIMD2<Float>(1, 0)
            var faceUp = SIMD2<Float>(0, 1)
            if let le = leftEyePt, let re = rightEyePt {
                let diff = re - le
                let len = simd_length(diff)
                if len > 4 {
                    faceRight = diff / len
                    if faceRight.x < 0 { faceRight = -faceRight }
                    faceUp = SIMD2<Float>(-faceRight.y, faceRight.x)
                }
            }

            var leftCheek = faceCenter - faceRight * (faceSize.x * 0.48) - faceUp * (faceSize.y * 0.06)
            var rightCheek = faceCenter + faceRight * (faceSize.x * 0.48) - faceUp * (faceSize.y * 0.06)
            var leftJaw = faceCenter - faceRight * (faceSize.x * 0.40) - faceUp * (faceSize.y * 0.30)
            var rightJaw = faceCenter + faceRight * (faceSize.x * 0.40) - faceUp * (faceSize.y * 0.30)
            var chin = faceCenter - faceUp * (faceSize.y * 0.48)

            if let contour = landmarks?.faceContour?.normalizedPoints, contour.count >= 11 {
                let pts = contour.map { pt in
                    SIMD2<Float>(
                        Float(faceRect.origin.x + pt.x * faceRect.width),
                        Float(faceRect.origin.y + pt.y * faceRect.height)
                    )
                }
                let n = pts.count
                chin = pts[n / 2]

                let cheekLeftIdx = max(0, Int(Float(n - 1) * 0.14))
                let jawLeftIdx = max(0, Int(Float(n - 1) * 0.30))
                let jawRightIdx = min(n - 1, Int(Float(n - 1) * 0.70))
                let cheekRightIdx = min(n - 1, Int(Float(n - 1) * 0.86))

                let p0 = pts[cheekLeftIdx]
                let p1 = pts[cheekRightIdx]
                if simd_dot(p0 - faceCenter, faceRight) < simd_dot(p1 - faceCenter, faceRight) {
                    leftCheek = p0
                    rightCheek = p1
                    leftJaw = pts[jawLeftIdx]
                    rightJaw = pts[jawRightIdx]
                } else {
                    leftCheek = p1
                    rightCheek = p0
                    leftJaw = pts[jawRightIdx]
                    rightJaw = pts[jawLeftIdx]
                }
            }

            return MetalFaceUniform(
                faceCenter: faceCenter,
                faceSize: faceSize,
                faceRight: faceRight,
                faceUp: faceUp,
                leftEye: leftEyePt ?? .zero,
                rightEye: rightEyePt ?? .zero,
                leftBrow: leftBrowPt ?? .zero,
                rightBrow: rightBrowPt ?? .zero,
                lips: lipsPt ?? .zero,
                nose: nosePt ?? .zero,
                leftCheek: leftCheek,
                rightCheek: rightCheek,
                leftJaw: leftJaw,
                rightJaw: rightJaw,
                chin: chin,
                hasLeftEye: leftEyePt != nil ? 1.0 : 0.0,
                hasRightEye: rightEyePt != nil ? 1.0 : 0.0,
                hasLeftBrow: leftBrowPt != nil ? 1.0 : 0.0,
                hasRightBrow: rightBrowPt != nil ? 1.0 : 0.0,
                hasLips: lipsPt != nil ? 1.0 : 0.0,
                hasNose: nosePt != nil ? 1.0 : 0.0,
                pad0: 0.0,
                pad1: 0.0
            )
        }
    }

    private func centroid(of region: VNFaceLandmarkRegion2D?, in faceRect: CGRect) -> SIMD2<Float>? {
        guard let points = region?.normalizedPoints, !points.isEmpty else { return nil }
        var sumX: CGFloat = 0
        var sumY: CGFloat = 0
        for pt in points {
            sumX += pt.x
            sumY += pt.y
        }
        let avgX = sumX / CGFloat(points.count)
        let avgY = sumY / CGFloat(points.count)
        return SIMD2<Float>(
            Float(faceRect.origin.x + avgX * faceRect.width),
            Float(faceRect.origin.y + avgY * faceRect.height)
        )
    }
}
