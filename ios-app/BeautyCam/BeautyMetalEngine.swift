import CoreGraphics
import CoreImage
import Foundation
import Metal
import simd

/// Uniforms passed to Metal shaders for a single detected face (in bottom-left pixel coords).
/// 15 x SIMD2<Float> (120 bytes) + 8 x Float (32 bytes) = 152 bytes (8-byte aligned).
struct MetalFaceUniform {
    var faceCenter: SIMD2<Float>
    var faceSize: SIMD2<Float>
    var faceRight: SIMD2<Float>
    var faceUp: SIMD2<Float>
    var leftEye: SIMD2<Float>
    var rightEye: SIMD2<Float>
    var leftBrow: SIMD2<Float>
    var rightBrow: SIMD2<Float>
    var lips: SIMD2<Float>
    var nose: SIMD2<Float>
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
    var hasNose: Float
    var pad0: Float
    var pad1: Float
}

/// 80 bytes (16-byte aligned) beauty & portrait lighting parameters passed to Metal kernels.
struct MetalBeautyParams {
    var width: Float
    var height: Float
    var faceCount: Int32
    var isEnabled: Float
    var smoothAmount: Float
    var blemishAmount: Float
    var skinToneAmount: Float
    var whitenAmount: Float
    var rosyAmount: Float
    var underEyeAmount: Float
    var teethWhitenAmount: Float
    var thinFaceAmount: Float
    var faceReshapeAmount: Float
    var jawAmount: Float
    var eyeEnlargeAmount: Float
    var noseSlimAmount: Float
    var detailAmount: Float
    var portraitLightMode: Int32
    var hasPersonMask: Int32
    var pad0: Float
}

