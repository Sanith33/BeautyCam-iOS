import Foundation

/// All 18 real 512x512 LUT color filters extracted from base.apk, plus Original.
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
    case vintage1970 = "1970"
    case chaplin = "Chaplin"
    case food = "Food"
    case jerusalem = "Jerusalem"
    case marca = "Marca"
    case sandbeach = "Beach"
    case sky = "Sky"
    case xiaoquan = "Xiaoquan"
    case yummy = "Yummy"

    var id: String { rawValue }

    /// Filename (without .png) inside `LUTs/` bundle folder.
    var lutResourceName: String? {
        switch self {
        case .normal: return nil
        case .portrait: return "filter_portrait"
        case .mint: return "filter_mint"
        case .grapefruit: return "filter_grapefruit"
        case .sunset: return "filter_sunset"
        case .champagne: return "filter_champagne"
        case .retro: return "filter_retro"
        case .fog: return "filter_fog"
        case .snow: return "filter_snow"
        case .night: return "filter_night"
        case .vintage1970: return "filter_1970"
        case .chaplin: return "filter_chaplin"
        case .food: return "filter_food"
        case .jerusalem: return "filter_jerusalem"
        case .marca: return "filter_marca"
        case .sandbeach: return "filter_sandbeach"
        case .sky: return "filter_sky"
        case .xiaoquan: return "filter_xiaoquan"
        case .yummy: return "filter_yummy"
        }
    }
}

/// Real-time Face Beauty parameters applied to BOTH Front and Back cameras.
struct BeautySettings: Equatable {
    var isEnabled: Bool = true

    // Skin tab
    /// 0.0 ... 1.0 edge-preserving skin smoothing (bilateral filter)
    var skinSmoothing: Float = 0.55
    /// 0.0 ... 1.0 face blemish & spot removal
    var blemishRemoval: Float = 0.45
    /// 0.0 ... 1.0 skin-only brightening / whitening
    var whitening: Float = 0.25
    /// 0.0 ... 1.0 rosy / warm peach skin tone
    var rosyTone: Float = 0.15
    /// 0.0 ... 1.0 crisp detail & texture preservation (eyes, brows, beard, hair)
    var detailSharpen: Float = 0.50

    // Shape tab (Vivo-style independent controls)
    /// 0.0 ... 1.0 Thin face — narrows face smoothly from both sides (cheeks & temples)
    var thinFace: Float = 0.30
    /// 0.0 ... 1.0 Face reshape — sculpts jawline & lower cheeks into a crisp V-line
    var faceReshape: Float = 0.35
    /// -1.0 ... 1.0 Jaw / Chin — negative elongates chin, positive lifts & shortens chin
    var jaw: Float = 0.0
    /// 0.0 ... 1.0 Eye enlarge (via Vision landmarks)
    var eyeEnlarge: Float = 0.15
    /// 0.0 ... 1.0 Nose slim (via Vision nose landmark)
    var noseSlim: Float = 0.15

    // Filter tab
    var filter: CameraFilterPreset = .normal
    var filterIntensity: Float = 0.85

    mutating func reset() {
        isEnabled = true
        skinSmoothing = 0.55
        blemishRemoval = 0.45
        whitening = 0.25
        rosyTone = 0.15
        detailSharpen = 0.50
        thinFace = 0.30
        faceReshape = 0.35
        jaw = 0.0
        eyeEnlarge = 0.15
        noseSlim = 0.15
        filter = .normal
        filterIntensity = 0.85
    }
}
