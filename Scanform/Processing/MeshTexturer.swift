import Foundation
import simd

/// Projects camera keyframes onto the mesh and bakes a texture atlas.
///
/// Every triangle gets its own half of a small square cell in the atlas (a "per-triangle" atlas,
/// no UV unwrapping needed). For each triangle the best keyframe is chosen (facing angle, distance,
/// position in the image, LiDAR depth occlusion test, motion blur), then every texel of the
/// triangle is mapped back to 3D and sampled from that photo.
enum MeshTexturer {
    struct Result {
        var mesh: ScanMesh
        var jpeg: Data
    }

    private struct Texel {
        let dx: Int
        let dy: Int
        let weights: SIMD3<Float>
    }

    struct FrameProjector {
        let view: simd_float4x4
        let position: SIMD3<Float>
        let fx: Float, fy: Float, cx: Float, cy: Float
        let width: Float, height: Float
        let depth: [UInt16]
        let depthWidth: Int, depthHeight: Int
        let penalty: Float

        init(_ keyframe: Keyframe) {
            view = keyframe.cameraTransform.inverse
            position = keyframe.cameraTransform.translation
            fx = keyframe.intrinsics[0][0]
            fy = keyframe.intrinsics[1][1]
            cx = keyframe.intrinsics[2][0]
            cy = keyframe.intrinsics[2][1]
            width = Float(keyframe.width)
            height = Float(keyframe.height)
            depth = keyframe.depth
            depthWidth = keyframe.depthWidth
            depthHeight = keyframe.depthHeight
            penalty = keyframe.motionPenalty
        }

        /// Pixel coordinates (x right, y down) and depth in front of the camera.
        @inline(__always)
        func project(_ p: SIMD3<Float>) -> SIMD3<Float>? {
            let c = view * SIMD4<Float>(p.x, p.y, p.z, 1)
            let z = -c.z
            guard z > 0.05 else { return nil }
            return SIMD3<Float>(fx * c.x / z + cx, -fy * c.y / z + cy, z)
        }

        @inline(__always)
        func inside(_ q: SIMD3<Float>, margin: Float) -> Bool {
            q.x >= margin && q.y >= margin && q.x <= width - margin && q.y <= height - margin
        }

        /// LiDAR occlusion test: the point must not be behind the surface seen by the sensor.
        @inline(__always)
        func visible(_ q: SIMD3<Float>) -> Bool {
            guard depthWidth > 0, depthHeight > 0, depth.count == depthWidth * depthHeight else { return true }
            let dx = Int(q.x / width * Float(depthWidth))
            let dy = Int(q.y / height * Float(depthHeight))
            guard dx >= 0, dy >= 0, dx < depthWidth, dy < depthHeight else { return false }
            let raw = depth[dy * depthWidth + dx]
            if raw == 0 { return true }
            let measured = Float(raw) / 1000
            return q.z <= measured + 0.03 + 0.02 * measured
        }
    }

