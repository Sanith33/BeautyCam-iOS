import SwiftUI

struct ContentView: View {
    private enum BeautyTab: String, CaseIterable {
        case skin = "Skin"
        case shape = "Shape"
    }

    @StateObject private var camera = CameraManager()
    @State private var showBeautyPanel = false
    @State private var showFiltersPanel = false
    @State private var selectedBeautyTab: BeautyTab = .shape
    @State private var shutterFlash = false
    @State private var focusPoint: CGPoint?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                // Live Camera Preview (full-bleed without pushing controls off-screen)
                if let image = camera.previewImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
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
                        Text("Allow Camera permission in iPhone Settings to use Face Beauty.")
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
                            .padding(.bottom, 12)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    if showFiltersPanel {
                        filtersPanel
                            .padding(.bottom, 12)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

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

    private var topBar: some View {
        HStack {
            Button {
                camera.toggleFlash()
            } label: {
                Image(systemName: camera.isFlashOn ? "bolt.fill" : "bolt.slash.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(camera.isFlashOn ? .yellow : .white)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    .frame(width: 44, height: 44)
                    .clearLiquidGlassCircle(tintOpacity: camera.isFlashOn ? 0.14 : 0.05)
            }
            .opacity(camera.currentPosition == .back ? 1.0 : 0.45)
            .disabled(camera.currentPosition == .front)

            Spacer()

            HStack(spacing: 6) {
                Circle()
                    .fill(camera.beautySettings.isEnabled ? Color.pink : Color.white.opacity(0.55))
                    .frame(width: 6, height: 6)
                Text(camera.currentPosition == .front ? "FRONT • BEAUTY" : "BACK • BEAUTY")
                    .font(.caption2.weight(.bold))
                    .tracking(0.9)
                    .foregroundColor(.white)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 9)
            .clearLiquidGlassCapsule()

            Spacer()

            Button {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                    camera.beautySettings.isEnabled.toggle()
                }
            } label: {
                Image(systemName: camera.beautySettings.isEnabled ? "sparkles" : "sparkles.slash")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(camera.beautySettings.isEnabled ? .white : .white.opacity(0.65))
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    .frame(width: 44, height: 44)
                    .background {
                        if camera.beautySettings.isEnabled {
                            Circle()
                                .fill(Color.pink.opacity(0.55))
                        }
                    }
                    .clearLiquidGlassCircle(tintOpacity: camera.beautySettings.isEnabled ? 0.02 : 0.05)
            }
        }
        .padding(.horizontal, 18)
    }

    private var beautyControlsPanel: some View {
        VStack(spacing: 9) {
            HStack(spacing: 8) {
                // Segmented Liquid Glass Tabs
                HStack(spacing: 3) {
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
                                .padding(.horizontal, 15)
                                .padding(.vertical, 6)
                                .background {
                                    if isSelected {
                                        Capsule()
                                            .fill(Color.white.opacity(0.92))
                                    }
                                }
                        }
                    }
                }
                .padding(3)
                .background(Color.white.opacity(0.14), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.32), lineWidth: 0.7))

                Spacer()

                // Hold to compare Original (no beauty) vs Beauty
                Text("Compare")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.white)
                    .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
                    .padding(.horizontal, 11)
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
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(Color.pink.opacity(0.55), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.42), lineWidth: 0.7))
            }
            .padding(.bottom, 2)

            if selectedBeautyTab == .skin {
                LiquidGlassPillSlider(title: "Smooth", value: $camera.beautySettings.skinSmoothing)
                LiquidGlassPillSlider(title: "Blemish", value: $camera.beautySettings.blemishRemoval)
                LiquidGlassPillSlider(title: "Bright", value: $camera.beautySettings.whitening)
                LiquidGlassPillSlider(title: "Rosy", value: $camera.beautySettings.rosyTone)
                LiquidGlassPillSlider(title: "Detail", value: $camera.beautySettings.detailSharpen)
            } else {
                LiquidGlassPillSlider(title: "Thin face", value: $camera.beautySettings.thinFace, range: 0...0.04)
                LiquidGlassPillSlider(title: "Reshape", value: $camera.beautySettings.faceReshape, range: 0...0.04)
                LiquidGlassPillSlider(title: "Jaw", value: $camera.beautySettings.jaw, range: -0.02...0.02)
                LiquidGlassPillSlider(title: "Eyes", value: $camera.beautySettings.eyeEnlarge, range: 0...0.15)
                LiquidGlassPillSlider(title: "Nose", value: $camera.beautySettings.noseSlim, range: 0...0.15)
            }
        }
        .padding(16)
        .clearLiquidGlassCard(cornerRadius: 30, blurIntensity: 0.28, tintOpacity: 0.05, rimOpacity: 0.92)
    }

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

    private var bottomDock: some View {
        HStack(spacing: 0) {
            // Latest Saved Photo Thumbnail (tap to open Photos app)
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

            // Beauty Panel Toggle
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

            // Luminous Glass Shutter Button (Saves directly to Camera Roll)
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
                    Circle()
                        .fill(Color.white)
                        .frame(width: 58, height: 58)
                }
            }
            .frame(maxWidth: .infinity)

            // Filter Strip Toggle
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

            // Front / Back Camera Switch
            Button {
                camera.switchCamera()
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundColor(.white)
                    .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
                    .frame(width: 46, height: 46)
                    .background(Color.white.opacity(0.14), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.42), lineWidth: 0.8))
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .clearLiquidGlassCapsule(blurIntensity: 0.28, tintOpacity: 0.05, rimOpacity: 0.94)
    }

    private func triggerShutter() {
        withAnimation(.easeOut(duration: 0.08)) {
            shutterFlash = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            withAnimation(.easeIn(duration: 0.18)) {
                shutterFlash = false
            }
        }
        camera.capturePhoto()
    }
}
