import AppleArchive
import CryptoKit
import Foundation
import System

/// Writes a backup's entries straight into an Apple Archive (LZFSE), one at
/// a time: nothing is gathered in a folder first, and each entry's SHA-256
/// is kept for the manifest, which goes in last.
nonisolated final class BackupArchiveWriter {
    let url: URL
    private(set) var entries: [String: String] = [:]
    private let file: ArchiveByteStream
    private let compressed: ArchiveByteStream
    private let encoder: ArchiveStream
    private var closed = false

    private static let pathKey = ArchiveHeader.FieldKey("PAT")
    private static let typeKey = ArchiveHeader.FieldKey("TYP")
    static let dataKey = ArchiveHeader.FieldKey("DAT")

    init(url: URL) throws {
        self.url = url
        try? FileManager.default.removeItem(at: url)
        guard let file = ArchiveByteStream.fileStream(path: FilePath(url.path), mode: .writeOnly,
                                                      options: [.create, .truncate],
                                                      permissions: FilePermissions(rawValue: 0o600)) else {
            throw Backup.Problem.couldNotWrite
        }
        guard let compressed = ArchiveByteStream.compressionStream(using: .lzfse, writingTo: file) else {
            try? file.close()
            throw Backup.Problem.couldNotWrite
        }
        guard let encoder = ArchiveStream.encodeStream(writingTo: compressed) else {
            try? compressed.close()
            try? file.close()
            throw Backup.Problem.couldNotWrite
        }
        self.file = file
        self.compressed = compressed
        self.encoder = encoder
    }

    /// Adds one entry. The manifest itself isn't listed in `entries`.
    func add(_ path: String, data: Data) throws {
        let header = ArchiveHeader()
        header.append(.string(key: Self.pathKey, value: path))
        header.append(.uint(key: Self.typeKey, value: UInt64(ArchiveHeader.EntryType.regularFile.rawValue)))
        header.append(.blob(key: Self.dataKey, size: UInt64(data.count)))
        do {
            try encoder.writeHeader(header)
            if !data.isEmpty {
                try data.withUnsafeBytes { try encoder.writeBlob(key: Self.dataKey, from: $0) }
            }
        } catch {
            throw Backup.Problem.couldNotWrite
        }
        if path != Backup.manifestEntry { entries[path] = Backup.sha256(data) }
    }

    /// Closes the archive: only now is it a whole file.
    func finish() throws {
        guard !closed else { return }
        closed = true
        do {
            try encoder.close()
            try compressed.close()
            try file.close()
        } catch {
            throw Backup.Problem.couldNotWrite
        }
    }

    /// A failed or cancelled backup: closed and removed.
    func abandon() {
        if !closed {
            closed = true
            try? encoder.close()
            try? compressed.close()
            try? file.close()
        }
        try? FileManager.default.removeItem(at: url)
    }
}

