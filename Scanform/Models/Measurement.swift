import Foundation
import simd

enum MeasurementKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case distance, height, area

    var id: String { rawValue }

    var title: String {
        switch self {
        case .distance: return "Odległość"
        case .height: return "Wysokość"
        case .area: return "Powierzchnia"
        }
    }

    var systemImage: String {
        switch self {
        case .distance: return "ruler"
        case .height: return "arrow.up.and.down"
        case .area: return "skew"
        }
    }

    var instruction: String {
        switch self {
        case .distance: return "Dotknij dwóch punktów na modelu."
        case .height: return "Dotknij punktu dolnego i górnego – liczona jest różnica wysokości."
        case .area: return "Dotknij co najmniej 3 narożników powierzchni, potem „Zakończ”."
        }
    }

    var requiredPoints: Int {
        switch self {
        case .distance, .height: return 2
        case .area: return 3
        }
    }
}

struct SavedMeasurement: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var kind: MeasurementKind
    var points: [SIMD3<Float>]
    var createdAt = Date()

    var isComplete: Bool { points.count >= kind.requiredPoints }

    /// Value in meters (distance/height) or square meters (area).
    var value: Float {
        switch kind {
        case .distance:
            guard points.count >= 2 else { return 0 }
            return simd_distance(points[0], points[1])
        case .height:
            guard points.count >= 2 else { return 0 }
            return abs(points[1].y - points[0].y)
        case .area:
            return polygonArea3D(points)
        }
    }

    func formatted(_ unit: LengthUnit) -> String {
        switch kind {
        case .distance, .height: return Fmt.length(value, unit)
        case .area: return Fmt.area(value, unit)
        }
    }

    /// Anchor point for the 3D label.
    var labelPosition: SIMD3<Float> {
        guard !points.isEmpty else { return .zero }
        switch kind {
        case .distance:
            return points.count >= 2 ? (points[0] + points[1]) / 2 : points[0]
        case .height:
            guard points.count >= 2 else { return points[0] }
            let low = points[0].y < points[1].y ? points[0] : points[1]
            let high = points[0].y < points[1].y ? points[1] : points[0]
            return SIMD3<Float>(low.x, (low.y + high.y) / 2, low.z)
        case .area:
            return points.reduce(SIMD3<Float>(repeating: 0), +) / Float(points.count)
        }
    }
}
