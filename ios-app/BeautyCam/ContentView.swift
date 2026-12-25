import SwiftUI

struct ContentView: View {
    private enum BeautyTab: String, CaseIterable {
        case skin = "Skin"
        case shape = "Shape"
        case light = "Light"
    }

    @StateObject private var camera = CameraManager()
    @State private var showBeautyPanel = false
    @State private var showFiltersPanel = false
    @State private var selectedBeautyTab: BeautyTab = .skin
    @State private var shutterFlash = false
    @State private var focusPoint: CGPoint?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                // Hidden MPVolumeView so hardware Volume Up/Down act as shutter buttons without HUD
                HiddenVolumeView()
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)

                // Live Camera Preview (respects selected aspect ratio cleanly)
                if let image = camera.previewImage {
                    let isFull = (camera.captureMode == .video) || (camera.aspectRatio == .full)
                    Group {
                        if isFull {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: geo.size.width, height: geo.size.height)
                                .clipped()
                        } else {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: geo.size.width, maxHeight: geo.size.height)
                        }
                    }
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        let normalized = CGPoint(
                            x: max(0, min(1, location.y / max(1, geo.size.height))),
                            y: max(0, min(1, 1.0 - location.x / max(1, geo.size.width)))
                        )
                        camera.focus(at: normalized)
                        focusPoint = location
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                            if focusPoint == location {
                                withAnimation(.easeOut(duration: 0.2)) {
                                    focusPoint = nil
                                }
                            }
                        }
                    }
                } else if camera.permissionDenied {
                    VStack(spacing: 14) {
                        Image(systemName: "camera.fill")
                            .font(.system(size: 44))
                            .foregroundColor(.white.opacity(0.95))
                        Text("Camera Access Required")
                            .font(.headline)
                            .foregroundColor(.white)
                        Text("Allow Camera permission in iPhone Settings to use Sanith Camera.")
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.82))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 10)
                        .clearLiquidGlassCapsule(tintOpacity: 0.14)
                    }
                    .padding(28)
                    .clearLiquidGlassCard(cornerRadius: 30)
                    .padding(.horizontal, 24)
                } else {
                    VStack(spacing: 12) {
                        ProgressView()
                            .tint(.white)
                        Text("Starting Camera...")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.white.opacity(0.9))
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 18)
                    .clearLiquidGlassCard(cornerRadius: 24)
                }

                // Focus Reticle
                if let pt = focusPoint {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.yellow.opacity(0.95), lineWidth: 1.5)
                        .frame(width: 68, height: 68)
                        .shadow(color: .yellow.opacity(0.35), radius: 6)
                        .position(pt)
                        .transition(.scale.combined(with: .opacity))
                }

                // Palm Detection 3-2-1 Countdown Overlay
                if let count = camera.countdownValue {
                    Text("\(count)")
                        .font(.system(size: 84, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .shadow(color: .black.opacity(0.4), radius: 8, y: 2)
                        .frame(width: 140, height: 140)
                        .clearLiquidGlassCircle(blurIntensity: 0.30, tintOpacity: 0.10, rimOpacity: 0.96)
                        .transition(.scale.combined(with: .opacity))
                }

                // Shutter Flash Effect
                if shutterFlash {
                    Color.white
                        .ignoresSafeArea()
                        .transition(.opacity)
                }

                // Floating Clear Liquid Glass Controls Overlay
                VStack(spacing: 0) {
                    topBar
                        .padding(.top, max(8, geo.safeAreaInsets.top + 6))

                    if camera.isRecording {
                        recordingTimerBadge
                            .padding(.top, 10)
                    } else if camera.captureMode == .video {
                        videoSettingsBar
                            .padding(.top, 10)
                    }

                    Spacer()

                    if camera.showSaveToast, let msg = camera.statusMessage {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundColor(.white)
                            Text(msg)
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.white)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .clearLiquidGlassCapsule(tintOpacity: 0.10)
                        .padding(.bottom, 10)
                        .transition(.scale.combined(with: .opacity))
                    }

                    if showBeautyPanel {
                        beautyControlsPanel
                            .padding(.horizontal, 14)
                            .padding(.bottom, 10)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    if showFiltersPanel {
                        filtersPanel
                            .padding(.bottom, 10)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    modeSwitcher
                        .padding(.bottom, 10)

                    bottomDock
                        .padding(.horizontal, 14)
                        .padding(.bottom, max(16, geo.safeAreaInsets.bottom + 8))
                }
            }
            .ignoresSafeArea()
        }
        .onAppear {
            camera.start()
        }
        .onDisappear {
            camera.stop()
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 8) {
            // Flash
            Button {
                camera.toggleFlash()
            } label: {
                Image(systemName: camera.isFlashOn ? "bolt.fill" : "bolt.slash.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(camera.isFlashOn ? .yellow : .white)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    .frame(width: 40, height: 40)
                    .clearLiquidGlassCircle(tintOpacity: camera.isFlashOn ? 0.14 : 0.05)
            }
            .opacity(camera.currentPosition == .back ? 1.0 : 0.45)
            .disabled(camera.currentPosition == .front)

            // Voice Shutter ("Cheese")
            Button {
                camera.toggleVoiceTrigger()
            } label: {
                Image(systemName: camera.isVoiceTriggerEnabled ? "mic.fill" : "mic.slash")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    .frame(width: 40, height: 40)
                    .background {
                        if camera.isVoiceTriggerEnabled {
                            Circle().fill(Color.pink.opacity(0.58))
                        }
                    }
                    .clearLiquidGlassCircle(tintOpacity: camera.isVoiceTriggerEnabled ? 0.02 : 0.05)
            }

            // Palm 3s Timer
            Button {
                camera.togglePalmDetection()
            } label: {
                Image(systemName: camera.isPalmDetectionEnabled ? "hand.raised.fill" : "hand.raised")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    .frame(width: 40, height: 40)
                    .background {
                        if camera.isPalmDetectionEnabled {
                            Circle().fill(Color.pink.opacity(0.58))
                        }
                    }
                    .clearLiquidGlassCircle(tintOpacity: camera.isPalmDetectionEnabled ? 0.02 : 0.05)
            }

            Spacer()

            // Aspect Ratio Switcher (Photo mode) or Active Camera Badge (Video mode)
            if camera.captureMode == .photo {
                Menu {
                    ForEach(PhotoAspectRatio.allCases) { ratio in
                        Button {
                            camera.aspectRatio = ratio
                        } label: {
                            HStack {
                                Text(ratio.rawValue)
                                if camera.aspectRatio == ratio {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Text(camera.aspectRatio.rawValue)
                        .font(.caption.weight(.bold))
                        .foregroundColor(.white)
                        .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .clearLiquidGlassCapsule()
                }
            } else {
                Text("\(camera.videoResolution.rawValue) • \(camera.videoFPS.label)")
                    .font(.caption2.weight(.bold))
                    .foregroundColor(.white)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .clearLiquidGlassCapsule()
            }

            Spacer()

            // Beauty On/Off
            Button {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                    camera.beautySettings.isEnabled.toggle()
                }
            } label: {
                Image(systemName: camera.beautySettings.isEnabled ? "sparkles" : "sparkles.slash")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(camera.beautySettings.isEnabled ? .white : .white.opacity(0.65))
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    .frame(width: 40, height: 40)
                    .background {
                        if camera.beautySettings.isEnabled {
                            Circle().fill(Color.pink.opacity(0.58))
                        }
                    }
                    .clearLiquidGlassCircle(tintOpacity: camera.beautySettings.isEnabled ? 0.02 : 0.05)
            }
        }
        .padding(.horizontal, 16)
    }

    private var videoSettingsBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 3) {
                ForEach(VideoResolution.allCases) { res in
                    let isSelected = camera.videoResolution == res
                    Button {
                        camera.videoResolution = res
                    } label: {
                        Text(res.rawValue)
                            .font(.caption2.weight(.bold))
                            .foregroundColor(isSelected ? .black.opacity(0.86) : .white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background {
                                if isSelected {
                                    Capsule().fill(Color.white.opacity(0.92))
                                }
                            }
                    }
                }
            }
            .padding(3)
            .clearLiquidGlassCapsule(blurIntensity: 0.24, tintOpacity: 0.04)

            HStack(spacing: 3) {
                ForEach(VideoFPS.allCases) { fps in
                    let isSelected = camera.videoFPS == fps
                    Button {
                        camera.videoFPS = fps
                    } label: {
                        Text("\(fps.label)fps")
                            .font(.caption2.weight(.bold))
                            .foregroundColor(isSelected ? .black.opacity(0.86) : .white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background {
                                if isSelected {
                                    Capsule().fill(Color.white.opacity(0.92))
                                }
                            }
                    }
                }
            }
            .padding(3)
            .clearLiquidGlassCapsule(blurIntensity: 0.24, tintOpacity: 0.04)
        }
    }

    private var recordingTimerBadge: some View {
        let mins = camera.recordingSeconds / 60
        let secs = camera.recordingSeconds % 60
        return HStack(spacing: 6) {
            Circle()
                .fill(Color.red)
                .frame(width: 8, height: 8)
            Text(String(format: "REC %02d:%02d", mins, secs))
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundColor(.white)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .clearLiquidGlassCapsule(tintOpacity: 0.12)
    }

    // MARK: - Beauty Panel (Skin | Shape | Light)

    private var beautyControlsPanel: some View {
        VStack(spacing: 9) {
            HStack(spacing: 6) {
                // Segmented Liquid Glass Tabs
                HStack(spacing: 2) {
                    ForEach(BeautyTab.allCases, id: \.self) { tab in
                        let isSelected = selectedBeautyTab == tab
                        Button {
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                                selectedBeautyTab = tab
                            }
                        } label: {
                            Text(tab.rawValue)
                                .font(.caption2.weight(.bold))
                                .foregroundColor(isSelected ? .black.opacity(0.86) : .white)
                                .shadow(color: .black.opacity(isSelected ? 0 : 0.28), radius: 2, y: 1)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background {
                                    if isSelected {
                                        Capsule().fill(Color.white.opacity(0.92))
                                    }
                                }
                        }
                    }
                }
                .padding(3)
                .background(Color.white.opacity(0.14), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.32), lineWidth: 0.7))

                Spacer()

                Text("Compare")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.white)
                    .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.14), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.38), lineWidth: 0.7))
                    .onLongPressGesture(minimumDuration: 0, maximumDistance: 40, pressing: { isPressing in
                        camera.beautySettings.isEnabled = !isPressing
                    }, perform: {})

                Button("Reset") {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        camera.beautySettings.reset()
                    }
                }
                .font(.caption2.weight(.bold))
                .foregroundColor(.white)
                .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color.pink.opacity(0.55), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.42), lineWidth: 0.7))
            }
            .padding(.bottom, 2)

            switch selectedBeautyTab {
            case .skin:
                LiquidGlassPillSlider(title: "Smooth", value: $camera.beautySettings.skinSmoothing)
                LiquidGlassPillSlider(title: "Blemish", value: $camera.beautySettings.blemishRemoval)
                LiquidGlassPillSlider(title: "Skin Tone", value: $camera.beautySettings.skinTone)
                LiquidGlassPillSlider(title: "Bright", value: $camera.beautySettings.whitening)
                LiquidGlassPillSlider(title: "Rosy", value: $camera.beautySettings.rosyTone)
                LiquidGlassPillSlider(title: "Detail", value: $camera.beautySettings.detailSharpen)
            case .shape:
                LiquidGlassPillSlider(title: "Thin face", value: $camera.beautySettings.thinFace, range: 0...0.04)
                LiquidGlassPillSlider(title: "Reshape", value: $camera.beautySettings.faceReshape, range: 0...0.04)
                LiquidGlassPillSlider(title: "Jaw", value: $camera.beautySettings.jaw, range: -0.02...0.02)
                LiquidGlassPillSlider(title: "Eyes", value: $camera.beautySettings.eyeEnlarge, range: 0...0.15)
                LiquidGlassPillSlider(title: "Nose", value: $camera.beautySettings.noseSlim, range: 0...0.15)
            case .light:
                portraitLightingGrid
            }
        }
        .padding(16)
        .clearLiquidGlassCard(cornerRadius: 30, blurIntensity: 0.28, tintOpacity: 0.05, rimOpacity: 0.92)
    }

    private var portraitLightingGrid: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(PortraitLightMode.allCases) { mode in
                    let isSelected = camera.beautySettings.portraitLight == mode
                    Button {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                            camera.beautySettings.portraitLight = mode
                        }
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: mode.systemImage)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundColor(isSelected ? .black.opacity(0.86) : .white)
                                .frame(width: 44, height: 44)
                                .background(
                                    isSelected ? Color.white.opacity(0.92) : Color.white.opacity(0.14),
                                    in: Circle()
                                )
                                .overlay(
                                    Circle().strokeBorder(Color.white.opacity(isSelected ? 0.8 : 0.35), lineWidth: 0.8)
                                )
                            Text(mode.displayName)
                                .font(.caption2.weight(isSelected ? .bold : .medium))
                                .foregroundColor(.white)
                        }
                        .frame(width: 58)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Filters Panel

    private var filtersPanel: some View {
        VStack(spacing: 10) {
            if camera.beautySettings.filter != .normal {
                LiquidGlassPillSlider(title: "Strength", value: $camera.beautySettings.filterIntensity)
                    .padding(8)
                    .clearLiquidGlassCapsule(blurIntensity: 0.26, tintOpacity: 0.04)
                    .padding(.horizontal, 14)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(CameraFilterPreset.allCases) { preset in
                        let isSelected = camera.beautySettings.filter == preset
                        Button {
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                                camera.beautySettings.filter = preset
                            }
                        } label: {
                            Text(preset.rawValue)
                                .font(.caption.weight(isSelected ? .bold : .semibold))
                                .foregroundColor(isSelected ? .black.opacity(0.86) : .white)
                                .shadow(color: .black.opacity(isSelected ? 0 : 0.30), radius: 2, y: 1)
                                .padding(.horizontal, 15)
                                .padding(.vertical, 9)
                                .background {
                                    if isSelected {
                                        Capsule().fill(Color.white.opacity(0.92))
                                    }
                                }
                                .clearLiquidGlassCapsule(
                                    blurIntensity: 0.26,
                                    tintOpacity: isSelected ? 0.0 : 0.05,
                                    rimOpacity: 0.88
                                )
                        }
                    }
                }
                .padding(.horizontal, 14)
            }
        }
    }

    // MARK: - Photo / Video Mode Switcher

    private var modeSwitcher: some View {
        HStack(spacing: 4) {
            ForEach(CaptureMode.allCases) { mode in
                let isSelected = camera.captureMode == mode
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                        camera.captureMode = mode
                    }
                } label: {
                    Text(mode.rawValue.uppercased())
                        .font(.caption2.weight(.bold))
                        .tracking(0.8)
                        .foregroundColor(isSelected ? .black.opacity(0.86) : .white)
                        .shadow(color: .black.opacity(isSelected ? 0 : 0.3), radius: 2, y: 1)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background {
                            if isSelected {
                                Capsule().fill(Color.white.opacity(0.92))
                            }
                        }
                }
            }
        }
        .padding(3)
        .clearLiquidGlassCapsule(blurIntensity: 0.24, tintOpacity: 0.04)
    }

    // MARK: - Floating Liquid Glass Bottom Dock

    private var bottomDock: some View {
        HStack(spacing: 0) {
            Button {
                if let url = URL(string: "photos-redirect://") {
                    UIApplication.shared.open(url)
                }
            } label: {
                if let thumb = camera.lastSavedThumbnail {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 46, height: 46)
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.75), lineWidth: 1.2)
                        )
                } else {
                    Image(systemName: "photo")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(.white)
                        .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
                        .frame(width: 46, height: 46)
                        .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.42), lineWidth: 0.8)
                        )
                }
            }
            .frame(maxWidth: .infinity)

            Button {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                    showBeautyPanel.toggle()
                    if showBeautyPanel { showFiltersPanel = false }
                }
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "face.smiling")
                        .font(.system(size: 19, weight: .semibold))
                    Text("Beauty")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundColor(showBeautyPanel ? .black.opacity(0.86) : .white)
                .shadow(color: .black.opacity(showBeautyPanel ? 0 : 0.28), radius: 2, y: 1)
                .frame(width: 56, height: 50)
                .background {
                    if showBeautyPanel {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.white.opacity(0.92))
                    }
                }
            }
            .frame(maxWidth: .infinity)

            // Photo Shutter / Video Record Button
            Button {
                triggerShutter()
            } label: {
                ZStack {
                    Circle()
                        .strokeBorder(
                            AngularGradient(
                                gradient: Gradient(stops: [
                                    .init(color: .white.opacity(0.95), location: 0.0),
                                    .init(color: .white.opacity(0.55), location: 0.25),
                                    .init(color: .white.opacity(0.95), location: 0.5),
                                    .init(color: .white.opacity(0.55), location: 0.75),
                                    .init(color: .white.opacity(0.95), location: 1.0)
                                ]),
                                center: .center
                            ),
                            lineWidth: 3.5
                        )
                        .frame(width: 72, height: 72)
                        .shadow(color: .white.opacity(0.28), radius: 10)

                    if camera.captureMode == .video {
                        if camera.isRecording {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.red)
                                .frame(width: 28, height: 28)
                        } else {
                            Circle()
                                .fill(Color.red)
                                .frame(width: 56, height: 56)
                        }
                    } else {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 58, height: 58)
                    }
                }
            }
            .frame(maxWidth: .infinity)

            Button {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                    showFiltersPanel.toggle()
                    if showFiltersPanel { showBeautyPanel = false }
                }
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "camera.filters")
                        .font(.system(size: 19, weight: .semibold))
                    Text("Filters")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundColor(showFiltersPanel ? .black.opacity(0.86) : .white)
                .shadow(color: .black.opacity(showFiltersPanel ? 0 : 0.28), radius: 2, y: 1)
                .frame(width: 56, height: 50)
                .background {
                    if showFiltersPanel {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.white.opacity(0.92))
                    }
                }
            }
            .frame(maxWidth: .infinity)

            Button {
                camera.switchCamera()
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundColor(camera.isRecording ? .white.opacity(0.35) : .white)
                    .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
                    .frame(width: 46, height: 46)
                    .background(Color.white.opacity(0.14), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.42), lineWidth: 0.8))
            }
            .disabled(camera.isRecording)
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .clearLiquidGlassCapsule(blurIntensity: 0.28, tintOpacity: 0.05, rimOpacity: 0.94)
    }

    private func triggerShutter() {
        if camera.captureMode == .photo {
            withAnimation(.easeOut(duration: 0.08)) {
                shutterFlash = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                withAnimation(.easeIn(duration: 0.18)) {
                    shutterFlash = false
                }
            }
        }
        camera.handleShutterAction()
    }
}
