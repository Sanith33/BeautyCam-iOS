import CoreGraphics
import CoreImage
import Foundation
import Metal
import simd

/// Uniforms passed to Metal shaders for a single detected face (in bottom-left pixel coords).
struct MetalFaceUniform {
    var faceCenter: SIMD2<Float>
    var faceSize: SIMD2<Float>
    var faceRight: SIMD2<Float>   // Unit vector pointing left -> right cheek
    var faceUp: SIMD2<Float>      // Unit vector pointing chin -> forehead
    var leftEye: SIMD2<Float>
    var rightEye: SIMD2<Float>
    var leftBrow: SIMD2<Float>
    var rightBrow: SIMD2<Float>
    var lips: SIMD2<Float>
    var leftCheek: SIMD2<Float>
    var rightCheek: SIMD2<Float>
    var leftJaw: SIMD2<Float>
    var rightJaw: SIMD2<Float>
    var chin: SIMD2<Float>
    var hasLeftEye: Float
    var hasRightEye: Float
    var hasLeftBrow: Float
    var hasRightBrow: Float
    var hasLips: Float
    var pad0: Float
}

struct MetalBeautyParams {
    var width: Float
    var height: Float
    var faceCount: Int32
    var isEnabled: Float
    var smoothAmount: Float
    var blemishAmount: Float
    var whitenAmount: Float
    var rosyAmount: Float
    var eyeEnlargeAmount: Float
    var faceSlimAmount: Float
    var detailAmount: Float
    var pad0: Float
}

/// GPU-accelerated Metal beauty engine providing:
/// 1. Vivo-style directional liquefaction face slimming, jawline V-contour, chin lift & eye enlarge
/// 2. True edge-preserving bilateral filter (smooths skin ONLY, keeps eyes/brows/beard/hair razor sharp)
/// 3. YCbCr skin-tone gating + explicit Vision eye/brow/lip exclusion masks
/// 4. Dark-spot/blemish suppression & high-frequency crisp detail recovery
/// 5. Skin-only brightening & rosy blush tone
final class BeautyMetalEngine {
    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    private let warpPipeline: MTLComputePipelineState
    private let skinPipeline: MTLComputePipelineState
    private let colorSpace: CGColorSpace

    private static let metalSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct FaceUniform {
        float2 faceCenter;
        float2 faceSize;
        float2 faceRight;
        float2 faceUp;
        float2 leftEye;
        float2 rightEye;
        float2 leftBrow;
        float2 rightBrow;
        float2 lips;
        float2 leftCheek;
        float2 rightCheek;
        float2 leftJaw;
        float2 rightJaw;
        float2 chin;
        float hasLeftEye;
        float hasRightEye;
        float hasLeftBrow;
        float hasRightBrow;
        float hasLips;
        float pad0;
    };

    struct BeautyParams {
        float width;
        float height;
        int faceCount;
        float isEnabled;
        float smoothAmount;
        float blemishAmount;
        float whitenAmount;
        float rosyAmount;
        float eyeEnlargeAmount;
        float faceSlimAmount;
        float detailAmount;
        float pad0;
    };

    // Smooth directional push warp (inverse mapping: moves visible tissue opposite to pushDir)
    inline float2 applyPushWarp(float2 p, float2 center, float2 outwardDir, float radius, float strength) {
        if (radius <= 1.0 || strength <= 0.001) return float2(0.0);
        float2 dVec = p - center;
        float d = length(dVec) / radius;
        if (d >= 1.0) return float2(0.0);
        float t = 1.0 - d * d;
        float w = t * t;
        return outwardDir * (w * strength);
    }

    inline float2 applyEyeZoom(float2 p, float2 eyeCenter, float radius, float strength) {
        if (radius <= 1.0 || strength <= 0.001) return float2(0.0);
        float2 dVec = p - eyeCenter;
        float d = length(dVec) / radius;
        if (d >= 1.0) return float2(0.0);
        float t = 1.0 - d * d;
        // Negative offset pulls source closer to eye center -> enlarges eye smoothly
        return -dVec * (t * strength);
    }

