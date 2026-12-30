import CHikmicro
import CoreGraphics
import CoreText
import Foundation

enum ImageRotation: Int {
    case upright, right, upsideDown, left

    static let sourceSize = CGSize(width: RenderedFrame.width, height: RenderedFrame.height)

    var next: Self {
        switch self {
        case .upright: .right
        case .right: .upsideDown
        case .upsideDown: .left
        case .left: .upright
        }
    }

    var swapsDimensions: Bool { self == .right || self == .left }

    var size: CGSize {
        let source = Self.sourceSize
        return swapsDimensions ? CGSize(width: source.height, height: source.width) : source
    }

    // Image coordinates start at the upper-left corner, including in Syphon's output.
    func transform(mirrored: Bool) -> CGAffineTransform {
        let source = Self.sourceSize
        let rotation: CGAffineTransform
        switch self {
        case .upright: rotation = .identity
        case .right: rotation = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: source.height, ty: 0)
        case .upsideDown: rotation = CGAffineTransform(a: -1, b: 0, c: 0, d: -1,
                                                       tx: source.width, ty: source.height)
        case .left: rotation = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: source.width)
        }
        guard mirrored else { return rotation }
        let mirror = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: size.width, ty: 0)
        return rotation.concatenating(mirror)
    }

    func sourcePixel(at point: CGPoint, mirrored: Bool) -> (x: Int, y: Int)? {
        guard (0..<size.width).contains(point.x), (0..<size.height).contains(point.y) else { return nil }
        // Map the displayed pixel's center so flipped edges still select the correct pixel.
        let center = CGPoint(x: floor(point.x) + 0.5, y: floor(point.y) + 0.5)
        let source = center.applying(transform(mirrored: mirrored).inverted())
        return (Int(source.x), Int(source.y))
    }
}

struct TemperatureScale {
    private static let paletteImages = Dictionary(uniqueKeysWithValues:
        PreviewPalette.allCases.compactMap { palette in
            paletteImage(palette).map { (palette, $0) }
        }
    )
    private let colors: CGImage
    private let minimum: String
    private let maximum: String

    init?(summary: HikmicroSummary?, palette: PreviewPalette) {
        guard let summary, let colors = Self.paletteImages[palette] else { return nil }
        self.colors = colors
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(1))
        minimum = summary.cold.celsius.formatted(format)
        maximum = summary.hot.celsius.formatted(format)
    }

    var accessibilityLabel: String { "Approximate color scale, \(minimum) to \(maximum) degrees Celsius" }

    // Draws the scale upright in image coordinates, with positive y pointing down.
    func draw(in context: CGContext, size: CGSize) {
        let panel = CGRect(x: size.width - 132, y: size.height - 34, width: 126, height: 28)
        let ramp = CGRect(x: panel.minX + 5, y: panel.minY + 5, width: panel.width - 10, height: 6)
        context.saveGState()
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 0.8)
        context.addPath(CGPath(roundedRect: panel, cornerWidth: 4, cornerHeight: 4, transform: nil))
        context.fillPath()
        context.interpolationQuality = .none
        context.draw(colors, in: ramp)
        context.setStrokeColor(gray: 1, alpha: 0.45)
        context.setLineWidth(0.5)
        context.stroke(ramp)
        let font = CTFontCreateWithName("Menlo" as CFString, 9, nil)
        drawLabel(minimum, font: font, in: context, x: ramp.minX, y: panel.minY + 22)
        drawLabel("≈ °C", font: font, in: context, x: ramp.midX, y: panel.minY + 22, alignment: 0.5)
        drawLabel(maximum, font: font, in: context, x: ramp.maxX, y: panel.minY + 22, alignment: 1)
        context.restoreGState()
    }

    private func drawLabel(_ text: String, font: CTFont, in context: CGContext, x: CGFloat, y: CGFloat,
                           alignment: CGFloat = 0) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
        ]))
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        context.saveGState()
        context.translateBy(x: x - alignment * width, y: y)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        context.textPosition = .zero
        CTLineDraw(line, context)
        context.restoreGState()
    }

    private static func paletteImage(_ palette: PreviewPalette) -> CGImage? {
        var rgb = Data(count: 256 * 3)
        let status = rgb.withUnsafeMutableBytes { output in
            hikmicro_render_palette(palette.code, output.bindMemory(to: UInt8.self).baseAddress, output.count)
        }
        guard Int(status) == HIKMICRO_OK, let provider = CGDataProvider(data: rgb as CFData) else { return nil }
        return CGImage(width: 256, height: 1, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: 256 * 3,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
