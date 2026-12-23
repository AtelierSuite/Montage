import Foundation

/// Writes a ZIP archive a file at a time, its entries stored as they are,
/// as media doesn't get smaller and stored entries can be read in place.
/// Sizes and offsets past 4 GB go in ZIP64's records.
final class ZipWriter {
    private struct Entry {
        var path: Data
        var crc32: UInt32
        var size: UInt64
        var offset: UInt64
    }

    private let output: FileHandle
    private var position: UInt64 = 0
    private var entries: [Entry] = []
    private static let chunkSize = 1024 * 1024
    private static let limit32 = UInt64(UInt32.max)
    /// The start of 1980, the earliest date ZIP can hold.
    private static let date: UInt32 = 0x0021_0000

    /// An archive in a new file at `url`, in place of any there.
    init(url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        output = try FileHandle(forWritingTo: url)
    }

    deinit { try? output.close() }

    func add(_ data: Data, at path: String) throws {
        try addEntry(at: path, size: UInt64(data.count)) { write in try write(data) }
    }

    /// Copies a file in, a piece at a time. Stops if the task is cancelled.
    func add(contentsOf file: URL, at path: String) throws {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        let size = try input.seekToEnd()
        try input.seek(toOffset: 0)
        try addEntry(at: path, size: size) { write in
            while let chunk = try autoreleasepool(invoking: { try input.read(upToCount: Self.chunkSize) }), !chunk.isEmpty {
                try Task.checkCancellation()
                try write(chunk)
            }
        }
    }

    private func addEntry(at path: String, size: UInt64, contents: ((Data) throws -> Void) throws -> Void) throws {
        let path = Data(path.utf8)
        let offset = position
        let isLarge = size >= Self.limit32
        try write(header(path: path, crc32: 0, size: size, isLarge: isLarge))
        var crc = CRC32()
        var written: UInt64 = 0
        try contents { data in
            data.withUnsafeBytes { crc.update($0) }
            written += UInt64(data.count)
            try self.write(data)
        }
        // A file that changed while it was copied.
        guard written == size else { throw CocoaError(.fileReadCorruptFile) }
        // The checksum is only known now, and goes in the entry's header.
        try output.seek(toOffset: offset)
        try output.write(contentsOf: header(path: path, crc32: crc.value, size: size, isLarge: isLarge))
        try output.seek(toOffset: position)
        entries.append(Entry(path: path, crc32: crc.value, size: size, offset: offset))
    }

    private func header(path: Data, crc32: UInt32, size: UInt64, isLarge: Bool) -> Data {
        var data = Data()
        data.append(littleEndian: UInt32(0x0403_4B50))
        data.append(littleEndian: UInt16(isLarge ? 45 : 20))
        data.append(littleEndian: UInt16(0x0800))
        data.append(littleEndian: UInt16(0))
        data.append(littleEndian: Self.date)
        data.append(littleEndian: crc32)
        let short = isLarge ? UInt32.max : UInt32(size)
        data.append(littleEndian: short)
        data.append(littleEndian: short)
        data.append(littleEndian: UInt16(path.count))
        data.append(littleEndian: UInt16(isLarge ? 20 : 0))
        data.append(path)
        if isLarge {
            data.append(littleEndian: UInt16(1))
            data.append(littleEndian: UInt16(16))
            data.append(littleEndian: size)
            data.append(littleEndian: size)
        }
        return data
    }

    /// Writes the archive's directory and closes it.
    func finish() throws {
        let start = position
        for entry in entries {
            var large = Data()
            if entry.size >= Self.limit32 {
                large.append(littleEndian: entry.size)
                large.append(littleEndian: entry.size)
            }
            if entry.offset >= Self.limit32 { large.append(littleEndian: entry.offset) }
            var data = Data()
            data.append(littleEndian: UInt32(0x0201_4B50))
            data.append(littleEndian: UInt16(0x031E))
            data.append(littleEndian: UInt16(large.isEmpty ? 20 : 45))
            data.append(littleEndian: UInt16(0x0800))
            data.append(littleEndian: UInt16(0))
            data.append(littleEndian: Self.date)
            data.append(littleEndian: entry.crc32)
            let short = UInt32(min(entry.size, Self.limit32))
            data.append(littleEndian: short)
            data.append(littleEndian: short)
            data.append(littleEndian: UInt16(entry.path.count))
            data.append(littleEndian: UInt16(large.isEmpty ? 0 : large.count + 4))
            data.append(littleEndian: UInt16(0))
            data.append(littleEndian: UInt16(0))
            data.append(littleEndian: UInt16(0))
            data.append(littleEndian: UInt32(0o100644 << 16))
            data.append(littleEndian: UInt32(min(entry.offset, Self.limit32)))
            data.append(entry.path)
            if !large.isEmpty {
                data.append(littleEndian: UInt16(1))
                data.append(littleEndian: UInt16(large.count))
                data.append(large)
            }
            try write(data)
        }
        let size = position - start
        let count = UInt64(entries.count)
        var end = Data()
        if start >= Self.limit32 || size >= Self.limit32 || count >= 0xFFFF {
            let recordOffset = position
            end.append(littleEndian: UInt32(0x0606_4B50))
            end.append(littleEndian: UInt64(44))
            end.append(littleEndian: UInt16(45))
            end.append(littleEndian: UInt16(45))
            end.append(littleEndian: UInt32(0))
            end.append(littleEndian: UInt32(0))
            end.append(littleEndian: count)
            end.append(littleEndian: count)
            end.append(littleEndian: size)
            end.append(littleEndian: start)
            end.append(littleEndian: UInt32(0x0706_4B50))
            end.append(littleEndian: UInt32(0))
            end.append(littleEndian: recordOffset)
            end.append(littleEndian: UInt32(1))
        }
        end.append(littleEndian: UInt32(0x0605_4B50))
        end.append(littleEndian: UInt16(0))
        end.append(littleEndian: UInt16(0))
        end.append(littleEndian: UInt16(min(count, 0xFFFF)))
        end.append(littleEndian: UInt16(min(count, 0xFFFF)))
        end.append(littleEndian: UInt32(min(size, Self.limit32)))
        end.append(littleEndian: UInt32(min(start, Self.limit32)))
        end.append(littleEndian: UInt16(0))
        try write(end)
        try output.close()
    }

    private func write(_ data: Data) throws {
        try output.write(contentsOf: data)
        position += UInt64(data.count)
    }
}

private extension Data {
    mutating func append(littleEndian value: some FixedWidthInteger) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
