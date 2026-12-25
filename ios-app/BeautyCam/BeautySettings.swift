import CoreGraphics
import Foundation

/// All 18 real 512x512 LUT color filters extracted from base.apk, plus Original.
enum CameraFilterPreset: String, CaseIterable, Codable, Identifiable {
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

/// 6 Vivo Portrait Lighting modes + Off (GPU-accelerated in Metal for Front & Back cameras).
enum PortraitLightMode: Int32, CaseIterable, Codable, Identifiable {
    case off = 0
    case natural = 1
    case studio = 2
    case stereo = 3
    case loop = 4
    case rainbow = 5
    case monochromeBG = 6

    var id: Int32 { rawValue }

    var displayName: String {
        switch self {
        case .off: return "Off"
        case .natural: return "Natural"
        case .studio: return "Studio"
        case .stereo: return "Stereo"
        case .loop: return "Loop"
        case .rainbow: return "Rainbow"
        case .monochromeBG: return "Mono BG"
        }
    }

    var systemImage: String {
        switch self {
        case .off: return "circle.slash"
        case .natural: return "sun.min"
        case .studio: return "sun.max.fill"
        case .stereo: return "circle.lefthalf.filled"
        case .loop: return "circle.dashed"
        case .rainbow: return "rainbow"
        case .monochromeBG: return "person.crop.rectangle"
        }
    }
}

/// Photo aspect ratio options (applied to both preview & saved photo).
enum PhotoAspectRatio: String, CaseIterable, Codable, Identifiable {
    case ratio4x3 = "4:3"
    case ratio16x9 = "16:9"
    case ratio1x1 = "1:1"
    case full = "Full"

    var id: String { rawValue }

    var portraitWidthOverHeight: CGFloat? {
        switch self {
        case .ratio4x3: return 3.0 / 4.0
        case .ratio16x9: return 9.0 / 16.0
        case .ratio1x1: return 1.0
        case .full: return 9.0 / 19.5
        }
    }
}

enum SelfTimerOption: Int, CaseIterable, Codable, Identifiable {
    case off = 0
    case s3 = 3
    case s5 = 5
    case s10 = 10

    var id: Int { rawValue }
    var label: String { self == .off ? "Off" : "\(rawValue)s" }
}

enum CaptureMode: String, CaseIterable, Identifiable {
    case photo = "Photo"
    case video = "Video"
    var id: String { rawValue }
}

enum VideoResolution: String, CaseIterable, Codable, Identifiable {
    case p720 = "720p"
    case p1080 = "1080p"
    case p4K = "4K"

    var id: String { rawValue }

    var targetWidth: Int32 {
        switch self {
        case .p720: return 1280
        case .p1080: return 1920
        case .p4K: return 3840
        }
    }

    var targetHeight: Int32 {
        switch self {
        case .p720: return 720
        case .p1080: return 1080
        case .p4K: return 2160
        }
    }
}

enum VideoFPS: Int, CaseIterable, Codable, Identifiable {
    case fps24 = 24
    case fps30 = 30
    case fps60 = 60

    var id: Int { rawValue }
    var label: String { "\(rawValue)" }
}

/// Real-time Face Beauty parameters applied to BOTH Front and Back cameras (Photos & Video).
struct BeautySettings: Equatable, Codable {
    var isEnabled: Bool = true

    // Skin tab
    var skinSmoothing: Float = 0.55
    var blemishRemoval: Float = 0.45
    /// 0.0 ... 1.0 fair / luminous skin tone (neutralizes iPhone brownish cast, protects eyes/brows!)
    var skinTone: Float = 0.30
    /// 0.0 ... 1.0 gentle skin-only brightening
    var whitening: Float = 0.20
    /// 0.0 ... 1.0 rosy / warm peach glow
    var rosyTone: Float = 0.15
    /// 0.0 ... 1.0 targeted under-eye dark circle brightening
    var underEye: Float = 0.30
    /// 0.0 ... 1.0 smile / teeth whitening inside mouth region
    var teethWhiten: Float = 0.25
    /// 0.0 ... 1.0 crisp detail & texture preservation (eyes, brows, beard, hair)
    var detailSharpen: Float = 0.45

    // Shape tab (exact user-requested caps & defaults)
    var thinFace: Float = 0.02       // 0...4 (default 2)
    var faceReshape: Float = 0.02    // 0...4 (default 2)
    var jaw: Float = 0.0             // -2...+2 (default 0)
    var eyeEnlarge: Float = 0.15     // 0...15 (default 15)
    var noseSlim: Float = 0.15       // 0...15 (default 15)

    // Light tab (6 Vivo Portrait Lighting modes + real DSLR Bokeh blur)
    var portraitLight: PortraitLightMode = .off
    /// 0.0 ... 1.0 real background bokeh blur using Apple Person Segmentation matte
    var bokehBlur: Float = 0.0

    // Filter tab (18 real APK LUTs)
    var filter: CameraFilterPreset = .normal
    var filterIntensity: Float = 0.85

    mutating func reset() {
        isEnabled = true
        skinSmoothing = 0.55
        blemishRemoval = 0.45
        skinTone = 0.30
        whitening = 0.20
        rosyTone = 0.15
        underEye = 0.30
        teethWhiten = 0.25
        detailSharpen = 0.45
        thinFace = 0.02
        faceReshape = 0.02
        jaw = 0.0
        eyeEnlarge = 0.15
        noseSlim = 0.15
        portraitLight = .off
        bokehBlur = 0.0
        filter = .normal
        filterIntensity = 0.85
    }

    // MARK: - Persistence (UserDefaults)

    private static let storageKey = "com.sanithcamera.beautySettings.v2"

    static func loadSaved() -> BeautySettings {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(BeautySettings.self, from: data) else {
            return BeautySettings()
        }
        return decoded
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}

/// Camera preferences persisted across launches.
struct CameraPreferences: Equatable, Codable {
    var aspectRatio: PhotoAspectRatio = .ratio4x3
    var timer: SelfTimerOption = .off
    var showGrid: Bool = false
    var mirrorFrontSave: Bool = true
    var cinematicStabilization: Bool = true

    private static let storageKey = "com.sanithcamera.preferences.v1"

    static func loadSaved() -> CameraPreferences {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(CameraPreferences.self, from: data) else {
            return CameraPreferences()
        }
        return decoded
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}
