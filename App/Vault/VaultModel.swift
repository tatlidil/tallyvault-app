import SwiftUI
import UIKit
import Photos
import PhotosUI
import UniformTypeIdentifiers

/// UI state for an unlocked vault. Dropped (with its key) when the vault locks.
@MainActor
final class VaultModel: ObservableObject {
    struct Progress: Equatable {
        var title: String
        var done: Int
        var total: Int
    }

    let repo: VaultRepository
    private(set) var keys: UnlockedKeys
    private weak var app: AppModel?
    @Published private(set) var revision = 0
    @Published var progress: Progress?
    @Published var notice: String?
    /// Messages shown on top of the settings sheet.
    @Published var settingsNotice: String?
    private let thumbCache = NSCache<NSUUID, UIImage>()
    private var closed = false

    init(repository: VaultRepository, keys: UnlockedKeys, app: AppModel) {
        self.repo = repository
        self.keys = keys
        self.app = app
        thumbCache.countLimit = 400
    }

    var keyVault: KeyVault? { app?.keys }

    /// Camera captures exist nowhere else, so a lock lets them finish
    /// (see `waitForCaptures`) before the store stops accepting writes.
    private var capturesInFlight = 0
    private var captureWaiters: [CheckedContinuation<Void, Never>] = []
    var hasCapturesInFlight: Bool { capturesInFlight > 0 }

    func close() {
        closed = true
        thumbCache.removeAllObjects()
        if capturesInFlight == 0 { repo.close() }
    }

    func waitForCaptures() async {
        guard capturesInFlight > 0 else { return }
        await withCheckedContinuation { captureWaiters.append($0) }
    }

    private func captureFinished() {
        capturesInFlight -= 1
        guard capturesInFlight == 0 else { return }
        if closed { repo.close() }
        captureWaiters.forEach { $0.resume() }
        captureWaiters = []
    }

    func updateKeys(_ new: UnlockedKeys) {
        keys = new
    }

    private func changed() { revision += 1 }

    // MARK: Reading

    func children(of parent: UUID?) -> [VaultItem] { repo.children(of: parent) }

    func cachedThumbnail(_ id: UUID) -> UIImage? { thumbCache.object(forKey: id as NSUUID) }

    func loadThumbnail(_ id: UUID) async -> UIImage? {
        if let cached = cachedThumbnail(id) { return cached }
        let repo = self.repo
        let image = await Task.detached(priority: .utility) { () -> UIImage? in
            guard let data = repo.thumbnail(id) else { return nil }
            return UIImage(data: data)?.preparingForDisplay()
        }.value
        if let image, !closed { thumbCache.setObject(image, forKey: id as NSUUID) }
        return image
    }

    func count(in folder: UUID) -> Int { repo.children(of: folder).count }

    // MARK: Importing

    struct ImportResult {
        /// Photo library ids (photos) or source URLs (files) that made it in.
        var assetIDs: [String] = []
        var sourceURLs: [URL] = []
        var itemIDs: [UUID] = []
        /// Live Photos are kept as still photos.
        var livePhotos = 0
        var failed = 0
    }

    /// Photos picker results.
    func importPhotos(_ results: [PHPickerResult], into parent: UUID?) async -> ImportResult {
        guard !results.isEmpty else { return ImportResult() }
        var imported = ImportResult()
        var failed = 0
        progress = Progress(title: String(localized: "Encrypting"), done: 0, total: results.count)
        for (i, result) in results.enumerated() {
            if closed { break } // the vault locked mid-import
            do {
                let file = try await Self.copyFromPicker(result.itemProvider)
                defer { try? FileManager.default.removeItem(at: file.url) }
                if result.itemProvider.hasItemConformingToTypeIdentifier(UTType.livePhoto.identifier) {
                    imported.livePhotos += 1
                }
                let item = try await encrypt(file: file.url, name: file.name, parent: parent)
                imported.itemIDs.append(item)
                if let id = result.assetIdentifier { imported.assetIDs.append(id) }
            } catch {
                failed += 1
            }
            progress?.done = i + 1
            changed()
        }
        progress = nil
        imported.failed = failed
        return imported
    }

