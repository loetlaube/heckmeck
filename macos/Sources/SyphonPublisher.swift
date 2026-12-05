import CoreGraphics
import Foundation

#if canImport(CSyphon)
import CSyphon
import Metal
#endif

@MainActor
final class SyphonPublisher {
    static let name = "Heckmeck Thermal"

    static var isAvailable: Bool {
        #if canImport(CSyphon)
        true
        #else
        false
        #endif
    }

    #if canImport(CSyphon)
    private let server: SyphonMetalServer
    private let queue: any MTLCommandQueue
    private let texture: any MTLTexture
    private let idleTexture: any MTLTexture
    private let bitmap: CGContext
    private let bounds: CGRect
    private var lastCommand: (any MTLCommandBuffer)?
    #endif

    init(width: Int, height: Int) throws {
        #if canImport(CSyphon)
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { throw SyphonError.metalUnavailable }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width,
                                                                 height: height, mipmapped: false)
        #if arch(x86_64)
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        #else
        descriptor.storageMode = .shared
        #endif
        descriptor.usage = .shaderRead
        let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let texture = device.makeTexture(descriptor: descriptor),
              let idleTexture = device.makeTexture(descriptor: descriptor),
              let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: format),
              let server = SyphonMetalServer(name: Self.name, device: device, options: nil)
        else { throw SyphonError.couldNotStart }
        self.server = server
        self.queue = queue
        self.texture = texture
        self.idleTexture = idleTexture
        self.bitmap = bitmap
        self.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        bitmap.setBlendMode(.copy)
        bitmap.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        bitmap.fill(bounds)
        upload(to: idleTexture)
        #else
        throw SyphonError.frameworkUnavailable
        #endif
    }

    func publish(_ image: CGImage, mirrored: Bool) {
        #if canImport(CSyphon)
        // The GPU may still be reading the texture. Skip this frame instead of blocking the preview.
        if let lastCommand, lastCommand.status != .completed && lastCommand.status != .error { return }
        guard let command = queue.makeCommandBuffer() else { return }
        bitmap.saveGState()
        // OBS's Syphon source samples the bottom row of the texture at the top of the image.
        bitmap.translateBy(x: 0, y: bounds.height)
        bitmap.scaleBy(x: 1, y: -1)
        if mirrored {
            bitmap.translateBy(x: bounds.width, y: 0)
            bitmap.scaleBy(x: -1, y: 1)
        }
        bitmap.draw(image, in: bounds)
        bitmap.restoreGState()
        upload(to: texture)
        send(texture, on: command)
        #endif
    }

    func publishIdleFrame() {
        #if canImport(CSyphon)
        guard let command = queue.makeCommandBuffer() else { return }
        send(idleTexture, on: command)
        #endif
    }

    #if canImport(CSyphon)
    private func upload(to texture: any MTLTexture) {
        guard let bytes = bitmap.data else { return }
        let region = MTLRegionMake2D(0, 0, texture.width, texture.height)
        texture.replace(region: region, mipmapLevel: 0, withBytes: bytes, bytesPerRow: bitmap.bytesPerRow)
    }

    private func send(_ texture: any MTLTexture, on command: any MTLCommandBuffer) {
        server.publish(texture, on: command, region: bounds, flipped: false)
        command.commit()
        lastCommand = command
    }
    #endif
}

private enum SyphonError: LocalizedError {
    case frameworkUnavailable
    case metalUnavailable
    case couldNotStart

    var errorDescription: String? {
        switch self {
        case .frameworkUnavailable: "Install OBS Studio and rebuild Heckmeck to enable Syphon."
        case .metalUnavailable: "Metal is unavailable on this Mac."
        case .couldNotStart: "The Syphon server could not start."
        }
    }
}
