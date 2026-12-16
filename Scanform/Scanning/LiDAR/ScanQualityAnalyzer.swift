import ARKit
import SwiftUI

struct ScanQualityReport: Equatable {
    enum Level: Int, Equatable {
        case poor, fair, good, excellent

        var title: String {
            switch self {
            case .poor: return "Słaba"
            case .fair: return "Średnia"
            case .good: return "Dobra"
            case .excellent: return "Doskonała"
            }
        }

        var color: Color {
            switch self {
            case .poor: return Theme.danger
            case .fair: return Theme.warning
            case .good: return Theme.accent
            case .excellent: return Theme.success
            }
        }
    }

    var score: Int
    var level: Level
    var message: String?
    var distance: Float?
    var trackingNormal: Bool

    static let initial = ScanQualityReport(score: 0, level: .poor, message: "Inicjalizacja – powoli przesuwaj telefon", distance: nil, trackingNormal: false)
}

/// Evaluates every AR frame: tracking state, device motion, distance to the surface,
/// LiDAR depth confidence and lighting. Produces a 0–100 score and the most important hint.
final class ScanQualityAnalyzer {
    private(set) var linearSpeed: Float = 0
    private(set) var angularSpeed: Float = 0
    private var lastPosition: SIMD3<Float>?
    private var lastForward: SIMD3<Float>?
    private var lastTimestamp: TimeInterval = 0

    func reset() {
        lastPosition = nil
        lastForward = nil
        linearSpeed = 0
        angularSpeed = 0
    }

    func analyze(frame: ARFrame, recommended: ClosedRange<Float>) -> ScanQualityReport {
        let transform = frame.camera.transform
        let position = transform.translation
        let forward = (-transform.columns.2.xyz).safeNormalized()
        let timestamp = frame.timestamp
        if let lastPosition, let lastForward, timestamp > lastTimestamp {
            let dt = Float(timestamp - lastTimestamp)
            if dt > 0.001 && dt < 0.5 {
                let velocity = simd_distance(position, lastPosition) / dt
                let angle = acos(max(-1, min(1, simd_dot(forward, lastForward)))) / dt
                linearSpeed = linearSpeed * 0.85 + velocity * 0.15
                angularSpeed = angularSpeed * 0.85 + angle * 0.15
            }
        }
        lastPosition = position
        lastForward = forward
        lastTimestamp = timestamp

        var score: Float = 100
        var hints: [(priority: Int, text: String)] = []
        var trackingNormal = false

        switch frame.camera.trackingState {
        case .normal:
            trackingNormal = true
        case .notAvailable:
            score = 0
            hints.append((100, "Śledzenie niedostępne"))
        case .limited(let reason):
            score = min(score, 35)
            switch reason {
            case .initializing: hints.append((90, "Inicjalizacja – powoli przesuwaj telefon"))
            case .excessiveMotion: hints.append((95, "Za szybki ruch – zwolnij"))
            case .insufficientFeatures: hints.append((85, "Za mało detali w kadrze"))
            case .relocalizing: hints.append((92, "Odzyskiwanie pozycji – wróć do zeskanowanego miejsca"))
            @unknown default: hints.append((80, "Ograniczone śledzenie"))
            }
        }

        if linearSpeed > 0.5 {
            score -= 25
            hints.append((70, "Zwolnij – poruszaj telefonem płynniej"))
        }
        if angularSpeed > 1.1 {
            score -= 25
            hints.append((72, "Obracaj telefon wolniej"))
        }

        let depth = Self.centerDepth(frame)
        if let distance = depth.distance {
            if distance < recommended.lowerBound {
                score -= 20
                hints.append((60, "Odsuń się od powierzchni"))
            } else if distance > recommended.upperBound {
                score -= 20
                hints.append((60, "Podejdź bliżej"))
            }
            if depth.confidence < 0.45 {
                score -= 15
                hints.append((50, "Niska pewność głębi – zmień kąt"))
            }
        }

        if let light = frame.lightEstimate?.ambientIntensity, light < 280 {
            score -= 20
            hints.append((65, "Za ciemno – doświetl scenę"))
        }

        let clamped = Int(max(0, min(100, score)))
        let level: ScanQualityReport.Level
        if clamped >= 85 { level = .excellent } else if clamped >= 65 { level = .good } else if clamped >= 40 { level = .fair } else { level = .poor }
        let message = hints.max(by: { $0.priority < $1.priority })?.text
        return ScanQualityReport(score: clamped, level: level, message: message, distance: depth.distance, trackingNormal: trackingNormal)
    }

    /// Median LiDAR depth and fraction of high-confidence pixels in the centre of the frame.
    static func centerDepth(_ frame: ARFrame) -> (distance: Float?, confidence: Float) {
        guard let sceneDepth = frame.sceneDepth else { return (nil, 1) }
        let map = sceneDepth.depthMap
        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        let width = CVPixelBufferGetWidth(map)
        let height = CVPixelBufferGetHeight(map)
        let rowBytes = CVPixelBufferGetBytesPerRow(map)
        guard let base = CVPixelBufferGetBaseAddress(map), width > 20, height > 20 else { return (nil, 1) }

        var samples: [Float] = []
        samples.reserveCapacity(64)
        for y in stride(from: height / 2 - 6, to: height / 2 + 6, by: 2) {
            for x in stride(from: width / 2 - 8, to: width / 2 + 8, by: 2) {
                let value = base.load(fromByteOffset: y * rowBytes + x * 4, as: Float32.self)
                if value.isFinite && value > 0 { samples.append(value) }
            }
        }
        guard !samples.isEmpty else { return (nil, 1) }
        samples.sort()
        let median = samples[samples.count / 2]

        var confidence: Float = 1
        if let confidenceMap = sceneDepth.confidenceMap {
            CVPixelBufferLockBaseAddress(confidenceMap, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(confidenceMap, .readOnly) }
            let cw = CVPixelBufferGetWidth(confidenceMap)
            let ch = CVPixelBufferGetHeight(confidenceMap)
            let cRow = CVPixelBufferGetBytesPerRow(confidenceMap)
            if let cBase = CVPixelBufferGetBaseAddress(confidenceMap), cw > 20, ch > 20 {
                var high = 0, total = 0
                for y in stride(from: ch / 2 - 6, to: ch / 2 + 6, by: 2) {
                    for x in stride(from: cw / 2 - 8, to: cw / 2 + 8, by: 2) {
                        let level = cBase.load(fromByteOffset: y * cRow + x, as: UInt8.self)
                        if level >= UInt8(ARConfidenceLevel.high.rawValue) { high += 1 }
                        total += 1
                    }
                }
                confidence = total > 0 ? Float(high) / Float(total) : 1
            }
        }
        return (median, confidence)
    }
}