    static func texture(
        _ input: ScanMesh,
        keyframes: [Keyframe],
        atlasSize: Int,
        maxTexelsPerCell: Int,
        progress: (Double) -> Void
    ) throws -> Result? {
        let triangleCount = input.triangleCount
        guard triangleCount > 0, !keyframes.isEmpty else { return nil }
        let frames = keyframes.map { FrameProjector($0) }

        // Atlas layout.
        let cellsNeeded = (triangleCount + 1) / 2
        let perSide = Int(ceil(sqrt(Double(cellsNeeded))))
        var side = max(1024, atlasSize)
        var cell = side / perSide
        if cell < 4 && side < 4096 {
            side = 4096
            cell = side / perSide
        }
        guard cell >= 3 else { return nil }
        cell = min(cell, max(3, maxTexelsPerCell))
        let atlasSide = perSide * cell

        // 1. Best keyframe per triangle.
        var best = [Int32](repeating: -1, count: triangleCount)
        try frames.withUnsafeBufferPointer { frameBuffer in
            for t in 0..<triangleCount {
                if t & 1023 == 0 {
                    try Task.checkCancellation()
                    progress(0.45 * Double(t) / Double(triangleCount))
                }
                let (a, b, c) = input.corners(t)
                let cross = simd_cross(b - a, c - a)
                let crossLength = simd_length(cross)
                guard crossLength > 1e-10 else { continue }
                let normal = cross / crossLength
                let centroid = (a + b + c) / 3

                var bestScore: Float = 0
                var bestIndex: Int32 = -1
                var fallbackScore: Float = 0
                var fallbackIndex: Int32 = -1
                for fi in 0..<frameBuffer.count {
                    let toCamera = frameBuffer[fi].position - centroid
                    let distance = simd_length(toCamera)
                    guard distance > 0.05 else { continue }
                    let cosine = simd_dot(normal, toCamera) / distance
                    guard cosine > 0.05 else { continue }
                    guard let qc = frameBuffer[fi].project(centroid), frameBuffer[fi].inside(qc, margin: 2) else { continue }
                    let relaxed = cosine / distance
                    if relaxed > fallbackScore {
                        fallbackScore = relaxed
                        fallbackIndex = Int32(fi)
                    }
                    guard cosine > 0.25, frameBuffer[fi].visible(qc),
                          let qa = frameBuffer[fi].project(a), frameBuffer[fi].inside(qa, margin: 1),
                          let qb = frameBuffer[fi].project(b), frameBuffer[fi].inside(qb, margin: 1),
                          let qcc = frameBuffer[fi].project(c), frameBuffer[fi].inside(qcc, margin: 1) else { continue }
                    let rx = (qc.x - frameBuffer[fi].cx) / (frameBuffer[fi].width * 0.5)
                    let ry = (qc.y - frameBuffer[fi].cy) / (frameBuffer[fi].height * 0.5)
                    let centerWeight = 1 - 0.35 * min(1, rx * rx + ry * ry)
                    let score = cosine * cosine * centerWeight / max(distance, 0.15) / (1 + frameBuffer[fi].penalty)
                    if score > bestScore {
                        bestScore = score
                        bestIndex = Int32(fi)
                    }
                }
                best[t] = bestIndex >= 0 ? bestIndex : fallbackIndex
            }
        }

        // 2. Group triangles by keyframe so every JPEG is decoded only once.
        var buckets = [[Int32]](repeating: [], count: frames.count)
        var untextured: [Int32] = []
        for t in 0..<triangleCount {
            let frame = Int(best[t])
            if frame >= 0 { buckets[frame].append(Int32(t)) } else { untextured.append(Int32(t)) }
        }

        let templates = [texelTemplate(cell: cell, half: 0), texelTemplate(cell: cell, half: 1)]
        let uvCorners = [cornerPixels(cell: cell, half: 0), cornerPixels(cell: cell, half: 1)]
        var atlas = RGBAImage(width: atlasSide, height: atlasSide, fill: 0)
        let neutral = SIMD3<Float>(repeating: 150)

        func cellOrigin(_ triangle: Int) -> (x: Int, y: Int) {
            let cellIndex = triangle / 2
            return ((cellIndex % perSide) * cell, (cellIndex / perSide) * cell)
        }

        // 3. Fill texels.
        var processed = 0
        for (frameIndex, bucket) in buckets.enumerated() where !bucket.isEmpty {
            try Task.checkCancellation()
            guard let image = ImageCoding.decode(keyframes[frameIndex].jpeg) else {
                untextured.append(contentsOf: bucket)
                continue
            }
            let projector = frames[frameIndex]
            let scaleX = Float(image.width) / projector.width
            let scaleY = Float(image.height) / projector.height
            for triangle in bucket {
                let t = Int(triangle)
                let origin = cellOrigin(t)
                let (a, b, c) = input.corners(t)
                for texel in templates[t & 1] {
                    let world = a * texel.weights.x + b * texel.weights.y + c * texel.weights.z
                    let color: SIMD3<Float>
                    if let q = projector.project(world) {
                        color = image.sample(q.x * scaleX, q.y * scaleY)
                    } else {
                        color = neutral
                    }
                    atlas.set(origin.x + texel.dx, origin.y + texel.dy, color)
                }
            }
            processed += bucket.count
            progress(0.45 + 0.5 * Double(processed) / Double(triangleCount))
        }
        for triangle in untextured {
            let t = Int(triangle)
            let origin = cellOrigin(t)
            for texel in templates[t & 1] {
                atlas.set(origin.x + texel.dx, origin.y + texel.dy, neutral)
            }
        }

        // 4. Corner UVs (USD convention: v up) and vertex colours sampled from the atlas.
        var output = input
        output.cornerUVs = [SIMD2<Float>](repeating: .zero, count: input.indices.count)
        var colorSums = [SIMD3<Float>](repeating: .zero, count: input.vertexCount)
        var colorCounts = [Float](repeating: 0, count: input.vertexCount)
        let inverseSide = 1 / Float(atlasSide)
        for t in 0..<triangleCount {
            let origin = cellOrigin(t)
            let corners = uvCorners[t & 1]
            for k in 0..<3 {
                let px = Float(origin.x) + corners[k].x
                let py = Float(origin.y) + corners[k].y
                output.cornerUVs[t * 3 + k] = SIMD2<Float>(px * inverseSide, 1 - py * inverseSide)
                let vertex = Int(input.indices[t * 3 + k])
                let texelX = min(atlasSide - 1, max(0, Int(px)))
                let texelY = min(atlasSide - 1, max(0, Int(py)))
                colorSums[vertex] += atlas.get(texelX, texelY)
                colorCounts[vertex] += 1
            }
        }
        output.colors = (0..<input.vertexCount).map { i in
            colorCounts[i] > 0 ? colorSums[i] / (colorCounts[i] * 255) : SIMD3<Float>(repeating: 0.6)
        }

        progress(0.97)
        guard let jpeg = ImageCoding.jpegData(from: atlas, quality: 0.95) else { return nil }
        progress(1)
        return Result(mesh: output, jpeg: jpeg)
    }

