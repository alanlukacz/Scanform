import Foundation
import simd

enum ProcessingStage: Int, Sendable, CaseIterable {
    case merging, cropping, welding, cleaning, simplifying, smoothing, normals, texturing, analyzing

    var title: String {
        switch self {
        case .merging: return "Łączenie fragmentów skanu…"
        case .cropping: return "Przycinanie do obiektu…"
        case .welding: return "Spawanie wierzchołków…"
        case .cleaning: return "Usuwanie szumów i luźnych fragmentów…"
        case .simplifying: return "Optymalizacja dużej siatki…"
        case .smoothing: return "Wygładzanie powierzchni…"
        case .normals: return "Obliczanie normalnych…"
        case .texturing: return "Nakładanie tekstury z kamery…"
        case .analyzing: return "Analiza geometrii i brakujących fragmentów…"
        }
    }

    /// Share of the total progress bar for each stage.
    private var range: ClosedRange<Double> {
        switch self {
        case .merging: return 0.00...0.06
        case .cropping: return 0.06...0.09
        case .welding: return 0.09...0.18
        case .cleaning: return 0.18...0.25
        case .simplifying: return 0.25...0.32
        case .smoothing: return 0.32...0.42
        case .normals: return 0.42...0.45
        case .texturing: return 0.45...0.92
        case .analyzing: return 0.92...0.97
        }
    }

    func overallProgress(_ fraction: Double) -> Double {
        let f = max(0, min(1, fraction))
        return range.lowerBound + (range.upperBound - range.lowerBound) * f
    }
}

struct ProcessingInput: Sendable {
    var snapshots: [MeshAnchorSnapshot]
    var keyframes: [Keyframe]
    /// High-resolution surface from depth fusion (object scans).
    var fusedMesh: ScanMesh? = nil
    var region: TargetRegion?
    var options: MeshScanOptions
}

struct ProcessingOutput: Sendable {
    var mesh: ScanMesh
    var textureJPEG: Data?
    var analysis: MeshAnalysisReport
}

enum MeshProcessingError: LocalizedError {
    case insufficientGeometry
    case storeUnavailable

    var errorDescription: String? {
        switch self {
        case .insufficientGeometry:
            return "Zebrano za mało geometrii. Zeskanuj obiekt dokładniej lub powiększ ramkę skanowania."
        case .storeUnavailable:
            return "Nie można zapisać projektu."
        }
    }
}

/// Throttles progress callbacks so the main actor is not flooded.
final class ProgressReporter: @unchecked Sendable {
    private let handler: MeshProcessor.Progress
    private var lastStage: ProcessingStage?
    private var lastFraction: Double = -1

    init(_ handler: @escaping MeshProcessor.Progress) {
        self.handler = handler
    }

    func report(_ stage: ProcessingStage, _ fraction: Double) {
        if stage != lastStage || fraction - lastFraction >= 0.02 || fraction >= 1 {
            lastStage = stage
            lastFraction = fraction
            handler(stage, fraction)
        }
    }
}

/// LiDAR mesh pipeline: merge anchors → crop → weld → remove noise → (simplify) →
/// orient → Taubin smoothing → normals → camera texture → analysis.
/// Runs off the main thread and honours task cancellation.
enum MeshProcessor {
    typealias Progress = @Sendable (ProcessingStage, Double) -> Void

