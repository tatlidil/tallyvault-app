import Foundation
import CryptoKit
import UniformTypeIdentifiers

enum ItemKind: String, Codable {
    case folder, image, video, audio, pdf, document

    static func from(_ type: UTType?) -> ItemKind {
        guard let type else { return .document }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .pdf) { return .pdf }
        return .document
    }
}

struct VaultItem: Codable, Identifiable, Hashable {
    var id: UUID
    var parent: UUID?
    var kind: ItemKind
    var name: String
    var typeIdentifier: String?
    var size: Int64
    var added: Date
    var hasThumbnail: Bool

    var isFolder: Bool { kind == .folder }
}

struct VaultIndex: Codable {
    var version = 1
    var items: [VaultItem] = []
}

enum VaultRepositoryError: Error, Equatable {
    case closed
    case notFound
    case invalidName
    case invalidMove
}

/// The encrypted file store. On disk everything is opaque:
///
///     Vault/index.bin          encrypted list of names, types, folders
///     Vault/blobs/<uuid>.bin   encrypted file contents
///     Vault/thumbs/<uuid>.bin  encrypted thumbnails
///
/// The folder lives in Application Support (not visible in the Files app),
/// is excluded from iCloud/computer backups and uses complete file
/// protection (unreadable while the phone is locked).
final class VaultRepository: @unchecked Sendable {
    let root: URL
    private let key: SymmetricKey
    private let lock = NSRecursiveLock()
    private var index: VaultIndex
    /// Set when the vault locks. Work still running from before the lock
    /// can't write anymore, so it can never overwrite a newer index.
    private var closed = false

    private var indexURL: URL { root.appendingPathComponent("index.bin") }
    private var blobs: URL { root.appendingPathComponent("blobs", isDirectory: true) }
    private var thumbs: URL { root.appendingPathComponent("thumbs", isDirectory: true) }

