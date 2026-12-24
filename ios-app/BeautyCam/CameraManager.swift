import AudioToolbox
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
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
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
                if #available(iOS 16.0, *),
                   let maxDim = device.activeFormat.supportedMaxPhotoDimensions.last {
                    self.photoOutput.maxPhotoDimensions = maxDim
                }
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
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    func focus(at normalizedPoint: CGPoint) {
        sessionQueue.async { [weak self] in
            guard let device = self?.currentDeviceInput?.device else { return }
            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = normalizedPoint
                    if device.isFocusModeSupported(.autoFocus) {
                        device.focusMode = .autoFocus
                    }
                }
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = normalizedPoint
                    if device.isExposureModeSupported(.autoExpose) {
                        device.exposureMode = .autoExpose
                    }
                }
                device.unlockForConfiguration()
            } catch {
                // Ignore transient focus lock errors
            }
        }
    }

    /// Captures a high-resolution photo, applies the active Face Beauty + APK LUT pipeline
    /// (works on BOTH Front and Back cameras), and saves directly to Camera Roll.
    func capturePhoto() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        AudioServicesPlaySystemSound(1108)

        let flash = isFlashOn
        let position = currentPosition
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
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
            permissionDenied = false
            configureSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor in
                    if granted {
                        self?.permissionDenied = false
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

                guard let device = self.bestCamera(for: .front) ?? self.bestCamera(for: .back),
                      let input = try? AVCaptureDeviceInput(device: device),
                      self.session.canAddInput(input) else {
                    self.session.commitConfiguration()
                    return
                }

                let startPosition = device.position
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
                    if #available(iOS 16.0, *) {
                        if let maxDim = device.activeFormat.supportedMaxPhotoDimensions.last {
                            self.photoOutput.maxPhotoDimensions = maxDim
                        }
                    } else {
                        self.photoOutput.isHighResolutionCaptureEnabled = true
                    }
                }

                self.updateOutputOrientation(position: startPosition)
                self.session.commitConfiguration()
                self.isConfigured = true

                DispatchQueue.main.async {
                    self.currentPosition = startPosition
                }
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
                    self?.showToast("Allow Photos access in Settings to save.")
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
                        self.showToast("Saved to Camera Roll")
                    } else {
                        self.showToast(error?.localizedDescription ?? "Failed to save photo.")
                    }
                }
            }
        }
    }

    private func showToast(_ message: String) {
        statusMessage = message
        withAnimation(.easeOut(duration: 0.2)) {
            showSaveToast = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            withAnimation(.easeIn(duration: 0.25)) {
                self?.showSaveToast = false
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
        autoreleasepool {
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
}

extension CameraManager: AVCapturePhotoCaptureDelegate {
    nonisolated func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        guard error == nil,
              let data = photo.fileDataRepresentation(),
              let rawUIImage = UIImage(data: data) else {
            Task { @MainActor [weak self] in
                self?.showToast("Capture failed — please try again.")
            }
            return
        }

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
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { _ in
            draw(in: CGRect(origin: .zero, size: size))
        }
    }
}
