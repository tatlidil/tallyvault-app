import XCTest
import CryptoKit
@testable import TallyVault

final class CryptoTests: XCTestCase {
    /// RFC 7914 / well-known PBKDF2-HMAC-SHA256 vectors.
    func testPBKDF2Vectors() throws {
        let salt = Data("salt".utf8)
        XCTAssertEqual(try Crypto.pbkdf2(Data("password".utf8), salt: salt, rounds: 1).rawData,
                       Data(hex: "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b"))
        XCTAssertEqual(try Crypto.pbkdf2(Data("password".utf8), salt: salt, rounds: 2).rawData,
                       Data(hex: "ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43"))
        XCTAssertEqual(try Crypto.pbkdf2(Data("password".utf8), salt: salt, rounds: 4096).rawData,
                       Data(hex: "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a"))
    }

    func testPBKDF2RejectsEmptyInput() {
        XCTAssertThrowsError(try Crypto.pbkdf2(Data(), salt: Data("s".utf8), rounds: 10))
        XCTAssertThrowsError(try Crypto.pbkdf2(Data("p".utf8), salt: Data(), rounds: 10))
    }

    func testRandomDigitsAreDigitsAndVary() throws {
        let a = try Crypto.randomDigits(24)
        let b = try Crypto.randomDigits(24)
        XCTAssertEqual(a.count, 24)
        XCTAssertTrue(a.allSatisfy(\.isNumber))
        XCTAssertNotEqual(a, b)
        // Rough uniformity check over many digits.
        let many = try Crypto.randomDigits(20_000)
        for d in "0123456789" {
            let n = many.filter { $0 == d }.count
            XCTAssertTrue((1500...2500).contains(n), "digit \(d) appeared \(n) times")
        }
    }

    func testNormalizationMakesComposedAndDecomposedEqual() {
        XCTAssertEqual(Crypto.normalized("e\u{301}"), Crypto.normalized("\u{e9}"))
    }

    func testSealOpenAndAAD() throws {
        let key = SymmetricKey(size: .bits256)
        let sealed = try Crypto.seal(Data("hi".utf8), key: key, aad: Data("a".utf8))
        XCTAssertEqual(try Crypto.open(sealed, key: key, aad: Data("a".utf8)), Data("hi".utf8))
        XCTAssertThrowsError(try Crypto.open(sealed, key: key, aad: Data("b".utf8)))
        XCTAssertThrowsError(try Crypto.open(sealed, key: SymmetricKey(size: .bits256), aad: Data("a".utf8)))
    }

    func testConstantTimeEqual() {
        XCTAssertTrue(Crypto.constantTimeEqual(Data([1, 2, 3]), Data([1, 2, 3])))
        XCTAssertFalse(Crypto.constantTimeEqual(Data([1, 2, 3]), Data([1, 2, 4])))
        XCTAssertFalse(Crypto.constantTimeEqual(Data([1, 2]), Data([1, 2, 3])))
    }
}

final class FileCipherTests: XCTestCase {
    let key = SymmetricKey(size: .bits256)
    let chunk = 1024