    /// Pixel positions (relative to the cell) of the three UV corners of a triangle half.
    /// Corners sit on texel centres; the two halves are separated by one diagonal row of texels.
    static func cornerPixels(cell: Int, half: Int) -> [SIMD2<Float>] {
        let s = Float(cell)
        if half == 0 {
            return [SIMD2<Float>(0.5, 0.5), SIMD2<Float>(s - 1.5, 0.5), SIMD2<Float>(0.5, s - 1.5)]
        }
        return [SIMD2<Float>(s - 0.5, s - 0.5), SIMD2<Float>(1.5, s - 0.5), SIMD2<Float>(s - 0.5, 1.5)]
    }

    private static func texelTemplate(cell: Int, half: Int) -> [Texel] {
        let corners = cornerPixels(cell: cell, half: half)
        var texels: [Texel] = []
        for j in 0..<cell {
            for i in 0..<cell {
                let inFirstHalf = i + j <= cell - 1
                if (half == 0) != inFirstHalf { continue }
                let point = SIMD2<Float>(Float(i) + 0.5, Float(j) + 0.5)
                var weights = barycentric(point, corners[0], corners[1], corners[2])
                weights = simd_max(weights, SIMD3<Float>(repeating: 0))
                let sum = weights.x + weights.y + weights.z
                weights = sum > 0 ? weights / sum : SIMD3<Float>(repeating: 1.0 / 3.0)
                texels.append(Texel(dx: i, dy: j, weights: weights))
            }
        }
        return texels
    }

    private static func barycentric(_ p: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) -> SIMD3<Float> {
        let v0 = b - a, v1 = c - a, v2 = p - a
        let d00 = simd_dot(v0, v0), d01 = simd_dot(v0, v1), d11 = simd_dot(v1, v1)
        let d20 = simd_dot(v2, v0), d21 = simd_dot(v2, v1)
        let denominator = d00 * d11 - d01 * d01
        guard abs(denominator) > 1e-12 else { return SIMD3<Float>(repeating: 1.0 / 3.0) }
        let v = (d11 * d20 - d01 * d21) / denominator
        let w = (d00 * d21 - d01 * d20) / denominator
        return SIMD3<Float>(1 - v - w, v, w)
    }
}