    static func process(_ input: ProcessingInput, progress: @escaping Progress) throws -> ProcessingOutput {
        let reporter = ProgressReporter(progress)
        let options = input.options

        reporter.report(.merging, 0)
        let fused = input.fusedMesh.flatMap { $0.triangleCount >= 300 ? $0 : nil }
        var mesh = try fused ?? merge(input.snapshots)
        reporter.report(.merging, 1)
        try Task.checkCancellation()

        if let region = input.region, options.useTargetRegion {
            reporter.report(.cropping, 0)
            mesh = fused != nil
                ? ObjectIsolation.isolate(mesh, region: region, removeGround: options.removeGround)
                : crop(mesh, to: region, removeGround: options.removeGround)
            reporter.report(.cropping, 1)
        }
        guard mesh.triangleCount >= 20 else { throw MeshProcessingError.insufficientGeometry }

        reporter.report(.welding, 0)
        if fused == nil { mesh = try MeshWelding.weld(mesh, tolerance: options.weldTolerance) }
        reporter.report(.welding, 1)

        reporter.report(.cleaning, 0)
        mesh = MeshCleanup.removeSmallComponents(mesh, minTriangles: options.minComponentTriangles, minFraction: options.minComponentFraction)
        try Task.checkCancellation()
        guard mesh.triangleCount >= 20 else { throw MeshProcessingError.insufficientGeometry }
        reporter.report(.cleaning, 1)

        if mesh.triangleCount > options.triangleBudget {
            reporter.report(.simplifying, 0)
            mesh = try MeshSimplifier.simplify(mesh, targetTriangles: options.triangleBudget)
            reporter.report(.simplifying, 1)
        }

        MeshCleanup.orientConsistently(&mesh)
        if fused != nil { _ = MeshHoleFiller.fill(&mesh, maxPerimeter: 0.12) }

        if options.smoothingIterations > 0 {
            reporter.report(.smoothing, 0)
            try MeshSmoothing.taubin(&mesh, iterations: options.smoothingIterations) { fraction in
                reporter.report(.smoothing, fraction)
            }
        }

        reporter.report(.normals, 0)
        mesh.recomputeNormals()
        reporter.report(.normals, 1)

        var texture: Data?
        if options.textureEnabled && !input.keyframes.isEmpty {
            reporter.report(.texturing, 0)
            if let textured = try MeshTexturer.texture(
                mesh,
                keyframes: input.keyframes,
                atlasSize: options.atlasSize,
                maxTexelsPerCell: options.maxTexelsPerCell,
                progress: { fraction in reporter.report(.texturing, fraction) }
            ) {
                mesh = textured.mesh
                texture = textured.jpeg
            }
        }

        reporter.report(.analyzing, 0)
        let analysis = MeshAnalyzer.analyze(mesh)
        reporter.report(.analyzing, 1)
        return ProcessingOutput(mesh: mesh, textureJPEG: texture, analysis: analysis)
    }

    /// Transforms every anchor to world space and concatenates them.
    static func merge(_ snapshots: [MeshAnchorSnapshot]) throws -> ScanMesh {
        var mesh = ScanMesh()
        let totalVertices = snapshots.reduce(0) { $0 + $1.vertexCount }
        let totalIndices = snapshots.reduce(0) { $0 + $1.faces.count }
        mesh.positions.reserveCapacity(totalVertices)
        mesh.normals.reserveCapacity(totalVertices)
        mesh.indices.reserveCapacity(totalIndices)
        for snapshot in snapshots {
            try Task.checkCancellation()
            let base = UInt32(mesh.positions.count)
            let transform = snapshot.transform
            let rotation = transform.upperLeft3x3
            for vertex in snapshot.vertices {
                mesh.positions.append(transform.transformPoint(vertex))
            }
            if snapshot.normals.count == snapshot.vertices.count {
                for normal in snapshot.normals { mesh.normals.append((rotation * normal).safeNormalized()) }
            } else {
                mesh.normals.append(contentsOf: [SIMD3<Float>](repeating: SIMD3<Float>(0, 1, 0), count: snapshot.vertices.count))
            }
            let count = snapshot.vertices.count
            var i = 0
            while i + 2 < snapshot.faces.count {
                let a = snapshot.faces[i], b = snapshot.faces[i + 1], c = snapshot.faces[i + 2]
                if Int(a) < count && Int(b) < count && Int(c) < count {
                    mesh.indices.append(base + a)
                    mesh.indices.append(base + b)
                    mesh.indices.append(base + c)
                }
                i += 3
            }
        }
        return mesh
    }

    /// Keeps triangles whose centroid lies inside the target region; optionally drops the support surface.
    static func crop(_ mesh: ScanMesh, to region: TargetRegion, removeGround: Bool) -> ScanMesh {
        let clearance: Float = removeGround ? 0.012 : -0.03
        var keep = [Bool](repeating: false, count: mesh.triangleCount)
        for t in 0..<mesh.triangleCount {
            let (a, b, c) = mesh.corners(t)
            let centroid = (a + b + c) / 3
            guard region.contains(centroid, margin: 0.01, floorClearance: clearance) else { continue }
            if removeGround {
                // Flat, upward facing triangles hugging the support plane are part of the ground.
                let normal = simd_cross(b - a, c - a).safeNormalized()
                let maxHeight = max(a.y, max(b.y, c.y)) - region.groundHeight
                if abs(normal.y) > 0.92 && maxHeight < 0.02 { continue }
            }
            keep[t] = true
        }
        return mesh.keepingTriangles(keep)
    }
}
