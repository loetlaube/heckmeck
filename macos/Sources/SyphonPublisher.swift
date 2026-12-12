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
    private let landscape: Surface
    private let portrait: Surface
    private let scaledLandscape: Surface
    private let scaledPortrait: Surface
    #endif

    init() throws {
        #if canImport(CSyphon)
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { throw SyphonError.metalUnavailable }
        landscape = try Surface(device: device, size: ImageRotation.upright.size)
        portrait = try Surface(device: device, size: ImageRotation.right.size)
        scaledLandscape = try Surface(device: device, size: ImageRotation.upright.size, magnification: 4)
        scaledPortrait = try Surface(device: device, size: ImageRotation.right.size, magnification: 4)
        guard let server = SyphonMetalServer(name: Self.name, device: device, options: nil) else {
            throw SyphonError.couldNotStart
        }
        self.server = server
        self.queue = queue
        #else
        throw SyphonError.frameworkUnavailable
        #endif
    }

    func publish(_ image: CGImage, rotation: ImageRotation, mirrored: Bool,
                 highResolution: Bool, temperatureScale: TemperatureScale?) {
        #if canImport(CSyphon)
        let surface = surface(for: rotation, highResolution: highResolution)
        // Skip frames while the GPU is still reading this upload texture.
        if let status = surface.lastUpload?.status, status != .completed && status != .error { return }
        guard let command = queue.makeCommandBuffer() else { return }
        let source = ImageRotation.sourceSize
        let bitmap = surface.bitmap
        bitmap.saveGState()
        bitmap.scaleBy(x: surface.magnification, y: surface.magnification)
        bitmap.saveGState()
        bitmap.setBlendMode(.copy)
        bitmap.interpolationQuality = .none
        bitmap.concatenate(rotation.transform(mirrored: mirrored))
        // OBS reads the last row first. Draw in its upper-left image coordinates.
        bitmap.translateBy(x: 0, y: source.height)
        bitmap.scaleBy(x: 1, y: -1)
        bitmap.draw(image, in: CGRect(origin: .zero, size: source))
        bitmap.restoreGState()
        temperatureScale?.draw(in: bitmap, size: rotation.size)
        bitmap.restoreGState()
        surface.upload(to: surface.texture)
        send(surface.texture, bounds: surface.bounds, on: command)
        surface.lastUpload = command
        #endif
    }

    func publishIdleFrame(rotation: ImageRotation, highResolution: Bool) {
        #if canImport(CSyphon)
        guard let command = queue.makeCommandBuffer() else { return }
        let surface = surface(for: rotation, highResolution: highResolution)
        send(surface.idleTexture, bounds: surface.bounds, on: command)
        #endif
    }

    #if canImport(CSyphon)
    private func surface(for rotation: ImageRotation, highResolution: Bool) -> Surface {
        if highResolution {
            return rotation.swapsDimensions ? scaledPortrait : scaledLandscape
        }
        return rotation.swapsDimensions ? portrait : landscape
    }

    private func send(_ texture: any MTLTexture, bounds: CGRect, on command: any MTLCommandBuffer) {
        server.publish(texture, on: command, region: bounds, flipped: false)
        command.commit()
    }

    private final class Surface {
        let texture: any MTLTexture
        let idleTexture: any MTLTexture
        let bitmap: CGContext
        let bounds: CGRect
        let magnification: CGFloat
        var lastUpload: (any MTLCommandBuffer)?

        init(device: any MTLDevice, size: CGSize, magnification: CGFloat = 1) throws {
            let width = Int(size.width * magnification)
            let height = Int(size.height * magnification)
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
                                         bitmapInfo: format) else { throw SyphonError.couldNotStart }
            self.texture = texture
            self.idleTexture = idleTexture
            self.bitmap = bitmap
            self.bounds = CGRect(x: 0, y: 0, width: width, height: height)
            self.magnification = magnification
            bitmap.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            bitmap.fill(bounds)
            upload(to: idleTexture)
        }

        func upload(to texture: any MTLTexture) {
            guard let bytes = bitmap.data else { return }
            let region = MTLRegionMake2D(0, 0, texture.width, texture.height)
            texture.replace(region: region, mipmapLevel: 0, withBytes: bytes, bytesPerRow: bitmap.bytesPerRow)
        }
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
