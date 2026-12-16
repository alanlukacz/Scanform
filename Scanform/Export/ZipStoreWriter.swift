import Foundation

/// Minimal ZIP writer without compression ("stored"), with configurable data alignment.
/// With 64-byte alignment the result is a valid USDZ package; it is also used for OBJ bundles.
enum ZipStoreWriter {
    struct Entry {
        let name: String
        let url: URL
    }

    static func write(entries: [Entry], to output: URL, alignment: Int = 64) throws {
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let out = try FileHandle(forWritingTo: output)
        defer { try? out.close() }

        let (dosTime, dosDate) = dosDateTime(Date())
        var offset: UInt64 = 0
        var central = ByteBuffer(capacity: 1024)

        for entry in entries {
            let size = UInt64(FileStorage.fileSize(entry.url))
            guard size < UInt64(UInt32.max), offset < UInt64(UInt32.max) else { throw ExportError.fileTooLarge }
            let crc = try crc32(of: entry.url)
            let name = Array(entry.name.utf8)
            let headerOffset = offset

            var padding = 0
            let dataStart = Int(offset) + 30 + name.count
            let remainder = dataStart % alignment
            if remainder != 0 {
                padding = alignment - remainder
                if padding < 4 { padding += alignment }
            }

            var header = ByteBuffer(capacity: 30 + name.count + padding)
            header.appendLE(UInt32(0x0403_4B50))
            header.appendLE(UInt16(20))       // version needed
            header.appendLE(UInt16(0))        // flags
            header.appendLE(UInt16(0))        // method: stored
            header.appendLE(dosTime)
            header.appendLE(dosDate)
            header.appendLE(crc)
            header.appendLE(UInt32(size))     // compressed size
            header.appendLE(UInt32(size))     // uncompressed size
            header.appendLE(UInt16(name.count))
            header.appendLE(UInt16(padding))  // extra field length
            header.appendBytes(name)
            if padding > 0 {
                header.appendLE(UInt16(0x1986))           // padding extra-field id
                header.appendLE(UInt16(padding - 4))
                header.appendZeros(padding - 4)
            }
            try out.write(contentsOf: Data(header.bytes))
            offset += UInt64(header.count)

            try copy(entry.url, to: out)
            offset += size

            central.appendLE(UInt32(0x0201_4B50))
            central.appendLE(UInt16(20))      // version made by
            central.appendLE(UInt16(20))      // version needed
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(dosTime)
            central.appendLE(dosDate)
            central.appendLE(crc)
            central.appendLE(UInt32(size))
            central.appendLE(UInt32(size))
            central.appendLE(UInt16(name.count))
            central.appendLE(UInt16(0))       // extra
            central.appendLE(UInt16(0))       // comment
            central.appendLE(UInt16(0))       // disk
            central.appendLE(UInt16(0))       // internal attributes
            central.appendLE(UInt32(0))       // external attributes
            central.appendLE(UInt32(headerOffset))
            central.appendBytes(name)
        }

        let centralOffset = offset
        try out.write(contentsOf: Data(central.bytes))
        var end = ByteBuffer(capacity: 22)
        end.appendLE(UInt32(0x0605_4B50))
        end.appendLE(UInt16(0))
        end.appendLE(UInt16(0))
        end.appendLE(UInt16(entries.count))
        end.appendLE(UInt16(entries.count))
        end.appendLE(UInt32(central.count))
        end.appendLE(UInt32(centralOffset))
        end.appendLE(UInt16(0))
        try out.write(contentsOf: Data(end.bytes))
    }

    private static let crcTable: [UInt32] = (0..<256).map { index -> UInt32 in
        var c = UInt32(index)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1
        }
        return c
    }

    static func crc32(of url: URL) throws -> UInt32 {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let table = crcTable
        var crc: UInt32 = 0xFFFF_FFFF
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            chunk.withUnsafeBytes { raw in
                for byte in raw {
                    crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
                }
            }
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static func copy(_ url: URL, to out: FileHandle) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            try out.write(contentsOf: chunk)
        }
    }

    private static func dosDateTime(_ date: Date) -> (UInt16, UInt16) {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year: Int = max(1980, c.year ?? 1980)
        let hour: Int = c.hour ?? 0
        let minute: Int = c.minute ?? 0
        let second: Int = c.second ?? 0
        let month: Int = c.month ?? 1
        let dayOfMonth: Int = c.day ?? 1
        let timeBits: Int = (hour << 11) | (minute << 5) | (second / 2)
        let dateBits: Int = ((year - 1980) << 9) | (month << 5) | dayOfMonth
        return (UInt16(truncatingIfNeeded: timeBits), UInt16(truncatingIfNeeded: dateBits))
    }
}
