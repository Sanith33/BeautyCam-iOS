import SwiftUI

struct ContentView: View {
    @StateObject private var camera = CameraManager()
    @State private var showBeautyPanel = true
    @State private var showFiltersPanel = false
    @State private var shutterFlash = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Live Camera Preview
            if let image = camera.previewImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .ignoresSafeArea()
            } else if camera.permissionDenied {
                VStack(spacing: 12) {
                    Image(systemName: "camera.fill")
                        .font(.system(size: 40))
                        .foregroundColor(.white.opacity(0.8))
                    Text("Camera access is required")
                        .font(.headline)
                        .foregroundColor(.white)
                    Text("Enable Camera permission in iPhone Settings.")
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.7))
                }
            } else {
                ProgressView()
                    .tint(.white)
            }

            // Shutter Flash Effect
            if shutterFlash {
                Color.white
                    .ignoresSafeArea()
                    .transition(.opacity)
            }

            // Top & Bottom Controls Overlay
            VStack {
                topBar

                Spacer()

                if camera.showSaveToast, let msg = camera.statusMessage {
                    Text(msg)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 8)
                        .transition(.opacity)
                }

                if showBeautyPanel {
                    beautyControlsPanel
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                if showFiltersPanel {
                    filterStrip
                        .padding(.bottom, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                bottomControls
                    .padding(.bottom, 26)
            }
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
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(camera.isFlashOn ? .yellow : .white)
                    .frame(width: 42, height: 42)
                    .background(.black.opacity(0.35), in: Circle())
            }
            .opacity(camera.currentPosition == .back ? 1.0 : 0.35)
            .disabled(camera.currentPosition == .front)

            Spacer()

            // Active Camera Badge (Front / Back)
            Text(camera.currentPosition == .front ? "FRONT • BEAUTY" : "BACK • BEAUTY")
                .font(.caption2.weight(.bold))
                .tracking(0.8)
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.black.opacity(0.35), in: Capsule())

            Spacer()

            Button {
                camera.beautySettings.isEnabled.toggle()
            } label: {
                Image(systemName: camera.beautySettings.isEnabled ? "sparkles" : "sparkles.slash")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(camera.beautySettings.isEnabled ? .pink : .white.opacity(0.6))
                    .frame(width: 42, height: 42)
                    .background(.black.opacity(0.35), in: Circle())
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
    }

    private var beautyControlsPanel: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Face Beauty")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
                Spacer()
                Button("Reset") {
                    camera.beautySettings.reset()
                }
                .font(.caption2.weight(.semibold))
                .foregroundColor(.pink)
            }

            beautySlider(title: "Smooth", value: $camera.beautySettings.skinSmoothing)
            beautySlider(title: "Bright", value: $camera.beautySettings.whitening)
            beautySlider(title: "Rosy", value: $camera.beautySettings.rosyTone)
            beautySlider(title: "Detail", value: $camera.beautySettings.detailSharpen)
        }
        .padding(14)
        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func beautySlider(title: String, value: Binding<Float>) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundColor(.white.opacity(0.9))
                .frame(width: 48, alignment: .leading)

            Slider(value: value, in: 0...1)
                .tint(.pink)

            Text("\(Int(value.wrappedValue * 100))")
                .font(.caption2.monospacedDigit())
                .foregroundColor(.white.opacity(0.8))
                .frame(width: 28, alignment: .trailing)
        }
    }

    private var filterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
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
                                isSelected ? Color.white : Color.black.opacity(0.45),
                                in: Capsule()
                            )
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private var bottomControls: some View {
        HStack(spacing: 0) {
            // Latest Saved Photo Thumbnail
            Group {
                if let thumb = camera.lastSavedThumbnail {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(Color.white.opacity(0.7), lineWidth: 1.5)
                        )
                } else {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.15))
                        .frame(width: 48, height: 48)
                        .overlay(
                            Image(systemName: "photo")
                                .foregroundColor(.white.opacity(0.6))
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
                        .font(.system(size: 18))
                    Text("Beauty")
                        .font(.caption2)
                }
                .foregroundColor(showBeautyPanel ? .pink : .white)
            }
            .frame(maxWidth: .infinity)

            // Shutter Button (Saves to Camera Roll)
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
                        .font(.system(size: 18))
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
                    .background(.black.opacity(0.35), in: Circle())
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
