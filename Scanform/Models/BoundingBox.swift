import Foundation
import simd

struct BoundingBox: Codable, Hashable, Sendable {
    var lower: SIMD3<Float>
    var upper: SIMD3<Float>

    static let empty = BoundingBox(
        lower: SIMD3<Float>(repeating: .greatestFiniteMagnitude),
        upper: SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
    )

    init(lower: SIMD3<Float>, upper: SIMD3<Float>) {
        self.lower = lower
        self.upper = upper
    }

    init<S: Sequence>(points: S) where S.Element == SIMD3<Float> {
        var box = BoundingBox.empty
        for point in points { box.include(point) }
        self = box
    }

    var isValid: Bool { lower.x <= upper.x && lower.y <= upper.y && lower.z <= upper.z }
    var size: SIMD3<Float> { isValid ? upper - lower : .zero }
    var center: SIMD3<Float> { isValid ? (lower + upper) * 0.5 : .zero }
    var diagonal: Float { simd_length(size) }
    var radius: Float { diagonal * 0.5 }

    mutating func include(_ point: SIMD3<Float>) {
        lower = simd_min(lower, point)
        upper = simd_max(upper, point)
    }

    func contains(_ point: SIMD3<Float>, margin: Float = 0) -> Bool {
        point.x >= lower.x - margin && point.y >= lower.y - margin && point.z >= lower.z - margin &&
            point.x <= upper.x + margin && point.y <= upper.y + margin && point.z <= upper.z + margin
    }

    /// Returns the sub-box described by normalized ranges (0...1) on each axis.
    func subBox(minFraction: SIMD3<Float>, maxFraction: SIMD3<Float>) -> BoundingBox {
        let s = size
        return BoundingBox(lower: lower + s * minFraction, upper: lower + s * maxFraction)
    }

    var corners: [SIMD3<Float>] {
        [
            SIMD3<Float>(lower.x, lower.y, lower.z), SIMD3<Float>(upper.x, lower.y, lower.z),
            SIMD3<Float>(upper.x, lower.y, upper.z), SIMD3<Float>(lower.x, lower.y, upper.z),
            SIMD3<Float>(lower.x, upper.y, lower.z), SIMD3<Float>(upper.x, upper.y, lower.z),
            SIMD3<Float>(upper.x, upper.y, upper.z), SIMD3<Float>(lower.x, upper.y, upper.z)
        ]
    }
}
