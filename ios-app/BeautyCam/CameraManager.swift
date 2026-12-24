import AVFoundation
import CoreImage
import Photos
import SwiftUI
import UIKit

@MainActor
final class CameraManager: NSObject, ObservableObject {
    @Published var previewImage: UIImage?
    @Published var currentPosition: AVCaptureDevice.Position = .front
    @Published var isFlashOn: Bool = false
    @Published var lastSavedThumbnail: UIImage?
    @Published var showSaveToast: Bool = false
    @Published var statusMessage: String?
    @Published var permissionDenied: Bool = false
    @Published var beautySettings = BeautySettings() {
        didSet {
            let copy = beautySettings
            processingQueue.async { [weak self] in
                self?.activeBeautySettings = copy
            }
        }
    }

    private let session = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private let sessionQueue = DispatchQueue(label: "com.beautycam.session", qos: .userInteractive)
    private let processingQueue = DispatchQueue(label: "com.beautycam.processing", qos: .userInteractive)
    nonisolated(unsafe) private let beautyProcessor = FaceBeautyProcessor()
    nonisolated(unsafe) private var activeBeautySettings = BeautySettings()
    private var currentDeviceInput: AVCaptureDeviceInput?
    private var isConfigured = false

    func start() {
        checkPermissionsAndConfigure()
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    func switchCamera() {
        let newPosition: AVCaptureDevice.Position = (currentPosition == .front) ? .back : .front
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.session.beginConfiguration()
            if let existing = self.currentDeviceInput {
                self.session.removeInput(existing)
            }
            if let device = self.bestCamera(for: newPosition),
               let input = try? AVCaptureDeviceInput(device: device),
               self.session.canAddInput(input) {
                self.session.addInput(input)
                self.currentDeviceInput = input
                self.updateOutputOrientation(position: newPosition)
                DispatchQueue.main.async {
                    self.currentPosition = newPosition
                    if newPosition == .front {
                        self.isFlashOn = false
                    }
                }
            } else if let existing = self.currentDeviceInput, self.session.canAddInput(existing) {
                self.session.addInput(existing)
            }
            self.session.commitConfiguration()
        }
    }

    func toggleFlash() {
        guard currentPosition == .back else { return }
        isFlashOn.toggle()
    }

    /// Captures a high-res photo, applies the active Face Beauty pipeline (front or back),
    /// and saves directly to the iPhone Camera Roll.
    func capturePhoto() {
        let flash = isFlashOn
        let position = currentPosition
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let settings = AVCapturePhotoSettings()
            if position == .back,
               let device = self.currentDeviceInput?.device,
               device.hasFlash {
                settings.flashMode = flash ? .on : .off
            } else {
                settings.flashMode = .off
            }
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    private func checkPermissionsAndConfigure() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor in
                    if granted {
                        self?.configureSession()
                    } else {
                        self?.permissionDenied = true
                    }
                }
            }
        default:
            permissionDenied = true
        }
    }

    private func configureSession() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if !self.isConfigured {
                self.session.beginConfiguration()
                self.session.sessionPreset = .photo

                guard let device = self.bestCamera(for: .front),
                      let input = try? AVCaptureDeviceInput(device: device),
                      self.session.canAddInput(input) else {
                    self.session.commitConfiguration()
                    return
                }

                self.session.addInput(input)
                self.currentDeviceInput = input

                self.videoOutput.alwaysDiscardsLateVideoFrames = true
                self.videoOutput.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                ]
                self.videoOutput.setSampleBufferDelegate(self, queue: self.processingQueue)
                if self.session.canAddOutput(self.videoOutput) {
                    self.session.addOutput(self.videoOutput)
                }

                if self.session.canAddOutput(self.photoOutput) {
                    self.session.addOutput(self.photoOutput)
                    self.photoOutput.isHighResolutionCaptureEnabled = true
                }

                self.updateOutputOrientation(position: .front)
                self.session.commitConfiguration()
                self.isConfigured = true
            }

            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    private func bestCamera(for position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        if let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position) {
            return device
        }
        return AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .builtInDualWideCamera, .builtInDualCamera],
            mediaType: .video,
            position: position
        ).devices.first
    }

    private func updateOutputOrientation(position: AVCaptureDevice.Position) {
        if let videoConnection = videoOutput.connection(with: .video) {
            if videoConnection.isVideoOrientationSupported {
                videoConnection.videoOrientation = .portrait
            }
            if videoConnection.isVideoMirroringSupported {
                videoConnection.isVideoMirrored = (position == .front)
            }
        }
        if let photoConnection = photoOutput.connection(with: .video) {
            if photoConnection.isVideoOrientationSupported {
                photoConnection.videoOrientation = .portrait
            }
            if photoConnection.isVideoMirroringSupported {
                photoConnection.isVideoMirrored = (position == .front)
            }
        }
    }

    private func saveToCameraRoll(image: UIImage) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in
                    self?.statusMessage = "Allow Photos access in Settings to save."
                }
                return
            }

            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }) { success, error in
                Task { @MainActor in
                    guard let self else { return }
                    if success {
                        self.lastSavedThumbnail = image
                        self.statusMessage = "Saved to Camera Roll"
                        withAnimation(.easeOut(duration: 0.2)) {
                            self.showSaveToast = true
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            withAnimation(.easeIn(duration: 0.25)) {
                                self.showSaveToast = false
                            }
                        }
                    } else {
                        self.statusMessage = error?.localizedDescription ?? "Failed to save photo."
                        self.showSaveToast = true
                    }
                }
            }
        }
    }
}

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let settings = activeBeautySettings
        let processed = beautyProcessor.process(image: ciImage, settings: settings, isStillCapture: false)

        guard let cgImage = beautyProcessor.context.createCGImage(processed, from: processed.extent) else {
            return
        }
        let uiImage = UIImage(cgImage: cgImage)
        DispatchQueue.main.async { [weak self] in
            self?.previewImage = uiImage
        }
    }
}

extension CameraManager: AVCapturePhotoCaptureDelegate {
    nonisolated func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        guard error == nil, let data = photo.fileDataRepresentation(), let rawUIImage = UIImage(data: data) else {
            return
        }

        // Normalize orientation so saved photo matches the preview
        let normalized = rawUIImage.normalizedUpOrientation()
        guard let ciImage = CIImage(image: normalized) else { return }

        let settings = activeBeautySettings
        let processed = beautyProcessor.process(image: ciImage, settings: settings, isStillCapture: true)

        guard let cgImage = beautyProcessor.context.createCGImage(processed, from: processed.extent) else {
            return
        }
        let finalImage = UIImage(cgImage: cgImage, scale: normalized.scale, orientation: .up)

        Task { @MainActor in
            self.saveToCameraRoll(image: finalImage)
        }
    }
}

private extension UIImage {
    func normalizedUpOrientation() -> UIImage {
        if imageOrientation == .up { return self }
        UIGraphicsBeginImageContextWithOptions(size, false, scale)
        draw(in: CGRect(origin: .zero, size: size))
        let normalized = UIGraphicsGetImageFromCurrentImageContext() ?? self
        UIGraphicsEndImageContext()
        return normalized
    }
}