    /// Files from the document picker (security-scoped URLs).
    func importFiles(_ urls: [URL], into parent: UUID?) async -> ImportResult {
        var done = ImportResult()
        var failed = 0
        progress = Progress(title: String(localized: "Encrypting"), done: 0, total: urls.count)
        for (i, url) in urls.enumerated() {
            if closed { break }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
                if values?.isDirectory == true { throw CocoaError(.fileReadUnsupportedScheme) }
                let item = try await encrypt(file: url, name: url.lastPathComponent, parent: parent)
                done.itemIDs.append(item)
                done.sourceURLs.append(url)
            } catch {
                failed += 1
            }
            progress?.done = i + 1
            changed()
        }
        progress = nil
        done.failed = failed
        return done
    }

    /// Photo or video straight from the in-app camera: never touches the
    /// photo library.
    func importCapture(imageData: Data?, movieURL: URL?, into parent: UUID?) async {
        let stamp = Self.stampFormatter.string(from: Date())
        capturesInFlight += 1
        let background = UIApplication.shared.beginBackgroundTask(withName: "SaveCapture")
        progress = Progress(title: String(localized: "Saving"), done: 0, total: 1)
        defer {
            progress = nil
            captureFinished()
            UIApplication.shared.endBackgroundTask(background)
        }
        do {
            if let imageData {
                let thumb = await Task.detached { Thumbnailer.thumbnail(imageData: imageData) }.value
                let repo = self.repo
                _ = try await Task.detached {
                    try repo.importData(imageData, name: "Photo \(stamp).jpg", type: .jpeg, parent: parent, thumbnail: thumb)
                }.value
            } else if let movieURL {
                defer { try? FileManager.default.removeItem(at: movieURL) }
                _ = try await encrypt(file: movieURL, name: "Video \(stamp).\(movieURL.pathExtension.isEmpty ? "mov" : movieURL.pathExtension)", parent: parent)
            }
        } catch {
            notice = String(localized: "The capture could not be saved.")
        }
        changed()
    }

    private func encrypt(file: URL, name: String, parent: UUID?) async throws -> UUID {
        let repo = self.repo
        return try await Task.detached(priority: .userInitiated) {
            let thumb = await Thumbnailer.thumbnail(for: file)
            return try repo.importFile(at: file, name: name, parent: parent, thumbnail: thumb).id
        }.value
    }

    /// Checks that freshly imported items decrypt correctly before deleting
    /// the originals anywhere else.
    func verify(_ ids: [UUID]) async -> Bool {
        let repo = self.repo
        return await Task.detached {
            for id in ids {
                guard (try? repo.verify(id)) != nil else { return false }
            }
            return true
        }.value
    }

    func deleteFromLibrary(_ identifiers: [String]) async -> Bool {
        guard !identifiers.isEmpty else { return true }
        // The permission prompt and the system's delete confirmation make the
        // app inactive; keep the vault visible behind them.
        app?.authInProgress = true
        defer { app?.authInProgress = false }
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            notice = String(localized: "Allow photo access in Settings to remove originals, or delete them in Photos.")
            return false
        }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        guard assets.count > 0 else { return false }
        let missing = identifiers.count - assets.count
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assets)
            }
            if missing > 0 {
                // Limited photo access: only the photos the app can see were removed.
                notice = String(localized: "\(missing) original(s) weren't deleted because the app can't see them. Delete them in the Photos app.")
            }
            return true
        } catch {
            return false
        }
    }

    func deleteOriginalFiles(_ urls: [URL]) -> Int {
        var removed = 0
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if (try? FileManager.default.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }

    // MARK: Organising

    func createFolder(_ name: String, in parent: UUID?) {
        perform { try self.repo.createFolder(name: name, parent: parent) }
    }

    func rename(_ id: UUID, to name: String) {
        perform { try self.repo.rename(id, to: name) }
    }

    func move(_ ids: [UUID], to parent: UUID?) {
        perform { try self.repo.move(ids, to: parent) }
    }

    func delete(_ ids: [UUID]) {
        perform { try self.repo.delete(ids) }
        for id in ids { thumbCache.removeObject(forKey: id as NSUUID) }
    }

    private func perform(_ work: () throws -> Void) {
        do {
            try work()
        } catch VaultRepositoryError.invalidMove {
            notice = String(localized: "A folder can't be moved inside itself.")
        } catch VaultRepositoryError.invalidName {
            notice = String(localized: "Please enter a name.")
        } catch {
            notice = String(localized: "That didn't work. Please try again.")
        }
        changed()
    }

    // MARK: Exporting

    func exportToTemp(_ ids: [UUID]) async -> [URL] {
        let repo = self.repo
        let files = ids.compactMap { repo.item($0) }.filter { !$0.isFolder }
        guard !files.isEmpty else {
            notice = String(localized: "Folders can't be shared. Select the files inside instead.")
            return []
        }
        progress = Progress(title: String(localized: "Decrypting"), done: 0, total: files.count)
        var urls: [URL] = []
        for (i, item) in files.enumerated() {
            if closed { break }
            let task = Task.detached(priority: .userInitiated) { try repo.decryptToTemp(item.id) }
            if let url = try? await task.value {
                if closed {
                    // Locked while decrypting: don't leave a plain copy behind.
                    try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                    break
                }
                urls.append(url)
            }
            progress?.done = i + 1
        }
        progress = nil
        return urls
    }

    func data(for id: UUID) async throws -> Data {
        let repo = self.repo
        return try await Task.detached(priority: .userInitiated) { try repo.readData(id) }.value
    }

    func tempFile(for id: UUID) async throws -> URL {
        let repo = self.repo
        let url = try await Task.detached(priority: .userInitiated) { try repo.decryptToTemp(id) }.value
        if closed {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            throw CancellationError()
        }
        return url
    }

    // MARK: Picker plumbing

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return f
    }()

    struct PickedFile: Sendable {
        let url: URL
        let name: String
    }

    /// Copies the picker's temporary file into our own temp area (the
    /// system deletes its copy when the callback returns).
    static func copyFromPicker(_ provider: NSItemProvider) async throws -> PickedFile {
        let types = provider.registeredTypeIdentifiers.compactMap(UTType.init)
        let preferred = types.first { $0.conforms(to: .movie) }
            ?? types.first { $0.conforms(to: .image) && !$0.conforms(to: .livePhoto) }
            ?? types.first
        guard let type = preferred else { throw CocoaError(.fileReadUnknown) }
        let suggested = provider.suggestedName
        return try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                guard let url else {
                    continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
                    return
                }
                do {
                    let ext = url.pathExtension.isEmpty ? (type.preferredFilenameExtension ?? "") : url.pathExtension
                    let dest = try TempArea.newImportURL(fileExtension: ext)
                    try FileManager.default.copyItem(at: url, to: dest)
                    var name = suggested ?? url.deletingPathExtension().lastPathComponent
                    if !ext.isEmpty { name += "." + ext }
                    continuation.resume(returning: PickedFile(url: dest, name: name))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
