import ARKit
import Foundation
import RealityKit
import SwiftUI
import UIKit
#if canImport(RoomPlan)
import RoomPlan
#endif

/// Runtime detection of the LiDAR scanner and of the frameworks that depend on it.
/// Nothing here is hard-coded per model: support is always asked from ARKit / RoomPlan / RealityKit,
/// the model table is only used for a friendly name and a performance tier.
@MainActor
final class DeviceCapabilities: ObservableObject {
    enum PerformanceTier: String {
        case standard, high, ultra

        var title: String {
            switch self {
            case .standard: return "Standard (A14/A15)"
            case .high: return "Wysoka (A16)"
            case .ultra: return "Najwyższa (A17 Pro i nowsze)"
            }
        }
    }

    let modelIdentifier: String
    let modelName: String
    let hasLiDAR: Bool
    let supportsSceneDepth: Bool
    let supportsMeshClassification: Bool
    let supportsRoomPlan: Bool
    let supportsObjectCapture: Bool
    let physicalMemory: UInt64
    let tier: PerformanceTier
    let systemVersion: String

    @Published private(set) var thermalState: ProcessInfo.ThermalState
    @Published private(set) var isLowPowerMode: Bool

    private var observers: [NSObjectProtocol] = []

    init() {
        let identifier = Self.readModelIdentifier()
        modelIdentifier = identifier
        modelName = Self.marketingName(for: identifier)
        hasLiDAR = ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)
        supportsMeshClassification = ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification)
        supportsSceneDepth = ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)
        #if canImport(RoomPlan)
        supportsRoomPlan = RoomCaptureSession.isSupported
        #else
        supportsRoomPlan = false
        #endif
        #if targetEnvironment(simulator)
        supportsObjectCapture = false
        #else
        supportsObjectCapture = ObjectCaptureSession.isSupported && PhotogrammetrySession.isSupported
        #endif
        physicalMemory = ProcessInfo.processInfo.physicalMemory
        tier = Self.performanceTier(identifier: identifier, memory: ProcessInfo.processInfo.physicalMemory)
        systemVersion = UIDevice.current.systemVersion
        thermalState = ProcessInfo.processInfo.thermalState
        isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.thermalState = ProcessInfo.processInfo.thermalState
            }
        })
        observers.append(center.addObserver(forName: Notification.Name.NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
        })
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    var memoryDescription: String {
        let gb = Double(physicalMemory) / 1_073_741_824
        return String(format: "%.0f GB", gb.rounded())
    }

    var thermalDescription: String {
        switch thermalState {
        case .nominal: return "Normalna"
        case .fair: return "Podwyższona"
        case .serious: return "Wysoka"
        case .critical: return "Krytyczna"
        @unknown default: return "Nieznana"
        }
    }

    // MARK: - Helpers

    private static func readModelIdentifier() -> String {
        #if targetEnvironment(simulator)
        return ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? "Simulator"
        #else
        var info = utsname()
        uname(&info)
        let mirror = Mirror(reflecting: info.machine)
        var identifier = ""
        for child in mirror.children {
            guard let value = child.value as? Int8, value != 0 else { break }
            identifier.append(Character(UnicodeScalar(UInt8(bitPattern: value))))
        }
        return identifier
        #endif
    }

    private static func marketingName(for identifier: String) -> String {
        let names: [String: String] = [
            "iPhone13,3": "iPhone 12 Pro",
            "iPhone13,4": "iPhone 12 Pro Max",
            "iPhone14,2": "iPhone 13 Pro",
            "iPhone14,3": "iPhone 13 Pro Max",
            "iPhone15,2": "iPhone 14 Pro",
            "iPhone15,3": "iPhone 14 Pro Max",
            "iPhone16,1": "iPhone 15 Pro",
            "iPhone16,2": "iPhone 15 Pro Max",
            "iPhone17,1": "iPhone 16 Pro",
            "iPhone17,2": "iPhone 16 Pro Max",
            "iPhone18,1": "iPhone 17 Pro",
            "iPhone18,2": "iPhone 17 Pro Max"
        ]
        if let name = names[identifier] { return name }
        if identifier.hasPrefix("iPad") { return "iPad (\(identifier))" }
        if identifier.hasPrefix("iPhone") { return "iPhone (\(identifier))" }
        return identifier
    }

    private static func performanceTier(identifier: String, memory: UInt64) -> PerformanceTier {
        let gigabytes = Double(memory) / 1_073_741_824
        if gigabytes >= 7.5 { return .ultra }
        if identifier.hasPrefix("iPhone") {
            let numbers = identifier.dropFirst("iPhone".count).split(separator: ",")
            if let major = numbers.first.flatMap({ Int($0) }) {
                if major >= 16 { return .ultra }
                if major >= 15 { return .high }
            }
        }
        return .standard
    }
}
