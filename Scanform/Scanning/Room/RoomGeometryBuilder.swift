#if canImport(RoomPlan)
import Foundation
import RoomPlan
import simd

/// Builds an editable, colour-coded mesh directly from RoomPlan's parametric result
/// (walls, floor, doors, windows, openings, furniture boxes) – independent of the USDZ exporter.
enum RoomGeometryBuilder {
    private static let wallColor = SIMD3<Float>(0.86, 0.87, 0.90)
    private static let floorColor = SIMD3<Float>(0.42, 0.45, 0.52)
    private static let doorColor = SIMD3<Float>(0.80, 0.58, 0.36)
    private static let windowColor = SIMD3<Float>(0.45, 0.78, 0.98)
    private static let openingColor = SIMD3<Float>(0.62, 0.66, 0.74)
    private static let objectColor = SIMD3<Float>(0.30, 0.56, 1.00)

    static func mesh(from room: CapturedRoom) -> ScanMesh {
        var mesh = ScanMesh()
        for wall in room.walls {
            addBox(&mesh, transform: wall.transform, size: SIMD3<Float>(wall.dimensions.x, wall.dimensions.y, 0.08), color: wallColor)
        }
        for door in room.doors {
            addBox(&mesh, transform: door.transform, size: SIMD3<Float>(door.dimensions.x, door.dimensions.y, 0.11), color: doorColor)
        }
        for window in room.windows {
            addBox(&mesh, transform: window.transform, size: SIMD3<Float>(window.dimensions.x, window.dimensions.y, 0.11), color: windowColor)
        }
        for opening in room.openings {
            addBox(&mesh, transform: opening.transform, size: SIMD3<Float>(opening.dimensions.x, opening.dimensions.y, 0.10), color: openingColor)
        }
        for object in room.objects {
            addBox(&mesh, transform: object.transform, size: object.dimensions, color: objectColor)
        }
        for floor in room.floors {
            addFloor(&mesh, floor: floor)
        }
        mesh.recomputeNormals()
        return mesh
    }

    static func summary(from room: CapturedRoom) -> RoomSummary {
        var categories: [String: Int] = [:]
        for object in room.objects {
            categories[categoryName(object.category), default: 0] += 1
        }
        var floorArea: Float = 0
        for floor in room.floors {
            let corners = floor.polygonCorners
            if corners.count >= 3 {
                floorArea += polygonArea3D(corners)
            } else {
                floorArea += floor.dimensions.x * max(floor.dimensions.y, floor.dimensions.z)
            }
        }
        let wallHeight = room.walls.map { $0.dimensions.y }.max() ?? 0
        return RoomSummary(
            wallCount: room.walls.count,
            doorCount: room.doors.count,
            windowCount: room.windows.count,
            openingCount: room.openings.count,
            objectCount: room.objects.count,
            floorArea: floorArea,
            wallHeight: wallHeight,
            objectCategories: categories
        )
    }

    static func categoryName(_ category: CapturedRoom.Object.Category) -> String {
        switch category {
        case .storage: return "Szafki / regały"
        case .refrigerator: return "Lodówki"
        case .stove: return "Kuchenki"
        case .bed: return "Łóżka"
        case .sink: return "Zlewy"
        case .washerDryer: return "Pralki / suszarki"
        case .toilet: return "Toalety"
        case .bathtub: return "Wanny"
        case .oven: return "Piekarniki"
        case .dishwasher: return "Zmywarki"
        case .table: return "Stoły"
        case .sofa: return "Sofy"
        case .chair: return "Krzesła"
        case .fireplace: return "Kominki"
        case .television: return "Telewizory"
        case .stairs: return "Schody"
        @unknown default: return "Inne"
        }
    }

