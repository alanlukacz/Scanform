import Foundation
import simd

/// Lets raw pointers be used inside `concurrentPerform` (rows never overlap).
struct UnsafeSendable<T>: @unchecked Sendable {
    let pointer: T
    init(_ pointer: T) { self.pointer = pointer }
}

/// One LiDAR depth image with its pose. Depth is in metres along the optical axis (0 = invalid).
struct DepthFrame: Sendable {
    var depth: [Float]
    /// 0 low, 1 medium, 2 high (ARConfidenceLevel).
    var confidence: [UInt8]
    var width: Int
    var height: Int
    /// Intrinsics at depth resolution.
    var fx: Float
    var fy: Float
    var cx: Float
    var cy: Float
    var cameraTransform: simd_float4x4
}

/// Truncated signed distance volume (KinectFusion style) around the scanned object.
///
/// ARKit's scene mesh has 1–3 cm triangles, far too coarse for parts. Here hundreds of raw depth
/// images are averaged into a grid of a few millimetres, free space is carved away, and each frame is
/// first aligned to the model built so far, which removes most of the tracking drift.
/// Not thread-safe: use it from one queue.
final class FusionVolume {
    let voxel: Float
    let truncation: Float
    let nx: Int, ny: Int, nz: Int
    let worldFromVolume: simd_float4x4
    let volumeFromWorld: simd_float4x4
    /// Drift correction applied on top of the ARKit pose, in volume coordinates.
    private(set) var correction = matrix_identity_float4x4
    private(set) var integratedFrames = 0

    private let sdf: UnsafeMutablePointer<Float>
    private let weight: UnsafeMutablePointer<Float>
    private let count: Int
    private let maxWeight: Float = 80

