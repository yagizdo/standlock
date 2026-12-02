import AppKit
import Combine
import StandLockCore

/// Owns the break screen images: the copies on disk, the import, the thumbnails for Settings,
/// and the one decoded image the next break shows.
///
/// `ready` is the only part of this type a break reads. Everything that touches a file or
/// decodes runs on a background task first, so a missing, damaged or slow image can delay
/// nothing: without a ready image the break uses its colours.
@MainActor
final class BreakImageStore: ObservableObject {
    enum ImportStatus: Equatable {
        case running(done: Int, total: Int)
        case finished(BreakImageFile.ImportSummary)
    }

    let folder: URL
    @Published private(set) var images: [String] = []
    @Published private(set) var thumbnails: [String: CGImage] = [:]
    @Published private(set) var importStatus: ImportStatus?
    /// Fully decoded, so drawing it decodes nothing. Replaced only once the next one has decoded.
    @Published private(set) var ready: CGImage?
    private var readyName: String?
    private var settings = BreakScreenPreferences()
    private var shuffle = BreakImageShuffle()
    /// Bumped whenever a pending result must be dropped: a newer request, a removal, a switch off.
    private var generation = 0

    init(folder: URL) {
        self.folder = folder
    }

    static func defaultFolder() -> URL {
        let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return BreakImageLibrary.folder(applicationSupport: applicationSupport, bundleIdentifier: Bundle.main.bundleIdentifier)
    }

    var isImporting: Bool {
        if case .running = importStatus { return true }
        return false
    }

    /// The image the break screen preview and the next break use, when one is ready.
    func apply(_ breakScreen: BreakScreenPreferences) {
        settings = breakScreen
        refresh(advancing: false)
    }

    func reload() {
        let folder = folder
        Task {
            let names = await Task.detached(priority: .utility) { BreakImageFile.list(folder) }.value
            setImages(names)
        }
    }

    /// Called when a break overlay closes, so a different image is decoded for the next one.
    func overlayDidClose() {
        guard settings.changesImageEachBreak else { return }
        refresh(advancing: true)
    }

    func add(_ urls: [URL]) {
        guard !isImporting, !urls.isEmpty else { return }
        importStatus = .running(done: 0, total: urls.count)
        let folder = folder
        Task {
            let summary = await Task.detached(priority: .userInitiated) {
                BreakImageFile.importImages(from: urls, into: folder) { done, total in
                    Task { @MainActor in
                        guard self.isImporting else { return }
                        self.importStatus = .running(done: done, total: total)
                    }
                }
            }.value
            let names = await Task.detached(priority: .utility) { BreakImageFile.list(folder) }.value
            importStatus = .finished(summary)
            setImages(names)
        }
    }

    /// Drops the image from memory now, so it cannot show at the next break, then deletes it.
    func remove(_ name: String) {
        guard images.contains(name) else { return }
        if readyName == name { dropReady() }
        // The last import's summary no longer describes the list once it changes.
        if case .finished = importStatus { importStatus = nil }
        thumbnails[name] = nil
        setImages(images.filter { $0 != name })
        let file = folder.appendingPathComponent(name)
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: file) }
    }

    /// Deletes the whole folder, so copies past the list limit or left half-written go too.
    /// Refused while an import runs: its copies would come back when it finishes.
    func removeAll() {
        guard !isImporting else { return }
        dropReady()
        thumbnails = [:]
        importStatus = nil
        setImages([])
        let folder = folder
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: folder) }
    }

    /// Makes the small images Settings shows; ones already made are kept.
    func loadThumbnails() {
        let missing = images.filter { thumbnails[$0] == nil }
        guard !missing.isEmpty else { return }
        let folder = folder
        Task {
            let made = await Task.detached(priority: .utility) {
                missing.reduce(into: [String: CGImage]()) { result, name in
                    result[name] = BreakImageFile.thumbnail(folder.appendingPathComponent(name), maxSide: 288)
                }
            }.value
            for (name, image) in made where images.contains(name) { thumbnails[name] = image }
        }
    }

    private func setImages(_ names: [String]) {
        images = names
        if let readyName, !names.contains(readyName) { dropReady() }
        refresh(advancing: false)
    }

    private func refresh(advancing: Bool) {
        guard settings.showsImage, !images.isEmpty else {
            dropReady()
            return
        }
        if settings.changesImageEachBreak {
            guard advancing || readyName == nil else { return }
            prepare(shuffle.next(from: images, current: readyName))
        } else {
            prepare(BreakImageLibrary.selectedImage(settings.imageName, in: images))
        }
    }

    private func prepare(_ name: String?) {
        guard let name, name != readyName || ready == nil else { return }
        generation += 1
        let request = generation
        let file = folder.appendingPathComponent(name)
        Task {
            // A decode that never returns holds only this task; the ready image stays as it was.
            let image = await Task.detached(priority: .utility) { BreakImageFile.decoded(file) }.value
            guard let image, request == generation, settings.showsImage, images.contains(name) else { return }
            ready = image
            readyName = name
        }
    }

    private func dropReady() {
        generation += 1
        ready = nil
        readyName = nil
    }
}
