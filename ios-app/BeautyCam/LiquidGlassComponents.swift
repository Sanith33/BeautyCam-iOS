import SwiftUI
import UIKit

// MARK: - Optical Partial-Blur Backdrop (clearer than muddy dark .ultraThinMaterial)

final class PartialBlurUIView: UIVisualEffectView {
    private let blurStyle: UIBlurEffect.Style
    private let blurIntensity: CGFloat
    private var animator: UIViewPropertyAnimator?
    private var foregroundObserver: NSObjectProtocol?

    init(style: UIBlurEffect.Style = .systemUltraThinMaterial, intensity: CGFloat = 0.42) {
        self.blurStyle = style
        self.blurIntensity = intensity
        super.init(effect: nil)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        setupAnimator()

        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.setupAnimator()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let observer = foregroundObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        animator?.stopAnimation(true)
        animator = nil
    }

    func setupAnimator() {
        animator?.stopAnimation(true)
        animator = nil
        effect = nil

        let blur = UIBlurEffect(style: blurStyle)
        let anim = UIViewPropertyAnimator(duration: 1.0, curve: .linear) { [weak self] in
            self?.effect = blur
        }
        anim.startAnimation()
        anim.pauseAnimation()
        anim.fractionComplete = blurIntensity
        animator = anim
    }

    func cleanup() {
        animator?.stopAnimation(true)
        animator = nil
    }
}

struct ClearGlassBlurView: UIViewRepresentable {
    var style: UIBlurEffect.Style = .systemUltraThinMaterialLight
    var intensity: CGFloat = 0.28

    func makeUIView(context: Context) -> PartialBlurUIView {
        PartialBlurUIView(style: style, intensity: intensity)
    }

    func updateUIView(_ uiView: PartialBlurUIView, context: Context) {}

    static func dismantleUIView(_ uiView: PartialBlurUIView, coordinator: ()) {
        uiView.cleanup()
    }
}

// MARK: - Clear Liquid Glass Modifier (Native on iOS 26+/Xcode 26+, Optical Glass on Xcode 16)

struct ClearLiquidGlassModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    var blurIntensity: CGFloat = 0.30
    var tintOpacity: Double = 0.06
    var rimOpacity: Double = 0.90
    var shadowOpacity: Double = 0.22
    var shadowRadius: CGFloat = 16

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            content
                .glassEffect(.clear.interactive(), in: shape)
                .shadow(color: .black.opacity(shadowOpacity * 0.7), radius: shadowRadius * 0.8, x: 0, y: 6)
        } else {
            fallbackGlass(content: content)
        }
        #else
        fallbackGlass(content: content)
        #endif
    }

    @ViewBuilder
    private func fallbackGlass(content: Content) -> some View {
        content
            .background {
                ZStack {
                    // 1. Real optical clear blur (low density so live camera colors shine vividly through)
                    ClearGlassBlurView(style: .systemUltraThinMaterialLight, intensity: blurIntensity)
                        .clipShape(shape)

                    // 2. Whisper-light glass surface sheen (top specular glow, crystal-clear center)
                    shape.fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(tintOpacity * 1.8),
                                Color.white.opacity(tintOpacity * 0.2),
                                Color.white.opacity(tintOpacity * 0.1),
                                Color.white.opacity(tintOpacity * 0.9)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )

                    // 3. Subtle inner top caustic highlight (gives curved-glass thickness)
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.28),
                                Color.clear,
                                Color.clear,
                                Color.white.opacity(0.16)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 2.2
                    )
                }
            }
            .overlay {
                // 4. Razor-sharp Apple prism rim highlight (bright at opposing corners, near-invisible along sides)
                shape.strokeBorder(
                    AngularGradient(
                        gradient: Gradient(stops: [
                            .init(color: .white.opacity(rimOpacity * 0.12), location: 0.00),
                            .init(color: .white.opacity(rimOpacity * 0.88), location: 0.12), // bottom-right curve
                            .init(color: .white.opacity(rimOpacity * 0.10), location: 0.28),
                            .init(color: .white.opacity(rimOpacity * 0.06), location: 0.45),
                            .init(color: .white.opacity(rimOpacity * 0.96), location: 0.62), // top-left curve
                            .init(color: .white.opacity(rimOpacity * 0.14), location: 0.78),
                            .init(color: .white.opacity(rimOpacity * 0.12), location: 1.00)
                        ]),
                        center: .center
                    ),
                    lineWidth: 1.0
                )
            }
            .shadow(color: .black.opacity(shadowOpacity), radius: shadowRadius, x: 0, y: 8)
    }
}

