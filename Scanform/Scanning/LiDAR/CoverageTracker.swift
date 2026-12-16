import Foundation
import simd

struct CoverageSnapshot: Equatable {
    /// 24 azimuth sectors around the object, 0…1 (0.5 = one height band, 1 = both).
    var sectors: [Float]
    /// 0…1 coverage from above.
    var top: Float
    var completeness: Float
    var missingHint: String?

    static let sectorCount = 24
    static let empty = CoverageSnapshot(sectors: Array(repeating: 0, count: sectorCount), top: 0, completeness: 0, missingHint: nil)
}

/// Tracks from which directions the object inside the target region has been observed.
/// Used to show the coverage ring and to point the user towards missing views.
final class CoverageTracker {
    private let center: SIMD3<Float>
    private let yaw: Float
    private let maxDistance: Float
    private var low = [Bool](repeating: false, count: CoverageSnapshot.sectorCount)
    private var mid = [Bool](repeating: false, count: CoverageSnapshot.sectorCount)
    private var high = [Bool](repeating: false, count: CoverageSnapshot.sectorCount)
    private var referenceSector: Int?

    init(region: TargetRegion) {
        center = region.midCenter
        yaw = region.yaw
        maxDistance = max(2.5, max(region.size.x, region.size.z) * 5)
    }

    /// Returns `true` when a new sector became covered.
    @discardableResult
    func update(cameraTransform: simd_float4x4) -> Bool {
        let position = cameraTransform.translation
        let toCenter = center - position
        let distance = simd_length(toCenter)
        guard distance > 0.12, distance < maxDistance else { return false }
        let forward = (-cameraTransform.columns.2.xyz).safeNormalized()
        guard simd_dot(toCenter / distance, forward) > 0.82 else { return false } // looking at the object (±35°)

        let d = -toCenter // object → camera
        let c = cos(-yaw), s = sin(-yaw)
        let localX = c * d.x + s * d.z
        let localZ = -s * d.x + c * d.z
        let azimuth = atan2(localX, localZ)
        let count = CoverageSnapshot.sectorCount
        var sector = Int(((azimuth + .pi) / (2 * .pi)) * Float(count))
        sector = min(max(sector, 0), count - 1)
        if referenceSector == nil { referenceSector = sector }

        let elevation = asin(max(-1, min(1, d.y / distance))) * 180 / .pi
        if elevation > 55 {
            if !high[sector] { high[sector] = true; return true }
        } else if elevation > 20 {
            if !mid[sector] { mid[sector] = true; return true }
        } else {
            if !low[sector] { low[sector] = true; return true }
        }
        return false
    }

    var snapshot: CoverageSnapshot {
        let count = CoverageSnapshot.sectorCount
        var sectors = [Float](repeating: 0, count: count)
        var ringCovered = 0
        var bothCovered = 0
        for i in 0..<count {
            sectors[i] = (low[i] ? 0.5 : 0) + (mid[i] ? 0.5 : 0)
            if low[i] || mid[i] { ringCovered += 1 }
            if low[i] && mid[i] { bothCovered += 1 }
        }
        let topCount = high.filter { $0 }.count
        let top = min(1, Float(topCount) / 4)
        let completeness = Float(ringCovered) / Float(count) * 0.6 + Float(bothCovered) / Float(count) * 0.25 + top * 0.15
        return CoverageSnapshot(sectors: sectors, top: top, completeness: min(1, completeness), missingHint: missingHint(topCount: topCount, ringCovered: ringCovered))
    }

    private func missingHint(topCount: Int, ringCovered: Int) -> String? {
        let count = CoverageSnapshot.sectorCount
        guard let reference = referenceSector else { return nil }
        // Largest circular run of uncovered sectors.
        var bestStart = -1, bestLength = 0
        for start in 0..<count where !(low[start] || mid[start]) {
            var length = 0
            while length < count && !(low[(start + length) % count] || mid[(start + length) % count]) { length += 1 }
            if length > bestLength { bestLength = length; bestStart = start }
        }
        if bestLength >= 3 {
            let middle = (bestStart + bestLength / 2) % count
            let offset = (middle - reference + count) % count
            let degrees = offset * 360 / count
            if degrees >= 135 && degrees <= 225 { return "Brakuje ujęć z tyłu obiektu" }
            if degrees > 45 && degrees < 135 { return "Brakuje ujęć z jednego boku obiektu" }
            if degrees > 225 && degrees < 315 { return "Brakuje ujęć z drugiego boku obiektu" }
            return "Brakuje ujęć z przodu obiektu"
        }
        if ringCovered >= count - 2 && topCount == 0 { return "Zeskanuj obiekt także od góry" }
        if ringCovered >= count - 2 && mid.filter({ $0 }).count < count / 2 { return "Zrób okrążenie z wyższego kąta" }
        return nil
    }
}