    /// Axis-aligned box in the element's local frame, flat-shaded (24 vertices).
    private static func addBox(_ mesh: inout ScanMesh, transform: simd_float4x4, size: SIMD3<Float>, color: SIMD3<Float>) {
        let h = simd_max(size, SIMD3<Float>(repeating: 0.01)) / 2
        let faces: [(normal: SIMD3<Float>, corners: [SIMD3<Float>])] = [
            (SIMD3<Float>(1, 0, 0), [SIMD3<Float>(h.x, -h.y, -h.z), SIMD3<Float>(h.x, h.y, -h.z), SIMD3<Float>(h.x, h.y, h.z), SIMD3<Float>(h.x, -h.y, h.z)]),
            (SIMD3<Float>(-1, 0, 0), [SIMD3<Float>(-h.x, -h.y, h.z), SIMD3<Float>(-h.x, h.y, h.z), SIMD3<Float>(-h.x, h.y, -h.z), SIMD3<Float>(-h.x, -h.y, -h.z)]),
            (SIMD3<Float>(0, 1, 0), [SIMD3<Float>(-h.x, h.y, -h.z), SIMD3<Float>(-h.x, h.y, h.z), SIMD3<Float>(h.x, h.y, h.z), SIMD3<Float>(h.x, h.y, -h.z)]),
            (SIMD3<Float>(0, -1, 0), [SIMD3<Float>(-h.x, -h.y, h.z), SIMD3<Float>(-h.x, -h.y, -h.z), SIMD3<Float>(h.x, -h.y, -h.z), SIMD3<Float>(h.x, -h.y, h.z)]),
            (SIMD3<Float>(0, 0, 1), [SIMD3<Float>(h.x, -h.y, h.z), SIMD3<Float>(h.x, h.y, h.z), SIMD3<Float>(-h.x, h.y, h.z), SIMD3<Float>(-h.x, -h.y, h.z)]),
            (SIMD3<Float>(0, 0, -1), [SIMD3<Float>(-h.x, -h.y, -h.z), SIMD3<Float>(-h.x, h.y, -h.z), SIMD3<Float>(h.x, h.y, -h.z), SIMD3<Float>(h.x, -h.y, -h.z)])
        ]
        for face in faces {
            let base = UInt32(mesh.positions.count)
            for corner in face.corners {
                mesh.positions.append(transform.transformPoint(corner))
                mesh.colors.append(color)
            }
            // Corners are listed so that (0,1,2),(0,2,3) winds counter-clockwise seen from outside.
            mesh.indices.append(contentsOf: [base, base + 1, base + 2, base, base + 2, base + 3])
        }
    }

    private static func addFloor(_ mesh: inout ScanMesh, floor: CapturedRoom.Surface) {
        let corners = floor.polygonCorners.map { floor.transform.transformPoint($0) }
        guard corners.count >= 3 else { return }
        let base = UInt32(mesh.positions.count)
        for corner in corners {
            mesh.positions.append(corner)
            mesh.colors.append(floorColor)
        }
        let polygon = corners.map { SIMD2<Float>($0.x, $0.z) }
        for triangle in earClip(polygon) {
            let (a, b, c) = triangle
            // Make the floor face upwards.
            let pa = corners[a], pb = corners[b], pc = corners[c]
            if simd_cross(pb - pa, pc - pa).y >= 0 {
                mesh.indices.append(contentsOf: [base + UInt32(a), base + UInt32(b), base + UInt32(c)])
            } else {
                mesh.indices.append(contentsOf: [base + UInt32(a), base + UInt32(c), base + UInt32(b)])
            }
        }
    }

    /// Ear clipping triangulation of a simple polygon (handles L-shaped rooms).
    static func earClip(_ polygon: [SIMD2<Float>]) -> [(Int, Int, Int)] {
        var indices = Array(polygon.indices)
        guard indices.count >= 3 else { return [] }
        var signedArea: Float = 0
        for i in 0..<polygon.count {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            signedArea += a.x * b.y - b.x * a.y
        }
        if signedArea < 0 { indices.reverse() }

        func cross(_ o: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        func inTriangle(_ p: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) -> Bool {
            cross(a, b, p) >= 0 && cross(b, c, p) >= 0 && cross(c, a, p) >= 0
        }

        var result: [(Int, Int, Int)] = []
        var guardCounter = 0
        while indices.count > 3 && guardCounter < 10_000 {
            guardCounter += 1
            var clipped = false
            for i in 0..<indices.count {
                let prev = indices[(i + indices.count - 1) % indices.count]
                let current = indices[i]
                let next = indices[(i + 1) % indices.count]
                let a = polygon[prev], b = polygon[current], c = polygon[next]
                guard cross(a, b, c) > 1e-9 else { continue }
                var containsOther = false
                for other in indices where other != prev && other != current && other != next {
                    if inTriangle(polygon[other], a, b, c) { containsOther = true; break }
                }
                if containsOther { continue }
                result.append((prev, current, next))
                indices.remove(at: i)
                clipped = true
                break
            }
            if !clipped { break }
        }
        if indices.count == 3 { result.append((indices[0], indices[1], indices[2])) }
        return result
    }
}
#endif
