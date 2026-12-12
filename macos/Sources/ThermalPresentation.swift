import CoreGraphics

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
        return CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: source.width, ty: 0)
            .concatenating(rotation)
    }
}
