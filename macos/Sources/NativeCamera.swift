import AVFoundation
import Foundation

enum CameraError: LocalizedError, Equatable {
    case missingCamera
    case multipleCameras
    case unsupportedFormat(Int)
    case permission
    case unavailableInput
    case unavailableOutput
    case failedStart
    case disconnected
    case stopped
    case invalidBuffer

    var errorDescription: String? {
        switch self {
        case .missingCamera: "Connect the Mini2Plus V2 to this Mac."
        case .multipleCameras: "Connect one Mini2Plus V2 at a time."
        case .unsupportedFormat(let height): "The camera did not offer native 256×\(height) YUY2 video."
        case .permission: "Allow Heckmeck in System Settings › Privacy & Security › Camera."
        case .unavailableInput: "macOS could not add the Mini2Plus V2 input."
        case .unavailableOutput: "macOS could not add the native camera output."
        case .failedStart: "macOS could not start the thermal stream. Close other camera apps and retry."
        case .disconnected: "The Mini2Plus V2 was disconnected."
        case .stopped: "macOS stopped the thermal stream."
        case .invalidBuffer: "macOS delivered a buffer in an unexpected video format."
        }
    }
}

enum CameraAvailability {
    case disconnected
    case connected
    case multiple

    init(_ discovery: AVCaptureDevice.DiscoverySession) {
        switch NativeCamera.matchingDevices(in: discovery).count {
        case 0: self = .disconnected
        case 1: self = .connected
        default: self = .multiple
        }
    }
}

/// The owner configures, starts and stops the session on the same queue.
final class NativeCamera {
    static let width = 256
    static let stackedHeight = 344
    private static let pixelFormat = kCVPixelFormatType_422YpCbCr8_yuvs

    let device: AVCaptureDevice
    let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let format: AVCaptureDevice.Format
    private var locked = false

    static func discoverySession() -> AVCaptureDevice.DiscoverySession {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external], mediaType: .video, position: .unspecified
        )
    }

    static func matchingDevices(in discovery: AVCaptureDevice.DiscoverySession) -> [AVCaptureDevice] {
        discovery.devices.filter { device in
            guard device.isConnected else { return false }
            return device.uniqueID.lowercased().hasSuffix("2bdf0102")
                || (device.localizedName == "Camera"
                    && device.formats.contains { Self.matches($0, height: 196) }
                    && device.formats.contains { Self.matches($0, height: Self.stackedHeight) })
        }
    }

    init(height: Int) throws {
        let cameras = Self.matchingDevices(in: Self.discoverySession())
        guard let device = cameras.first else { throw CameraError.missingCamera }
        guard cameras.count == 1 else { throw CameraError.multipleCameras }
        guard let format = device.formats.first(where: { Self.matches($0, height: height) }) else {
            throw CameraError.unsupportedFormat(height)
        }
        self.device = device
        self.format = format
    }

    func start(delegate: AVCaptureVideoDataOutputSampleBufferDelegate, queue: DispatchQueue) throws {
        let input = try AVCaptureDeviceInput(device: device)
        output.videoSettings = [:]
        output.alwaysDiscardsLateVideoFrames = true

        do {
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            guard session.canAddInput(input) else { throw CameraError.unavailableInput }
            session.addInput(input)
            guard session.canAddOutput(output) else { throw CameraError.unavailableOutput }
            session.addOutput(output)
        }

        try device.lockForConfiguration()
        locked = true
        device.activeFormat = format
        session.startRunning()
        guard session.isRunning else { throw CameraError.failedStart }
        if device.activeFormat != format {
            device.activeFormat = format
        }
        output.setSampleBufferDelegate(delegate, queue: queue)
    }

    func stop() {
        output.setSampleBufferDelegate(nil, queue: nil)
        if session.isRunning { session.stopRunning() }
        if locked {
            device.unlockForConfiguration()
            locked = false
        }
    }

    static func pack(_ sample: CMSampleBuffer, height: Int) throws -> Data {
        let rowLength = width * 2
        guard let buffer = CMSampleBufferGetImageBuffer(sample),
              CVPixelBufferGetPixelFormatType(buffer) == pixelFormat,
              CVPixelBufferGetWidth(buffer) == width, CVPixelBufferGetHeight(buffer) == height,
              !CVPixelBufferIsPlanar(buffer),
              CVPixelBufferGetBytesPerRow(buffer) >= rowLength,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else {
            throw CameraError.invalidBuffer
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let start = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else {
            throw CameraError.invalidBuffer
        }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        if stride == rowLength {
            return Data(bytes: start, count: rowLength * height)
        }
        var packed = Data(capacity: rowLength * height)
        for row in 0..<height {
            packed.append(start.advanced(by: row * stride), count: rowLength)
        }
        return packed
    }

    private static func matches(_ format: AVCaptureDevice.Format, height: Int) -> Bool {
        let description = format.formatDescription
        let size = CMVideoFormatDescriptionGetDimensions(description)
        return size.width == width && size.height == height
            && CMFormatDescriptionGetMediaSubType(description) == pixelFormat
    }
}
