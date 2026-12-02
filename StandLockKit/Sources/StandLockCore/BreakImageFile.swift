import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Reading and writing break screen images. Everything here reads files and decodes, so it runs
/// off the main thread and never in the break path: a break only reads an image already decoded.
public enum BreakImageFile {
    public struct Limits: Sendable {
        public var maxCount: Int
        public var maxBytes: Int
        public var maxPixels: Int
        public var maxSide: Int

        public init(maxCount: Int, maxBytes: Int, maxPixels: Int, maxSide: Int) {
            self.maxCount = maxCount
            self.maxBytes = maxBytes
            self.maxPixels = maxPixels
            self.maxSide = maxSide
        }

        public static let standard = Limits(
            maxCount: BreakSafety.maximumBreakImageCount,
            maxBytes: BreakSafety.maximumBreakImageSourceBytes,
            maxPixels: BreakSafety.maximumBreakImageSourcePixels,
            maxSide: BreakSafety.breakImageMaxSide
        )
    }

    /// Why a picked file was not added. The order is the order of the checks.
    public enum Refusal: Int, Error, Sendable, Comparable {
        case notImage, tooLarge, tooManyPixels, unreadable, notSaved, listFull

        public static func < (lhs: Refusal, rhs: Refusal) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public struct ImportSummary: Sendable, Equatable {
        public var added: [String] = []
        public var refused: [Refusal: Int] = [:]

        public init() {}

        public var refusedCount: Int { refused.values.reduce(0, +) }
    }

    /// The files a pick stands for: picked files as they are, and the files directly inside a
    /// picked folder. Subfolders, hidden files and symlinks inside a folder are left out.
    public static func files(in picked: [URL]) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        return picked.flatMap { url -> [URL] in
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isDirectory == true, values?.isSymbolicLink != true else { return [url] }
            let contents = (try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: keys + [.isRegularFileKey], options: [.skipsHiddenFiles]
            )) ?? []
            return contents
                .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }
    }

    /// Adds each file as a new copy, stopping at the first failed check for that file. A file
    /// that fails leaves nothing behind; once the folder holds `maxCount` images the rest are
    /// counted as `listFull`.
    public static func importImages(
        from picked: [URL], into folder: URL, limits: Limits = .standard,
        progress: (_ done: Int, _ total: Int) -> Void = { _, _ in }
    ) -> ImportSummary {
        var summary = ImportSummary()
        let files = files(in: picked)
        var count = list(folder, limits: limits).count
        for (index, file) in files.enumerated() {
            progress(index, files.count)
            guard count < limits.maxCount else {
                summary.refused[.listFull, default: 0] += files.count - index
                break
            }
            do {
                let name = BreakImageLibrary.newImageName()
                try importCopy(of: file, into: folder, named: name, limits: limits)
                summary.added.append(name)
                count += 1
            } catch let refusal as Refusal {
                summary.refused[refusal, default: 0] += 1
            } catch {
                summary.refused[.notSaved, default: 0] += 1
            }
        }
        progress(files.count, files.count)
        return summary
    }

    /// The images in `folder`, in the order they were added, cut at `maxCount`.
    public static func list(_ folder: URL, limits: Limits = .standard) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return BreakImageLibrary.images(in: names, limit: limits.maxCount)
    }

    /// One copy: checked, downsampled with its orientation applied, written with no metadata
    /// from the original, decoded once, then moved in under `name` in one step.
    static func importCopy(of source: URL, into folder: URL, named name: String, limits: Limits) throws {
        let image = try downsampled(source, limits: limits)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw Refusal.notSaved
        }
        // Hidden and not in the generated form, so a half-written copy is never listed.
        let incoming = folder.appendingPathComponent(".incoming-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: incoming) }
        guard let destination = CGImageDestinationCreateWithURL(
            incoming as CFURL, UTType.jpeg.identifier as CFString, 1, nil
        ) else { throw Refusal.notSaved }
        // No properties from the source: the copy carries no location or other metadata.
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Refusal.notSaved }
        guard decoded(incoming, limits: limits) != nil else { throw Refusal.unreadable }
        do {
            try FileManager.default.moveItem(at: incoming, to: folder.appendingPathComponent(name))
        } catch {
            throw Refusal.notSaved
        }
    }

    /// The image fully decoded, ready to draw without decoding on the main thread, or nil for
    /// anything over the limits or unreadable. The limits apply again here, so a file that
    /// reached the folder by another route is still bounded.
    public static func decoded(_ url: URL, limits: Limits = .standard) -> CGImage? {
        guard let image = try? downsampled(url, limits: limits) else { return nil }
        return rendered(image)
    }

    /// A small image for the Settings grid.
    public static func thumbnail(_ url: URL, maxSide: Int) -> CGImage? {
        try? downsampled(url, limits: Limits(
            maxCount: .max, maxBytes: BreakSafety.maximumBreakImageSourceBytes,
            maxPixels: BreakSafety.maximumBreakImageSourcePixels, maxSide: maxSide
        ))
    }

    private static func downsampled(_ url: URL, limits: Limits) throws -> CGImage {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values?.isRegularFile == true, values?.isSymbolicLink != true else { throw Refusal.notImage }
        guard let size = values?.fileSize else { throw Refusal.unreadable }
        guard size <= limits.maxBytes else { throw Refusal.tooLarge }
        let noCache = [kCGImageSourceShouldCache: false] as CFDictionary
        // The content type comes from the extension; only the decoder can tell an image.
        guard let source = CGImageSourceCreateWithURL(url as CFURL, noCache),
              CGImageSourceGetType(source) != nil, CGImageSourceGetCount(source) > 0
        else { throw Refusal.notImage }
        // Header only: reading the size decodes nothing.
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, noCache) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0
        else { throw Refusal.unreadable }
        guard width.multipliedReportingOverflow(by: height).partialValue <= limits.maxPixels,
              width <= limits.maxPixels, height <= limits.maxPixels
        else { throw Refusal.tooManyPixels }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: max(limits.maxSide, 1),
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary) else { throw Refusal.unreadable }
        return image
    }

    /// Draws into a plain bitmap, so the result holds decoded pixels in a format the display
    /// can use as they are, and the first frame of a break does no decoding.
    private static func rendered(_ image: CGImage) -> CGImage? {
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }
}