    // PASS 1: Vivo-grade Face Slimming + Jawline V-Shape + Chin Lift + Eye Enlargement
    kernel void beautyWarpKernel(
        texture2d<float, access::sample> inTex [[texture(0)]],
        texture2d<float, access::write> outTex [[texture(1)]],
        constant BeautyParams &params [[buffer(0)]],
        constant FaceUniform *faces [[buffer(1)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) return;

        constexpr sampler s(coord::pixel, address::clamp_to_edge, filter::linear);
        float2 p = float2(gid) + float2(0.5);
        float2 srcOffset = float2(0.0);

        if (params.isEnabled > 0.5 && params.faceCount > 0 &&
            (params.faceSlimAmount > 0.005 || params.eyeEnlargeAmount > 0.005)) {
            int count = min(params.faceCount, 4);
            for (int i = 0; i < count; i++) {
                FaceUniform f = faces[i];
                float fSize = min(f.faceSize.x, f.faceSize.y);
                if (fSize < 24.0) continue;

                // Face Slimming: strong, smooth, directional inward contour pull (like Vivo)
                if (params.faceSlimAmount > 0.005) {
                    float cheekRadius = fSize * 0.58;
                    float cheekStrength = fSize * 0.125 * params.faceSlimAmount;

                    // Left & Right mid-cheeks pulled inward toward face centerline
                    srcOffset += applyPushWarp(p, f.leftCheek, -f.faceRight, cheekRadius, cheekStrength);
                    srcOffset += applyPushWarp(p, f.rightCheek, f.faceRight, cheekRadius, cheekStrength);

                    // Lower jawline pulled inward & slightly upward for natural V-taper
                    float jawRadius = fSize * 0.50;
                    float jawStrength = fSize * 0.135 * params.faceSlimAmount;
                    float2 leftOut = normalize(-f.faceRight - f.faceUp * 0.25);
                    float2 rightOut = normalize(f.faceRight - f.faceUp * 0.25);
                    srcOffset += applyPushWarp(p, f.leftJaw, leftOut, jawRadius, jawStrength);
                    srcOffset += applyPushWarp(p, f.rightJaw, rightOut, jawRadius, jawStrength);

                    // Subtle chin lift/taper
                    float chinRadius = fSize * 0.36;
                    float chinStrength = fSize * 0.055 * params.faceSlimAmount;
                    srcOffset += applyPushWarp(p, f.chin, -f.faceUp, chinRadius, chinStrength);
                }

                // Eye Enlargement
                if (params.eyeEnlargeAmount > 0.005) {
                    float eyeRadius = fSize * 0.22;
                    float eyeStrength = 0.26 * params.eyeEnlargeAmount;
                    if (f.hasLeftEye > 0.5) {
                        srcOffset += applyEyeZoom(p, f.leftEye, eyeRadius, eyeStrength);
                    }
                    if (f.hasRightEye > 0.5) {
                        srcOffset += applyEyeZoom(p, f.rightEye, eyeRadius, eyeStrength);
                    }
                }
            }
        }

        float4 color = inTex.sample(s, p + srcOffset);
        outTex.write(color, gid);
    }

    inline float luma(float3 c) {
        return dot(c, float3(0.299, 0.587, 0.114));
    }

    // Smooth YCbCr skin-tone detector covering fair, olive, tan, brown & deep skin tones
    // Automatically rejects dark beard hair, eyebrows, eyes, pupils, and bright white shirts/walls
    inline float computeSkinMask(float3 rgb) {
        float y  = dot(rgb, float3(0.299, 0.587, 0.114));
        float cb = 0.5 + dot(rgb, float3(-0.168736, -0.331264, 0.5));
        float cr = 0.5 + dot(rgb, float3(0.5, -0.418688, -0.081312));

        // Generous elliptical chroma gate centered on human skin tones
        float dcb = (cb - 0.415) / 0.115;
        float dcr = (cr - 0.595) / 0.105;
        float chromaDist = dcb * dcb + dcr * dcr;
        float chromaMask = 1.0 - smoothstep(0.65, 1.35, chromaDist);

        // Luminance gate: strictly exclude black beard/brows/eyes/hair (< 0.18) and blown whites (> 0.96)
        float lowGate = smoothstep(0.16, 0.30, y);
        float highGate = 1.0 - smoothstep(0.90, 0.99, y);

        return clamp(chromaMask * lowGate * highGate, 0.0, 1.0);
    }

    inline float ellipseExclude(float2 p, float2 center, float2 faceRight, float2 faceUp, float rx, float ry) {
        float2 d = p - center;
        float ex = dot(d, faceRight) / max(rx, 1.0);
        float ey = dot(d, faceUp) / max(ry, 1.0);
        float r2 = ex * ex + ey * ey;
        // Returns 0 inside feature (protected / NO blur), smoothly 1 outside
        return smoothstep(0.55, 1.35, r2);
    }

    // PASS 2: Edge-Preserving Bilateral Skin Smooth + Blemish Removal + Crisp Detail + Skin-Only Tone
    kernel void beautySkinKernel(
        texture2d<float, access::sample> inTex [[texture(0)]],
        texture2d<float, access::write> outTex [[texture(1)]],
        constant BeautyParams &params [[buffer(0)]],
        constant FaceUniform *faces [[buffer(1)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        uint w = outTex.get_width();
        uint h = outTex.get_height();
        if (gid.x >= w || gid.y >= h) return;

        constexpr sampler s(coord::pixel, address::clamp_to_edge, filter::linear);
        float2 p = float2(gid) + float2(0.5);
        float4 centerRGBA = inTex.sample(s, p);
        float3 center = centerRGBA.rgb;

        if (params.isEnabled < 0.5) {
            outTex.write(centerRGBA, gid);
            return;
        }

        // 1. Skin probability + explicit feature protection (eyes, eyebrows, lips, beard, hair)
        float skinMask = computeSkinMask(center);

        if (params.faceCount > 0) {
            int count = min(params.faceCount, 4);
            float featureProtect = 1.0;
            float faceBoost = 0.0;
            for (int i = 0; i < count; i++) {
                FaceUniform f = faces[i];
                float fSize = min(f.faceSize.x, f.faceSize.y);
                if (fSize < 24.0) continue;

                // Protect eyes, eyebrows & lips from ANY smoothing
                if (f.hasLeftEye > 0.5) {
                    featureProtect *= ellipseExclude(p, f.leftEye, f.faceRight, f.faceUp, fSize * 0.145, fSize * 0.085);
                }
                if (f.hasRightEye > 0.5) {
                    featureProtect *= ellipseExclude(p, f.rightEye, f.faceRight, f.faceUp, fSize * 0.145, fSize * 0.085);
                }
                if (f.hasLeftBrow > 0.5) {
                    featureProtect *= ellipseExclude(p, f.leftBrow, f.faceRight, f.faceUp, fSize * 0.175, fSize * 0.068);
                }
                if (f.hasRightBrow > 0.5) {
                    featureProtect *= ellipseExclude(p, f.rightBrow, f.faceRight, f.faceUp, fSize * 0.175, fSize * 0.068);
                }
                if (f.hasLips > 0.5) {
                    featureProtect *= ellipseExclude(p, f.lips, f.faceRight, f.faceUp, fSize * 0.21, fSize * 0.105);
                }

                // Slightly favor detected face area while still preserving skin-tone gate for beard/hair
                float2 df = p - f.faceCenter;
                float fx = dot(df, f.faceRight) / max(f.faceSize.x * 0.62, 1.0);
                float fy = dot(df, f.faceUp) / max(f.faceSize.y * 0.72, 1.0);
                float fd = fx * fx + fy * fy;
                faceBoost = max(faceBoost, 1.0 - smoothstep(0.65, 1.35, fd));
            }
            // Combine: keep neck/chest subtly smoothed too (0.35), full strength on face (1.0)
            skinMask *= featureProtect * mix(0.35, 1.0, faceBoost);
        } else {
            // No face detected -> gentle skin-only protection (NO full-frame blur!)
            skinMask *= 0.25;
        }

        // 2. Fast high-quality multi-ring bilateral filter (scales with resolution)
        float resScale = clamp(float(max(w, h)) / 1080.0, 0.75, 2.8);
        float stepR = (1.6 + 1.8 * max(params.smoothAmount, params.blemishAmount)) * resScale;
        float sigmaColor = 0.055 + 0.055 * params.smoothAmount;
        float invTwoSigmaC2 = 1.0 / max(2.0 * sigmaColor * sigmaColor, 0.0005);

        float3 bilateralSum = center;
        float weightSum = 1.0;

        // Inner 8-tap ring (crisp local smoothing + blemish reference)
        float3 localAvg = center;
        float localW = 1.0;

        const float2 ring1[8] = {
            float2( 1.0,  0.0), float2(-1.0,  0.0),
            float2( 0.0,  1.0), float2( 0.0, -1.0),
            float2( 0.707,  0.707), float2(-0.707,  0.707),
            float2( 0.707, -0.707), float2(-0.707, -0.707)
        };

        // Always sample inner ring for crispness / high-frequency detail separation
        float detailStep = max(1.0, 1.1 * resScale);
        for (int i = 0; i < 8; i++) {
            float3 sc = inTex.sample(s, p + ring1[i] * detailStep).rgb;
            localAvg += sc;
            localW += 1.0;
        }
        localAvg /= localW;

        float3 result = center;

        if (skinMask > 0.01 && (params.smoothAmount > 0.005 || params.blemishAmount > 0.005)) {
            // Two-ring edge-preserving bilateral sampling (16 taps total = blazing fast 60fps!)
            for (int i = 0; i < 8; i++) {
                float3 c1 = inTex.sample(s, p + ring1[i] * stepR).rgb;
                float3 d1 = c1 - center;
                float w1 = exp(-dot(d1, d1) * invTwoSigmaC2) * 0.85;
                bilateralSum += c1 * w1;
                weightSum += w1;

                // Rotated outer ring at 2x radius for silky even skin
                float2 rotDir = float2(
                    ring1[i].x * 0.9239 - ring1[i].y * 0.3827,
                    ring1[i].x * 0.3827 + ring1[i].y * 0.9239
                );
                float3 c2 = inTex.sample(s, p + rotDir * (stepR * 2.0)).rgb;
                float3 d2 = c2 - center;
                float w2 = exp(-dot(d2, d2) * invTwoSigmaC2) * 0.55;
                bilateralSum += c2 * w2;
                weightSum += w2;
            }

            float3 smoothed = bilateralSum / weightSum;

            // Blemish suppression: lift isolated dark spots/pimples toward local bilateral skin tone
            if (params.blemishAmount > 0.005) {
                float cy = luma(center);
                float sy = luma(smoothed);
                float spotDeficit = sy - cy;
                // Only suppress small/medium dark spots (not deep shadows or beard!)
                float spotMask = smoothstep(0.012, 0.075, spotDeficit) * (1.0 - smoothstep(0.16, 0.28, spotDeficit));
                float blemishBlend = clamp(spotMask * params.blemishAmount * 1.15, 0.0, 0.90);
                smoothed = mix(smoothed, max(smoothed, center + (smoothed - center) * 1.15), blemishBlend);
                center = mix(center, smoothed, blemishBlend * 0.7);
            }

            // Mix smoothing proportional to skinMask (smooths skin ONLY, keeps edges RAZOR sharp!)
            float smoothFactor = clamp(params.smoothAmount * 0.90 * skinMask, 0.0, 0.92);
            result = mix(center, smoothed, smoothFactor);

            // Preserve subtle photographic micro-texture on skin so it looks crisp like Vivo (NOT waxy!)
            float3 microDetail = center - localAvg;
            float skinTextureKeep = 0.14 + 0.30 * params.detailAmount;
            result += microDetail * (skinTextureKeep * skinMask * (0.4 + 0.6 * params.smoothAmount));
        }

        // 3. Crisp Detail Sharpen on eyes, eyelashes, eyebrows, beard, hair, and edges (Vivo crispness!)
        if (params.detailAmount > 0.005) {
            float3 highFreq = center - localAvg;
            // Stronger crispness on non-skin features (eyes, brows, beard, hair)
            float crispStrength = mix(0.95, 0.30, skinMask) * params.detailAmount;
            // Clamp overshoot to avoid white halos
            float3 sharpDelta = clamp(highFreq * crispStrength, float3(-0.18), float3(0.18));
            result += sharpDelta;
        }

        // 4. Skin-Only Brightening / Whitening (does NOT blow out white shirts or background!)
        if (params.whitenAmount > 0.005 && skinMask > 0.01) {
            float gamma = 1.0 - (params.whitenAmount * 0.26 * skinMask);
            float3 brightened = pow(max(result, float3(0.0001)), float3(gamma));
            // Subtle clarity lift without washing out blacks
            brightened = mix(brightened, brightened * 1.04 + float3(0.012), params.whitenAmount * 0.35 * skinMask);
            result = mix(result, brightened, skinMask);
        }

        // 5. Skin-Only Rosy / Warm Peach Glow
        if (params.rosyAmount > 0.005 && skinMask > 0.01) {
            float y = luma(result);
            float midtoneWeight = sin(clamp(y, 0.0, 1.0) * 3.14159265);
            float3 rosyShift = float3(0.055, 0.008, 0.012) * params.rosyAmount * midtoneWeight * skinMask;
            result += rosyShift;
        }

        outTex.write(float4(clamp(result, 0.0, 1.0), centerRGBA.a), gid);
    }
    """

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            return nil
        }

        self.device = device
        self.commandQueue = queue
        self.colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        do {
            let library = try device.makeLibrary(source: Self.metalSource, options: nil)
            guard let warpFn = library.makeFunction(name: "beautyWarpKernel"),
                  let skinFn = library.makeFunction(name: "beautySkinKernel") else {
                return nil
            }
            self.warpPipeline = try device.makeComputePipelineState(function: warpFn)
            self.skinPipeline = try device.makeComputePipelineState(function: skinFn)
        } catch {
            print("BeautyMetalEngine failed to compile shaders: \(error)")
            return nil
        }
    }

    func process(
        ciImage: CIImage,
        ciContext: CIContext,
        faces: [MetalFaceUniform],
        params: MetalBeautyParams
    ) -> CIImage? {
        let extent = ciImage.extent
        let width = Int(extent.width.rounded())
        let height = Int(extent.height.rounded())
        guard width > 0, height > 0 else { return nil }

        // Normalize origin to (0, 0) so bounds match texture coordinates 1:1
        let normalizedImage = (extent.origin == .zero)
            ? ciImage
            : ciImage.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite, .renderTarget]

        guard let texIn = device.makeTexture(descriptor: desc),
              let texMid = device.makeTexture(descriptor: desc),
              let texOut = device.makeTexture(descriptor: desc),
              let commandBuffer = commandQueue.makeCommandBuffer() else {
            return nil
        }

        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        ciContext.render(normalizedImage, to: texIn, commandBuffer: commandBuffer, bounds: bounds, colorSpace: colorSpace)

        var mutableParams = params
        var faceArray = faces
        if faceArray.isEmpty {
            // Allocate 1 dummy uniform so buffer binding is always valid
            faceArray.append(MetalFaceUniform(
                faceCenter: .zero, faceSize: .zero, faceRight: SIMD2(1, 0), faceUp: SIMD2(0, 1),
                leftEye: .zero, rightEye: .zero, leftBrow: .zero, rightBrow: .zero, lips: .zero,
                leftCheek: .zero, rightCheek: .zero, leftJaw: .zero, rightJaw: .zero, chin: .zero,
                hasLeftEye: 0, hasRightEye: 0, hasLeftBrow: 0, hasRightBrow: 0, hasLips: 0, pad0: 0
            ))
        }

        let tgSize = MTLSize(width: 16, height: 16, depth: 1)
        let gridSize = MTLSize(width: width, height: height, depth: 1)

        // Pass 1: Face Slimming & Eye Enlargement Warp
        guard let warpEnc = commandBuffer.makeComputeCommandEncoder() else { return nil }
        warpEnc.setComputePipelineState(warpPipeline)
        warpEnc.setTexture(texIn, index: 0)
        warpEnc.setTexture(texMid, index: 1)
        warpEnc.setBytes(&mutableParams, length: MemoryLayout<MetalBeautyParams>.stride, index: 0)
        faceArray.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress {
                warpEnc.setBytes(base, length: ptr.count, index: 1)
            }
        }
        warpEnc.dispatchThreads(gridSize, threadsPerThreadgroup: tgSize)
        warpEnc.endEncoding()

        // Pass 2: Bilateral Skin Smooth + Blemish Removal + Crisp Detail + Skin-Only Tone
        guard let skinEnc = commandBuffer.makeComputeCommandEncoder() else { return nil }
        skinEnc.setComputePipelineState(skinPipeline)
        skinEnc.setTexture(texMid, index: 0)
        skinEnc.setTexture(texOut, index: 1)
        skinEnc.setBytes(&mutableParams, length: MemoryLayout<MetalBeautyParams>.stride, index: 0)
        faceArray.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress {
                skinEnc.setBytes(base, length: ptr.count, index: 1)
            }
        }
        skinEnc.dispatchThreads(gridSize, threadsPerThreadgroup: tgSize)
        skinEnc.endEncoding()

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        guard let outImage = CIImage(mtlTexture: texOut, options: [.colorSpace: colorSpace]) else {
            return nil
        }

        // Restore original origin if non-zero
        if extent.origin != .zero {
            return outImage.transformed(by: CGAffineTransform(translationX: extent.origin.x, y: extent.origin.y))
        }
        return outImage
    }
}