/// Reads a backup's entries into a folder of its own, checking as it goes:
/// only a regular file at a path a backup has (`manifest.json`,
/// `records.json`, `logo`, `photos/<id>`, `receipts/<id>`) is written,
/// under a name PlowR makes; anything else in the archive is skipped. Each
/// entry is read a megabyte at a time, hashed while it's written.
nonisolated enum BackupArchiveReader {
    struct Entry: Equatable, Sendable {
        var sha256: String
        var bytes: Int64
    }

    static let chunk = 1 << 20

    /// The entry's file in `folder`, if `path` is one a backup has.
    static func file(for path: String, in folder: URL) -> URL? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        switch parts.count {
        case 1 where [Backup.manifestEntry, Backup.recordsEntry, Backup.logoEntry].contains(parts[0]):
            return folder.appending(path: parts[0])
        case 2 where [Backup.photosFolder, Backup.receiptsFolder].contains(parts[0]):
            guard let id = UUID(uuidString: parts[1]) else { return nil }
            return folder.appending(path: parts[0]).appending(path: id.uuidString)
        default:
            return nil
        }
    }

    /// What a failed write while reading a backup in says: a full disk is
    /// said as one; anything else is a file that couldn't be read in.
    static func problem(writing error: Error) -> Backup.Problem {
        let error = error as NSError
        let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError
        let full = [error, underlying].contains { error in
            guard let error else { return false }
            return (error.domain == NSCocoaErrorDomain && error.code == NSFileWriteOutOfSpaceError)
                || (error.domain == NSPOSIXErrorDomain && error.code == Int(ENOSPC))
        }
        return full ? .diskFull : .couldNotRead
    }

    /// Extracts `archive` into `folder` and returns what was read, by path.
    /// Throws `damaged` for a file that isn't an archive.
    static func extract(_ archive: URL, into folder: URL,
                        checkCancelled: () throws -> Void = { try Task.checkCancellation() }) throws -> [String: Entry] {
        let manager = FileManager.default
        for sub in [Backup.photosFolder, Backup.receiptsFolder] {
            try manager.createDirectory(at: folder.appending(path: sub), withIntermediateDirectories: true)
        }
        guard let file = ArchiveByteStream.fileStream(path: FilePath(archive.path), mode: .readOnly, options: [],
                                                      permissions: FilePermissions(rawValue: 0o600)) else {
            throw Backup.Problem.damaged("open")
        }
        defer { try? file.close() }
        guard let decompressed = ArchiveByteStream.decompressionStream(readingFrom: file) else {
            throw Backup.Problem.damaged("not compressed")
        }
        defer { try? decompressed.close() }
        guard let decoder = ArchiveStream.decodeStream(readingFrom: decompressed) else {
            throw Backup.Problem.damaged("not an archive")
        }
        defer { try? decoder.close() }

        var found: [String: Entry] = [:]
        var buffer = [UInt8](repeating: 0, count: chunk)
        while true {
            try checkCancelled()
            let header: ArchiveHeader?
            do { header = try decoder.readHeader() } catch { throw Backup.Problem.damaged("header") }
            guard let header else { break }
            guard case .string(_, let path)? = header.field(forKey: ArchiveHeader.FieldKey("PAT")) else { continue }
            let isFile: Bool
            if case .uint(_, let type)? = header.field(forKey: ArchiveHeader.FieldKey("TYP")) {
                isFile = UInt32(truncatingIfNeeded: type) == ArchiveHeader.EntryType.regularFile.rawValue
            } else {
                isFile = false
            }
            var size: UInt64 = 0
            if case .blob(_, let blobSize, _)? = header.field(forKey: BackupArchiveWriter.dataKey) { size = blobSize }
            let target = isFile ? Self.file(for: path, in: folder) : nil
            guard found[path] == nil else { throw Backup.Problem.damaged("entry twice") }
            var hasher = SHA256()
            var handle: FileHandle?
            if let target {
                do {
                    try Data().write(to: target)
                    handle = try FileHandle(forWritingTo: target)
                } catch {
                    throw problem(writing: error)
                }
            }
            defer { try? handle?.close() }
            // The blob is read whole even when skipped: the stream moves on
            // from where its reading stopped.
            var left = size
            while left > 0 {
                let count = Int(min(left, UInt64(chunk)))
                do {
                    try buffer.withUnsafeMutableBytes {
                        try decoder.readBlob(key: BackupArchiveWriter.dataKey,
                                             into: UnsafeMutableRawBufferPointer(rebasing: $0[0..<count]))
                    }
                } catch {
                    throw Backup.Problem.damaged("blob")
                }
                if let handle {
                    let piece = Data(buffer[0..<count])
                    hasher.update(data: piece)
                    do { try handle.write(contentsOf: piece) } catch { throw problem(writing: error) }
                }
                left -= UInt64(count)
            }
            if target != nil {
                let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
                found[path] = Entry(sha256: digest, bytes: Int64(size))
            }
        }
        return found
    }
}
