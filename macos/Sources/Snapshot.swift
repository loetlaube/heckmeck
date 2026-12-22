import CoreGraphics
import Foundation
import ImageIO
import Photos
import UniformTypeIdentifiers

enum Snapshot {
    static func save(_ image: CGImage, takenAt: Date) async throws {
        let png = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else {
            throw SaveError.encoding
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw SaveError.encoding }
        let data = png as Data

        var access = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if access == .notDetermined {
            access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        }
        guard access == .authorized else { throw SaveError.permission }

        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.creationDate = takenAt
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = "Heckmeck Snapshot.png"
            request.addResource(with: .photo, data: data, options: options)
        }
    }

    enum SaveError: LocalizedError {
        case encoding
        case permission

        var errorDescription: String? {
            switch self {
            case .encoding: "Heckmeck couldn’t create the snapshot image."
            case .permission: "Allow Heckmeck to add photos in System Settings › Privacy & Security › Photos."
            }
        }
    }
}
