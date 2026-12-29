import AppKit
import SwiftUI

// MARK: - Layout Constants

enum LayoutConstants {
    static let barItemSpacing: CGFloat = 8
    static let sectionSpacing: CGFloat = 12
    static let hotwordsPickerMaxWidth: CGFloat = 160
    static let messageLineLimit: Int = 6
    static let editorBorderCornerRadius: CGFloat = 8
    static let magicBorderCornerRadius: CGFloat = 16
    static let magicBorderGlowLineWidth: CGFloat = 30
    static let magicBorderGlowOpacity: Double = 0.5
    static let magicBorderBlurRadius: Double = 6
    static let magicBorderExtraPadding: CGFloat = 10
    static let magicBorderRotationDuration: Double = 20.0
    static let settingsSliderMaxWidth: CGFloat = 180
    static let fontPointSizeMin: Int = 8
    static let fontPointSizeMax: Int = 72
    static let enhancementHighlightOpacity: Double = 0.4
    static let enhancementReviewSheetWidth: CGFloat = 520
    static let enhancementReviewTextMinHeight: CGFloat = 220
    static let heatmapCellSize: CGFloat = 12
    static let heatmapCellCornerRadius: CGFloat = 2
    static let heatmapDaySpacing: CGFloat = 3
    static let heatmapWeekSpacing: CGFloat = 3
    static let heatmapMonthAxisHeight: CGFloat = 14
    /// 热力图活跃格绿色（格子/图例共用，避免字面量重复散落）
    static let heatmapActiveGreen = Color(red: 0.18, green: 0.55, blue: 0.30)
}

private struct PointingHandCursorModifier: ViewModifier {
    @State private var didPush: Bool = false

    func body(content: Content) -> some View {
        content
            .onHover { hovering in
                if hovering {
                    if !didPush {
                        NSCursor.pointingHand.push()
                        didPush = true
                    }
                } else if didPush {
                    NSCursor.pop()
                    didPush = false
                }
            }
            .onDisappear {
                if didPush {
                    NSCursor.pop()
                    didPush = false
                }
            }
    }
}

extension View {
    func pointingHandCursor() -> some View {
        modifier(PointingHandCursorModifier())
    }
}

// MARK: - Status Indicator Symbol

struct StatusIndicatorSymbol: View {
    let systemName: String
    let color: Color
    let isPulsing: Bool

    @State private var pulseOn: Bool = false

    var body: some View {
        Image(systemName: systemName)
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(color)
            .scaleEffect(isPulsing && pulseOn ? 1.1 : 1.0)
            .opacity(isPulsing && pulseOn ? 0.7 : 1.0)
            .onAppear {
                updatePulseAnimation(isEnabled: isPulsing)
            }
            .onChange(of: isPulsing) { _, newValue in
                updatePulseAnimation(isEnabled: newValue)
            }
    }

    private func updatePulseAnimation(isEnabled: Bool) {
        guard isEnabled else {
            pulseOn = false
            return
        }
        withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) {
            pulseOn = true
        }
    }
}

// MARK: - Magic Glow Border Frame

struct MagicGlowBorderFrame: NSViewRepresentable {
    func makeNSView(context: Context) -> MagicBorderView {
        MagicBorderView()
    }

    func updateNSView(_ nsView: MagicBorderView, context: Context) {}
}

final class MagicBorderView: NSView {
    private let blurContainer = CALayer()
    private let glowContainer = CALayer()
    private let glowGradient = CAGradientLayer()
    private let glowMask = CAShapeLayer()

    private static let gradientColors: [CGColor] = [
        NSColor.controlAccentColor.cgColor,
        NSColor.systemPink.cgColor,
        NSColor.systemPurple.cgColor,
        NSColor.systemIndigo.cgColor,
        NSColor.systemBlue.cgColor,
        NSColor.systemTeal.cgColor,
        NSColor.systemGreen.cgColor,
        NSColor.systemOrange.cgColor,
        NSColor.systemRed.cgColor,
        NSColor.controlAccentColor.cgColor,
    ]

    override init(frame: NSRect) {
        super.init(frame: frame)
        setupLayers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupLayers()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func setupLayers() {
        wantsLayer = true

        let rotation = CABasicAnimation(keyPath: "transform.rotation.z")
        rotation.fromValue = 0
        rotation.toValue = CGFloat.pi * 2
        rotation.duration = LayoutConstants.magicBorderRotationDuration
        rotation.repeatCount = .infinity
        rotation.isRemovedOnCompletion = false

        // CIFilter blur → GPU 柔化，stroke 中心最亮，边缘自然渐隐
        let blurFilter = CIFilter(name: "CIGaussianBlur")!
        blurFilter.setValue(LayoutConstants.magicBorderBlurRadius, forKey: kCIInputRadiusKey)

        glowGradient.type = .conic
        glowGradient.colors = Self.gradientColors
        glowGradient.startPoint = CGPoint(x: 0.5, y: 0.5)
        glowGradient.endPoint = CGPoint(x: 1.0, y: 0.5)
        glowGradient.add(rotation, forKey: "rotation")

        glowMask.fillColor = nil
        glowMask.strokeColor = NSColor.white.cgColor
        glowMask.lineWidth = LayoutConstants.magicBorderGlowLineWidth

        glowContainer.mask = glowMask
        glowContainer.addSublayer(glowGradient)
        glowContainer.opacity = Float(LayoutConstants.magicBorderGlowOpacity)

        blurContainer.filters = [blurFilter]
        blurContainer.addSublayer(glowContainer)

        layer?.addSublayer(blurContainer)
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0, bounds.height > 0 else { return }

        // 描边中心在距外边缘 1pt → 最亮点紧贴外边缘
        let pathInset: CGFloat = 1
        let rect = bounds.insetBy(dx: pathInset, dy: pathInset)
        let path = CGPath(
            roundedRect: rect,
            cornerWidth: LayoutConstants.magicBorderCornerRadius,
            cornerHeight: LayoutConstants.magicBorderCornerRadius,
            transform: nil
        )

        glowMask.path = path

        // gradient 层扩大到对角线尺寸，旋转时覆盖整个窗口
        let diagonal = sqrt(pow(bounds.width, 2) + pow(bounds.height, 2))
        let gradientFrame = CGRect(
            x: (bounds.width - diagonal) / 2,
            y: (bounds.height - diagonal) / 2,
            width: diagonal,
            height: diagonal
        )

        blurContainer.frame = bounds
        glowContainer.frame = bounds
        glowGradient.frame = gradientFrame
    }
}
