import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

/// Detects hardware Volume Up / Down button presses as camera shutter triggers
/// using KVO on `AVAudioSession.sharedInstance().outputVolume`.
final class VolumeButtonHandler: NSObject {
    var onVolumeButtonPressed: (() -> Void)?

    private var observation: NSKeyValueObservation?
    private var lastVolume: Float = 0.5
    private var isActive = false
    private var lastFireDate: Date = .distantPast
    private let debounceSeconds: TimeInterval = 0.35

    func start() {
        guard !isActive else { return }
        isActive = true

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.ambient, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            // Non-fatal; audio session might already be configured
        }

        lastVolume = session.outputVolume
        observation = session.observe(\.outputVolume, options: [.new, .old]) { [weak self] _, change in
            guard let self, self.isActive else { return }
            guard let newVal = change.newValue, let oldVal = change.oldValue else { return }
            guard abs(newVal - oldVal) > 0.001 else { return }

            self.lastVolume = newVal
            let now = Date()
            if now.timeIntervalSince(self.lastFireDate) >= self.debounceSeconds {
                self.lastFireDate = now
                DispatchQueue.main.async {
                    self.onVolumeButtonPressed?()
                }
            }
        }
    }

    func stop() {
        isActive = false
        observation?.invalidate()
        observation = nil
    }
}

/// Invisible MPVolumeView placed off-screen so pressing volume buttons triggers
/// our shutter without showing the giant system volume HUD.
struct HiddenVolumeView: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 1, height: 1))
        view.alpha = 0.01
        view.clipsToBounds = true
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}