    init(root: URL, key: SymmetricKey) throws {
        self.root = root
        self.key = key
        let fm = FileManager.default
        for dir in [root, root.appendingPathComponent("blobs"), root.appendingPathComponent("thumbs")] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                   attributes: [.protectionKey: FileProtectionType.complete])
        }
        let indexURL = root.appendingPathComponent("index.bin")
        if fm.fileExists(atPath: indexURL.path) {
            let data = try Data(contentsOf: indexURL)
            index = try JSONDecoder().decode(VaultIndex.self,
                                             from: FileCipher.decrypt(data, key: key, context: "index"))
        } else {
            index = VaultIndex()
            try saveIndex()
        }
        removeOrphans()
    }

    func close() {
        lock.withLock { closed = true }
    }

    /// Files on disk that no index entry points to (an import cut short).
    private func removeOrphans() {
        let known = Set(index.items.map { $0.id.uuidString + ".bin" })
        for dir in [blobs, thumbs] {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where !known.contains(name) {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
            }
        }
    }

    // MARK: Queries

    var allItems: [VaultItem] { lock.withLock { index.items } }

    func item(_ id: UUID) -> VaultItem? {
        lock.withLock { index.items.first { $0.id == id } }
    }

    /// Folders first (A–Z), then files, newest first.
    func children(of parent: UUID?) -> [VaultItem] {
        lock.withLock {
            index.items.filter { $0.parent == parent }.sorted { a, b in
                if a.isFolder != b.isFolder { return a.isFolder }
                if a.isFolder { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
                return a.added > b.added
            }
        }
    }

    func folders() -> [VaultItem] {
        lock.withLock { index.items.filter(\.isFolder) }
    }

    func path(to id: UUID?) -> [VaultItem] {
        var out: [VaultItem] = []
        var cursor = id
        while let current = cursor, let found = item(current), out.count < 64 {
            out.insert(found, at: 0)
            cursor = found.parent
        }
        return out
    }

    var totalSize: Int64 { lock.withLock { index.items.reduce(0) { $0 + $1.size } } }

    // MARK: Adding

    /// Encrypts a file into the vault. The source is left untouched.
    @discardableResult
    func importFile(at source: URL, name: String, parent: UUID?, thumbnail: Data?) throws -> VaultItem {
        guard !lock.withLock({ closed }) else { throw VaultRepositoryError.closed }
        let id = UUID()
        let type = UTType(filenameExtension: source.pathExtension.lowercased())
        try FileCipher.encryptFile(at: source, to: blobURL(id), key: key, context: "blob." + id.uuidString)
        let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        return try add(id: id, name: name, type: type, size: size, parent: parent, thumbnail: thumbnail)
    }

    @discardableResult
    func importData(_ data: Data, name: String, type: UTType?, parent: UUID?, thumbnail: Data?) throws -> VaultItem {
        guard !lock.withLock({ closed }) else { throw VaultRepositoryError.closed }
        let id = UUID()
        let sealed = try FileCipher.encrypt(data, key: key, context: "blob." + id.uuidString)
        try sealed.write(to: blobURL(id), options: [.atomic, .completeFileProtection])
        return try add(id: id, name: name, type: type, size: Int64(data.count), parent: parent, thumbnail: thumbnail)
    }

    private func add(id: UUID, name: String, type: UTType?, size: Int64, parent: UUID?, thumbnail: Data?) throws -> VaultItem {
        var hasThumb = false
        if let thumbnail {
            do {
                let sealed = try FileCipher.encrypt(thumbnail, key: key, context: "thumb." + id.uuidString)
                try sealed.write(to: thumbURL(id), options: [.atomic, .completeFileProtection])
                hasThumb = true
            } catch {
                removeFiles(id)
                throw error
            }
        }
        let item = VaultItem(id: id, parent: validParent(parent), kind: ItemKind.from(type),
                             name: Self.cleanName(name), typeIdentifier: type?.identifier,
                             size: size, added: Date(), hasThumbnail: hasThumb)
        try lock.withLock {
            guard !closed else {
                removeFiles(id)
                throw VaultRepositoryError.closed
            }
            index.items.append(item)
            do {
                try saveIndex()
            } catch {
                index.items.removeAll { $0.id == id }
                removeFiles(id)
                throw error
            }
        }
        return item
    }

    @discardableResult
    func createFolder(name: String, parent: UUID?) throws -> VaultItem {
        let clean = Self.cleanName(name)
        guard !clean.isEmpty else { throw VaultRepositoryError.invalidName }
        let item = VaultItem(id: UUID(), parent: validParent(parent), kind: .folder, name: clean,
                             typeIdentifier: nil, size: 0, added: Date(), hasThumbnail: false)
        try mutate { $0.items.append(item) }
        return item
    }

    // MARK: Changing

    func rename(_ id: UUID, to name: String) throws {
        var clean = Self.cleanName(name)
        guard !clean.isEmpty else { throw VaultRepositoryError.invalidName }
        try mutate { index in
            guard let i = index.items.firstIndex(where: { $0.id == id }) else { throw VaultRepositoryError.notFound }
            // Keep the file extension so the file still opens correctly.
            let oldExt = (index.items[i].name as NSString).pathExtension
            if !index.items[i].isFolder, !oldExt.isEmpty,
               (clean as NSString).pathExtension.lowercased() != oldExt.lowercased() {
                clean += "." + oldExt
            }
            index.items[i].name = clean
        }
    }

    func move(_ ids: [UUID], to parent: UUID?) throws {
        try mutate { index in
            if let parent {
                guard index.items.contains(where: { $0.id == parent && $0.isFolder }) else {
                    throw VaultRepositoryError.invalidMove
                }
                // A folder cannot go inside itself or one of its subfolders.
                var cursor: UUID? = parent
                var guardCount = 0
                while let current = cursor, guardCount < 64 {
                    if ids.contains(current) { throw VaultRepositoryError.invalidMove }
                    cursor = index.items.first { $0.id == current }?.parent
                    guardCount += 1
                }
            }
            for i in index.items.indices where ids.contains(index.items[i].id) {
                index.items[i].parent = parent
            }
        }
    }

    /// Deletes items; folders take their contents with them.
    func delete(_ ids: [UUID]) throws {
        var doomed = Set<UUID>()
        lock.withLock {
            var queue = ids
            while let next = queue.popLast() {
                guard doomed.insert(next).inserted else { continue }
                queue.append(contentsOf: index.items.filter { $0.parent == next }.map(\.id))
            }
        }
        try mutate { $0.items.removeAll { doomed.contains($0.id) } }
        for id in doomed { removeFiles(id) }
    }

    // MARK: Reading

    func thumbnail(_ id: UUID) -> Data? {
        guard let data = try? Data(contentsOf: thumbURL(id)) else { return nil }
        return try? FileCipher.decrypt(data, key: key, context: "thumb." + id.uuidString)
    }

    func readData(_ id: UUID) throws -> Data {
        let data = try Data(contentsOf: blobURL(id))
        return try FileCipher.decrypt(data, key: key, context: "blob." + id.uuidString)
    }

    /// Decrypts into the private temp folder (wiped whenever the vault locks)
    /// so the viewer or the share sheet can use it.
    func decryptToTemp(_ id: UUID) throws -> URL {
        guard let item = item(id), !item.isFolder else { throw VaultRepositoryError.notFound }
        let dir = TempArea.openDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        let out = dir.appendingPathComponent(Self.safeFileName(item.name))
        try FileCipher.decryptFile(at: blobURL(id), to: out, key: key, context: "blob." + id.uuidString)
        return out
    }

    func verify(_ id: UUID) throws {
        try FileCipher.verifyFile(at: blobURL(id), key: key, context: "blob." + id.uuidString)
    }

    // MARK: Helpers

    static func cleanName(_ name: String) -> String {
        let banned = CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.newlines)
        let cleaned = name.unicodeScalars.filter { !banned.contains($0) }
        let trimmed = String(String.UnicodeScalarView(cleaned)).trimmingCharacters(in: .whitespaces)
        return String(trimmed.prefix(120))
    }

    static func safeFileName(_ name: String) -> String {
        var clean = cleanName(name)
        while clean.hasPrefix(".") { clean.removeFirst() }
        return clean.isEmpty ? "file" : clean
    }

    private func validParent(_ parent: UUID?) -> UUID? {
        guard let parent, item(parent)?.isFolder == true else { return nil }
        return parent
    }

    private func mutate(_ change: (inout VaultIndex) throws -> Void) throws {
        try lock.withLock {
            guard !closed else { throw VaultRepositoryError.closed }
            var copy = index
            try change(&copy)
            let previous = index
            index = copy
            do {
                try saveIndex()
            } catch {
                index = previous
                throw error
            }
        }
    }

    private func saveIndex() throws {
        let data = try JSONEncoder().encode(index)
        let sealed = try FileCipher.encrypt(data, key: key, context: "index")
        try sealed.write(to: indexURL, options: [.atomic, .completeFileProtection])
    }

    private func blobURL(_ id: UUID) -> URL { blobs.appendingPathComponent(id.uuidString + ".bin") }
    private func thumbURL(_ id: UUID) -> URL { thumbs.appendingPathComponent(id.uuidString + ".bin") }

    private func removeFiles(_ id: UUID) {
        try? FileManager.default.removeItem(at: blobURL(id))
        try? FileManager.default.removeItem(at: thumbURL(id))
    }
}

/// Plain-text copies only ever exist here, briefly, while the user views,
/// imports or shares something. Wiped on every lock and every launch.
enum TempArea {
    static var base: URL { FileManager.default.temporaryDirectory.appendingPathComponent("tv-work", isDirectory: true) }
    static var openDirectory: URL { base.appendingPathComponent("open", isDirectory: true) }
    static var importDirectory: URL { base.appendingPathComponent("import", isDirectory: true) }

    static func newImportURL(fileExtension: String) throws -> URL {
        try FileManager.default.createDirectory(at: importDirectory, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var url = importDirectory.appendingPathComponent(UUID().uuidString)
        if !fileExtension.isEmpty { url.appendPathExtension(fileExtension) }
        return url
    }

    static func wipe(keepImports: Bool = false) {
        if keepImports {
            // A camera capture is still being encrypted from here.
            try? FileManager.default.removeItem(at: openDirectory)
        } else {
            try? FileManager.default.removeItem(at: base)
        }
        // Files the system document picker copied in for us.
        let tmp = FileManager.default.temporaryDirectory
        if let entries = try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil) {
            for entry in entries where entry.lastPathComponent.hasSuffix("-Inbox") {
                try? FileManager.default.removeItem(at: entry)
            }
        }
    }
}
