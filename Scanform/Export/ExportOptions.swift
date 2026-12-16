import Foundation
import simd

struct ExportOptions: Hashable, Sendable {
    var format: ExportFormat
    var scale: ExportScale
    /// Rotate so that Z points up (3D printing / many CAD tools). USDZ always stays Y-up.
    var zUp: Bool
    /// Move the model so it is centred on X/Z and stands on the origin.
    var centerOnOrigin: Bool
    var includeColors: Bool
    var includeTexture: Bool
    /// For USDZ: share the untouched RoomPlan / Object Capture model when available.
    var preferOriginalModel: Bool
}

/// Coordinate conversion applied by every writer.
struct ExportTransform {
    let offset: SIMD3<Float>
    let scale: Float
    let zUp: Bool

    init(bounds: BoundingBox, options: ExportOptions, allowZUp: Bool = true) {
        if options.centerOnOrigin && bounds.isValid {
            offset = SIMD3<Float>(bounds.center.x, bounds.lower.y, bounds.center.z)
        } else {
            offset = .zero
        }
        scale = options.scale.factor
        zUp = allowZUp && options.zUp
    }

    @inline(__always)
    func point(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let q = (p - offset) * scale
        return zUp ? SIMD3<Float>(q.x, -q.z, q.y) : q
    }

    @inline(__always)
    func normal(_ n: SIMD3<Float>) -> SIMD3<Float> {
        zUp ? SIMD3<Float>(n.x, -n.z, n.y) : n
    }

    /// Decimal places that keep sub-millimetre precision in the chosen unit.
    var decimals: Int {
        switch scale {
        case 1000: return 3
        case 100: return 4
        default: return 6
        }
    }
}

enum ExportError: LocalizedError {
    case emptyMesh
    case fileTooLarge
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .emptyMesh: return "Model nie zawiera geometrii do eksportu."
        case .fileTooLarge: return "Plik jest za duży dla formatu ZIP/USDZ (ponad 4 GB)."
        case .writeFailed(let reason): return "Nie udało się zapisać pliku: \(reason)"
        }
    }
}
