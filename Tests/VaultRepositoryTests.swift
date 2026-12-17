import XCTest
import CryptoKit
import UIKit
@testable import TallyVault

final class VaultRepositoryTests: XCTestCase {
    var dir: URL!
    let key = SymmetricKey(size: .bits256)

    override func setUp() { dir = makeTempDir() }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func repo() throws -> VaultRepository {
        try VaultRepository(root: dir.appendingPathComponent("Vault"), key: key)
    }

    private func writeSource(_ name: String, _ data: Data) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func allBytesOnDisk(_ root: URL) throws -> Data {
        var all = Data()
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
        for case let url as URL in files where !url.hasDirectoryPath {
            all.append(try Data(contentsOf: url))
            all.append(Data(url.lastPathComponent.utf8))
        }
        return all
    }

    func testImportStoresNothingReadable() throws {
        let r = try repo()
        let secret = Data("TOP-SECRET-CONTENT-123".utf8)
        let src = try writeSource("Diary-2026.txt", secret)
        let item = try r.importFile(at: src, name: "Diary-2026.txt", parent: nil, thumbnail: Data("THUMB-DATA".utf8))
        XCTAssertEqual(item.kind, .document)
        XCTAssertEqual(try r.readData(item.id), secret)
        XCTAssertEqual(r.thumbnail(item.id), Data("THUMB-DATA".utf8))
        let disk = try allBytesOnDisk(r.root)
        XCTAssertFalse(disk.contains(secret))
        XCTAssertFalse(disk.contains(Data("Diary-2026".utf8)), "file name leaked to disk")
        XCTAssertFalse(disk.contains(Data("THUMB-DATA".utf8)))
        // The original is left alone.
        XCTAssertTrue(FileManager.default.fileExists(atPath: src.path))
    }

    func testReopenWithSameKeyAndRejectWrongKey() throws {
        let r = try repo()
        try r.importData(Data("a".utf8), name: "a.txt", type: .plainText, parent: nil, thumbnail: nil)
        let again = try repo()
        XCTAssertEqual(again.allItems.map(\.name), ["a.txt"])
        XCTAssertThrowsError(try VaultRepository(root: dir.appendingPathComponent("Vault"), key: SymmetricKey(size: .bits256)))
    }

    func testKinds() throws {
        let r = try repo()
        XCTAssertEqual(try r.importData(Data(), name: "x.jpg", type: .jpeg, parent: nil, thumbnail: nil).kind, .image)
        XCTAssertEqual(try r.importData(Data(), name: "x.mov", type: .quickTimeMovie, parent: nil, thumbnail: nil).kind, .video)
        XCTAssertEqual(try r.importData(Data(), name: "x.pdf", type: .pdf, parent: nil, thumbnail: nil).kind, .pdf)
        XCTAssertEqual(try r.importData(Data(), name: "x.m4a", type: .mpeg4Audio, parent: nil, thumbnail: nil).kind, .audio)
        let heic = try writeSource("IMG.HEIC", Data([1, 2, 3]))
        XCTAssertEqual(try r.importFile(at: heic, name: "IMG.HEIC", parent: nil, thumbnail: nil).kind, .image)
    }

    func testFoldersMoveAndOrder() throws {
        let r = try repo()
        let photos = try r.createFolder(name: "Photos", parent: nil)
        let trips = try r.createFolder(name: "Trips", parent: photos.id)
        let file = try r.importData(Data("x".utf8), name: "x.txt", type: .plainText, parent: nil, thumbnail: nil)
        XCTAssertEqual(r.children(of: nil).map(\.name), ["Photos", "x.txt"])
        try r.move([file.id], to: trips.id)
        XCTAssertEqual(r.children(of: trips.id).map(\.id), [file.id])
        XCTAssertEqual(r.path(to: trips.id).map(\.name), ["Photos", "Trips"])
        // A folder can't go into itself or its own subfolder.
        XCTAssertThrowsError(try r.move([photos.id], to: trips.id))
        XCTAssertThrowsError(try r.move([photos.id], to: photos.id))
        // Moving to a non-folder is refused.
        XCTAssertThrowsError(try r.move([trips.id], to: file.id))
        try r.move([trips.id], to: nil)
        XCTAssertEqual(r.children(of: nil).filter(\.isFolder).count, 2)
    }

    func testRecursiveDeleteRemovesBlobs() throws {
        let r = try repo()
        let folder = try r.createFolder(name: "F", parent: nil)
        let sub = try r.createFolder(name: "S", parent: folder.id)
        let a = try r.importData(Data("a".utf8), name: "a.txt", type: .plainText, parent: folder.id, thumbnail: Data("t".utf8))
        let b = try r.importData(Data("b".utf8), name: "b.txt", type: .plainText, parent: sub.id, thumbnail: nil)
        let keep = try r.importData(Data("k".utf8), name: "k.txt", type: .plainText, parent: nil, thumbnail: nil)
        try r.delete([folder.id])
        XCTAssertEqual(r.allItems.map(\.id), [keep.id])
        let blobs = try FileManager.default.contentsOfDirectory(atPath: r.root.appendingPathComponent("blobs").path)
        let thumbs = try FileManager.default.contentsOfDirectory(atPath: r.root.appendingPathComponent("thumbs").path)
        XCTAssertEqual(blobs, [keep.id.uuidString + ".bin"])
        XCTAssertTrue(thumbs.isEmpty)
        XCTAssertThrowsError(try r.readData(a.id))
        XCTAssertThrowsError(try r.readData(b.id))
    }