    private func sample(_ n: Int) -> Data {
        Data((0..<n).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
    }

    func testRoundTripAcrossChunkBoundaries() throws {
        for size in [0, 1, 1023, 1024, 1025, 2048, 3 * 1024 + 7] {
            let plain = sample(size)
            let sealed = try FileCipher.encrypt(plain, key: key, context: "t", chunkSize: chunk)
            XCTAssertEqual(try FileCipher.decrypt(sealed, key: key, context: "t"), plain, "size \(size)")
        }
    }

    func testCiphertextHidesPlaintextAndIsRandomized() throws {
        let plain = Data(repeating: 0x41, count: 5000)
        let a = try FileCipher.encrypt(plain, key: key, context: "t", chunkSize: chunk)
        let b = try FileCipher.encrypt(plain, key: key, context: "t", chunkSize: chunk)
        XCTAssertFalse(a.contains(Data(repeating: 0x41, count: 16)))
        XCTAssertNotEqual(a, b)
    }

    func testBitFlipFails() throws {
        var sealed = try FileCipher.encrypt(sample(3000), key: key, context: "t", chunkSize: chunk)
        sealed[sealed.count / 2] ^= 0x01
        XCTAssertThrowsError(try FileCipher.decrypt(sealed, key: key, context: "t"))
    }

    func testHeaderTamperFails() throws {
        var sealed = try FileCipher.encrypt(sample(3000), key: key, context: "t", chunkSize: chunk)
        sealed[10] ^= 0x01 // inside the salt
        XCTAssertThrowsError(try FileCipher.decrypt(sealed, key: key, context: "t"))
        var badMagic = try FileCipher.encrypt(sample(10), key: key, context: "t", chunkSize: chunk)
        badMagic[0] = 0
        XCTAssertThrowsError(try FileCipher.decrypt(badMagic, key: key, context: "t")) {
            XCTAssertEqual($0 as? VaultCryptoError, .corrupt)
        }
    }

    func testTruncationAtChunkBoundaryFails() throws {
        let sealed = try FileCipher.encrypt(sample(3 * 1024), key: key, context: "t", chunkSize: chunk)
        let oneChunk = FileCipher.headerLength + chunk + FileCipher.tagLength
        XCTAssertThrowsError(try FileCipher.decrypt(sealed.prefix(oneChunk), key: key, context: "t"))
        XCTAssertThrowsError(try FileCipher.decrypt(sealed.prefix(oneChunk * 2 - FileCipher.headerLength), key: key, context: "t"))
        XCTAssertThrowsError(try FileCipher.decrypt(sealed.prefix(FileCipher.headerLength), key: key, context: "t"))
    }

    func testAppendingDataFails() throws {
        let sealed = try FileCipher.encrypt(sample(2000), key: key, context: "t", chunkSize: chunk)
        XCTAssertThrowsError(try FileCipher.decrypt(sealed + Data(repeating: 0, count: 40), key: key, context: "t"))
    }

    func testSwappingChunksFails() throws {
        let sealed = try FileCipher.encrypt(sample(3 * 1024), key: key, context: "t", chunkSize: chunk)
        let h = FileCipher.headerLength, c = chunk + FileCipher.tagLength
        let header = sealed.prefix(h)
        let c0 = sealed.subdata(in: h..<h + c), c1 = sealed.subdata(in: h + c..<h + 2 * c)
        let rest = sealed.suffix(from: h + 2 * c)
        XCTAssertThrowsError(try FileCipher.decrypt(header + c1 + c0 + rest, key: key, context: "t"))
    }

    func testWrongKeyOrContextFails() throws {
        let sealed = try FileCipher.encrypt(sample(100), key: key, context: "blob.A", chunkSize: chunk)
        XCTAssertThrowsError(try FileCipher.decrypt(sealed, key: SymmetricKey(size: .bits256), context: "blob.A"))
        // A blob moved under another item's id does not decrypt.
        XCTAssertThrowsError(try FileCipher.decrypt(sealed, key: key, context: "blob.B"))
    }

    func testFileRoundTripAndVerify() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.bin"), enc = dir.appendingPathComponent("enc.bin"),
            out = dir.appendingPathComponent("out.bin")
        let plain = sample(2 * 1024 * 1024 + 333)
        try plain.write(to: src)
        try FileCipher.encryptFile(at: src, to: enc, key: key, context: "f")
        try FileCipher.verifyFile(at: enc, key: key, context: "f")
        try FileCipher.decryptFile(at: enc, to: out, key: key, context: "f")
        XCTAssertEqual(try Data(contentsOf: out), plain)
    }

    func testFailedDecryptLeavesNoPartialPlaintext() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var sealed = try FileCipher.encrypt(sample(5000), key: key, context: "f", chunkSize: chunk)
        sealed[sealed.count - 5] ^= 0xFF
        let enc = dir.appendingPathComponent("enc.bin"), out = dir.appendingPathComponent("out.bin")
        try sealed.write(to: enc)
        XCTAssertThrowsError(try FileCipher.decryptFile(at: enc, to: out, key: key, context: "f"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }
}
