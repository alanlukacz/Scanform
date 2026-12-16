import Foundation
import simd

/// Geometry statistics computed after processing or editing.
struct MeshAnalysisReport: Codable, Hashable, Sendable {
    var vertexCount: Int
    var triangleCount: Int
    var bounds: BoundingBox
    var surfaceArea: Float
    /// Enclosed volume relative to the lowest point (see `ScanMesh.enclosedVolume`).
    var volume: Float
    var isWatertight: Bool
    var boundaryEdgeCount: Int
    /// Number of open boundary loops (holes / missing fragments). The biggest loop is usually
    /// the natural border of the scan (e.g. the removed ground), so it is reported separately.
    var boundaryLoopCount: Int
    var largestLoopPerimeter: Float
    var holeCount: Int
    /// Minimal-area footprint rectangle on the ground plane (true width/length regardless of rotation).
    var footprintWidth: Float
    var footprintLength: Float
    var footprintAngle: Float

    var size: SIMD3<Float> { bounds.size }
}

/// Summary of a RoomPlan capture.
struct RoomSummary: Codable, Hashable, Sendable {
    var wallCount: Int
    var doorCount: Int
    var windowCount: Int
    var openingCount: Int
    var objectCount: Int
    var floorArea: Float
    var wallHeight: Float
    var objectCategories: [String: Int]

    var estimatedVolume: Float { floorArea * wallHeight }
}

struct ScanProject: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var name: String
    var createdAt: Date
    var modifiedAt: Date
    var mode: ScanMode
    var method: CaptureMethod
    var scanDuration: TimeInterval
    var analysis: MeshAnalysisReport?
    var roomSummary: RoomSummary?
    var measurements: [SavedMeasurement]
    var hasTexture: Bool
    var hasVertexColors: Bool
    /// The original model produced by RoomPlan / Object Capture is still valid (geometry not edited).
    var hasOriginalModel: Bool
    var isEdited: Bool
    var fileSizeBytes: Int64

    var methodBadge: String { method.title }

    static func defaultName(for mode: ScanMode, date: Date = Date()) -> String {
        let prefix: String
        switch mode {
        case .object: prefix = "Obiekt"
        case .room: prefix = "Pomieszczenie"
        case .space: prefix = "Przestrzeń"
        case .custom: prefix = "Skan"
        }
        return "\(prefix) \(date.formatted(.dateTime.day().month(.twoDigits).hour().minute()))"
    }
}

/// Output of any capture pipeline, ready to be persisted by `ProjectStore`.
struct ScanResult: Sendable {
    var name: String
    var mode: ScanMode
    var method: CaptureMethod
    var mesh: ScanMesh
    var textureJPEG: Data?
    /// Optional original model (USDZ) that is moved into the project folder.
    var sourceModelURL: URL?
    var duration: TimeInterval
    var roomSummary: RoomSummary?
    var analysis: MeshAnalysisReport?
}