    func testRenameKeepsExtensionAndCleansName() throws {
        let r = try repo()
        let item = try r.importData(Data(), name: "IMG_1.jpg", type: .jpeg, parent: nil, thumbnail: nil)
        try r.rename(item.id, to: "Beach")
        XCTAssertEqual(r.item(item.id)?.name, "Beach.jpg")
        try r.rename(item.id, to: "../../etc/pass:wd.JPG")
        XCTAssertEqual(r.item(item.id)?.name, "....etcpasswd.JPG")
        XCTAssertThrowsError(try r.rename(item.id, to: "   "))
        XCTAssertThrowsError(try r.createFolder(name: "/", parent: nil))
    }

    func testDecryptToTempUsesSafeNameInsideTempArea() throws {
        let r = try repo()
        let item = try r.importData(Data("hello".utf8), name: "..hidden", type: .plainText, parent: nil, thumbnail: nil)
        let url = try r.decryptToTemp(item.id)
        defer { TempArea.wipe() }
        XCTAssertTrue(url.path.hasPrefix(TempArea.openDirectory.path))
        XCTAssertEqual(url.lastPathComponent, "hidden")
        XCTAssertEqual(try Data(contentsOf: url), Data("hello".utf8))
        TempArea.wipe()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testTamperedBlobFailsVerify() throws {
        let r = try repo()
        let item = try r.importData(Data(repeating: 1, count: 4000), name: "a.bin", type: .data, parent: nil, thumbnail: nil)
        XCTAssertNoThrow(try r.verify(item.id))
        let blob = r.root.appendingPathComponent("blobs/\(item.id.uuidString).bin")
        var bytes = try Data(contentsOf: blob)
        bytes[bytes.count - 1] ^= 1
        try bytes.write(to: blob)
        XCTAssertThrowsError(try r.verify(item.id))
    }

    func testSwappedBlobsDoNotDecrypt() throws {
        let r = try repo()
        let a = try r.importData(Data("A".utf8), name: "a.txt", type: .plainText, parent: nil, thumbnail: nil)
        let b = try r.importData(Data("B".utf8), name: "b.txt", type: .plainText, parent: nil, thumbnail: nil)
        let blobs = r.root.appendingPathComponent("blobs")
        let aURL = blobs.appendingPathComponent(a.id.uuidString + ".bin"), bURL = blobs.appendingPathComponent(b.id.uuidString + ".bin")
        let aData = try Data(contentsOf: aURL)
        try Data(contentsOf: bURL).write(to: aURL)
        try aData.write(to: bURL)
        XCTAssertThrowsError(try r.readData(a.id))
        XCTAssertThrowsError(try r.readData(b.id))
    }

    func testThumbnailerMakesImageThumbnails() async throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 800)).image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 800))
        }
        let png = try writeSource("pic.png", image.pngData()!)
        let thumb = await Thumbnailer.thumbnail(for: png)
        let decoded = try XCTUnwrap(thumb.flatMap(UIImage.init(data:)))
        XCTAssertLessThanOrEqual(max(decoded.size.width, decoded.size.height) * decoded.scale, Thumbnailer.maxPixel + 1)
        let text = try writeSource("a.txt", Data("x".utf8))
        let none = await Thumbnailer.thumbnail(for: text)
        XCTAssertNil(none)
    }

    func testLargeFileStreams() throws {
        let r = try repo()
        let big = Data((0..<(5 * 1024 * 1024 + 17)).map { UInt8(truncatingIfNeeded: $0) })
        let src = try writeSource("big.bin", big)
        let item = try r.importFile(at: src, name: "big.bin", parent: nil, thumbnail: nil)
        XCTAssertEqual(item.size, Int64(big.count))
        let out = try r.decryptToTemp(item.id)
        defer { TempArea.wipe() }
        XCTAssertEqual(try Data(contentsOf: out), big)
    }
}

final class VaultRepositoryLifecycleTests: XCTestCase {
    func testClosedRepositoryCannotWriteAndNewOneKeepsItsItems() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let key = SymmetricKey(size: .bits256)
        let root = dir.appendingPathComponent("Vault")
        let old = try VaultRepository(root: root, key: key)
        try old.importData(Data("a".utf8), name: "a.txt", type: .plainText, parent: nil, thumbnail: nil)
        old.close()
        // The vault is unlocked again and something new is added.
        let current = try VaultRepository(root: root, key: key)
        try current.importData(Data("b".utf8), name: "b.txt", type: .plainText, parent: nil, thumbnail: nil)
        // Work left over from before the lock can't overwrite the index.
        XCTAssertThrowsError(try old.importData(Data("c".utf8), name: "c.txt", type: .plainText, parent: nil, thumbnail: nil))
        XCTAssertThrowsError(try old.createFolder(name: "x", parent: nil))
        XCTAssertThrowsError(try old.delete(old.allItems.map(\.id)))
        let reopened = try VaultRepository(root: root, key: key)
        XCTAssertEqual(Set(reopened.allItems.map(\.name)), ["a.txt", "b.txt"])
        let blobs = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("blobs").path)
        XCTAssertEqual(blobs.count, 2)
    }

    func testOrphanFilesAreSweptOnOpen() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let key = SymmetricKey(size: .bits256)
        let root = dir.appendingPathComponent("Vault")
        let repo = try VaultRepository(root: root, key: key)
        let kept = try repo.importData(Data("k".utf8), name: "k.txt", type: .plainText, parent: nil, thumbnail: Data("t".utf8))
        let orphan = root.appendingPathComponent("blobs/\(UUID().uuidString).bin")
        try Data("x".utf8).write(to: orphan)
        _ = try VaultRepository(root: root, key: key)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        XCTAssertNotNil(repo.thumbnail(kept.id))
        XCTAssertEqual(try repo.readData(kept.id), Data("k".utf8))
    }
}