/// GPU-accelerated Metal beauty & portrait lighting engine:
/// - Pass 1: Independent Thin Face, Face Reshape (jawline), Jaw (chin), Eye Enlarge & Nose Slim
/// - Pass 2: Edge-preserving Bilateral Smooth + Blemish Removal + Under-Eye Brighten + Teeth Whiten
///           + Fair Skin Tone + Crisp Detail + 6 Vivo Portrait Lighting modes (with real person matte!)
final class BeautyMetalEngine {
    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    private let warpPipeline: MTLComputePipelineState
    private let skinPipeline: MTLComputePipelineState
    private let dummyMaskTexture: MTLTexture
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
        float2 nose;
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
        float hasNose;
        float pad0;
        float pad1;
    };

    struct BeautyParams {
        float width;
        float height;
        int faceCount;
        float isEnabled;
        float smoothAmount;
        float blemishAmount;
        float skinToneAmount;
        float whitenAmount;
        float rosyAmount;
        float underEyeAmount;
        float teethWhitenAmount;
        float thinFaceAmount;
        float faceReshapeAmount;
        float jawAmount;
        float eyeEnlargeAmount;
        float noseSlimAmount;
        float detailAmount;
        int portraitLightMode;
        int hasPersonMask;
        float pad0;
    };

    inline float2 applyPushWarp(float2 p, float2 center, float2 outwardDir, float radius, float strength) {
        if (radius <= 1.0 || abs(strength) <= 0.001) return float2(0.0);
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
        return -dVec * (t * strength);
    }

    // PASS 1: Independent Face Shaping (Thin Face, Reshape, Jaw, Eyes, Nose)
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

        bool hasWarp = (params.thinFaceAmount > 0.005)
            || (params.faceReshapeAmount > 0.005)
            || (abs(params.jawAmount) > 0.005)
            || (params.eyeEnlargeAmount > 0.005)
            || (params.noseSlimAmount > 0.005);

        if (params.isEnabled > 0.5 && params.faceCount > 0 && hasWarp) {
            int count = min(params.faceCount, 4);
            for (int i = 0; i < count; i++) {
                FaceUniform f = faces[i];
                float fSize = min(f.faceSize.x, f.faceSize.y);
                if (fSize < 24.0) continue;

                if (params.thinFaceAmount > 0.005) {
                    float sideRadius = fSize * 0.62;
                    float sideStrength = fSize * 0.145 * params.thinFaceAmount;
                    srcOffset += applyPushWarp(p, f.leftCheek, -f.faceRight, sideRadius, sideStrength);
                    srcOffset += applyPushWarp(p, f.rightCheek, f.faceRight, sideRadius, sideStrength);

                    float2 leftTemple = f.leftCheek + f.faceUp * (fSize * 0.22);
                    float2 rightTemple = f.rightCheek + f.faceUp * (fSize * 0.22);
                    srcOffset += applyPushWarp(p, leftTemple, -f.faceRight, sideRadius * 0.80, sideStrength * 0.55);
                    srcOffset += applyPushWarp(p, rightTemple, f.faceRight, sideRadius * 0.80, sideStrength * 0.55);
                }

                if (params.faceReshapeAmount > 0.005) {
                    float jawRadius = fSize * 0.52;
                    float jawStrength = fSize * 0.155 * params.faceReshapeAmount;
                    float2 leftJawOut = normalize(-f.faceRight - f.faceUp * 0.30);
                    float2 rightJawOut = normalize(f.faceRight - f.faceUp * 0.30);
                    srcOffset += applyPushWarp(p, f.leftJaw, leftJawOut, jawRadius, jawStrength);
                    srcOffset += applyPushWarp(p, f.rightJaw, rightJawOut, jawRadius, jawStrength);

                    float2 leftSubJaw = mix(f.leftJaw, f.chin, 0.45);
                    float2 rightSubJaw = mix(f.rightJaw, f.chin, 0.45);
                    srcOffset += applyPushWarp(p, leftSubJaw, leftJawOut, jawRadius * 0.72, jawStrength * 0.62);
                    srcOffset += applyPushWarp(p, rightSubJaw, rightJawOut, jawRadius * 0.72, jawStrength * 0.62);
                }

                if (abs(params.jawAmount) > 0.005) {
                    float chinRadius = fSize * 0.38;
                    float chinStrength = fSize * 0.085 * params.jawAmount;
                    srcOffset += applyPushWarp(p, f.chin, -f.faceUp, chinRadius, chinStrength);
                }

                if (params.eyeEnlargeAmount > 0.005) {
                    float eyeRadius = fSize * 0.22;
                    float eyeStrength = 0.28 * params.eyeEnlargeAmount;
                    if (f.hasLeftEye > 0.5) {
                        srcOffset += applyEyeZoom(p, f.leftEye, eyeRadius, eyeStrength);
                    }
                    if (f.hasRightEye > 0.5) {
                        srcOffset += applyEyeZoom(p, f.rightEye, eyeRadius, eyeStrength);
                    }
                }

                if (params.noseSlimAmount > 0.005 && f.hasNose > 0.5) {
                    float noseRadius = fSize * 0.19;
                    float noseStrength = fSize * 0.055 * params.noseSlimAmount;
                    float2 leftWing = f.nose - f.faceRight * (fSize * 0.10);
                    float2 rightWing = f.nose + f.faceRight * (fSize * 0.10);
                    srcOffset += applyPushWarp(p, leftWing, -f.faceRight, noseRadius, noseStrength);
                    srcOffset += applyPushWarp(p, rightWing, f.faceRight, noseRadius, noseStrength);
                }
            }
        }

        float4 color = inTex.sample(s, p + srcOffset);
        outTex.write(color, gid);
    }

    inline float luma(float3 c) {
        return dot(c, float3(0.299, 0.587, 0.114));
    }

    inline float computeSkinMask(float3 rgb) {
        float y  = dot(rgb, float3(0.299, 0.587, 0.114));
        float cb = 0.5 + dot(rgb, float3(-0.168736, -0.331264, 0.5));
        float cr = 0.5 + dot(rgb, float3(0.5, -0.418688, -0.081312));

        float dcb = (cb - 0.415) / 0.120;
        float dcr = (cr - 0.595) / 0.110;
        float chromaDist = dcb * dcb + dcr * dcr;
        float chromaMask = 1.0 - smoothstep(0.65, 1.38, chromaDist);

        float lowGate = smoothstep(0.14, 0.27, y);
        float highGate = 1.0 - smoothstep(0.92, 0.995, y);

        return clamp(chromaMask * lowGate * highGate, 0.0, 1.0);
    }

    inline float ellipseExclude(float2 p, float2 center, float2 faceRight, float2 faceUp, float rx, float ry) {
        float2 d = p - center;
        float ex = dot(d, faceRight) / max(rx, 1.0);
        float ey = dot(d, faceUp) / max(ry, 1.0);
        float r2 = ex * ex + ey * ey;
        return smoothstep(0.55, 1.35, r2);
    }

    inline float ellipseInclude(float2 p, float2 center, float2 faceRight, float2 faceUp, float rx, float ry) {
        float2 d = p - center;
        float ex = dot(d, faceRight) / max(rx, 1.0);
        float ey = dot(d, faceUp) / max(ry, 1.0);
        float r2 = ex * ex + ey * ey;
        return 1.0 - smoothstep(0.35, 1.15, r2);
    }

    inline float3 rainbowSpectrum(float t) {
        float3 a = float3(0.55, 0.52, 0.58);
        float3 b = float3(0.45, 0.45, 0.42);
        float3 c = float3(1.0, 1.0, 1.0);
        float3 d = float3(0.00, 0.33, 0.67);
        return clamp(a + b * cos(6.28318 * (c * t + d)), 0.0, 1.0);
    }

    inline float3 screenBlend(float3 base, float3 blendColor) {
        return 1.0 - (1.0 - base) * (1.0 - blendColor);
    }

    inline float3 applyPortraitLighting(
        float3 rgb,
        float2 p,
        float2 uv,
        int mode,
        int faceCount,
        constant FaceUniform *faces,
        float skinMask,
        float personMask,
        int hasPersonMask
    ) {
        if (mode == 0) return rgb;

        float2 center = float2(0.5, 0.58);
        float2 size = float2(0.48, 0.56);
        float2 fRight = float2(1.0, 0.0);
        float2 fUp = float2(0.0, 1.0);

        if (faceCount > 0 && faces[0].faceSize.x > 20.0) {
            float2 res = p / max(uv, float2(0.0001));
            if (res.x > 1.0 && res.y > 1.0) {
                center = faces[0].faceCenter / res;
                size = faces[0].faceSize / res;
                fRight = faces[0].faceRight;
                fUp = faces[0].faceUp;
            }
        }

        float2 df = uv - center;
        float fx = dot(df, fRight) / max(size.x * 0.78, 0.12);
        float fy = dot(df, fUp) / max(size.y * 0.88, 0.14);
        float faceDist = sqrt(fx * fx + fy * fy);

        // Use real pixel-accurate Vision Person Segmentation matte when available!
        float subjectMask;
        if (hasPersonMask > 0) {
            subjectMask = clamp(personMask, 0.0, 1.0);
        } else {
            float2 ds = uv - (center - fUp * (size.y * 0.42));
            float sx = dot(ds, fRight) / max(size.x * 1.15, 0.18);
            float sy = dot(ds, fUp) / max(size.y * 1.65, 0.24);
            subjectMask = 1.0 - smoothstep(0.65, 1.25, sqrt(sx * sx + sy * sy));
            subjectMask = max(subjectMask, skinMask * 0.90);
        }

        if (mode == 1) {
            float glow = 1.0 - smoothstep(0.0, 1.25, faceDist);
            float3 lit = rgb * (0.94 + 0.15 * glow) + float3(0.025, 0.020, 0.015) * glow;
            return mix(rgb * 0.90, lit, clamp(glow + 0.25, 0.0, 1.0));
        } else if (mode == 2) {
            float studioFill = 1.0 - smoothstep(0.15, 1.15, faceDist);
            float3 bg = rgb * 0.68;
            float3 fg = mix(rgb, 1.0 - (1.0 - rgb) * 0.86, 0.55 * studioFill);
            fg = (fg - 0.5) * 1.05 + 0.5 + float3(0.018, 0.016, 0.018) * studioFill;
            return mix(bg, fg, subjectMask);
        } else if (mode == 3) {
            float keySide = smoothstep(-0.65, 0.55, fx);
            float rimHalo = exp(-pow((fx - 0.42) * 2.1, 2.0) - pow(fy * 1.2, 2.0));
            float3 litFace = rgb * (0.80 + 0.36 * keySide) + float3(0.10, 0.085, 0.075) * rimHalo;
            float3 bg = rgb * 0.52;
            return mix(bg, litFace, subjectMask);
        } else if (mode == 4) {
            float2 loopOffset = float2(fx - 0.22, fy - 0.18);
            float loopDist = length(loopOffset);
            float loopSpot = exp(-loopDist * loopDist * 1.9);
            float3 warmHalo = float3(1.0, 0.90, 0.76) * (0.28 * loopSpot);
            float3 bg = rgb * (0.65 + 0.18 * loopSpot);
            float3 fg = screenBlend(rgb, warmHalo) * (0.95 + 0.10 * loopSpot);
            return mix(bg, fg, clamp(subjectMask + 0.15, 0.0, 1.0));
        } else if (mode == 5) {
            float diag = (uv.x - center.x) * 0.85 + (uv.y - center.y) * 0.65 + 0.5;
            float band = exp(-pow((diag - 0.52) * 3.2, 2.0));
            float3 prism = rainbowSpectrum(diag * 1.15);
            float3 tinted = screenBlend(rgb, prism * (0.58 * band));
            float faceGlow = 1.0 - smoothstep(0.0, 1.15, faceDist);
            tinted = mix(tinted, screenBlend(tinted, float3(0.08, 0.06, 0.05)), 0.35 * faceGlow);
            return tinted;
        } else if (mode == 6) {
            float grayVal = luma(rgb);
            float3 monoBG = clamp((float3(grayVal * 0.96) - 0.5) * 1.14 + 0.5, 0.0, 1.0);
            float3 fg = rgb * 1.03;
            return mix(monoBG, fg, subjectMask);
        }

        return rgb;
    }

    // PASS 2: Edge-Preserving Bilateral Smooth + Blemish + Under-Eye + Teeth + Fair Skin Tone
    //         + Crisp Detail + 6 Vivo Portrait Lighting Modes (using real Person Matte!)
    kernel void beautySkinKernel(
        texture2d<float, access::sample> inTex [[texture(0)]],
        texture2d<float, access::write> outTex [[texture(1)]],
        texture2d<float, access::sample> personMaskTex [[texture(2)]],
        constant BeautyParams &params [[buffer(0)]],
        constant FaceUniform *faces [[buffer(1)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        uint w = outTex.get_width();
        uint h = outTex.get_height();
        if (gid.x >= w || gid.y >= h) return;

        constexpr sampler s(coord::pixel, address::clamp_to_edge, filter::linear);
        constexpr sampler normS(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 p = float2(gid) + float2(0.5);
        float2 uv = p / float2(float(w), float(h));
        float4 centerRGBA = inTex.sample(s, p);
        float3 center = centerRGBA.rgb;

        if (params.isEnabled < 0.5) {
            outTex.write(centerRGBA, gid);
            return;
        }

        float skinMask = computeSkinMask(center);
        float underEyeRegion = 0.0;
        float teethRegion = 0.0;

        if (params.faceCount > 0) {
            int count = min(params.faceCount, 4);
            float featureProtect = 1.0;
            float faceBoost = 0.0;
            for (int i = 0; i < count; i++) {
                FaceUniform f = faces[i];
                float fSize = min(f.faceSize.x, f.faceSize.y);
                if (fSize < 24.0) continue;

                if (f.hasLeftEye > 0.5) {
                    featureProtect *= ellipseExclude(p, f.leftEye, f.faceRight, f.faceUp, fSize * 0.145, fSize * 0.088);
                    float2 underL = f.leftEye - f.faceUp * (fSize * 0.105);
                    underEyeRegion = max(underEyeRegion, ellipseInclude(p, underL, f.faceRight, f.faceUp, fSize * 0.14, fSize * 0.055));
                }
                if (f.hasRightEye > 0.5) {
                    featureProtect *= ellipseExclude(p, f.rightEye, f.faceRight, f.faceUp, fSize * 0.145, fSize * 0.088);
                    float2 underR = f.rightEye - f.faceUp * (fSize * 0.105);
                    underEyeRegion = max(underEyeRegion, ellipseInclude(p, underR, f.faceRight, f.faceUp, fSize * 0.14, fSize * 0.055));
                }
                if (f.hasLeftBrow > 0.5) {
                    featureProtect *= ellipseExclude(p, f.leftBrow, f.faceRight, f.faceUp, fSize * 0.180, fSize * 0.072);
                }
                if (f.hasRightBrow > 0.5) {
                    featureProtect *= ellipseExclude(p, f.rightBrow, f.faceRight, f.faceUp, fSize * 0.180, fSize * 0.072);
                }
                if (f.hasLips > 0.5) {
                    featureProtect *= ellipseExclude(p, f.lips, f.faceRight, f.faceUp, fSize * 0.21, fSize * 0.105);
                    teethRegion = max(teethRegion, ellipseInclude(p, f.lips, f.faceRight, f.faceUp, fSize * 0.17, fSize * 0.065));
                }

                float2 df = p - f.faceCenter;
                float fx = dot(df, f.faceRight) / max(f.faceSize.x * 0.62, 1.0);
                float fy = dot(df, f.faceUp) / max(f.faceSize.y * 0.72, 1.0);
                float fd = fx * fx + fy * fy;
                faceBoost = max(faceBoost, 1.0 - smoothstep(0.65, 1.35, fd));
            }
            skinMask *= featureProtect * mix(0.45, 1.0, faceBoost);
            underEyeRegion *= featureProtect;
        } else {
            skinMask *= 0.30;
        }

        float resScale = clamp(float(max(w, h)) / 1080.0, 0.75, 2.8);
        float stepR = (1.6 + 1.8 * max(params.smoothAmount, params.blemishAmount)) * resScale;
        float sigmaColor = 0.055 + 0.055 * params.smoothAmount;
        float invTwoSigmaC2 = 1.0 / max(2.0 * sigmaColor * sigmaColor, 0.0005);

        float3 bilateralSum = center;
        float weightSum = 1.0;

        float3 localAvg = center;
        float localW = 1.0;

        const float2 ring1[8] = {
            float2( 1.0,  0.0), float2(-1.0,  0.0),
            float2( 0.0,  1.0), float2( 0.0, -1.0),
            float2( 0.707,  0.707), float2(-0.707,  0.707),
            float2( 0.707, -0.707), float2(-0.707, -0.707)
        };

        float detailStep = max(1.0, 1.1 * resScale);
        for (int i = 0; i < 8; i++) {
            float3 sc = inTex.sample(s, p + ring1[i] * detailStep).rgb;
            localAvg += sc;
            localW += 1.0;
        }
        localAvg /= localW;

        float3 result = center;

        if (skinMask > 0.01 && (params.smoothAmount > 0.005 || params.blemishAmount > 0.005)) {
            if (params.blemishAmount > 0.005) {
                float3 refSkinSum = float3(0.0);
                float refWeightSum = 0.0;
                float rInner = 3.2 * resScale;
                float rOuter = 6.4 * resScale;

                for (int i = 0; i < 8; i++) {
                    float3 s1 = inTex.sample(s, p + ring1[i] * rInner).rgb;
                    float w1s = computeSkinMask(s1);
                    refSkinSum += s1 * w1s;
                    refWeightSum += w1s;

                    float2 rotDir = float2(
                        ring1[i].x * 0.9239 - ring1[i].y * 0.3827,
                        ring1[i].x * 0.3827 + ring1[i].y * 0.9239
                    );
                    float3 s2 = inTex.sample(s, p + rotDir * rOuter).rgb;
                    float w2s = computeSkinMask(s2);
                    refSkinSum += s2 * w2s;
                    refWeightSum += w2s;
                }

                if (refWeightSum > 1.5) {
                    float3 refSkin = refSkinSum / refWeightSum;
                    float cy = luma(center);
                    float ry = luma(refSkin);

                    float darkDeficit = ry - cy;
                    float darkSpot = smoothstep(0.010, 0.085, darkDeficit) * (1.0 - smoothstep(0.24, 0.40, darkDeficit));

                    float centerRedness = center.r - center.g;
                    float refRedness = refSkin.r - refSkin.g;
                    float redExcess = centerRedness - refRedness;
                    float redSpot = smoothstep(0.012, 0.075, redExcess) * (1.0 - smoothstep(0.22, 0.36, redExcess));

                    float blemishMask = clamp(max(darkSpot, redSpot) + 0.28 * params.blemishAmount, 0.0, 1.0);
                    float blemishBlend = clamp(blemishMask * params.blemishAmount * 0.92 * skinMask, 0.0, 0.90);
                    center = mix(center, refSkin, blemishBlend);
                }
            }

            bilateralSum = center;
            weightSum = 1.0;

            for (int i = 0; i < 8; i++) {
                float3 c1 = inTex.sample(s, p + ring1[i] * stepR).rgb;
                float3 d1 = c1 - center;
                float w1 = exp(-dot(d1, d1) * invTwoSigmaC2) * 0.85;
                bilateralSum += c1 * w1;
                weightSum += w1;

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
            float smoothFactor = clamp(params.smoothAmount * 0.90 * skinMask, 0.0, 0.92);
            result = mix(center, smoothed, smoothFactor);

            float3 microDetail = center - localAvg;
            float skinTextureKeep = 0.14 + 0.28 * params.detailAmount;
            result += microDetail * (skinTextureKeep * skinMask * (0.4 + 0.6 * params.smoothAmount));
        }

        // Crisp detail sharpening (asymmetrically clamped so eyes & eyebrows NEVER get crushed darker!)
        if (params.detailAmount > 0.005) {
            float3 highFreq = center - localAvg;
            float crispStrength = mix(0.82, 0.28, skinMask) * params.detailAmount;
            float3 sharpDelta = clamp(highFreq * crispStrength, float3(-0.075), float3(0.16));
            result += sharpDelta;
        }

        // Under-Eye Dark Circle Removal (softly lifts dark hollow skin right below both eyes)
        if (params.underEyeAmount > 0.005 && underEyeRegion > 0.01 && skinMask > 0.05) {
            float ue = params.underEyeAmount * underEyeRegion * skinMask;
            float3 liftedUE = 1.0 - (1.0 - result) * (1.0 - 0.32 * ue);
            // Slightly neutralize cool purple/brown shadow under eyes
            liftedUE += float3(0.025, 0.022, 0.015) * ue;
            result = mix(result, clamp(liftedUE, 0.0, 1.0), clamp(ue * 1.1, 0.0, 0.85));
        }

        // Teeth Whitening (strictly selects bright, low-redness pixels inside mouth -> NEVER touches lips!)
        if (params.teethWhitenAmount > 0.005 && teethRegion > 0.01) {
            float yT = luma(result);
            float redness = result.r - result.g;
            float toothLike = smoothstep(0.42, 0.66, yT) * (1.0 - smoothstep(0.08, 0.20, redness));
            float tw = params.teethWhitenAmount * teethRegion * toothLike;
            if (tw > 0.005) {
                float3 whiter = mix(result, float3(yT), 0.55 * tw);
                whiter = 1.0 - (1.0 - whiter) * (1.0 - 0.22 * tw);
                whiter.b = min(1.0, whiter.b + 0.035 * tw);
                result = mix(result, whiter, clamp(tw * 1.2, 0.0, 0.90));
            }
        }

        // Fair Skin Tone (neutralizes iPhone brownish/muddy cast strictly on skin ONLY)
        if (params.skinToneAmount > 0.005 && skinMask > 0.01) {
            float st = params.skinToneAmount * skinMask;
            float3 fairLift = 1.0 - (1.0 - result) * (1.0 - 0.34 * st);
            float3 neutralized = fairLift * float3(1.00, 1.018, 1.055) + float3(0.012, 0.010, 0.022) * st;
            float fy = luma(neutralized);
            neutralized = mix(neutralized, float3(fy), 0.12 * st);
            result = mix(result, clamp(neutralized, 0.0, 1.0), clamp(st * 1.15, 0.0, 0.95));
        }

        // Gentle Skin-Only Brightening
        if (params.whitenAmount > 0.005 && skinMask > 0.01) {
            float bw = params.whitenAmount * skinMask;
            float3 lifted = 1.0 - (1.0 - result) * (1.0 - 0.24 * bw);
            result = mix(result, lifted, clamp(bw, 0.0, 0.85));
        }

        // Skin-Only Rosy / Peach Glow
        if (params.rosyAmount > 0.005 && skinMask > 0.01) {
            float y = luma(result);
            float midtoneWeight = sin(clamp(y, 0.0, 1.0) * 3.14159265);
            float3 rosyShift = float3(0.055, 0.008, 0.014) * params.rosyAmount * midtoneWeight * skinMask;
            result += rosyShift;
        }

        // 6 Vivo Portrait Lighting Modes (using real Person Segmentation matte when bound!)
        if (params.portraitLightMode > 0) {
            float pMask = (params.hasPersonMask > 0) ? personMaskTex.sample(normS, uv).r : 0.0;
            result = applyPortraitLighting(
                result,
                p,
                uv,
                params.portraitLightMode,
                params.faceCount,
                faces,
                skinMask,
                pMask,
                params.hasPersonMask
            );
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

        let dummyDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: 1,
            height: 1,
            mipmapped: false
        )
        dummyDesc.usage = [.shaderRead]
        guard let dummy = device.makeTexture(descriptor: dummyDesc) else {
            return nil
        }
        var whitePixel: [UInt8] = [255, 255, 255, 255]
        dummy.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &whitePixel, bytesPerRow: 4)
        self.dummyMaskTexture = dummy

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
        params: MetalBeautyParams,
        personMask: CIImage? = nil
    ) -> CIImage? {
        let extent = ciImage.extent
        let width = Int(extent.width.rounded())
        let height = Int(extent.height.rounded())
        guard width > 0, height > 0 else { return nil }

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
        var activeMaskTex: MTLTexture = dummyMaskTexture
        if let personMask {
            let mExt = personMask.extent
            let mW = max(1, Int(mExt.width.rounded()))
            let mH = max(1, Int(mExt.height.rounded()))
            let mDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm,
                width: mW,
                height: mH,
                mipmapped: false
            )
            mDesc.usage = [.shaderRead, .renderTarget]
            if let mTex = device.makeTexture(descriptor: mDesc) {
                let normMask = (mExt.origin == .zero)
                    ? personMask
                    : personMask.transformed(by: CGAffineTransform(translationX: -mExt.origin.x, y: -mExt.origin.y))
                ciContext.render(normMask, to: mTex, commandBuffer: commandBuffer, bounds: CGRect(x: 0, y: 0, width: mW, height: mH), colorSpace: colorSpace)
                activeMaskTex = mTex
                mutableParams.hasPersonMask = 1
            } else {
                mutableParams.hasPersonMask = 0
            }
        } else {
            mutableParams.hasPersonMask = 0
        }

        var faceArray = faces
        if faceArray.isEmpty {
            faceArray.append(MetalFaceUniform(
                faceCenter: .zero, faceSize: .zero, faceRight: SIMD2(1, 0), faceUp: SIMD2(0, 1),
                leftEye: .zero, rightEye: .zero, leftBrow: .zero, rightBrow: .zero, lips: .zero, nose: .zero,
                leftCheek: .zero, rightCheek: .zero, leftJaw: .zero, rightJaw: .zero, chin: .zero,
                hasLeftEye: 0, hasRightEye: 0, hasLeftBrow: 0, hasRightBrow: 0, hasLips: 0, hasNose: 0, pad0: 0, pad1: 0
            ))
        }

        let tgSize = MTLSize(width: 16, height: 16, depth: 1)
        let gridSize = MTLSize(width: width, height: height, depth: 1)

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

        guard let skinEnc = commandBuffer.makeComputeCommandEncoder() else { return nil }
        skinEnc.setComputePipelineState(skinPipeline)
        skinEnc.setTexture(texMid, index: 0)
        skinEnc.setTexture(texOut, index: 1)
        skinEnc.setTexture(activeMaskTex, index: 2)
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

        if extent.origin != .zero {
            return outImage.transformed(by: CGAffineTransform(translationX: extent.origin.x, y: extent.origin.y))
        }
        return outImage
    }
}
