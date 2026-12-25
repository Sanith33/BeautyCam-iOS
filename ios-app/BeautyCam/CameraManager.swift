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
    @Published var isSelfieRingLightOn: Bool = false
    @Published var lastSavedThumbnail: UIImage?
    @Published var showSaveToast: Bool = false
    @Published var statusMessage: String?
    @Published var permissionDenied: Bool = false

    // Zoom (normalized to human-friendly lens scale: 0.5, 1.0, 2.0, etc.)
    @Published var currentDisplayZoom: CGFloat = 1.0
    @Published var hasUltraWide: Bool = false
    @Published var exposureBias: Float = 0.0

    @Published var captureMode: CaptureMode = .photo {
        didSet {
            guard captureMode != oldValue else { return }
            if isRecording { stopVideoRecording() }
            reconfigureFormatForCurrentMode()
        }
    }

    @Published var preferences: CameraPreferences = CameraPreferences.loadSaved() {
        didSet {
            preferences.save()
            let copy = preferences
            processingQueue.async { [weak self] in
                self?.activeAspectRatio = copy.aspectRatio
            }
            sessionQueue.async { [weak self] in
                self?.updateOutputOrientation(position: self?.currentDeviceInput?.device.position ?? .front)
                self?.applyVideoStabilization(enabled: copy.cinematicStabilization)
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

    @Published var beautySettings: BeautySettings = BeautySettings.loadSaved() {
        didSet {
            beautySettings.save()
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

    nonisolated(unsafe) private var activeBeautySettings = BeautySettings.loadSaved()
    nonisolated(unsafe) private var activeAspectRatio: PhotoAspectRatio = CameraPreferences.loadSaved().aspectRatio
    nonisolated(unsafe) private var activeCaptureMode: CaptureMode = .photo
    nonisolated(unsafe) private var activePalmEnabled: Bool = false
    nonisolated(unsafe) private var activeCountdownRunning: Bool = false
    nonisolated(unsafe) private var palmFrameCounter: Int = 0
    nonisolated(unsafe) private var switchOverZoomFactor: CGFloat = 1.0

    private var currentDeviceInput: AVCaptureDeviceInput?
    private var currentAudioInput: AVCaptureDeviceInput?
    private var isConfigured = false
    private var recordingTimer: Timer?
    private var countdownTask: Task<Void, Never>?

    func start() {
        activeBeautySettings = beautySettings
        activeAspectRatio = preferences.aspectRatio

        voiceController.onTrigger = { [weak self] in
            Task { @MainActor in
                self?.showToast("Heard \"Cheese\"!")
                self?.handleShutterAction(bypassTimer: true)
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
                self.showToast(success ? "Say \"Cheese\" to capture" : (message ?? "Voice shutter unavailable"))
            }
        }
    }

    func togglePalmDetection() {
        isPalmDetectionEnabled.toggle()
        showToast(isPalmDetectionEnabled ? "Show palm for 3s timer" : "Palm timer off")
    }

    func setDisplayZoom(_ targetDisplayZoom: CGFloat) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.currentDeviceInput?.device else { return }
            let base = self.switchOverZoomFactor // 2.0 on iPhone 13 dual-wide, 1.0 otherwise
            let desiredRaw = targetDisplayZoom * base
            let clampedRaw = max(device.minAvailableVideoZoomFactor, min(min(device.maxAvailableVideoZoomFactor, 8.0 * base), desiredRaw))
            let actualDisplay = clampedRaw / max(0.01, base)

            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = clampedRaw
                device.unlockForConfiguration()
                DispatchQueue.main.async {
                    self.currentDisplayZoom = actualDisplay
                }
            } catch {
                // Ignore transient zoom lock error
            }
        }
    }

    func setExposureBias(_ ev: Float) {
        let clamped = max(-2.0, min(2.0, ev))
        exposureBias = clamped
        sessionQueue.async { [weak self] in
            guard let device = self?.currentDeviceInput?.device else { return }
            let safeBias = max(device.minExposureTargetBias, min(device.maxExposureTargetBias, clamped))
            do {
                try device.lockForConfiguration()
                device.setExposureTargetBias(safeBias, completionHandler: nil)
                device.unlockForConfiguration()
            } catch {
                // Ignore transient lock error
            }
        }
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
                self.updateZoomMetadata(for: device)
                self.applyFormat(for: device, mode: mode, resolution: res, fps: fps)
                if #available(iOS 16.0, *),
                   let maxDim = device.activeFormat.supportedMaxPhotoDimensions.last {
                    self.photoOutput.maxPhotoDimensions = maxDim
                }
                self.updateOutputOrientation(position: newPosition)
                self.applyVideoStabilization(enabled: self.preferences.cinematicStabilization)
                self.resetToOneX(on: device)

                DispatchQueue.main.async {
                    self.currentPosition = newPosition
                    self.exposureBias = 0.0
                }
            } else if let existing = self.currentDeviceInput, self.session.canAddInput(existing) {
                self.session.addInput(existing)
            }
            self.session.commitConfiguration()
        }
    }

    func toggleFlash() {
        isFlashOn.toggle()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if currentPosition == .back && isRecording {
            setTorch(on: isFlashOn)
        } else if currentPosition == .front {
            showToast(isFlashOn ? "Selfie Ring Light ON" : "Selfie Ring Light OFF")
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

    func handleShutterAction(bypassTimer: Bool = false) {
        if captureMode == .photo && !bypassTimer && preferences.timer != .off && countdownTask == nil {
            startCountdownCapture(seconds: preferences.timer.rawValue)
            return
        }

        switch captureMode {
        case .photo:
            capturePhotoWithOptionalRingLight()
        case .video:
            if isRecording {
                stopVideoRecording()
            } else {
                startVideoRecording()
            }
        }
    }

    private func capturePhotoWithOptionalRingLight() {
        if currentPosition == .front && isFlashOn {
            // Front-camera soft screen flash (Aura / Selfie Ring Light)
            isSelfieRingLightOn = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
                self?.capturePhoto()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                    self?.isSelfieRingLightOn = false
                }
            }
        } else {
            capturePhoto()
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

    func startCountdownCapture(seconds: Int = 3) {
        guard countdownTask == nil, !isRecording else { return }
        activeCountdownRunning = true
        countdownTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for n in stride(from: seconds, through: 1, by: -1) {
                self.countdownValue = n
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                try? await Task.sleep(nanoseconds: 950_000_000)
                if Task.isCancelled { break }
            }
            self.countdownValue = nil
            self.activeCountdownRunning = false
            self.countdownTask = nil
            if !Task.isCancelled {
                self.handleShutterAction(bypassTimer: true)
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
                if granted { addAudio() } else { DispatchQueue.main.async { completion() } }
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

    private func applyVideoStabilization(enabled: Bool) {
        guard let conn = videoOutput.connection(with: .video), conn.isVideoStabilizationSupported else { return }
        conn.preferredVideoStabilizationMode = enabled ? .cinematic : .off
    }

    private func updateZoomMetadata(for device: AVCaptureDevice) {
        if device.position == .back,
           device.isVirtualDevice,
           let firstSwitch = device.virtualDeviceSwitchOverVideoZoomFactors.first {
            switchOverZoomFactor = CGFloat(truncating: firstSwitch)
            DispatchQueue.main.async { self.hasUltraWide = true }
        } else {
            switchOverZoomFactor = 1.0
            DispatchQueue.main.async { self.hasUltraWide = false }
        }
    }

    private func resetToOneX(on device: AVCaptureDevice) {
        let oneX = switchOverZoomFactor
        let clamped = max(device.minAvailableVideoZoomFactor, min(device.maxAvailableVideoZoomFactor, oneX))
        try? device.lockForConfiguration()
        device.videoZoomFactor = clamped
        device.unlockForConfiguration()
        DispatchQueue.main.async {
            self.currentDisplayZoom = 1.0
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
            self.applyVideoStabilization(enabled: self.preferences.cinematicStabilization)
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
            if format.videoSupportedFrameRateRanges.contains(where: {
                $0.minFrameRate <= targetFPS && targetFPS <= $0.maxFrameRate
            }) {
                let duration = CMTime(value: 1, timescale: CMTimeScale(Int(targetFPS)))
                device.activeVideoMinFrameDuration = duration
                device.activeVideoMaxFrameDuration = duration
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
                self.updateZoomMetadata(for: device)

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
                self.applyVideoStabilization(enabled: self.preferences.cinematicStabilization)
                self.resetToOneX(on: device)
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
        if position == .back {
            // Prefer dual-wide on iPhone 13 so 0.5x Ultra-Wide & 1x Wide work seamlessly!
            if let dualWide = AVCaptureDevice.default(.builtInDualWideCamera, for: .video, position: .back) {
                return dualWide
            }
        }
        if let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position) {
            return device
        }
        return AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInDualWideCamera, .builtInWideAngleCamera, .builtInDualCamera],
            mediaType: .video,
            position: position
        ).devices.first
    }

    private func updateOutputOrientation(position: AVCaptureDevice.Position) {
        let shouldMirrorFront = preferences.mirrorFrontSave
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
                photoConnection.isVideoMirrored = (position == .front) && shouldMirrorFront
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

            if activePalmEnabled && !activeCountdownRunning && !videoRecorder.isRecording {
                palmFrameCounter += 1
                if palmFrameCounter % 4 == 0 {
                    if palmDetector.detectOpenPalm(in: rawCI) {
                        DispatchQueue.main.async { [weak self] in
                            self?.showToast("Palm detected — 3s timer!")
                            self?.startCountdownCapture(seconds: 3)
                        }
                    }
                }
            }

            let settings = activeBeautySettings
            let processed = beautyProcessor.process(image: rawCI, settings: settings, isStillCapture: false)

            if videoRecorder.isRecording {
                let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                videoRecorder.appendVideoFrame(
                    ciImage: processed,
                    ciContext: beautyProcessor.context,
                    presentationTime: pts
                )
            }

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
