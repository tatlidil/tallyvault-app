import Foundation
import CryptoKit

/// Streaming file encryption.
///
/// Layout: `"TVC1" | chunkSize (UInt32 BE) | salt (32)` followed by chunks of
/// `AES-GCM(ciphertext + tag)`. Every file gets its own key
/// (`HKDF(master, salt, context)`), every chunk its own nonce (its index), and
/// the chunk index plus a "last chunk" flag are authenticated, so reordering,
/// truncating, extending or swapping files between items all fail to decrypt.
enum FileCipher {
    static let magic = Data("TVC1".utf8)
    static let saltLength = 32
    static let headerLength = 4 + 4 + saltLength
    static let tagLength = 16
    static let defaultChunkSize = 1 << 20

    // MARK: Data helpers (index, thumbnails, small files)

    static func encrypt(_ data: Data, key: SymmetricKey, context: String, chunkSize: Int = defaultChunkSize) throws -> Data {
        var source = DataSource(data)
        var out = Data()
        try encrypt(source: &source, key: key, context: context, chunkSize: chunkSize) { out.append($0) }
        return out
    }

    static func decrypt(_ data: Data, key: SymmetricKey, context: String) throws -> Data {
        var source = DataSource(data)
        var out = Data()
        try decrypt(source: &source, key: key, context: context) { out.append($0) }
        return out
    }

    // MARK: File helpers

    static func encryptFile(at src: URL, to dst: URL, key: SymmetricKey, context: String, chunkSize: Int = defaultChunkSize) throws {
        let input = try FileHandle(forReadingFrom: src)
        defer { try? input.close() }
        var source = FileSource(handle: input)
        try writeProtected(to: dst) { sink in
            try encrypt(source: &source, key: key, context: context, chunkSize: chunkSize, sink: sink)
        }
    }

    static func decryptFile(at src: URL, to dst: URL, key: SymmetricKey, context: String) throws {
        let input = try FileHandle(forReadingFrom: src)
        defer { try? input.close() }
        var source = FileSource(handle: input)
        try writeProtected(to: dst) { sink in
            try decrypt(source: &source, key: key, context: context, sink: sink)
        }
    }

    /// Authenticates every chunk without writing plaintext anywhere.
    static func verifyFile(at src: URL, key: SymmetricKey, context: String) throws {
        let input = try FileHandle(forReadingFrom: src)
        defer { try? input.close() }
        var source = FileSource(handle: input)
        try decrypt(source: &source, key: key, context: context) { _ in }
    }

    // MARK: Core

    static func encrypt<S: ByteSource>(source: inout S, key: SymmetricKey, context: String,
                                       chunkSize: Int = defaultChunkSize, sink: (Data) throws -> Void) throws {
        precondition(chunkSize >= 1024 && chunkSize <= 16 << 20)
        let salt = try Crypto.random(saltLength)
        var header = magic
        header.append(contentsOf: withUnsafeBytes(of: UInt32(chunkSize).bigEndian, Array.init))
        header.append(salt)
        try sink(header)
        let fileKey = Crypto.hkdf(key, salt: salt, info: "tallyvault.file.v1." + context)

        var index: UInt64 = 0
        var current = try source.read(chunkSize)
        while true {
            let next = try source.read(chunkSize)
            let isLast = next.isEmpty
            try autoreleasepool {
                let nonce = try AES.GCM.Nonce(data: nonceData(index))
                let box = try AES.GCM.seal(current, using: fileKey, nonce: nonce,
                                           authenticating: aad(header: header, index: index, last: isLast))
                try sink(box.ciphertext + box.tag)
            }
            if isLast { break }
            current = next
            index += 1
        }
    }

    static func decrypt<S: ByteSource>(source: inout S, key: SymmetricKey, context: String,
                                       sink: (Data) throws -> Void) throws {
        let header = try source.read(headerLength)
        guard header.count == headerLength, header.prefix(4) == magic else { throw VaultCryptoError.corrupt }
        let sizeBytes = header.subdata(in: header.startIndex + 4 ..< header.startIndex + 8)
        let chunkSize = Int(sizeBytes.reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        guard chunkSize >= 1024 && chunkSize <= 16 << 20 else { throw VaultCryptoError.corrupt }
        let salt = header.suffix(saltLength)
        let fileKey = Crypto.hkdf(key, salt: Data(salt), info: "tallyvault.file.v1." + context)

        let sealedSize = chunkSize + tagLength
        var index: UInt64 = 0
        var current = try source.read(sealedSize)
        guard current.count >= tagLength else { throw VaultCryptoError.corrupt }
        while true {
            let next = try source.read(sealedSize)
            let isLast = next.isEmpty
            // Only the last chunk may be shorter than a full chunk.
            if !isLast && current.count != sealedSize { throw VaultCryptoError.corrupt }
            try autoreleasepool {
                do {
                    let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonceData(index)),
                                                    ciphertext: current.dropLast(tagLength),
                                                    tag: current.suffix(tagLength))
                    let plain = try AES.GCM.open(box, using: fileKey,
                                                 authenticating: aad(header: header, index: index, last: isLast))
                    try sink(plain)
                } catch let error as VaultCryptoError {
                    throw error
                } catch {
                    throw VaultCryptoError.authenticationFailed
                }
            }
            if isLast { break }
            guard next.count >= tagLength else { throw VaultCryptoError.corrupt }
            current = next
            index += 1
        }
    }

    private static func nonceData(_ index: UInt64) -> Data {
        Data(count: 4) + withUnsafeBytes(of: index.bigEndian, Array.init)
    }

    private static func aad(header: Data, index: UInt64, last: Bool) -> Data {
        header + withUnsafeBytes(of: index.bigEndian, Array.init) + [last ? 1 : 0]
    }

    private static func writeProtected(to dst: URL, _ body: ((Data) throws -> Void) throws -> Void) throws {
        let fm = FileManager.default
        try? fm.removeItem(at: dst)
        guard fm.createFile(atPath: dst.path, contents: nil,
                            attributes: [.protectionKey: FileProtectionType.complete]) else {
            throw VaultCryptoError.io
        }
        do {
            let out = try FileHandle(forWritingTo: dst)
            defer { try? out.close() }
            try body { try out.write(contentsOf: $0) }
            try out.synchronize()
        } catch {
            try? fm.removeItem(at: dst)
            throw error
        }
    }
}

protocol ByteSource {
    /// Returns exactly `count` bytes, or fewer only at the end of input.
    mutating func read(_ count: Int) throws -> Data
}

struct DataSource: ByteSource {
    private let data: Data
    private var offset: Int

    init(_ data: Data) {
        self.data = data
        self.offset = data.startIndex
    }

    mutating func read(_ count: Int) throws -> Data {
        let end = min(offset + count, data.endIndex)
        defer { offset = end }
        return data.subdata(in: offset..<end)
    }
}

struct FileSource: ByteSource {
    let handle: FileHandle

    mutating func read(_ count: Int) throws -> Data {
        var out = Data()
        while out.count < count {
            guard let part = try handle.read(upToCount: count - out.count), !part.isEmpty else { break }
            out.append(part)
        }
        return out
    }
}
