import AVFoundation
import CoreImage
import Foundation

/// Records GPU-filtered video frames (with Beauty, Skin Tone, Shape, Portrait Lighting,
/// and all 18 APK LUT filters) + synchronized microphone audio to a `.mov` file.
final class VideoRecorder {
    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var outputURL: URL?
    private var isWriting = false
    private var sessionStarted = false
    private var startTime: CMTime = .invalid
    private let queue = DispatchQueue(label: "com.beautycam.videowriter", qos: .userInitiated)

    var isRecording: Bool {
        queue.sync { isWriting }
    }

    func startRecording(width: Int, height: Int, fps: Int) throws -> URL {
        let tempDir = FileManager.default.temporaryDirectory
        let url = tempDir.appendingPathComponent("SanithCam_\(Int(Date().timeIntervalSince1970)).mov")
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }

        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)

        // Ensure even dimensions for H.264 encoder
        let evenW = max(2, width & ~1)
        let evenH = max(2, height & ~1)

        // Scale bitrate cleanly for 720p / 1080p / 4K and 24–60fps
        let pixels = Double(evenW * evenH)
        let baseRate: Int
        if pixels >= 3000 * 2000 {
            baseRate = fps >= 50 ? 45_000_000 : 28_000_000
        } else if pixels >= 1800 * 1000 {
            baseRate = fps >= 50 ? 18_000_000 : 12_000_000
        } else {
            baseRate = fps >= 50 ? 9_000_000 : 6_000_000
        }

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: evenW,
            AVVideoHeightKey: evenH,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: baseRate,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ]

        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true

        let sourcePixelAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: evenW,
            kCVPixelBufferHeightKey as String: evenH,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: vInput,
            sourcePixelBufferAttributes: sourcePixelAttributes
        )

        if writer.canAdd(vInput) {
            writer.add(vInput)
        }

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: 44100,
            AVEncoderBitRateKey: 128000
        ]
        let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        aInput.expectsMediaDataInRealTime = true
        if writer.canAdd(aInput) {
            writer.add(aInput)
        }

        guard writer.startWriting() else {
            throw writer.error ?? NSError(domain: "VideoRecorder", code: -1, userInfo: [NSLocalizedDescriptionKey: "Failed to start video writer."])
        }

        queue.sync {
            self.assetWriter = writer
            self.videoInput = vInput
            self.audioInput = aInput
            self.pixelBufferAdaptor = adaptor
            self.outputURL = url
            self.isWriting = true
            self.sessionStarted = false
            self.startTime = .invalid
        }

        return url
    }

    func appendVideoFrame(ciImage: CIImage, ciContext: CIContext, presentationTime: CMTime) {
        queue.async { [weak self] in
            guard let self,
                  self.isWriting,
                  let writer = self.assetWriter,
                  writer.status == .writing,
                  let vInput = self.videoInput,
                  vInput.isReadyForMoreMediaData,
                  let adaptor = self.pixelBufferAdaptor,
                  let pool = adaptor.pixelBufferPool else {
                return
            }

            if !self.sessionStarted {
                writer.startSession(atSourceTime: presentationTime)
                self.sessionStarted = true
                self.startTime = presentationTime
            }

            var pixelBuffer: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer)
            guard status == kCVReturnSuccess, let buffer = pixelBuffer else { return }

            let targetW = CVPixelBufferGetWidth(buffer)
            let targetH = CVPixelBufferGetHeight(buffer)
            let bounds = CGRect(x: 0, y: 0, width: targetW, height: targetH)

            // Scale-to-fill processed CIImage into encoder pixel buffer if dimensions differ
            let extent = ciImage.extent
            let imageToRender: CIImage
            if Int(extent.width.rounded()) != targetW || Int(extent.height.rounded()) != targetH {
                let scaleX = CGFloat(targetW) / max(1, extent.width)
                let scaleY = CGFloat(targetH) / max(1, extent.height)
                let scale = max(scaleX, scaleY)
                let scaled = ciImage
                    .transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
                    .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                let sExt = scaled.extent
                let dx = (sExt.width - CGFloat(targetW)) * 0.5
                let dy = (sExt.height - CGFloat(targetH)) * 0.5
                imageToRender = scaled
                    .cropped(to: CGRect(x: dx, y: dy, width: CGFloat(targetW), height: CGFloat(targetH)))
                    .transformed(by: CGAffineTransform(translationX: -dx, y: -dy))
            } else {
                imageToRender = ciImage.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
            }

            let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            ciContext.render(imageToRender, to: buffer, bounds: bounds, colorSpace: cs)
            adaptor.append(buffer, withPresentationTime: presentationTime)
        }
    }

    func appendAudioBuffer(_ sampleBuffer: CMSampleBuffer) {
        queue.async { [weak self] in
            guard let self,
                  self.isWriting,
                  self.sessionStarted,
                  let writer = self.assetWriter,
                  writer.status == .writing,
                  let aInput = self.audioInput,
                  aInput.isReadyForMoreMediaData else {
                return
            }
            aInput.append(sampleBuffer)
        }
    }

    func stopRecording(completion: @escaping (URL?) -> Void) {
        queue.async { [weak self] in
            guard let self, self.isWriting, let writer = self.assetWriter else {
                DispatchQueue.main.async { completion(nil) }
                return
            }

            self.isWriting = false
            let url = self.outputURL
            let started = self.sessionStarted

            self.videoInput?.markAsFinished()
            self.audioInput?.markAsFinished()

            guard started else {
                writer.cancelWriting()
                self.resetRefs()
                DispatchQueue.main.async { completion(nil) }
                return
            }

            writer.finishWriting { [weak self] in
                let finalURL = (writer.status == .completed) ? url : nil
                self?.resetRefs()
                DispatchQueue.main.async { completion(finalURL) }
            }
        }
    }

    private func resetRefs() {
        assetWriter = nil
        videoInput = nil
        audioInput = nil
        pixelBufferAdaptor = nil
        outputURL = nil
        sessionStarted = false
        startTime = .invalid
    }
}
