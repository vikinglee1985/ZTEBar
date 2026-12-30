import AppKit
import SwiftUI

/// Renders crisp native 5-bar cellular signal icons matching ZTE's 0...5 signal scale
/// (avoiding Apple's 4-bar `cellularbars` SF Symbol where 4/5 and 5/5 both appear full).
public enum SignalIconRenderer {
    public static let maxBars = 5

    public static func clampedBars(_ bars: Int) -> Int {
        min(maxBars, max(0, bars))
    }

    /// Generates a vector-sharp macOS template NSImage for `NSStatusBarButton`.
    public static func menuBarImage(bars: Int) -> NSImage {
        let activeCount = clampedBars(bars)
        let size = NSSize(width: 18, height: 12)
        let image = NSImage(size: size, flipped: false) { _ in
            let barWidth: CGFloat = 2.2
            let spacing: CGFloat = 1.5
            let heights: [CGFloat] = [3.2, 5.1, 7.0, 9.0, 11.0]
            let totalWidth = CGFloat(heights.count) * barWidth + CGFloat(heights.count - 1) * spacing
            let startX = (size.width - totalWidth) / 2.0
            let baseY: CGFloat = 0.5

            for (index, height) in heights.enumerated() {
                let x = startX + CGFloat(index) * (barWidth + spacing)
                let rect = NSRect(x: x, y: baseY, width: barWidth, height: height)
                let path = NSBezierPath(roundedRect: rect, xRadius: barWidth / 2.0, yRadius: barWidth / 2.0)
                let alpha: CGFloat = index < activeCount ? 1.0 : 0.26
                NSColor.black.withAlphaComponent(alpha).setFill()
                path.fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Signal \(activeCount) of \(maxBars)"
        return image
    }
}

/// Crisp 5-bar SwiftUI cellular signal meter for Popover & SwiftUI views.
public struct SignalBarsView: View {
    public let bars: Int
    public let barWidth: CGFloat
    public let spacing: CGFloat
    public let maxHeight: CGFloat

    public init(
        bars: Int,
        barWidth: CGFloat = 2.5,
        spacing: CGFloat = 1.6,
        maxHeight: CGFloat = 12
    ) {
        self.bars = bars
        self.barWidth = barWidth
        self.spacing = spacing
        self.maxHeight = maxHeight
    }

    public var body: some View {
        let activeCount = SignalIconRenderer.clampedBars(bars)
        let fractions: [CGFloat] = [0.28, 0.45, 0.63, 0.81, 1.0]

        HStack(alignment: .bottom, spacing: spacing) {
            ForEach(0..<fractions.count, id: \.self) { index in
                RoundedRectangle(cornerRadius: barWidth / 2.0, style: .continuous)
                    .frame(width: barWidth, height: max(2.5, maxHeight * fractions[index]))
                    .opacity(index < activeCount ? 1.0 : 0.25)
            }
        }
        .frame(height: maxHeight, alignment: .bottom)
        .accessibilityLabel("信号 \(activeCount) / \(SignalIconRenderer.maxBars) 格")
    }
}
