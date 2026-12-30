import CHikmicro
import CoreGraphics
import Foundation

@main
struct RecordingCheck {
    static func main() throws {
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let recording = try Recording(url: url)
        precondition(recording.frameCount == 2)

        let bytes = try Data(contentsOf: url)
        for index in 0..<recording.frameCount {
            let valid = bytes.withUnsafeBytes { input in
                let start = input.bindMemory(to: UInt8.self).baseAddress?.advanced(by: index * RenderedFrame.frameBytes)
                return hikmicro_check_live_frame(start, RenderedFrame.frameBytes)
            }
            precondition(valid, "Captured frame \(index) failed the live buffer check.")
        }

        let gray = try recording.render(at: 0, palette: .gray)
        let iron = try recording.render(at: 1, palette: .iron)
        check(gray, firstPixel: [211, 211, 211], hot: 22.171875, cold: 16.921875, firstTemperature: 20.296875)
        check(iron, firstPixel: [254, 154, 42], hot: 21.203125, cold: 15.8125, firstTemperature: 18.947265625)

        var damaged = Data(bytes.prefix(RenderedFrame.frameBytes))
        damaged.replaceSubrange(0..<512, with: repeatElement(UInt8(0xff), count: 512))
        let damagedFrame = try RenderedFrame.render(damaged, palette: .gray)
        precondition(damagedFrame.estimatedCelsius(x: 0, y: 1) == nil)
        print("Heckmeck recording test passed for both frames and palettes.")
    }

    private static func check(_ frame: RenderedFrame, firstPixel: [UInt8], hot: Double, cold: Double,
                              firstTemperature: Double) {
        precondition(frame.image.width == 256 && frame.image.height == 192)
        guard let data = frame.image.dataProvider?.data, let summary = frame.summary else {
            preconditionFailure("The frame must have RGB pixels and a temperature summary.")
        }
        precondition(Array((data as Data).prefix(3)) == firstPixel)
        precondition(summary.hot.celsius == hot && summary.cold.celsius == cold)
        precondition(frame.estimatedCelsius(x: 0, y: 0) == firstTemperature)
        precondition(frame.estimatedCelsius(x: -1, y: 0) == nil)
        precondition(frame.estimatedCelsius(x: RenderedFrame.width, y: 0) == nil)

        for rotation in [ImageRotation.upright, .right, .upsideDown, .left] {
            let center = CGPoint(x: CGFloat(summary.hot.x) + 0.5, y: CGFloat(summary.hot.y) + 0.5)
            let rotated = center.applying(rotation.transform(mirrored: false))
            let reflected = center.applying(rotation.transform(mirrored: true))
            precondition(reflected == CGPoint(x: rotation.size.width - rotated.x, y: rotated.y),
                         "Mirroring must flip left and right in the displayed image.")
            for mirrored in [false, true] {
                let displayed = center.applying(rotation.transform(mirrored: mirrored))
                guard let pixel = rotation.sourcePixel(at: displayed, mirrored: mirrored) else {
                    preconditionFailure("The rotated pixel must be inside the preview.")
                }
                precondition(pixel.x == Int(summary.hot.x) && pixel.y == Int(summary.hot.y))
                precondition(frame.estimatedCelsius(x: pixel.x, y: pixel.y) == hot)
                precondition(rotation.sourcePixel(at: .zero, mirrored: mirrored) != nil)
                precondition(rotation.sourcePixel(at: CGPoint(x: rotation.size.width, y: 0), mirrored: mirrored) == nil)
            }
        }
    }
}
