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

    @Published var captureMode: CaptureMode = .photo {
        didSet {
            guard captureMode != oldValue else { return }
            if isRecording { stopVideoRecording() }
            reconfigureFormatForCurrentMode()
        }
    }

    @Published var aspectRatio: PhotoAspectRatio = .ratio4x3 {
        didSet {
            let ratio = aspectRatio
            processingQueue.async { [weak self] in
                self?.activeAspectRatio = ratio
            }
        }
    }

    @Published var videoResolution: VideoResolution = .p1080 {
        didSet {
            guard videoResolution != oldValue else { return }
            if captureMode == .video && !isRecording {
                reconfigureFormatForCurrentMode()
            }
        }
    }

    @Published var videoFPS: VideoFPS = .fps30 {
        didSet {
            guard videoFPS != oldValue else { return }
            if captureMode == .video && !isRecording {
                reconfigureFormatForCurrentMode()
            }
        }
    }

    @Published var isRecording: Bool = false
    @Published var recordingSeconds: Int = 0
    @Published var countdownValue: Int? = nil
    @Published var isVoiceTriggerEnabled: Bool = false
    @Published var isPalmDetectionEnabled: Bool = false {
        didSet {
            let enabled = isPalmDetectionEnabled
            processingQueue.async { [weak self] in
                self?.activePalmEnabled = enabled
                self?.palmDetector.reset()
            }
        }
    }

    @Published var beautySettings = BeautySettings() {
        didSet {
            let copy = beautySettings
            processingQueue.async { [weak self] in
                self?.activeBeautySettings = copy
            }
        }
    }

    private let session = AVCaptureSession()
    nonisolated(unsafe) private let videoOutput = AVCaptureVideoDataOutput()
    nonisolated(unsafe) private let audioOutput = AVCaptureAudioDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private let sessionQueue = DispatchQueue(label: "com.beautycam.session", qos: .userInteractive)
    private let processingQueue = DispatchQueue(label: "com.beautycam.processing", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "com.beautycam.audio", qos: .userInteractive)

    nonisolated(unsafe) private let beautyProcessor = FaceBeautyProcessor()
    nonisolated(unsafe) private let palmDetector = PalmDetector()
    nonisolated(unsafe) private let videoRecorder = VideoRecorder()
    private let voiceController = VoiceShutterController()
    private let volumeHandler = VolumeButtonHandler()

    nonisolated(unsafe) private var activeBeautySettings = BeautySettings()
    nonisolated(unsafe) private var activeAspectRatio: PhotoAspectRatio = .ratio4x3
    nonisolated(unsafe) private var activeCaptureMode: CaptureMode = .photo
    nonisolated(unsafe) private var activePalmEnabled: Bool = false
    nonisolated(unsafe) private var activeCountdownRunning: Bool = false
    nonisolated(unsafe) private var palmFrameCounter: Int = 0
    nonisolated(unsafe) private var latestVideoSize: CGSize = CGSize(width: 1080, height: 1920)

    private var currentDeviceInput: AVCaptureDeviceInput?
    private var currentAudioInput: AVCaptureDeviceInput?
    private var isConfigured = false
    private var recordingTimer: Timer?
    private var countdownTask: Task<Void, Never>?

    func start() {
        voiceController.onTrigger = { [weak self] in
            Task { @MainActor in
                self?.showToast("Heard \"Cheese\"!")
                self?.handleShutterAction()
            }
        }
        volumeHandler.onVolumeButtonPressed = { [weak self] in
            Task { @MainActor in
                self?.handleShutterAction()
            }
        }
        volumeHandler.start()
        checkPermissionsAndConfigure()
    }

    func stop() {
        countdownTask?.cancel()
        countdownTask = nil
        countdownValue = nil
        activeCountdownRunning = false
        volumeHandler.stop()
        voiceController.stop()
        isVoiceTriggerEnabled = false
        if isRecording {
            stopVideoRecording()
        }
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    func toggleVoiceTrigger() {
        if isVoiceTriggerEnabled {
            voiceController.stop()
            isVoiceTriggerEnabled = false
            showToast("Voice shutter off")
        } else {
            voiceController.start { [weak self] success, message in
                guard let self else { return }
                self.isVoiceTriggerEnabled = success
                if success {
                    self.showToast("Say \"Cheese\" to capture")
                } else {
                    self.showToast(message ?? "Voice shutter unavailable")
                }
            }
        }
    }

    func togglePalmDetection() {
        isPalmDetectionEnabled.toggle()
        showToast(isPalmDetectionEnabled ? "Show palm for 3s timer" : "Palm timer off")
    }

    func switchCamera() {
        guard !isRecording else { return }
        let newPosition: AVCaptureDevice.Position = (currentPosition == .front) ? .back : .front
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let mode = captureMode
        let res = videoResolution
        let fps = videoFPS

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
                self.applyFormat(for: device, mode: mode, resolution: res, fps: fps)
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
        if isRecording {
            setTorch(on: isFlashOn)
        }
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

    /// Unified shutter handler used by on-screen button, Volume Up/Down, Voice "Cheese", and Palm timer.
    func handleShutterAction() {
        switch captureMode {
        case .photo:
            capturePhoto()
        case .video:
            if isRecording {
                stopVideoRecording()
            } else {
                startVideoRecording()
            }
        }
    }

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

    func startCountdownCapture() {
        guard countdownTask == nil, !isRecording else { return }
        activeCountdownRunning = true
        countdownTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for n in [3, 2, 1] {
                self.countdownValue = n
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                try? await Task.sleep(nanoseconds: 950_000_000)
                if Task.isCancelled { break }
            }
            self.countdownValue = nil
            self.activeCountdownRunning = false
            self.countdownTask = nil
            if !Task.isCancelled {
                self.handleShutterAction()
            }
        }
    }

    func startVideoRecording() {
        guard !isRecording else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if isVoiceTriggerEnabled {
            voiceController.setPausedForVideo(true)
        }

        ensureAudioInputIfAuthorized { [weak self] in
            guard let self else { return }
            let res = self.videoResolution
            let fps = self.videoFPS.rawValue

            // Portrait output dimensions (width < height) matching active stream
            let width = Int(res.targetHeight)
            let height = Int(res.targetWidth)

            do {
                _ = try self.videoRecorder.startRecording(width: width, height: height, fps: fps)
                self.isRecording = true
                self.recordingSeconds = 0
                if self.currentPosition == .back && self.isFlashOn {
                    self.setTorch(on: true)
                }
                self.recordingTimer?.invalidate()
                self.recordingTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                    Task { @MainActor in
                        self?.recordingSeconds += 1
                    }
                }
            } catch {
                self.showToast("Video failed: \(error.localizedDescription)")
                if self.isVoiceTriggerEnabled {
                    self.voiceController.setPausedForVideo(false)
                }
            }
        }
    }

    func stopVideoRecording() {
        guard isRecording else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        isRecording = false
        recordingTimer?.invalidate()
        recordingTimer = nil
        setTorch(on: false)

        videoRecorder.stopRecording { [weak self] url in
            guard let self else { return }
            if self.isVoiceTriggerEnabled {
                self.voiceController.setPausedForVideo(false)
            }
            guard let videoURL = url else {
                self.showToast("Recording too short")
                return
            }
            self.saveVideoToCameraRoll(url: videoURL)
        }
    }

    private func ensureAudioInputIfAuthorized(completion: @escaping () -> Void) {
        let addAudio = { [weak self] in
            guard let self else {
                DispatchQueue.main.async { completion() }
                return
            }
            self.sessionQueue.async {
                if self.currentAudioInput == nil,
                   let audioDevice = AVCaptureDevice.default(for: .audio),
                   let audioInput = try? AVCaptureDeviceInput(device: audioDevice),
                   self.session.canAddInput(audioInput) {
                    self.session.beginConfiguration()
                    self.session.addInput(audioInput)
                    self.currentAudioInput = audioInput
                    if self.session.canAddOutput(self.audioOutput) {
                        self.audioOutput.setSampleBufferDelegate(self, queue: self.audioQueue)
                        self.session.addOutput(self.audioOutput)
                    }
                    self.session.commitConfiguration()
                }
                DispatchQueue.main.async { completion() }
            }
        }

        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            addAudio()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                if granted {
                    addAudio()
                } else {
                    DispatchQueue.main.async { completion() }
                }
            }
        default:
            DispatchQueue.main.async { completion() }
        }
    }

    private func setTorch(on: Bool) {
        sessionQueue.async { [weak self] in
            guard let device = self?.currentDeviceInput?.device, device.hasTorch else { return }
            try? device.lockForConfiguration()
            device.torchMode = on ? .on : .off
            device.unlockForConfiguration()
        }
    }

    private func reconfigureFormatForCurrentMode() {
        let mode = captureMode
        let res = videoResolution
        let fps = videoFPS
        processingQueue.async { [weak self] in
            self?.activeCaptureMode = mode
        }
        sessionQueue.async { [weak self] in
            guard let self, let device = self.currentDeviceInput?.device else { return }
            self.session.beginConfiguration()
            self.applyFormat(for: device, mode: mode, resolution: res, fps: fps)
            self.updateOutputOrientation(position: device.position)
            self.session.commitConfiguration()
        }
    }

    private func applyFormat(
        for device: AVCaptureDevice,
        mode: CaptureMode,
        resolution: VideoResolution,
        fps: VideoFPS
    ) {
        if mode == .photo {
            if session.canSetSessionPreset(.photo) {
                session.sessionPreset = .photo
            }
            return
        }

        // Video mode: pick the best matching format supporting desired resolution & FPS
        let targetW = resolution.targetWidth
        let targetH = resolution.targetHeight
        let targetFPS = Double(fps.rawValue)

        let matchingFormats = device.formats.filter { format in
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let supportsFPS = format.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= targetFPS && targetFPS <= $0.maxFrameRate
            }
            return dims.width >= targetW && dims.height >= targetH && supportsFPS
        }

        // Prefer the smallest format that still meets or exceeds target resolution
        let chosen = matchingFormats.min { a, b in
            let da = CMVideoFormatDescriptionGetDimensions(a.formatDescription)
            let db = CMVideoFormatDescriptionGetDimensions(b.formatDescription)
            return (Int(da.width) * Int(da.height)) < (Int(db.width) * Int(db.height))
        } ?? device.formats.first(where: { format in
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return dims.width >= targetW && dims.height >= targetH
        })

        guard let format = chosen else {
            if session.canSetSessionPreset(.high) {
                session.sessionPreset = .high
            }
            return
        }

        do {
            try device.lockForConfiguration()
            device.activeFormat = format
            if let range = format.videoSupportedFrameRateRanges.first(where: {
                $0.minFrameRate <= targetFPS && targetFPS <= $0.maxFrameRate
            }) {
                let duration = CMTime(value: 1, timescale: CMTimeScale(Int(targetFPS)))
                device.activeVideoMinFrameDuration = duration
                device.activeVideoMaxFrameDuration = duration
                _ = range
            }
            device.unlockForConfiguration()
        } catch {
            // Leave current format intact if locked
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
        let mode = captureMode
        let res = videoResolution
        let fps = videoFPS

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
                    if #available(iOS 16.0, *),
                       let maxDim = device.activeFormat.supportedMaxPhotoDimensions.last {
                        self.photoOutput.maxPhotoDimensions = maxDim
                    } else {
                        self.photoOutput.isHighResolutionCaptureEnabled = true
                    }
                }

                self.applyFormat(for: device, mode: mode, resolution: res, fps: fps)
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

    private func saveVideoToCameraRoll(url: URL) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in
                    self?.showToast("Allow Photos access in Settings to save video.")
                }
                return
            }

            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }) { success, error in
                try? FileManager.default.removeItem(at: url)
                Task { @MainActor in
                    guard let self else { return }
                    if success {
                        self.showToast("Video saved to Camera Roll")
                    } else {
                        self.showToast(error?.localizedDescription ?? "Failed to save video.")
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            withAnimation(.easeIn(duration: 0.25)) {
                self?.showSaveToast = false
            }
        }
    }
}

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        if output === audioOutput {
            videoRecorder.appendAudioBuffer(sampleBuffer)
            return
        }

        autoreleasepool {
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let rawCI = CIImage(cvPixelBuffer: pixelBuffer)
            latestVideoSize = rawCI.extent.size

            // Palm detection for 3-second timer
            if activePalmEnabled && !activeCountdownRunning && !videoRecorder.isRecording {
                palmFrameCounter += 1
                if palmFrameCounter % 4 == 0 {
                    if palmDetector.detectOpenPalm(in: rawCI) {
                        DispatchQueue.main.async { [weak self] in
                            self?.showToast("Palm detected — 3s timer!")
                            self?.startCountdownCapture()
                        }
                    }
                }
            }

            let settings = activeBeautySettings
            let processed = beautyProcessor.process(image: rawCI, settings: settings, isStillCapture: false)

            // Write filtered GPU frame directly into VideoRecorder when recording
            if videoRecorder.isRecording {
                let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                videoRecorder.appendVideoFrame(
                    ciImage: processed,
                    ciContext: beautyProcessor.context,
                    presentationTime: pts
                )
            }

            // Apply selected aspect ratio crop for preview in Photo mode
            let previewCI = (activeCaptureMode == .photo)
                ? beautyProcessor.cropToAspectRatio(processed, ratio: activeAspectRatio)
                : processed

            guard let cgImage = beautyProcessor.context.createCGImage(previewCI, from: previewCI.extent) else {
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
        let cropped = beautyProcessor.cropToAspectRatio(processed, ratio: activeAspectRatio)

        guard let cgImage = beautyProcessor.context.createCGImage(cropped, from: cropped.extent) else {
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
