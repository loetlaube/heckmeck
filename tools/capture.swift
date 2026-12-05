import AVFoundation
import Foundation

private let frameCount = 16

private struct CaptureError: LocalizedError {
    let message: String
    var errorDescription: String? { message }

    init(_ message: String) { self.message = message }
}

private func fourCC(_ value: UInt32) -> String {
    let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
    return String(bytes: bytes, encoding: .ascii) ?? String(value)
}

private final class FrameCollector: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let ready = DispatchSemaphore(value: 0)
    private let height: Int
    private var bytes = Data()
    private var received = 0
    private(set) var result: Result<Data, any Error>?

    init(height: Int) {
        self.height = height
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard result == nil else { return }
        do {
            bytes.append(try NativeCamera.pack(sample, height: height))
        } catch {
            finish(.failure(error))
            return
        }
        received += 1
        if received == frameCount {
            finish(.success(bytes))
        }
    }

    private func finish(_ result: Result<Data, any Error>) {
        self.result = result
        ready.signal()
    }
}

private func capture() throws {
    let args = CommandLine.arguments
    guard args.count == 3, let height = Int(args[1]), [196, 344, 360].contains(height) else {
        throw CaptureError("Usage: \(args[0]) <196|344|360> <output.raw>")
    }

    let camera = try NativeCamera(height: height)

    if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
        let authorized = DispatchSemaphore(value: 0)
        AVCaptureDevice.requestAccess(for: .video) { _ in authorized.signal() }
        guard authorized.wait(timeout: .now() + 45) == .success else {
            throw CaptureError("Timed out waiting for camera permission.")
        }
    }
    guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
        throw CaptureError("Camera access is disabled. Check System Settings > Privacy & Security > Camera.")
    }

    let queue = DispatchQueue(label: "hikmicro.capture")
    let collector = FrameCollector(height: height)
    defer { camera.stop() }
    try camera.start(delegate: collector, queue: queue)
    let activeDescription = camera.device.activeFormat.formatDescription
    let activeSize = CMVideoFormatDescriptionGetDimensions(activeDescription)
    print("Active format \(activeSize.width)×\(activeSize.height) \(fourCC(CMFormatDescriptionGetMediaSubType(activeDescription)))")

    let completed = collector.ready.wait(timeout: .now() + 8)
    guard completed == .success, let result = queue.sync(execute: { collector.result }) else {
        throw CaptureError("Timed out waiting for \(frameCount) native frames at \(NativeCamera.width)×\(height).")
    }
    let bytes = try result.get()
    try bytes.write(to: URL(fileURLWithPath: args[2]), options: .withoutOverwriting)
    print("Wrote \(frameCount) packed \(NativeCamera.width)×\(height) YUY2 frames (\(bytes.count) bytes) to \(args[2])")
}

@main
private enum CaptureCommand {
    static func main() {
        do {
            try capture()
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }
}
