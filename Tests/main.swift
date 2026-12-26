// Synthetic check of the LiDAR fusion: a bracket-like part on a table is "scanned" with a noisy,
// drifting virtual sensor of the iPhone's depth resolution and compared with the exact shape.
import Foundation
import simd

struct RNG { var s: UInt64 = 42
    mutating func u() -> Float { s = s &* 6364136223846793005 &+ 1442695040888963407; return Float((s >> 33) & 0xFFFFFF) / Float(0x1000000) }
    mutating func n() -> Float { sqrtf(-2 * logf(max(1e-7, u()))) * cosf(2 * .pi * u()) } }
var rng = RNG()
func box(_ p: SIMD3<Float>, _ c: SIMD3<Float>, _ h: SIMD3<Float>) -> Float {
    let q = simd_abs(p - c) - h
    return simd_length(simd_max(q, .zero)) + min(0, max(q.x, max(q.y, q.z)))
}
func part(_ p: SIMD3<Float>) -> Float {
    let base = box(p, [0, 0.03, 0], [0.11, 0.03, 0.07])
    let wall = box(p, [-0.09, 0.09, 0], [0.02, 0.07, 0.07])
    let r = simd_length(SIMD2<Float>(p.x - 0.04, p.z)) - 0.035
    let cyl = max(r, abs(p.y - 0.08) - 0.05)
    return min(base, min(wall, cyl))
}
func scene(_ p: SIMD3<Float>) -> Float { min(part(p), p.y) }

let W = 256, H = 192
func render(_ cam: simd_float4x4) -> DepthFrame {
    let f: Float = 210, cx = Float(W) / 2 - 0.5, cy = Float(H) / 2 - 0.5
    var depth = [Float](repeating: 0, count: W * H)
    for y in 0..<H { for x in 0..<W {
        let local = SIMD3<Float>((Float(x) - cx) / f, -(Float(y) - cy) / f, -1)
        let scale = simd_length(local)
        let dir = cam.transformDirection(local) / scale
        var t: Float = 0.1
        for _ in 0..<120 { let d = scene(cam.translation + dir * t); t += d; if d < 0.0002 || t > 4 { break } }
        if t < 4 { depth[y * W + x] = t / scale + rng.n() * 0.004 }
    } }
    return DepthFrame(depth: depth, confidence: [UInt8](repeating: 2, count: W * H), width: W, height: H, fx: f, fy: f, cx: cx, cy: cy, cameraTransform: cam)
}
func look(_ eye: SIMD3<Float>, _ at: SIMD3<Float>) -> simd_float4x4 {
    let z = simd_normalize(eye - at), x = simd_normalize(simd_cross([0, 1, 0], z)), y = simd_cross(z, x)
    return simd_float4x4(SIMD4<Float>(x, 0), SIMD4<Float>(y, 0), SIMD4<Float>(z, 0), SIMD4<Float>(eye, 1))
}
func run(refine: Bool, driftScale: Float) -> (mean: Float, p95: Float, mesh: ScanMesh) {
    rng = RNG()
    let v = FusionVolume(center: .zero, size: [0.3, 0.22, 0.22], yaw: 0.3, preferredVoxel: 0.003)
    let n = 150
    var elapsed = 0.0
    for i in 0..<n {
        let a = Float(i) / Float(n) * 4 * .pi
        let e: Float = i < n / 2 ? 0.45 : 0.95
        let eye = SIMD3<Float>(cosf(e) * sinf(a), sinf(e), cosf(e) * cosf(a)) * 0.45 + SIMD3<Float>(0, 0.05, 0)
        var frame = render(look(eye, [0, 0.06, 0]))
        let k = Float(i) / Float(n) * driftScale
        var drift = simd_float4x4(simd_quatf(angle: 0.025 * k, axis: simd_normalize([0.2, 1, 0.1])))
        drift.columns.3 = SIMD4<Float>(0.012 * k, 0.004 * k, -0.009 * k, 1)
        frame.cameraTransform = drift * frame.cameraTransform
        let t = Date(); v.integrate(frame, refinePose: refine); elapsed += Date().timeIntervalSince(t)
    }
    let t = Date(); let mesh = v.extractMesh(minWeight: 2)
    var errors = mesh.positions.filter { $0.y > 0.012 }.map { abs(part($0)) }.sorted()
    if errors.isEmpty { errors = [1] }
    let mean = errors.reduce(0, +) / Float(errors.count), p95 = errors[errors.count * 95 / 100]
    print(String(format: "refine=%@ drift=%.0f: mean %.2f mm, p95 %.2f mm, %d tris, %.0f ms/frame, extract %.0f ms", refine ? "yes" : "no", driftScale, mean * 1000, p95 * 1000, mesh.triangleCount, elapsed / Double(n) * 1000, Date().timeIntervalSince(t) * 1000))
    return (mean, p95, mesh)
}
var failed = false
func check(_ name: String, _ ok: Bool) { print((ok ? "PASS " : "FAIL ") + name); if !ok { failed = true } }
let clean = run(refine: true, driftScale: 0)
let raw = run(refine: false, driftScale: 1)
let fixed = run(refine: true, driftScale: 1)
check("mean error without drift < 2 mm", clean.mean < 0.002)
check("drift correction improves accuracy", fixed.mean < raw.mean)
var outward = 0
for t in 0..<clean.mesh.triangleCount { let c = clean.mesh.centroid(t); if scene(c + clean.mesh.faceNormal(t) * 0.004) > scene(c - clean.mesh.faceNormal(t) * 0.004) { outward += 1 } }
check("triangles face outward", Float(outward) / Float(clean.mesh.triangleCount) > 0.97)
// Hole filling: open cube → closed cube with the exact volume.
var cube = ScanMesh()
cube.positions = [[0,0,0],[1,0,0],[1,0,1],[0,0,1],[0,1,0],[1,1,0],[1,1,1],[0,1,1]]
cube.indices = [4,7,6, 4,6,5, 0,4,5, 0,5,1, 3,2,6, 3,6,7, 0,3,7, 0,7,4, 1,5,6, 1,6,2]
let holes = MeshHoleFiller.fill(&cube)
check("one hole closed", holes == 1 && cube.triangleCount == 14)
check("closed volume is 1", abs(cube.enclosedVolume(baseY: -5) - 1) < 0.001)
exit(failed ? 1 : 0)
