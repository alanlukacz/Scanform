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
enum Shape: String { case bracket, disc, sheet }
var shape = Shape.bracket
func part(_ p: SIMD3<Float>) -> Float {
    if shape == .disc { // brake disc: 30 cm, 25 mm thick, with a hat
        let radial = simd_length(SIMD2<Float>(p.x, p.z))
        return min(max(radial - 0.15, abs(p.y - 0.0125) - 0.0125), max(radial - 0.075, abs(p.y - 0.03) - 0.03))
    }
    if shape == .sheet { // 3 mm sheet metal standing on a foot
        return min(box(p, [0, 0.09, 0], [0.1, 0.07, 0.0015]), box(p, [0, 0.01, 0], [0.1, 0.01, 0.03]))
    }
    let base = box(p, [0, 0.03, 0], [0.11, 0.03, 0.07])
    let wall = box(p, [-0.09, 0.09, 0], [0.02, 0.07, 0.07])
    let r = simd_length(SIMD2<Float>(p.x - 0.04, p.z)) - 0.035
    let cyl = max(r, abs(p.y - 0.08) - 0.05)
    return min(base, min(wall, cyl))
}
func scene(_ p: SIMD3<Float>) -> Float { min(part(p), p.y) }

let W = 256, H = 192
enum Noise { case white, sensor }
/// White: 4 mm per pixel. Sensor: smoothed edges, 3 mm patches of correlated error and a per-frame
/// range error, which is closer to what the phone delivers.
func render(_ cam: simd_float4x4, _ noise: Noise = .white) -> DepthFrame {
    let f: Float = 210, cx = Float(W) / 2 - 0.5, cy = Float(H) / 2 - 0.5
    var depth = [Float](repeating: 0, count: W * H)
    for y in 0..<H { for x in 0..<W {
        let local = SIMD3<Float>((Float(x) - cx) / f, -(Float(y) - cy) / f, -1)
        let scale = simd_length(local)
        let dir = cam.transformDirection(local) / scale
        var t: Float = 0.1
        for _ in 0..<120 { let d = scene(cam.translation + dir * t); t += d; if d < 0.0002 || t > 4 { break } }
        if t < 4 { depth[y * W + x] = t / scale + (noise == .white ? rng.n() * 0.004 : 0) }
    } }
    if noise == .sensor {
        let sharp = depth
        for y in 1..<(H - 1) { for x in 1..<(W - 1) {
            var sum: Float = 0
            for j in -1...1 { for i in -1...1 { sum += sharp[(y + j) * W + x + i] } }
            depth[y * W + x] = sum / 9
        } }
        let gw = W / 8 + 2, gh = H / 8 + 2
        let grid = (0..<(gw * gh)).map { _ in rng.n() * 0.003 }
        let range = 1 + rng.n() * 0.004
        for y in 0..<H { for x in 0..<W where depth[y * W + x] > 0 {
            let u = Float(x) / 8, v = Float(y) / 8, i = Int(u), j = Int(v), a = u - Float(i), b = v - Float(j)
            let low = (grid[j * gw + i] * (1 - a) + grid[j * gw + i + 1] * a) * (1 - b) + (grid[(j + 1) * gw + i] * (1 - a) + grid[(j + 1) * gw + i + 1] * a) * b
            depth[y * W + x] = depth[y * W + x] * range + low + rng.n() * 0.001
        } }
    }
    return DepthFrame(depth: depth, confidence: [UInt8](repeating: 2, count: W * H), width: W, height: H, fx: f, fy: f, cx: cx, cy: cy, cameraTransform: cam)
}
func look(_ eye: SIMD3<Float>, _ at: SIMD3<Float>) -> simd_float4x4 {
    let z = simd_normalize(eye - at), x = simd_normalize(simd_cross([0, 1, 0], z)), y = simd_cross(z, x)
    return simd_float4x4(SIMD4<Float>(x, 0), SIMD4<Float>(y, 0), SIMD4<Float>(z, 0), SIMD4<Float>(eye, 1))
}
func run(refine: Bool, driftScale: Float, noise: Noise = .white, shape kind: Shape = .bracket) -> (mean: Float, p95: Float, mesh: ScanMesh) {
    rng = RNG()
    shape = kind
    let v = FusionVolume(center: .zero, size: kind == .disc ? [0.36, 0.1, 0.36] : [0.3, 0.22, 0.22], yaw: 0.3, preferredVoxel: 0.003)
    let n = 100
    var elapsed = 0.0
    for i in 0..<n {
        let a = Float(i) / Float(n) * 4 * .pi
        let e: Float = i < n / 2 ? 0.45 : 0.95
        let eye = SIMD3<Float>(cosf(e) * sinf(a), sinf(e), cosf(e) * cosf(a)) * 0.45 + SIMD3<Float>(0, 0.05, 0)
        var frame = render(look(eye, [0, 0.06, 0]), noise)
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
    print(kind.rawValue, String(format: "refine=%@ drift=%.0f noise=%@: mean %.2f mm, p95 %.2f mm, %d tris, %.0f ms/frame, extract %.0f ms", refine ? "yes" : "no", driftScale, noise == .white ? "white" : "sensor", mean * 1000, p95 * 1000, mesh.triangleCount, elapsed / Double(n) * 1000, Date().timeIntervalSince(t) * 1000))
    return (mean, p95, mesh)
}
var failed = false
func check(_ name: String, _ ok: Bool) { print((ok ? "PASS " : "FAIL ") + name); if !ok { failed = true } }

// 1. Fusion accuracy
let clean = run(refine: true, driftScale: 0)
let raw = run(refine: false, driftScale: 1, noise: .sensor)
let fixed = run(refine: true, driftScale: 1, noise: .sensor)
let disc = run(refine: true, driftScale: 1, noise: .sensor, shape: .disc)
let sheet = run(refine: true, driftScale: 0, noise: .sensor, shape: .sheet)
check("fusion: mean error < 1 mm (white noise)", clean.mean < 0.001)
check("fusion: mean error < 1 mm with drift and sensor-like noise", fixed.mean < 0.001)
check("fusion: drift correction at least 3x better", fixed.mean * 3 < raw.mean)
check("fusion: brake disc < 1.2 mm", disc.mean < 0.0012)
check("fusion: 3 mm sheet metal < 1.5 mm", sheet.mean < 0.0015)
shape = .bracket
var outward = 0
for t in 0..<clean.mesh.triangleCount { let c = clean.mesh.centroid(t), n = clean.mesh.faceNormal(t) * 0.004; if scene(c + n) > scene(c - n) { outward += 1 } }
check("fusion: triangles face outward", Float(outward) / Float(clean.mesh.triangleCount) > 0.97)

// 2. Hole filling
var cube = ScanMesh()
cube.positions = [[0,0,0],[1,0,0],[1,0,1],[0,0,1],[0,1,0],[1,1,0],[1,1,1],[0,1,1]]
cube.indices = [4,7,6, 4,6,5, 0,4,5, 0,5,1, 3,2,6, 3,6,7, 0,3,7, 0,7,4, 1,5,6, 1,6,2]
check("holes: cube closed", MeshHoleFiller.fill(&cube) == 1 && MeshAnalyzer.analyze(cube).isWatertight)
check("holes: volume is 1", abs(cube.enclosedVolume(baseY: -5) - 1) < 0.001)

var split = cube // every triangle with its own vertices, like a textured model with seams everywhere
split.positions = cube.indices.map { cube.positions[Int($0)] }
split.normals = []
split.indices = (0..<UInt32(split.positions.count)).map { $0 }
MeshWelding.joinSeams(&split)
check("seams: joined model is closed", MeshAnalyzer.analyze(split).isWatertight)

// 3. Whole pipeline: automatic box → fusion → ground removal → clean-up → texture
func paint(_ p: SIMD3<Float>) -> SIMD3<Float> { SIMD3<Float>(0.5 + 0.35 * sinf(p.x * 35), 0.5 + 0.35 * sinf(p.y * 45 + 1), 0.5 + 0.35 * sinf(p.z * 40 + 2)) }
func photo(_ cam: simd_float4x4, _ index: Int) -> Keyframe {
    let w = 640, h = 480, f: Float = 525
    var image = RGBAImage(width: w, height: h)
    for y in 0..<h { for x in 0..<w {
        let dir = simd_normalize(cam.transformDirection(SIMD3<Float>((Float(x) + 0.5 - 320) / f, -(Float(y) + 0.5 - 240) / f, -1)))
        var t: Float = 0.1
        for _ in 0..<100 { let d = scene(cam.translation + dir * t); t += d; if d < 0.0003 || t > 4 { break } }
        let p = cam.translation + dir * t
        image.set(x, y, (t < 4 ? (p.y < 0.001 ? SIMD3<Float>(1, 0, 1) : paint(p)) : SIMD3<Float>(1, 0, 1)) * 255) // table is magenta
    } }
    let k = simd_float3x3(SIMD3<Float>(f, 0, 0), SIMD3<Float>(0, f, 0), SIMD3<Float>(320, 240, 1))
    return Keyframe(index: index, cameraTransform: cam, intrinsics: k, width: w, height: h, jpeg: ImageCoding.jpegData(from: image, quality: 0.95)!, depth: [], depthWidth: 0, depthHeight: 0, motionPenalty: 0)
}
func orbit(_ i: Int, _ n: Int) -> simd_float4x4 {
    let a = Float(i) / Float(n) * 4 * .pi, e: Float = i < n / 2 ? 0.45 : 0.95
    return look(SIMD3<Float>(cosf(e) * sinf(a), sinf(e), cosf(e) * cosf(a)) * 0.45 + SIMD3<Float>(0, 0.05, 0), [0, 0.06, 0])
}
rng = RNG()
let first = render(orbit(6, 100), .sensor)
var cloud: [SIMD3<Float>] = []
for y in stride(from: 0, to: H, by: 2) { for x in stride(from: 0, to: W, by: 2) {
    let d = first.depth[y * W + x]
    if d > 0 { cloud.append(first.cameraTransform.transformPoint(SIMD3<Float>((Float(x) - first.cx) / first.fx * d, -(Float(y) - first.cy) / first.fy * d, -d))) }
} }
if let region = TargetRegion.fit(hit: [0.04, 0.13, 0], cameraTransform: first.cameraTransform, points: cloud) {
    print("box", region.center, region.size, "yaw", region.yaw)
    var covered = 0, total = 0
    for x in stride(from: Float(-0.108), through: 0.108, by: 0.012) { for y in stride(from: Float(0.004), through: 0.156, by: 0.012) { for z in stride(from: Float(-0.066), through: 0.066, by: 0.012) {
        let p = SIMD3<Float>(x, y, z); if part(p) <= 0 { total += 1; if region.contains(p) { covered += 1 } }
    } } }
    print("box covers", covered, "of", total)
    check("box: covers the whole part", covered == total)
    check("box: not oversized", region.size.x < 0.45 && region.size.z < 0.5 && region.size.y < 0.25)
    let volume = FusionVolume(center: region.center, size: region.size, yaw: region.yaw, preferredVoxel: 0.003)
    for i in 0..<100 { volume.integrate(render(orbit(i, 100), .sensor)) }
    let input = ProcessingInput(snapshots: [], keyframes: (0..<16).map { photo(orbit($0 * 6, 100), $0) }, fusedMesh: volume.extractMesh(minWeight: 2), region: region, options: MeshScanOptions())
    let start = Date()
    let output = try MeshProcessor.process(input) { _, _ in }
    let errors = output.mesh.positions.map { abs(part($0)) }
    let mean = errors.reduce(0, +) / Float(errors.count)
    let size = output.analysis.size
    print(String(format: "pipeline: %d triangles, mean error %.2f mm, size %.1f x %.1f x %.1f mm (true 220 x 160 x 140), %d holes, %.1f s", output.mesh.triangleCount, mean * 1000, size.x * 1000, size.y * 1000, size.z * 1000, output.analysis.holeCount, Date().timeIntervalSince(start)))
    check("pipeline: mean error < 1 mm", mean < 0.001)
    check("pipeline: size within 4 mm", abs(size.x - 0.22) < 0.004 && abs(size.y - 0.16) < 0.004 && abs(size.z - 0.14) < 0.004)
    var colour: Float = 0, bad = 0
    for (i, c) in output.mesh.colors.enumerated() { let d = simd_length(c - paint(output.mesh.positions[i])); colour += d; if d > 0.4 { bad += 1 } }
    colour /= Float(max(1, output.mesh.colors.count))
    print(String(format: "texture: mean colour error %.3f, wrong %.2f%%", colour, Float(bad) / Float(max(1, output.mesh.colors.count)) * 100))
    check("texture: present and matches the part", output.textureJPEG != nil && output.mesh.hasUVs && colour < 0.08)
    check("texture: background bleeding < 2%", Float(bad) < Float(output.mesh.colors.count) * 0.02)
    var solid = output.mesh
    _ = MeshHoleFiller.fill(&solid)
    let report = MeshAnalyzer.analyze(solid)
    print("closed model: open edges", report.boundaryEdgeCount, "volume cm3", report.volume * 1e6)
    check("print: closing holes leaves < 0.1% open edges", report.boundaryEdgeCount < solid.triangleCount / 1000)
} else {
    check("box: fitted", false)
}
exit(failed ? 1 : 0)
