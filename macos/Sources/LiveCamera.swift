import AVFoundation
import CHikmicro
import Foundation

/// Session state lives on `sessionQueue`, and buffer state lives on `frameQueue`.
final class LiveCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    struct Sample: Sendable {
        let frame: Data?
        let accepted: Int
        let skipped: Int
        let lastFrameTime: Date?
    }

    typealias Stream = AsyncThrowingStream<Sample, any Error>

    // A restart waits for the previous capture to release the device.
    private static let sessionQueue = DispatchQueue(label: "local.heckmeck.session", qos: .userInitiated)

    let frames: Stream
    private let continuation: Stream.Continuation
    private let frameQueue = DispatchQueue(label: "local.heckmeck.frames", qos: .userInitiated)
    private var native: NativeCamera?
    private var observers: [any NSObjectProtocol] = []
    private var finished = false
    private var latest: Data?
    private var lastFrameTime: Date?
    private var accepted = 0
    private var skipped = 0

    override init() {
        (frames, continuation) = Stream.makeStream(bufferingPolicy: .bufferingNewest(1))
        super.init()
        continuation.onTermination = { [weak self] _ in self?.stop() }
    }

    func start() {
        Self.sessionQueue.async {
            guard !self.finished, self.native == nil else { return }
            do {
                self.native = try NativeCamera(height: NativeCamera.stackedHeight)
                self.authorize()
            } catch {
                self.finish(throwing: error)
            }
        }
    }

    func stop() {
        Self.sessionQueue.async { self.finish() }
    }

    private func authorize() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            startSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                LiveCamera.sessionQueue.async { [weak self] in
                    guard let self, !self.finished else { return }
                    if granted { self.startSession() } else { self.finish(throwing: CameraError.permission) }
                }
            }
        default:
            finish(throwing: CameraError.permission)
        }
    }

    private func startSession() {
        guard let native else { return }
        watch(AVCaptureDevice.wasDisconnectedNotification, object: native.device, error: .disconnected)
        watch(AVCaptureSession.runtimeErrorNotification, object: native.session, error: .failedStart)
        watch(AVCaptureSession.didStopRunningNotification, object: native.session, error: .stopped)
        do {
            try native.start(delegate: self, queue: frameQueue)
        } catch {
            finish(throwing: error)
        }
    }

    private func watch(_ name: Notification.Name, object: AnyObject, error: CameraError) {
        let observer = NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) {
            [weak self] _ in
            LiveCamera.sessionQueue.async { [weak self] in self?.finish(throwing: error) }
        }
        observers.append(observer)
    }

    private func finish(throwing error: (any Error)? = nil) {
        guard !finished else { return }
        finished = true
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        native?.stop()
        native = nil
        continuation.finish(throwing: error)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        if let frame = try? NativeCamera.pack(sample, height: NativeCamera.stackedHeight),
           frame.withUnsafeBytes({ hikmicro_check_live_frame($0.bindMemory(to: UInt8.self).baseAddress, $0.count) }) {
            latest = frame
            accepted += 1
            lastFrameTime = .now
        } else {
            skipped += 1
        }
        publish()
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        skipped += 1
        publish()
    }

    private func publish() {
        continuation.yield(Sample(frame: latest, accepted: accepted, skipped: skipped, lastFrameTime: lastFrameTime))
    }
}
