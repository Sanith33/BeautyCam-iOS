import CoreImage
import Foundation
import Vision

/// Detects an open palm gesture using Apple's Vision `VNDetectHumanHandPoseRequest`.
final class PalmDetector {
    private let request: VNDetectHumanHandPoseRequest = {
        let req = VNDetectHumanHandPoseRequest()
        req.maximumHandCount = 1
        return req
    }()

    private var consecutiveHits = 0
    private let requiredHits = 2

    func reset() {
        consecutiveHits = 0
    }

    /// Returns `true` when an open palm is steadily detected.
    func detectOpenPalm(in ciImage: CIImage) -> Bool {
        let handler = VNImageRequestHandler(ciImage: ciImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            consecutiveHits = 0
            return false
        }

        guard let observation = request.results?.first else {
            consecutiveHits = 0
            return false
        }

        let isOpen = isOpenPalm(observation)
        if isOpen {
            consecutiveHits += 1
            if consecutiveHits >= requiredHits {
                consecutiveHits = 0
                return true
            }
        } else {
            consecutiveHits = 0
        }
        return false
    }

    private func isOpenPalm(_ obs: VNHumanHandPoseObservation) -> Bool {
        guard let wrist = try? obs.recognizedPoint(.wrist), wrist.confidence > 0.35 else {
            return false
        }

        let fingerPairs: [(VNHumanHandPoseObservation.JointName, VNHumanHandPoseObservation.JointName)] = [
            (.indexTip, .indexPIP),
            (.middleTip, .middlePIP),
            (.ringTip, .ringPIP),
            (.littleTip, .littlePIP)
        ]

        var extendedCount = 0
        for (tipJoint, pipJoint) in fingerPairs {
            guard let tip = try? obs.recognizedPoint(tipJoint),
                  let pip = try? obs.recognizedPoint(pipJoint),
                  tip.confidence > 0.35,
                  pip.confidence > 0.35 else {
                continue
            }
            // Extended if fingertip is further from the wrist than its PIP joint
            let tipDist = hypot(tip.location.x - wrist.location.x, tip.location.y - wrist.location.y)
            let pipDist = hypot(pip.location.x - wrist.location.x, pip.location.y - wrist.location.y)
            if tipDist > pipDist * 1.18 {
                extendedCount += 1
            }
        }

        return extendedCount >= 4
    }
}
