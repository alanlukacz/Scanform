import Foundation

/// Fast byte buffer for text and binary model writers (no String formatting in hot loops).
struct ByteBuffer {
    private(set) var bytes: [UInt8] = []

    private static let powersOfTen: [Double] = [1, 10, 100, 1_000, 10_000, 100_000, 1_000_000, 10_000_000, 100_000_000]

    init(capacity: Int = 1 << 20) {
        bytes.reserveCapacity(capacity)
    }

    var count: Int { bytes.count }

    mutating func removeAll() {
        bytes.removeAll(keepingCapacity: true)
    }

    mutating func append(_ string: String) {
        bytes.append(contentsOf: string.utf8)
    }

    mutating func appendByte(_ byte: UInt8) {
        bytes.append(byte)
    }

    mutating func appendBytes(_ data: [UInt8]) {
        bytes.append(contentsOf: data)
    }

    mutating func appendZeros(_ count: Int) {
        guard count > 0 else { return }
        bytes.append(contentsOf: repeatElement(0, count: count))
    }

    mutating func appendUInt(_ value: UInt64) {
        if value == 0 {
            bytes.append(48)
            return
        }
        let start = bytes.count
        var v = value
        while v > 0 {
            bytes.append(UInt8(48 + v % 10))
            v /= 10
        }
        bytes[start...].reverse()
    }

    mutating func appendInt(_ value: Int) {
        if value < 0 {
            bytes.append(45)
            appendUInt(UInt64(-value))
        } else {
            appendUInt(UInt64(value))
        }
    }

    /// Fixed-point decimal with trailing zeros trimmed (e.g. 0.125, -3.5, 2).
    mutating func appendFloat(_ value: Float, decimals: Int = 6) {
        guard value.isFinite else {
            bytes.append(48)
            return
        }
        let places = max(0, min(8, decimals))
        var magnitude = Double(value)
        let negative = magnitude < 0
        if negative { magnitude = -magnitude }
        let factor = Self.powersOfTen[places]
        let scaled = (magnitude * factor).rounded()
        guard scaled < 9.0e15 else {
            append(String(value))
            return
        }
        let total = UInt64(scaled)
        let unit = UInt64(factor)
        let integerPart = total / unit
        var fraction = total % unit
        if negative && total != 0 { bytes.append(45) }
        appendUInt(integerPart)
        if places > 0 && fraction != 0 {
            bytes.append(46)
            var divisor = unit / 10
            while divisor > 0 && fraction != 0 {
                bytes.append(UInt8(48 + fraction / divisor))
                fraction %= divisor
                divisor /= 10
            }
        }
    }

    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
    }

    mutating func appendFloatLE(_ value: Float) {
        appendLE(value.bitPattern)
    }
}

/// Streams a `ByteBuffer` to disk in chunks so huge models never sit in memory twice.
final class FileSink {
    private let handle: FileHandle
    var buffer = ByteBuffer(capacity: 4 << 20)
    private let flushThreshold = 4 << 20

    init(url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
    }

    func flushIfNeeded() throws {
        if buffer.count >= flushThreshold { try flush() }
    }

    func flush() throws {
        guard buffer.count > 0 else { return }
        try handle.write(contentsOf: Data(buffer.bytes))
        buffer.removeAll()
    }

    func close() throws {
        try flush()
        try handle.close()
    }
}
