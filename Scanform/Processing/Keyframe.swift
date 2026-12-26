import Foundation
import simd

/// A camera image (JPEG) with its pose, intrinsics and LiDAR depth, used for texturing.
struct Keyframe: Sendable {
    let index: Int
    let cameraTransform: simd_float4x4
    /// Intrinsics already scaled to the JPEG resolution.
    let intrinsics: simd_float3x3
    let width: Int
    let height: Int
    let jpeg: Data
    /// Depth in millimetres (0 = unknown), row-major, `depthWidth × depthHeight`.
    let depth: [UInt16]
    let depthWidth: Int
    let depthHeight: Int
    /// Angular speed at capture time, used to prefer sharp frames.
    let motionPenalty: Float
    /// Contrast of fine detail in the image centre; low for blurred frames.
    var sharpness: Float = 1
}
