import SwiftUI

// MARK: - Clear Liquid Glass Helpers (iOS 16–27 compatible)

private struct LiquidGlassShapeModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    var tintOpacity: Double = 0.08
    var strokeOpacity: Double = 0.42
    var shadowRadius: CGFloat = 14

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(tintOpacity * 1.9),
                                Color.white.opacity(tintOpacity * 0.4),
                                Color.black.opacity(0.08)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                }
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(strokeOpacity),
                            Color.white.opacity(strokeOpacity * 0.22),
                            Color.white.opacity(strokeOpacity * 0.55)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
            }
            .shadow(color: .black.opacity(0.28), radius: shadowRadius, x: 0, y: 6)
    }
}

private extension View {
    func liquidGlassCapsule(tintOpacity: Double = 0.09, strokeOpacity: Double = 0.45) -> some View {
        modifier(LiquidGlassShapeModifier(shape: Capsule(), tintOpacity: tintOpacity, strokeOpacity: strokeOpacity))
    }

    func liquidGlassCircle(tintOpacity: Double = 0.09, strokeOpacity: Double = 0.45) -> some View {
        modifier(LiquidGlassShapeModifier(shape: Circle(), tintOpacity: tintOpacity, strokeOpacity: strokeOpacity))
    }

    func liquidGlassCard(cornerRadius: CGFloat = 24, tintOpacity: Double = 0.07, strokeOpacity: Double = 0.38) -> some View {
        modifier(
            LiquidGlassShapeModifier(
                shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                tintOpacity: tintOpacity,
                strokeOpacity: strokeOpacity,
                shadowRadius: 20
            )
        )
    }
}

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
                            .foregroundColor(.white.opacity(0.9))
                        Text("Camera Access Required")
                            .font(.headline)
                            .foregroundColor(.white)
                        Text("Allow Camera permission in iPhone Settings to use Face Beauty.")
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.75))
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
                        .liquidGlassCapsule(tintOpacity: 0.16, strokeOpacity: 0.55)
                    }
                    .padding(28)
                    .liquidGlassCard(cornerRadius: 28)
                    .padding(.horizontal, 24)
                } else {
                    VStack(spacing: 12) {
                        ProgressView()
                            .tint(.white)
                        Text("Starting Camera...")
                            .font(.caption.weight(.medium))
                            .foregroundColor(.white.opacity(0.85))
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 18)
                    .liquidGlassCard(cornerRadius: 22)
                }

                // Focus Reticle
                if let pt = focusPoint {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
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

                // Floating Liquid Glass Controls Overlay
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
                        .liquidGlassCapsule(tintOpacity: 0.14, strokeOpacity: 0.55)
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
                    .frame(width: 42, height: 42)
                    .liquidGlassCircle(tintOpacity: camera.isFlashOn ? 0.18 : 0.09)
            }
            .opacity(camera.currentPosition == .back ? 1.0 : 0.42)
            .disabled(camera.currentPosition == .front)

            Spacer()

            HStack(spacing: 6) {
                Circle()
                    .fill(camera.beautySettings.isEnabled ? Color.pink : Color.white.opacity(0.45))
                    .frame(width: 6, height: 6)
                Text(camera.currentPosition == .front ? "FRONT • BEAUTY" : "BACK • BEAUTY")
                    .font(.caption2.weight(.bold))
                    .tracking(0.9)
                    .foregroundColor(.white)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .liquidGlassCapsule()

            Spacer()

            Button {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                    camera.beautySettings.isEnabled.toggle()
                }
            } label: {
                Image(systemName: camera.beautySettings.isEnabled ? "sparkles" : "sparkles.slash")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(camera.beautySettings.isEnabled ? .pink : .white.opacity(0.65))
                    .frame(width: 42, height: 42)
                    .liquidGlassCircle(tintOpacity: camera.beautySettings.isEnabled ? 0.16 : 0.08)
            }
        }
        .padding(.horizontal, 18)
    }

    private var beautyControlsPanel: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                // Segmented Liquid Glass Tabs
                HStack(spacing: 4) {
                    ForEach(BeautyTab.allCases, id: \.self) { tab in
                        let isSelected = selectedBeautyTab == tab
                        Button {
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                                selectedBeautyTab = tab
                            }
                        } label: {
                            Text(tab.rawValue)
                                .font(.caption2.weight(.bold))
                                .foregroundColor(isSelected ? .white : .white.opacity(0.75))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background {
                                    if isSelected {
                                        Capsule()
                                            .fill(Color.white.opacity(0.24))
                                            .overlay(
                                                Capsule().strokeBorder(Color.white.opacity(0.55), lineWidth: 0.7)
                                            )
                                    }
                                }
                        }
                    }
                }
                .padding(3)
                .background(Color.black.opacity(0.18), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6))

                Spacer()

                // Hold to compare Original (no beauty) vs Beauty
                Text("Compare")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.white.opacity(0.92))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .liquidGlassCapsule(tintOpacity: 0.10, strokeOpacity: 0.36)
                    .onLongPressGesture(minimumDuration: 0, maximumDistance: 40, pressing: { isPressing in
                        camera.beautySettings.isEnabled = !isPressing
                    }, perform: {})

                Button("Reset") {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        camera.beautySettings.reset()
                    }
                }
                .font(.caption2.weight(.bold))
                .foregroundColor(.pink)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .liquidGlassCapsule(tintOpacity: 0.08, strokeOpacity: 0.32)
            }

            if selectedBeautyTab == .skin {
                beautySlider(title: "Smooth", value: $camera.beautySettings.skinSmoothing)
                beautySlider(title: "Blemish", value: $camera.beautySettings.blemishRemoval)
                beautySlider(title: "Bright", value: $camera.beautySettings.whitening)
                beautySlider(title: "Rosy", value: $camera.beautySettings.rosyTone)
                beautySlider(title: "Detail", value: $camera.beautySettings.detailSharpen)
            } else {
                beautySlider(title: "Thin face", value: $camera.beautySettings.thinFace, range: 0...0.04)
                beautySlider(title: "Reshape", value: $camera.beautySettings.faceReshape, range: 0...0.04)
                beautySlider(title: "Jaw", value: $camera.beautySettings.jaw, range: -0.02...0.02)
                beautySlider(title: "Eyes", value: $camera.beautySettings.eyeEnlarge, range: 0...0.15)
                beautySlider(title: "Nose", value: $camera.beautySettings.noseSlim, range: 0...0.15)
            }
        }
        .padding(16)
        .liquidGlassCard(cornerRadius: 26, tintOpacity: 0.07, strokeOpacity: 0.42)
    }

    private var filtersPanel: some View {
        VStack(spacing: 10) {
            if camera.beautySettings.filter != .normal {
                beautySlider(title: "Strength", value: $camera.beautySettings.filterIntensity)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .liquidGlassCapsule(tintOpacity: 0.07, strokeOpacity: 0.40)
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
                                .font(.caption.weight(isSelected ? .bold : .medium))
                                .foregroundColor(isSelected ? .black : .white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background {
                                    if isSelected {
                                        Capsule()
                                            .fill(Color.white.opacity(0.92))
                                            .shadow(color: .white.opacity(0.28), radius: 8)
                                    } else {
                                        Capsule().fill(Color.clear)
                                    }
                                }
                                .modifier(
                                    LiquidGlassShapeModifier(
                                        shape: Capsule(),
                                        tintOpacity: isSelected ? 0.0 : 0.08,
                                        strokeOpacity: isSelected ? 0.75 : 0.36,
                                        shadowRadius: 8
                                    )
                                )
                        }
                    }
                }
                .padding(.horizontal, 14)
            }
        }
    }

    private func beautySlider(title: String, value: Binding<Float>, range: ClosedRange<Float> = 0...1) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundColor(.white.opacity(0.95))
                .frame(width: 58, alignment: .leading)

            Slider(value: value, in: range)
                .tint(.white.opacity(0.9))

            Text("\(Int((value.wrappedValue * 100).rounded()))")
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundColor(.white.opacity(0.9))
                .frame(width: 34, alignment: .trailing)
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
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.65), lineWidth: 1.2)
                        )
                } else {
                    Image(systemName: "photo")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(.white.opacity(0.85))
                        .frame(width: 46, height: 46)
                        .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.8)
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
                        .font(.system(size: 19, weight: .medium))
                    Text("Beauty")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundColor(showBeautyPanel ? .pink : .white.opacity(0.92))
            }
            .frame(maxWidth: .infinity)

            // Liquid Glass Shutter Button (Saves directly to Camera Roll)
            Button {
                triggerShutter()
            } label: {
                ZStack {
                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.95), Color.white.opacity(0.45), Color.white.opacity(0.85)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 3.5
                        )
                        .frame(width: 74, height: 74)
                        .shadow(color: .white.opacity(0.22), radius: 10)
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color.white, Color.white.opacity(0.86)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 60, height: 60)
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
                        .font(.system(size: 19, weight: .medium))
                    Text("Filters")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundColor(showFiltersPanel ? .pink : .white.opacity(0.92))
            }
            .frame(maxWidth: .infinity)

            // Front / Back Camera Switch
            Button {
                camera.switchCamera()
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 46, height: 46)
                    .background(Color.white.opacity(0.10), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.32), lineWidth: 0.8))
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .liquidGlassCapsule(tintOpacity: 0.08, strokeOpacity: 0.45)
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
