import CHikmicro
import CoreGraphics
import Foundation

extension HikmicroPoint {
    var celsius: Double { Double(code) / 64 - 50 }
}

enum PreviewPalette: String, CaseIterable {
    case iron = "Iron"
    case gray = "Gray"

    var code: UInt32 {
        switch self {
        case .iron: UInt32(HIKMICRO_PALETTE_IRON)
        case .gray: UInt32(HIKMICRO_PALETTE_GRAY)
        }
    }
}

struct RenderedFrame {
    static let frameBytes = Int(HIKMICRO_FRAME_BYTES)
    static let width = Int(HIKMICRO_PREVIEW_WIDTH)
    static let height = Int(HIKMICRO_PREVIEW_HEIGHT)

    let image: CGImage
    let summary: HikmicroSummary?
    private let bytes: Data
    private let offset: Int

    func estimatedCelsius(x: Int, y: Int) -> Double? {
        let code = bytes.withUnsafeBytes { input in
            hikmicro_estimate_temperature_code(
                input.bindMemory(to: UInt8.self).baseAddress?.advanced(by: offset), Self.frameBytes, x, y
            )
        }
        return code.isFinite ? code / 64 - 50 : nil
    }

    static func render(_ bytes: Data, offset: Int = 0, palette: PreviewPalette) throws -> RenderedFrame {
        guard offset >= 0, offset <= bytes.count - frameBytes else { throw RecordingError.invalidLength }
        let rowBytes = Self.width * 3
        var rgb = Data(count: rowBytes * Self.height)
        var summary = HikmicroSummary()
        let status = bytes.withUnsafeBytes { input in
            rgb.withUnsafeMutableBytes { output in
                hikmicro_render_frame(
                    input.bindMemory(to: UInt8.self).baseAddress?.advanced(by: offset),
                    Self.frameBytes, palette.code, output.bindMemory(to: UInt8.self).baseAddress,
                    output.count, &summary
                )
            }
        }
        guard Int(status) == HIKMICRO_OK else { throw RecordingError.decoder(Int(status)) }
        guard let provider = CGDataProvider(data: rgb as CFData),
              let image = CGImage(
                width: Self.width, height: Self.height, bitsPerComponent: 8, bitsPerPixel: 24,
                bytesPerRow: rowBytes, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else { throw RecordingError.image }
        return RenderedFrame(image: image, summary: summary.available != 0 ? summary : nil, bytes: bytes, offset: offset)
    }
}

struct Recording {
    let name: String
    let frameCount: Int
    private let bytes: Data

    init(url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
        guard !bytes.isEmpty, bytes.count.isMultiple(of: RenderedFrame.frameBytes) else {
            throw RecordingError.invalidLength
        }
        self.name = url.lastPathComponent
        self.frameCount = bytes.count / RenderedFrame.frameBytes
        self.bytes = bytes
    }

    func render(at index: Int, palette: PreviewPalette) throws -> RenderedFrame {
        guard (0..<frameCount).contains(index) else { throw RecordingError.invalidIndex }
        return try RenderedFrame.render(bytes, offset: index * RenderedFrame.frameBytes, palette: palette)
    }
}

private enum RecordingError: LocalizedError {
    case invalidLength
    case invalidIndex
    case decoder(Int)
    case image

    var errorDescription: String? {
        switch self {
        case .invalidLength:
            "Choose a recording containing whole 176,128-byte Mini2Plus V2 frames."
        case .invalidIndex:
            "The frame index is outside the recording."
        case .decoder(HIKMICRO_MISSING_DEVICE_MARKER):
            "The device metadata marker is missing."
        case .decoder(HIKMICRO_MISSING_SUMMARY_MARKER):
            "The thermal summary marker is missing."
        case .decoder:
            "The decoder could not read this frame."
        case .image:
            "Could not display the decoded pixels."
        }
    }
}
