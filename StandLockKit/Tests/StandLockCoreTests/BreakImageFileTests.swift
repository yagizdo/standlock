import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import StandLockCore

/// The break image limits, each checked where a file is added and again where an image is
/// prepared for a break. Every image is drawn here; no file outside the temporary folder is read.
@Suite("Break image limits")
struct BreakImageFileTests {
    enum Limit: String, CaseIterable { case bytes, pixels }

    private static let roomy = BreakImageFile.Limits(maxCount: 30, maxBytes: 10_000_000, maxPixels: 10_000_000, maxSide: 3840)

    /// A 400 x 300 PNG is 120 000 pixels and a few kilobytes.
    private static func tight(_ limit: Limit) -> BreakImageFile.Limits {
        var limits = roomy
        switch limit {
        case .bytes: limits.maxBytes = 100
        case .pixels: limits.maxPixels = 119_999
        }
        return limits
    }

    @Test(arguments: Limit.allCases)
    func importRefusesASourceOverTheLimit(limit: Limit) throws {
        let folder = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try Self.png(width: 400, height: 300, in: folder.appendingPathComponent("source"))
        let images = folder.appendingPathComponent("images")

        let summary = BreakImageFile.importImages(from: [source], into: images, limits: Self.tight(limit))

        #expect(summary.added.isEmpty)
        #expect(summary.refused == [limit == .bytes ? .tooLarge : .tooManyPixels: 1])
        #expect(BreakImageFile.list(images).isEmpty)
    }

    @Test(arguments: Limit.allCases)
    func prepareRefusesAFileOverTheLimit(limit: Limit) throws {
        let folder = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try Self.png(width: 400, height: 300, in: folder)

        #expect(BreakImageFile.decoded(file, limits: Self.roomy) != nil)
        #expect(BreakImageFile.decoded(file, limits: Self.tight(limit)) == nil)
    }

    @Test func importAndPrepareShrinkToTheLongestSide() throws {
        let folder = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var limits = Self.roomy
        limits.maxSide = 100
        let source = try Self.png(width: 400, height: 300, in: folder.appendingPathComponent("source"))
        let images = folder.appendingPathComponent("images")

        let summary = BreakImageFile.importImages(from: [source], into: images, limits: limits)
        let name = try #require(summary.added.first)
        let copy = try #require(CGImageSourceCreateWithURL(images.appendingPathComponent(name) as CFURL, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(copy, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == 100)
        #expect(properties[kCGImagePropertyPixelHeight] as? Int == 75)

        let prepared = try #require(BreakImageFile.decoded(source, limits: limits))
        #expect(prepared.width == 100)
        #expect(prepared.height == 75)
    }

    @Test func importStopsAtTheCountLimit() throws {
        let folder = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var limits = Self.roomy
        limits.maxCount = 2
        let sources = try (0..<3).map { _ in try Self.png(width: 40, height: 30, in: folder.appendingPathComponent("source-\(UUID())")) }
        let images = folder.appendingPathComponent("images")

        let summary = BreakImageFile.importImages(from: sources, into: images, limits: limits)
        #expect(summary.added.count == 2)
        #expect(summary.refused == [.listFull: 1])

        let again = BreakImageFile.importImages(from: [sources[0]], into: images, limits: limits)
        #expect(again.added.isEmpty)
        #expect(again.refused == [.listFull: 1])
    }

    @Test func listIsCutAtTheCountLimit() {
        let names = (0..<5).map { "000000000000\($0)-0000000a.jpg" }
        #expect(BreakImageLibrary.images(in: names.reversed(), limit: 3) == Array(names.prefix(3)))
    }

    @Test func anUnknownSelectedNameFallsBackToTheFirstImage() {
        let images = ["0000000000001-0000000a.jpg", "0000000000002-0000000b.jpg"]
        #expect(BreakImageLibrary.selectedImage("0000000000002-0000000b.jpg", in: images) == images[1])
        #expect(BreakImageLibrary.selectedImage("0000000000009-0000000c.jpg", in: images) == images[0])
        #expect(BreakImageLibrary.selectedImage("../../etc/passwd", in: images) == images[0])
        #expect(BreakImageLibrary.selectedImage(nil, in: images) == images[0])
        #expect(BreakImageLibrary.selectedImage("0000000000001-0000000a.jpg", in: []) == nil)
    }

    private static func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("break-image-tests-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func png(width: Int, height: Int, in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let url = folder.appendingPathComponent("generated-\(width)x\(height).png")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }
}
