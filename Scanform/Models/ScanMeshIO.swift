import Foundation
import simd

enum ScanMeshIOError: LocalizedError {
    case corrupted
    case unsupportedVersion(UInt32)

    var errorDescription: String? {
        switch self {
        case .corrupted: return "Plik siatki jest uszkodzony."
        case .unsupportedVersion(let version): return "Nieobsługiwana wersja pliku siatki (\(version))."
        }
    }
}

/// Compact little-endian binary container for `ScanMesh` (mesh.bin).
///
/// Layout: header (6 × UInt32: magic, version, vertexCount, indexCount, flags, reserved),
/// positions (3 × Float32 per vertex), normals (optional), colors (optional, 3 × UInt8 + padding to 4 bytes),
/// indices (UInt32), corner UVs (optional, 2 × Float32 per index).
extension ScanMesh {
    private static let magic: UInt32 = 0x314D_4653 // "SFM1"
    private static let version: UInt32 = 1

    private struct Flags: OptionSet {
        let rawValue: UInt32
        static let normals = Flags(rawValue: 1 << 0)
        static let colors = Flags(rawValue: 1 << 1)
        static let uvs = Flags(rawValue: 1 << 2)
    }

    func write(to url: URL) throws {
        var flags: Flags = []
        if hasNormals { flags.insert(.normals) }
        if hasColors { flags.insert(.colors) }
        if hasUVs { flags.insert(.uvs) }

        var data = Data()
        data.reserveCapacity(24 + positions.count * 28 + indices.count * 12)
        let header: [UInt32] = [Self.magic, Self.version, UInt32(positions.count), UInt32(indices.count), flags.rawValue, 0]
        data.appendRaw(header)
        data.appendRaw(Self.pack3(positions))
        if flags.contains(.normals) { data.appendRaw(Self.pack3(normals)) }
        if flags.contains(.colors) {
            var bytes = [UInt8]()
            bytes.reserveCapacity(colors.count * 3 + 3)
            for color in colors {
                let clamped = simd_clamp(color, SIMD3<Float>(repeating: 0), SIMD3<Float>(repeating: 1)) * 255
                bytes.append(UInt8(clamped.x.rounded()))
                bytes.append(UInt8(clamped.y.rounded()))
                bytes.append(UInt8(clamped.z.rounded()))
            }
            while bytes.count % 4 != 0 { bytes.append(0) }
            data.appendRaw(bytes)
        }
        data.appendRaw(indices)
        if flags.contains(.uvs) {
            var packed = [Float]()
            packed.reserveCapacity(cornerUVs.count * 2)
            for uv in cornerUVs {
                packed.append(uv.x)
                packed.append(uv.y)
            }
            data.appendRaw(packed)
        }
        try data.write(to: url, options: .atomic)
    }

    static func read(from url: URL) throws -> ScanMesh {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        var reader = BinaryReader(data: data)
        guard try reader.read(UInt32.self) == magic else { throw ScanMeshIOError.corrupted }
        let fileVersion = try reader.read(UInt32.self)
        guard fileVersion == version else { throw ScanMeshIOError.unsupportedVersion(fileVersion) }
        let vertexCount = Int(try reader.read(UInt32.self))
        let indexCount = Int(try reader.read(UInt32.self))
        let flags = Flags(rawValue: try reader.read(UInt32.self))
        _ = try reader.read(UInt32.self)

        var mesh = ScanMesh()
        mesh.positions = unpack3(try reader.readArray(Float.self, count: vertexCount * 3))
        if flags.contains(.normals) {
            mesh.normals = unpack3(try reader.readArray(Float.self, count: vertexCount * 3))
        }
        if flags.contains(.colors) {
            let padded = (vertexCount * 3 + 3) / 4 * 4
            let bytes = try reader.readArray(UInt8.self, count: padded)
            mesh.colors = (0..<vertexCount).map { i in
                SIMD3<Float>(Float(bytes[i * 3]), Float(bytes[i * 3 + 1]), Float(bytes[i * 3 + 2])) / 255
            }
        }
        mesh.indices = try reader.readArray(UInt32.self, count: indexCount)
        if flags.contains(.uvs) {
            let packed = try reader.readArray(Float.self, count: indexCount * 2)
            mesh.cornerUVs = (0..<indexCount).map { SIMD2<Float>(packed[$0 * 2], packed[$0 * 2 + 1]) }
        }
        if let maxIndex = mesh.indices.max(), Int(maxIndex) >= vertexCount { throw ScanMeshIOError.corrupted }
        if !mesh.hasNormals { mesh.recomputeNormals() }
        return mesh
    }

    static func pack3(_ vectors: [SIMD3<Float>]) -> [Float] {
        var out = [Float]()
        out.reserveCapacity(vectors.count * 3)
        for v in vectors {
            out.append(v.x)
            out.append(v.y)
            out.append(v.z)
        }
        return out
    }

    static func unpack3(_ floats: [Float]) -> [SIMD3<Float>] {
        let count = floats.count / 3
        var out = [SIMD3<Float>]()
        out.reserveCapacity(count)
        for i in 0..<count {
            out.append(SIMD3<Float>(floats[i * 3], floats[i * 3 + 1], floats[i * 3 + 2]))
        }
        return out
    }
}

extension Data {
    mutating func appendRaw<T>(_ array: [T]) {
        array.withUnsafeBytes { raw in
            append(contentsOf: raw)
        }
    }
}

struct BinaryReader {
    let data: Data
    private(set) var offset = 0

    init(data: Data) {
        self.data = data
    }

    mutating func read<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        let size = MemoryLayout<T>.size
        guard offset + size <= data.count else { throw ScanMeshIOError.corrupted }
        let start = offset
        let value = data.withUnsafeBytes { raw in raw.loadUnaligned(fromByteOffset: start, as: T.self) }
        offset += size
        return T(littleEndian: value)
    }

    mutating func readArray<T>(_ type: T.Type, count: Int) throws -> [T] {
        let byteCount = count * MemoryLayout<T>.stride
        guard count >= 0, offset + byteCount <= data.count else { throw ScanMeshIOError.corrupted }
        let start = offset
        let result = Array<T>(unsafeUninitializedCapacity: count) { buffer, initialized in
            data.withUnsafeBytes { raw in
                let source = UnsafeRawBufferPointer(rebasing: raw[start..<(start + byteCount)])
                UnsafeMutableRawBufferPointer(buffer).copyMemory(from: source)
            }
            initialized = count
        }
        offset += byteCount
        return result
    }
}
