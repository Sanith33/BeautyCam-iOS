import AVFoundation
import Foundation
import Speech

/// Listens for the trigger word "Cheese" using Apple's Speech framework
/// and invokes `onTrigger` on the main actor with cooldown protection.
final class VoiceShutterController {
    var onTrigger: (() -> Void)?
    var onStatusChange: ((String) -> Void)?

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let audioEngine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var isListening = false
    private var isPausedForVideo = false
    private var lastTriggerDate: Date = .distantPast
    private let cooldownSeconds: TimeInterval = 2.5

    func start(completion: @escaping (Bool, String?) -> Void) {
        guard !isListening else {
            completion(true, nil)
            return
        }

        SFSpeechRecognizer.requestAuthorization { [weak self] authStatus in
            guard authStatus == .authorized else {
                DispatchQueue.main.async {
                    completion(false, "Allow Speech Recognition in Settings for \"Cheese\" shutter.")
                }
                return
            }

            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    guard granted else {
                        completion(false, "Allow Microphone in Settings for \"Cheese\" shutter.")
                        return
                    }
                    self.isPausedForVideo = false
                    let started = self.beginAudioSession()
                    completion(started, started ? nil : "Could not start voice listener.")
                }
            }
        }
    }

    func stop() {
        isListening = false
        isPausedForVideo = false
        tearDownEngine()
    }

    func setPausedForVideo(_ paused: Bool) {
        guard isListening else { return }
        isPausedForVideo = paused
        if paused {
            tearDownEngine()
        } else {
            _ = beginAudioSession()
        }
    }

    private func beginAudioSession() -> Bool {
        tearDownEngine()
        guard let recognizer, recognizer.isAvailable else { return false }

        do {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker, .allowBluetooth])
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)

            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            if recognizer.supportsOnDeviceRecognition {
                req.requiresOnDeviceRecognition = true
            }
            self.request = req

            let inputNode = audioEngine.inputNode
            let recordingFormat = inputNode.outputFormat(forBus: 0)
            guard recordingFormat.sampleRate > 0, recordingFormat.channelCount > 0 else {
                return false
            }

            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak self] buffer, _ in
                self?.request?.append(buffer)
            }

            audioEngine.prepare()
            try audioEngine.start()
            isListening = true

            recognitionTask = recognizer.recognitionTask(with: req) { [weak self] result, error in
                guard let self, self.isListening, !self.isPausedForVideo else { return }

                if let transcript = result?.bestTranscription.formattedString.lowercased() {
                    let matched = transcript.contains("cheese")
                        || transcript.contains("chees")
                        || transcript.contains("cheez")
                    if matched && Date().timeIntervalSince(self.lastTriggerDate) >= self.cooldownSeconds {
                        self.lastTriggerDate = Date()
                        DispatchQueue.main.async {
                            self.onTrigger?()
                        }
                        self.restartRecognitionSoon()
                        return
                    }
                }

                if error != nil || (result?.isFinal == true) {
                    self.restartRecognitionSoon()
                }
            }

            return true
        } catch {
            tearDownEngine()
            return false
        }
    }

    private func restartRecognitionSoon() {
        guard isListening, !isPausedForVideo else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, self.isListening, !self.isPausedForVideo else { return }
            _ = self.beginAudioSession()
        }
    }

    private func tearDownEngine() {
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        request = nil
        recognitionTask?.cancel()
        recognitionTask = nil
    }
}
