import CoreGraphics
import Foundation
import ImageIO
import LumenCore

final class WallpaperStore {
    enum ImportError: LocalizedError {
        case unreadableImage
        case jpegEncodingFailed

        var errorDescription: String? {
            switch self {
            case .unreadableImage: return L10n.wallpaperUnreadable
            case .jpegEncodingFailed: return L10n.wallpaperEncodingFailed
            }
        }
    }

    private let directory: URL
    private let fileManager = FileManager.default
    private let lock = NSLock()

    init(directory: URL) {
        self.directory = directory
    }

    func importImage(from sourceURL: URL, screenMaxPixelDimension: Int) throws -> String {
        lock.lock()
        defer { lock.unlock() }
        return try autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, sourceOptions),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0 else {
                throw ImportError.unreadableImage
            }

            let target = WallpaperSizing.targetMaxPixelSize(
                imageWidth: width, imageHeight: height, screenMaxPixelDimension: screenMaxPixelDimension
            )
            guard let image = thumbnail(from: source, maxPixelSize: target, cacheImmediately: false) else {
                throw ImportError.unreadableImage
            }

            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let uuid = UUID().uuidString.lowercased()
            let filename = "custom-\(uuid.prefix(8)).jpg"
            let destinationURL = directory.appendingPathComponent(filename)
            let temporaryURL = directory.appendingPathComponent(".\(uuid).tmp")
            defer { try? fileManager.removeItem(at: temporaryURL) }
            guard let destination = CGImageDestinationCreateWithURL(
                temporaryURL as CFURL, "public.jpeg" as CFString, 1, nil
            ) else {
                throw ImportError.jpegEncodingFailed
            }

            CGImageDestinationAddImage(destination, image, [
                kCGImageDestinationLossyCompressionQuality: 0.85
            ] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else {
                throw ImportError.jpegEncodingFailed
            }

            let previous = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            try fileManager.moveItem(at: temporaryURL, to: destinationURL)
            for url in previous where url != destinationURL && isWallpaperFilename(url.lastPathComponent) {
                removeFile(at: url)
            }
            return filename
        }
    }

    func loadCGImage(filename: String?, maxPixelSize: Int) -> CGImage? {
        guard let url = wallpaperURL(filename), maxPixelSize > 0 else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
            return thumbnail(from: source, maxPixelSize: maxPixelSize)
        }
    }

    func removeImage(filename: String?) {
        guard let url = wallpaperURL(filename) else { return }
        lock.lock()
        defer { lock.unlock() }
        removeFile(at: url)
    }

    private var sourceOptions: CFDictionary {
        [kCGImageSourceShouldCache: false] as CFDictionary
    }

    private func thumbnail(from source: CGImageSource, maxPixelSize: Int, cacheImmediately: Bool = true) -> CGImage? {
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: cacheImmediately,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ] as CFDictionary),
        CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
        max(image.width, image.height) <= maxPixelSize else { return nil }
        return image
    }

    private func wallpaperURL(_ filename: String?) -> URL? {
        guard let filename = filename, isWallpaperFilename(filename) else { return nil }
        return directory.appendingPathComponent(filename)
    }

    private func isWallpaperFilename(_ filename: String) -> Bool {
        filename.hasPrefix("custom-") && filename.hasSuffix(".jpg") && !filename.contains("/")
    }

    private func removeFile(at url: URL) {
        do {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return }
            try fileManager.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
            return
        } catch {
            NSLog("LumenRest: cannot remove wallpaper: %@", error.localizedDescription)
        }
    }
}
