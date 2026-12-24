import CoreGraphics
import CoreImage
import Foundation
import UIKit

/// Loads standard 512x512 (8x8 grid of 64x64 tiles) PNG color LUTs extracted from the APK
/// and converts them into cached `CIColorCubeWithColorSpace` data for real-time GPU filtering.
final class LUTLoader {
    static let shared = LUTLoader()
    private static let dimension = 64

    private var cache: [String: Data] = [:]
    private let lock = NSLock()
    private let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    private init() {}

    func applyLUT(named resourceName: String, to image: CIImage, intensity: Float) -> CIImage {
        let clampedIntensity = max(0, min(1, intensity))
        guard clampedIntensity > 0.005,
              let cubeData = loadCubeData(named: resourceName),
              let cubeFilter = CIFilter(name: "CIColorCubeWithColorSpace") else {
            return image
        }

        let extent = image.extent
        cubeFilter.setValue(Self.dimension, forKey: "inputCubeDimension")
        cubeFilter.setValue(cubeData, forKey: "inputCubeData")
        cubeFilter.setValue(image, forKey: kCIInputImageKey)
        cubeFilter.setValue(srgb, forKey: "inputColorSpace")

        guard let filtered = cubeFilter.outputImage?.cropped(to: extent) else {
            return image
        }

        if clampedIntensity >= 0.995 {
            return filtered
        }

        let dissolve = CIFilter(name: "CIDissolveTransition")
        dissolve?.setValue(image, forKey: kCIInputImageKey)
        dissolve?.setValue(filtered, forKey: kCIInputTargetImageKey)
        dissolve?.setValue(NSNumber(value: clampedIntensity), forKey: kCIInputTimeKey)
        return dissolve?.outputImage?.cropped(to: extent) ?? filtered
    }

    private func loadCubeData(named resourceName: String) -> Data? {
        lock.lock()
        if let cached = cache[resourceName] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let url = Bundle.main.url(forResource: resourceName, withExtension: "png", subdirectory: "LUTs")
            ?? Bundle.main.url(forResource: resourceName, withExtension: "png")
        guard let fileURL = url,
              let uiImage = UIImage(contentsOfFile: fileURL.path),
              let cgImage = uiImage.cgImage,
              let cubeData = Self.makeCubeData(from: cgImage) else {
            return nil
        }

        lock.lock()
        cache[resourceName] = cubeData
        lock.unlock()
        return cubeData
    }

    private static func makeCubeData(from cgImage: CGImage) -> Data? {
        let size = 512
        let dim = Self.dimension
        guard cgImage.width == size, cgImage.height == size else { return nil }

        let bytesPerPixel = 4
        let bytesPerRow = size * bytesPerPixel
        var rawBytes = [UInt8](repeating: 0, count: size * bytesPerRow)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: &rawBytes,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return nil
        }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        var cubeFloats = [Float](repeating: 0, count: dim * dim * dim * 4)
        var offset = 0

        for b in 0..<dim {
            let tileX = (b % 8) * dim
            let tileY = (b / 8) * dim
            for g in 0..<dim {
                let rowOffset = (tileY + g) * bytesPerRow
                for r in 0..<dim {
                    let pixelIndex = rowOffset + (tileX + r) * bytesPerPixel
                    cubeFloats[offset] = Float(rawBytes[pixelIndex]) / 255.0
                    cubeFloats[offset + 1] = Float(rawBytes[pixelIndex + 1]) / 255.0
                    cubeFloats[offset + 2] = Float(rawBytes[pixelIndex + 2]) / 255.0
                    cubeFloats[offset + 3] = 1.0
                    offset += 4
                }
            }
        }

        return cubeFloats.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}
