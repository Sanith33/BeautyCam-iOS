import Foundation

/// Color filter presets inspired by the reverse-engineered APK filter set.
enum CameraFilterPreset: String, CaseIterable, Identifiable {
    case normal = "Original"
    case portrait = "Portrait"
    case mint = "Mint"
    case grapefruit = "Grapefruit"
    case sunset = "Sunset"
    case champagne = "Champagne"
    case retro = "Retro"
    case fog = "Fog"
    case snow = "Snow"
    case night = "Night"

    var id: String { rawValue }
}

/// Real-time Face Beauty parameters applied to both Front and Back cameras.
/// Modeled after the APK's beauty pipeline (skin smoothing, whitening, rosy/ruddy tone, sharpening).
struct BeautySettings: Equatable {
    var isEnabled: Bool = true
    /// 0.0 (off) ... 1.0 (max smoothing)
    var skinSmoothing: Float = 0.55
    /// 0.0 (off) ... 1.0 (max brightening/whitening)
    var whitening: Float = 0.25
    /// 0.0 (off) ... 1.0 (max rosy/ruddy warmth)
    var rosyTone: Float = 0.20
    /// 0.0 (off) ... 1.0 (subtle detail preservation after smoothing)
    var detailSharpen: Float = 0.25
    /// Selected color filter preset
    var filter: CameraFilterPreset = .normal

    mutating func reset() {
        skinSmoothing = 0.55
        whitening = 0.25
        rosyTone = 0.20
        detailSharpen = 0.25
        filter = .normal
        isEnabled = true
    }
}
