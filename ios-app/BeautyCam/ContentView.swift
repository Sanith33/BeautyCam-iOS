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
                            .foregroundColor(.white.opacity(0.85))
                        Text("Camera Access Required")
                            .font(.headline)
                            .foregroundColor(.white)
                        Text("Allow Camera permission in iPhone Settings to use Face Beauty.")
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.75))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 36)
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .background(Color.white, in: Capsule())
                    }
                } else {
                    VStack(spacing: 12) {
                        ProgressView()
                            .tint(.white)
                        Text("Starting Camera...")
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.75))
                    }
                }

                // Focus Reticle
                if let pt = focusPoint {
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(Color.yellow, lineWidth: 1.5)
                        .frame(width: 68, height: 68)
                        .position(pt)
                        .transition(.scale.combined(with: .opacity))
                }

                // Shutter Flash Effect
                if shutterFlash {
                    Color.white
                        .ignoresSafeArea()
                        .transition(.opacity)
                }

                // Controls Overlay
                VStack(spacing: 0) {
                    topBar
                        .padding(.top, max(8, geo.safeAreaInsets.top + 4))

                    Spacer()

                    if camera.showSaveToast, let msg = camera.statusMessage {
                        Text(msg)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(.bottom, 10)
                            .transition(.opacity)
                    }

                    if showBeautyPanel {
                        beautyControlsPanel
                            .padding(.horizontal, 16)
                            .padding(.bottom, 12)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    if showFiltersPanel {
                        filtersPanel
                            .padding(.bottom, 12)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    bottomControls
                        .padding(.bottom, max(20, geo.safeAreaInsets.bottom + 8))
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
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(camera.isFlashOn ? .yellow : .white)
                    .frame(width: 40, height: 40)
                    .background(.black.opacity(0.4), in: Circle())
            }
            .opacity(camera.currentPosition == .back ? 1.0 : 0.35)
            .disabled(camera.currentPosition == .front)

            Spacer()

            Text(camera.currentPosition == .front ? "FRONT • BEAUTY" : "BACK • BEAUTY")
                .font(.caption2.weight(.bold))
                .tracking(0.8)
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.black.opacity(0.4), in: Capsule())

            Spacer()

            Button {
                camera.beautySettings.isEnabled.toggle()
            } label: {
                Image(systemName: camera.beautySettings.isEnabled ? "sparkles" : "sparkles.slash")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(camera.beautySettings.isEnabled ? .pink : .white.opacity(0.6))
                    .frame(width: 40, height: 40)
                    .background(.black.opacity(0.4), in: Circle())
            }
        }
        .padding(.horizontal, 20)
    }

    private var beautyControlsPanel: some View {
        VStack(spacing: 9) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    ForEach(BeautyTab.allCases, id: \.self) { tab in
                        Button {
                            selectedBeautyTab = tab
                        } label: {
                            Text(tab.rawValue)
                                .font(.caption2.weight(.bold))
                                .foregroundColor(selectedBeautyTab == tab ? .black : .white.opacity(0.85))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(
                                    selectedBeautyTab == tab ? Color.white : Color.white.opacity(0.14),
                                    in: Capsule()
                                )
                        }
                    }
                }
                Spacer()
                // Hold to compare Original (no beauty) vs Beauty
                Text("Compare")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.white.opacity(0.85))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.white.opacity(0.18), in: Capsule())
                    .onLongPressGesture(minimumDuration: 0, maximumDistance: 40, pressing: { isPressing in
                        camera.beautySettings.isEnabled = !isPressing
                    }, perform: {})
                Button("Reset") {
                    camera.beautySettings.reset()
                }
                .font(.caption2.weight(.semibold))
                .foregroundColor(.pink)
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
        .padding(14)
        .background(.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var filtersPanel: some View {
        VStack(spacing: 10) {
            if camera.beautySettings.filter != .normal {
                beautySlider(title: "Strength", value: $camera.beautySettings.filterIntensity)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.horizontal, 16)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(CameraFilterPreset.allCases) { preset in
                        let isSelected = camera.beautySettings.filter == preset
                        Button {
                            camera.beautySettings.filter = preset
                        } label: {
                            Text(preset.rawValue)
                                .font(.caption.weight(isSelected ? .bold : .medium))
                                .foregroundColor(isSelected ? .black : .white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(
                                    isSelected ? Color.white : Color.black.opacity(0.55),
                                    in: Capsule()
                                )
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func beautySlider(title: String, value: Binding<Float>, range: ClosedRange<Float> = 0...1) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundColor(.white.opacity(0.92))
                .frame(width: 58, alignment: .leading)

            Slider(value: value, in: range)
                .tint(.pink)

            Text("\(Int((value.wrappedValue * 100).rounded()))")
                .font(.caption2.monospacedDigit())
                .foregroundColor(.white.opacity(0.85))
                .frame(width: 34, alignment: .trailing)
        }
    }

    private var bottomControls: some View {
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
                        .frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(Color.white.opacity(0.75), lineWidth: 1.5)
                        )
                } else {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.18))
                        .frame(width: 48, height: 48)
                        .overlay(
                            Image(systemName: "photo")
                                .foregroundColor(.white.opacity(0.7))
                        )
                }
            }
            .frame(maxWidth: .infinity)

            // Beauty Panel Toggle
            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                    showBeautyPanel.toggle()
                    if showBeautyPanel { showFiltersPanel = false }
                }
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "face.smiling")
                        .font(.system(size: 19))
                    Text("Beauty")
                        .font(.caption2)
                }
                .foregroundColor(showBeautyPanel ? .pink : .white)
            }
            .frame(maxWidth: .infinity)

            // Shutter Button (Saves directly to Camera Roll)
            Button {
                triggerShutter()
            } label: {
                ZStack {
                    Circle()
                        .stroke(Color.white, lineWidth: 4)
                        .frame(width: 78, height: 78)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 64, height: 64)
                }
            }
            .frame(maxWidth: .infinity)

            // Filter Strip Toggle
            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                    showFiltersPanel.toggle()
                    if showFiltersPanel { showBeautyPanel = false }
                }
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "camera.filters")
                        .font(.system(size: 19))
                    Text("Filters")
                        .font(.caption2)
                }
                .foregroundColor(showFiltersPanel ? .pink : .white)
            }
            .frame(maxWidth: .infinity)

            // Front / Back Camera Switch
            Button {
                camera.switchCamera()
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 48, height: 48)
                    .background(.black.opacity(0.4), in: Circle())
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 12)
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