extension View {
    func clearLiquidGlassCapsule(
        blurIntensity: CGFloat = 0.28,
        tintOpacity: Double = 0.05,
        rimOpacity: Double = 0.90
    ) -> some View {
        modifier(
            ClearLiquidGlassModifier(
                shape: Capsule(),
                blurIntensity: blurIntensity,
                tintOpacity: tintOpacity,
                rimOpacity: rimOpacity
            )
        )
    }

    func clearLiquidGlassCircle(
        blurIntensity: CGFloat = 0.28,
        tintOpacity: Double = 0.06,
        rimOpacity: Double = 0.92
    ) -> some View {
        modifier(
            ClearLiquidGlassModifier(
                shape: Circle(),
                blurIntensity: blurIntensity,
                tintOpacity: tintOpacity,
                rimOpacity: rimOpacity,
                shadowRadius: 12
            )
        )
    }

    func clearLiquidGlassCard(
        cornerRadius: CGFloat = 30,
        blurIntensity: CGFloat = 0.30,
        tintOpacity: Double = 0.05,
        rimOpacity: Double = 0.90
    ) -> some View {
        modifier(
            ClearLiquidGlassModifier(
                shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                blurIntensity: blurIntensity,
                tintOpacity: tintOpacity,
                rimOpacity: rimOpacity,
                shadowRadius: 22
            )
        )
    }
}

// MARK: - Control Center–Style Clear Liquid Glass Pill Slider

struct LiquidGlassPillSlider: View {
    let title: String
    @Binding var value: Float
    var range: ClosedRange<Float> = 0...1

    private var normalizedProgress: CGFloat {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        let raw = (value - range.lowerBound) / span
        return CGFloat(min(1, max(0, raw)))
    }

    private var displayNumber: Int {
        Int((value * 100).rounded())
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let fillWidth = max(0, min(w, w * normalizedProgress))

            ZStack(alignment: .leading) {
                // Translucent empty glass track
                Capsule()
                    .fill(Color.white.opacity(0.14))
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.7)
                    )

                // Luminous white glass fill (like iOS Control Center brightness/volume bars)
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.95),
                                Color.white.opacity(0.84)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: fillWidth, height: h)
                    .clipShape(Capsule())

                // Light text (visible over clear/unfilled glass portion)
                rowLabels(color: .white, shadowOpacity: 0.35)

                // Dark text (masked strictly inside the bright white filled portion for crisp Apple contrast!)
                rowLabels(color: .black.opacity(0.82), shadowOpacity: 0.0)
                    .mask(alignment: .leading) {
                        Rectangle()
                            .frame(width: fillWidth, height: h)
                    }
            }
            .clipShape(Capsule())
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        let fraction = Float(min(1, max(0, gesture.location.x / max(1, w))))
                        let nextValue = range.lowerBound + fraction * (range.upperBound - range.lowerBound)
                        value = nextValue
                    }
            )
        }
        .frame(height: 32)
    }

    private func rowLabels(color: Color, shadowOpacity: Double) -> some View {
        HStack {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundColor(color)
                .shadow(color: .black.opacity(shadowOpacity), radius: 2, x: 0, y: 1)

            Spacer()

            Text("\(displayNumber)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundColor(color)
                .shadow(color: .black.opacity(shadowOpacity), radius: 2, x: 0, y: 1)
        }
        .padding(.horizontal, 14)
    }
}