    /// `center` is the bottom centre of the box, `size` its width/height/depth.
    init(center: SIMD3<Float>, size: SIMD3<Float>, yaw: Float, preferredVoxel: Float, maxVoxels: Int = 10_000_000) {
        let margin: Float = 0.02
        let extent = size + SIMD3<Float>(margin * 2, margin * 2, margin * 2)
        let volume = extent.x * extent.y * extent.z
        let minimum = cbrtf(volume / Float(maxVoxels))
        voxel = max(preferredVoxel, minimum)
        truncation = max(0.010, voxel * 2.5)
        nx = max(8, Int((extent.x / voxel).rounded(.up)) + 1)
        ny = max(8, Int((extent.y / voxel).rounded(.up)) + 1)
        nz = max(8, Int((extent.z / voxel).rounded(.up)) + 1)
        count = nx * ny * nz
        let rotation = simd_float4x4(simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0)))
        var toCenter = matrix_identity_float4x4
        toCenter.columns.3 = SIMD4<Float>(center.x, center.y, center.z, 1)
        var origin = matrix_identity_float4x4
        origin.columns.3 = SIMD4<Float>(-extent.x / 2, -margin, -extent.z / 2, 1)
        worldFromVolume = toCenter * rotation * origin
        volumeFromWorld = worldFromVolume.inverse
        sdf = .allocate(capacity: count)
        sdf.initialize(repeating: 1, count: count)
        weight = .allocate(capacity: count)
        weight.initialize(repeating: 0, count: count)
    }

    deinit {
        sdf.deallocate()
        weight.deallocate()
    }

    /// Correction expressed in world space (to be multiplied with the ARKit camera transform).
    var worldCorrection: simd_float4x4 { worldFromVolume * correction * volumeFromWorld }

    // MARK: - Integration

    func integrate(_ raw: DepthFrame, refinePose: Bool = true) {
        var frame = raw
        frame.depth = Self.denoise(raw)
        let weights = Self.pixelWeights(frame)
        if refinePose && integratedFrames >= 8 { alignPose(frame, weights: weights) }

        let volumeFromCamera = correction * volumeFromWorld * frame.cameraTransform
        let cameraFromVolume = volumeFromCamera.inverse
        let dx = cameraFromVolume.columns.0.xyz * voxel
        let dy = cameraFromVolume.columns.1.xyz * voxel
        let dz = cameraFromVolume.columns.2.xyz * voxel
        let start = cameraFromVolume.columns.3.xyz
        let width = frame.width, height = frame.height
        let fw = Float(width) - 0.5, fh = Float(height) - 0.5
        let fx = frame.fx, fy = frame.fy, cx = frame.cx, cy = frame.cy
        let trunc = truncation, inverseTrunc = 1 / truncation, half = truncation * 0.6, cap = maxWeight
        let nx = self.nx, ny = self.ny
        let sdf = self.sdf, weight = self.weight

        frame.depth.withUnsafeBufferPointer { depth in
            weights.withUnsafeBufferPointer { pixelWeight in
                DispatchQueue.concurrentPerform(iterations: nz) { z in
                    for y in 0..<ny {
                        var p = start + dz * Float(z) + dy * Float(y)
                        var index = (z * ny + y) * nx
                        for _ in 0..<nx {
                            let distance = -p.z
                            if distance > 0.1 {
                                let inverse = 1 / distance
                                let u = fx * p.x * inverse + cx
                                let v = cy - fy * p.y * inverse
                                if u > -0.5 && v > -0.5 && u < fw && v < fh {
                                    let pixel = Int(v + 0.5) * width + Int(u + 0.5)
                                    let w0 = pixelWeight[pixel]
                                    if w0 > 0 {
                                        let signed = depth[pixel] - distance
                                        if signed > -trunc {
                                            // Fade out deep behind the surface so thin sheet metal keeps both
                                            // sides. Fading closer to the surface would push it inwards.
                                            let w = signed < -half ? w0 * (signed + trunc) / (trunc - half) : w0
                                            if w > 0 {
                                                let value = min(1, signed * inverseTrunc)
                                                let old = weight[index]
                                                sdf[index] = (sdf[index] * old + value * w) / (old + w)
                                                weight[index] = min(cap, old + w)
                                            }
                                        }
                                    }
                                }
                            }
                            p += dx
                            index += 1
                        }
                    }
                }
            }
        }
        integratedFrames += 1
    }

    /// Edge-preserving 5×5 bilateral filter.
    static func denoise(_ frame: DepthFrame) -> [Float] {
        let width = frame.width, height = frame.height
        var out = frame.depth
        let spatial: [Float] = (0..<25).map { i in
            let dx = Float(i % 5 - 2), dy = Float(i / 5 - 2)
            return expf(-(dx * dx + dy * dy) / 5)
        }
        frame.depth.withUnsafeBufferPointer { source in
            out.withUnsafeMutableBufferPointer { target in
                let result = UnsafeSendable(target.baseAddress!)
                let input = UnsafeSendable(source.baseAddress!)
                DispatchQueue.concurrentPerform(iterations: max(0, height - 4)) { row in
                    let y = row + 2
                    for x in 2..<(width - 2) {
                        let center = input.pointer[y * width + x]
                        guard center > 0 else { continue }
                        let range = 0.008 + 0.012 * center
                        let inverse = 1 / (range * range)
                        var sum: Float = 0, total: Float = 0
                        var k = 0
                        for j in -2...2 {
                            let line = (y + j) * width + x
                            for i in -2...2 {
                                let d = input.pointer[line + i]
                                if d > 0 {
                                    let e = d - center
                                    let q = 1 - e * e * inverse
                                    if q > 0 {
                                        let w = spatial[k] * q * q
                                        sum += d * w
                                        total += w
                                    }
                                }
                                k += 1
                            }
                        }
                        if total > 0 { result.pointer[y * width + x] = sum / total }
                    }
                }
            }
        }
        return out
    }

    /// Reliability of every depth pixel: confidence, viewing angle, distance; 0 at depth edges.
    static func pixelWeights(_ frame: DepthFrame) -> [Float] {
        let width = frame.width, height = frame.height
        var out = [Float](repeating: 0, count: width * height)
        let hasConfidence = frame.confidence.count == width * height
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let i = y * width + x
                let d = frame.depth[i]
                guard d > 0.15, d < 3 else { continue }
                let confidence: Float = hasConfidence ? (frame.confidence[i] >= 2 ? 1 : (frame.confidence[i] == 1 ? 0.25 : 0)) : 1
                guard confidence > 0 else { continue }
                let l = frame.depth[i - 1], r = frame.depth[i + 1], t = frame.depth[i - width], b = frame.depth[i + width]
                let limit = 0.012 + 0.02 * d
                guard abs(l - d) < limit, abs(r - d) < limit, abs(t - d) < limit, abs(b - d) < limit else { continue }
                // Slope of the surface relative to the image plane.
                let gx = (r - l) * 0.5 * frame.fx / d
                let gy = (b - t) * 0.5 * frame.fy / d
                let cosine = 1 / sqrtf(1 + gx * gx + gy * gy)
                guard cosine > 0.2 else { continue }
                out[i] = confidence * cosine * min(1, 0.36 / (d * d))
            }
        }
        return out
    }

    // MARK: - Pose refinement

    /// Gauss–Newton alignment of the depth points to the zero level of the volume.
    private func alignPose(_ frame: DepthFrame, weights: [Float]) {
        let base = volumeFromWorld * frame.cameraTransform
        var points: [SIMD3<Float>] = []
        points.reserveCapacity(8_000)
        let step = max(1, Int(sqrtf(Float(frame.width * frame.height) / 12_000)))
        for y in stride(from: 1, to: frame.height - 1, by: step) {
            for x in stride(from: 1, to: frame.width - 1, by: step) {
                let i = y * frame.width + x
                guard weights[i] > 0 else { continue }
                let d = frame.depth[i]
                let camera = SIMD3<Float>((Float(x) - frame.cx) / frame.fx * d, -(Float(y) - frame.cy) / frame.fy * d, -d)
                points.append(base.transformPoint(camera))
            }
        }
        guard points.count > 300 else { return }

        var candidate = correction
        var firstError: Float = -1
        var lastError: Float = 0
        for _ in 0..<8 {
            var h = [Double](repeating: 0, count: 36)
            var g = [Double](repeating: 0, count: 6)
            var used = 0
            var error: Float = 0
            var centroid = SIMD3<Float>(repeating: 0)
            var samples: [(p: SIMD3<Float>, n: SIMD3<Float>, r: Float)] = []
            samples.reserveCapacity(points.count)
            for point in points {
                let p = candidate.transformPoint(point)
                guard let s = sample(p) else { continue }
                samples.append((p, s.normal, s.distance))
                centroid += p
                error += abs(s.distance)
                used += 1
            }
            guard used > 300 else { return }
            centroid /= Float(used)
            error /= Float(used)
            if firstError < 0 { firstError = error }
            lastError = error
            for s in samples {
                let a = simd_cross(s.p - centroid, s.n)
                let j: [Double] = [Double(s.n.x), Double(s.n.y), Double(s.n.z), Double(a.x), Double(a.y), Double(a.z)]
                let w = abs(s.r) < 0.004 ? 1.0 : 0.004 / Double(abs(s.r))
                for m in 0..<6 {
                    g[m] -= w * j[m] * Double(s.r)
                    for n in m..<6 { h[m * 6 + n] += w * j[m] * j[n] }
                }
            }
            for m in 0..<6 {
                for n in 0..<m { h[m * 6 + n] = h[n * 6 + m] }
                // Damping keeps directions the geometry does not constrain (flat or round parts) still.
                h[m * 6 + m] += Double(used) * (m < 3 ? 0.03 : 0.0003)
            }
            guard let x = Self.solve6(h, g) else { return }
            let t = SIMD3<Float>(Float(x[0]), Float(x[1]), Float(x[2]))
            let r = SIMD3<Float>(Float(x[3]), Float(x[4]), Float(x[5]))
            let angle = simd_length(r)
            let q = angle > 1e-9 ? simd_quatf(angle: angle, axis: r / angle) : simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
            var delta = simd_float4x4(q)
            let moved = centroid + t - q.act(centroid)
            delta.columns.3 = SIMD4<Float>(moved.x, moved.y, moved.z, 1)
            candidate = delta * candidate
            if simd_length(t) < 0.00005 && angle < 0.0001 { break }
        }
        // Reject jumps: tracking drift changes slowly between frames.
        let change = candidate * correction.inverse
        let middle = SIMD3<Float>(Float(nx), Float(ny), Float(nz)) * voxel / 2
        let shift = simd_distance(change.transformPoint(middle), middle)
        let trace = change.columns.0.x + change.columns.1.y + change.columns.2.z
        let rotation = acosf(max(-1, min(1, (trace - 1) / 2)))
        guard shift < 0.015, rotation < 0.035, lastError <= firstError else { return }
        correction = candidate
    }

    /// Trilinear distance (metres) and normal near the surface.
    private func sample(_ p: SIMD3<Float>) -> (distance: Float, normal: SIMD3<Float>)? {
        let g = p / voxel
        guard g.x >= 0, g.y >= 0, g.z >= 0 else { return nil }
        let x = Int(g.x), y = Int(g.y), z = Int(g.z)
        guard x < nx - 1, y < ny - 1, z < nz - 1 else { return nil }
        let i = (z * ny + y) * nx + x
        let sy = nx, sz = nx * ny
        let ids = (i, i + 1, i + sy, i + sy + 1, i + sz, i + sz + 1, i + sz + sy, i + sz + sy + 1)
        guard weight[ids.0] > 1, weight[ids.1] > 1, weight[ids.2] > 1, weight[ids.3] > 1,
              weight[ids.4] > 1, weight[ids.5] > 1, weight[ids.6] > 1, weight[ids.7] > 1 else { return nil }
        let a = sdf[ids.0], b = sdf[ids.1], c = sdf[ids.2], d = sdf[ids.3]
        let e = sdf[ids.4], f = sdf[ids.5], k = sdf[ids.6], l = sdf[ids.7]
        let tx = g.x - Float(x), ty = g.y - Float(y), tz = g.z - Float(z)
        let ab = a + (b - a) * tx, cd = c + (d - c) * tx
        let ef = e + (f - e) * tx, kl = k + (l - k) * tx
        let near = ab + (cd - ab) * ty, far = ef + (kl - ef) * ty
        let value = near + (far - near) * tz
        guard abs(value) < 0.95 else { return nil }
        let gx0 = (b - a) * (1 - ty) + (d - c) * ty
        let gx1 = (f - e) * (1 - ty) + (l - k) * ty
        let gradient = SIMD3<Float>(gx0 * (1 - tz) + gx1 * tz, (cd - ab) * (1 - tz) + (kl - ef) * tz, far - near)
        let length = simd_length(gradient)
        guard length > 1e-4 else { return nil }
        return (value * truncation, gradient / length)
    }

    static func solve6(_ matrix: [Double], _ rhs: [Double]) -> [Double]? {
        var a = matrix, b = rhs
        for c in 0..<6 {
            var pivot = c
            for r in c..<6 where abs(a[r * 6 + c]) > abs(a[pivot * 6 + c]) { pivot = r }
            guard abs(a[pivot * 6 + c]) > 1e-12 else { return nil }
            if pivot != c {
                for k in 0..<6 { a.swapAt(c * 6 + k, pivot * 6 + k) }
                b.swapAt(c, pivot)
            }
            for r in (c + 1)..<6 {
                let f = a[r * 6 + c] / a[c * 6 + c]
                for k in c..<6 { a[r * 6 + k] -= f * a[c * 6 + k] }
                b[r] -= f * b[c]
            }
        }
        for c in stride(from: 5, through: 0, by: -1) {
            for k in (c + 1)..<6 { b[c] -= a[c * 6 + k] * b[k] }
            b[c] /= a[c * 6 + c]
        }
        return b
    }

    // MARK: - Surface extraction (naive surface nets)

    func extractMesh(minWeight: Float) -> ScanMesh {
        var mesh = ScanMesh()
        let layer = nx * ny
        var previous = [Int32](repeating: -1, count: layer)
        var current = [Int32](repeating: -1, count: layer)
        let cornerOffsets = [0, 1, nx, nx + 1, layer, layer + 1, layer + nx, layer + nx + 1]
        let edges: [(Int, Int)] = [(0, 1), (2, 3), (4, 5), (6, 7), (0, 2), (1, 3), (4, 6), (5, 7), (0, 4), (1, 5), (2, 6), (3, 7)]
        var values = [Float](repeating: 0, count: 8)

        func quad(_ a: Int32, _ b: Int32, _ c: Int32, _ d: Int32, flip: Bool) {
            guard a >= 0, b >= 0, c >= 0, d >= 0 else { return }
            let i0 = UInt32(a), i1 = UInt32(flip ? d : b), i2 = UInt32(c), i3 = UInt32(flip ? b : d)
            let first = simd_distance_squared(mesh.positions[Int(i0)], mesh.positions[Int(i2)])
            let second = simd_distance_squared(mesh.positions[Int(i1)], mesh.positions[Int(i3)])
            if first <= second {
                mesh.indices.append(i0); mesh.indices.append(i1); mesh.indices.append(i2)
                mesh.indices.append(i0); mesh.indices.append(i2); mesh.indices.append(i3)
            } else {
                mesh.indices.append(i0); mesh.indices.append(i1); mesh.indices.append(i3)
                mesh.indices.append(i1); mesh.indices.append(i2); mesh.indices.append(i3)
            }
        }

        for z in 0..<(nz - 1) {
            for i in 0..<layer { current[i] = -1 }
            for y in 0..<(ny - 1) {
                for x in 0..<(nx - 1) {
                    let base = z * layer + y * nx + x
                    var mask = 0
                    var valid = true
                    for k in 0..<8 {
                        let id = base + cornerOffsets[k]
                        if weight[id] < minWeight { valid = false; break }
                        values[k] = sdf[id]
                        if values[k] < 0 { mask |= 1 << k }
                    }
                    guard valid, mask != 0, mask != 255 else { continue }
                    var sum = SIMD3<Float>(repeating: 0)
                    var crossings: Float = 0
                    for (a, b) in edges where (values[a] < 0) != (values[b] < 0) {
                        let t = values[a] / (values[a] - values[b])
                        let pa = SIMD3<Float>(Float(a & 1), Float((a >> 1) & 1), Float(a >> 2))
                        let pb = SIMD3<Float>(Float(b & 1), Float((b >> 1) & 1), Float(b >> 2))
                        sum += pa + (pb - pa) * t
                        crossings += 1
                    }
                    let local = (SIMD3<Float>(Float(x), Float(y), Float(z)) + sum / crossings) * voxel
                    current[y * nx + x] = Int32(mesh.positions.count)
                    mesh.positions.append(worldFromVolume.transformPoint(local))
                }
            }
            for y in 0..<(ny - 1) {
                for x in 0..<(nx - 1) {
                    let c = y * nx + x
                    guard current[c] >= 0 else { continue }
                    let base = z * layer + c
                    let inside = sdf[base] < 0
                    if y > 0, z > 0, inside != (sdf[base + 1] < 0) {
                        quad(previous[c - nx], previous[c], current[c], current[c - nx], flip: !inside)
                    }
                    if x > 0, z > 0, inside != (sdf[base + nx] < 0) {
                        quad(previous[c - 1], previous[c], current[c], current[c - 1], flip: inside)
                    }
                    if x > 0, y > 0, inside != (sdf[base + layer] < 0) {
                        quad(current[c - nx - 1], current[c - nx], current[c], current[c - 1], flip: !inside)
                    }
                }
            }
            swap(&previous, &current)
        }
        mesh.recomputeNormals()
        return mesh
    }
}
