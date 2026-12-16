import Foundation
import SwiftUI

enum LengthUnit: String, CaseIterable, Identifiable, Codable, Sendable {
    case millimeters, centimeters, meters

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .millimeters: return "mm"
        case .centimeters: return "cm"
        case .meters: return "m"
        }
    }

    var title: String {
        switch self {
        case .millimeters: return "Milimetry"
        case .centimeters: return "Centymetry"
        case .meters: return "Metry"
        }
    }

    var metersPerUnit: Double {
        switch self {
        case .millimeters: return 0.001
        case .centimeters: return 0.01
        case .meters: return 1
        }
    }
}

enum ScanQuality: String, CaseIterable, Identifiable, Codable, Sendable {
    case performance, balanced, maximum

    var id: String { rawValue }

    var title: String {
        switch self {
        case .performance: return "Wydajność"
        case .balanced: return "Zrównoważona"
        case .maximum: return "Maksymalna"
        }
    }

    var details: String {
        switch self {
        case .performance: return "Mniej klatek tekstury, rzadsze odświeżanie podglądu. Najmniejsze zużycie baterii i grzanie."
        case .balanced: return "Dobra tekstura i płynny podgląd. Zalecane dla większości skanów."
        case .maximum: return "Najwięcej klatek tekstury i największa tekstura. Dłuższe przetwarzanie."
        }
    }
}

enum LiveMeshStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case fill, wireframe

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fill: return "Wypełnienie"
        case .wireframe: return "Siatka"
        }
    }
}

enum ExportFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case usdz, obj, ply, stl

    var id: String { rawValue }
    var fileExtension: String { rawValue }
    var title: String { rawValue.uppercased() }

    var details: String {
        switch self {
        case .usdz: return "Format Apple (AR Quick Look, Reality Composer). Z teksturą."
        case .obj: return "Uniwersalny format 3D (Blender, CAD). Z teksturą jako ZIP (OBJ+MTL+JPG)."
        case .ply: return "Siatka z kolorami wierzchołków (MeshLab, CloudCompare)."
        case .stl: return "Sama geometria – druk 3D i CAD."
        }
    }

    var supportsTexture: Bool { self == .usdz || self == .obj }
    var supportsVertexColors: Bool { self == .obj || self == .ply || self == .usdz }
}

enum ExportScale: String, CaseIterable, Identifiable, Codable, Sendable {
    case meters, centimeters, millimeters

    var id: String { rawValue }

    var title: String {
        switch self {
        case .meters: return "Metry"
        case .centimeters: return "Centymetry"
        case .millimeters: return "Milimetry"
        }
    }

    /// Multiplier applied to coordinates stored in meters.
    var factor: Float {
        switch self {
        case .meters: return 1
        case .centimeters: return 100
        case .millimeters: return 1000
        }
    }

    var metersPerUnit: Double { 1 / Double(factor) }
}

/// Persistent user settings backed by UserDefaults.
@MainActor
final class AppSettings: ObservableObject {
    private enum Keys {
        static let userName = "settings.userName"
        static let unit = "settings.unit"
        static let quality = "settings.quality"
        static let textureEnabled = "settings.textureEnabled"
        static let smoothingLevel = "settings.smoothingLevel"
        static let liveMeshStyle = "settings.liveMeshStyle"
        static let hapticsEnabled = "settings.hapticsEnabled"
        static let exportFormat = "settings.exportFormat"
        static let exportScale = "settings.exportScale"
        static let exportZUp = "settings.exportZUp"
        static let exportCenter = "settings.exportCenter"
        static let exportColors = "settings.exportColors"
    }

    private let defaults: UserDefaults

    @Published var userName: String { didSet { defaults.set(userName, forKey: Keys.userName) } }
    @Published var unit: LengthUnit { didSet { defaults.set(unit.rawValue, forKey: Keys.unit) } }
    @Published var quality: ScanQuality { didSet { defaults.set(quality.rawValue, forKey: Keys.quality) } }
    @Published var textureEnabled: Bool { didSet { defaults.set(textureEnabled, forKey: Keys.textureEnabled) } }
    /// 0 = off, 1 = light, 2 = medium, 3 = strong
    @Published var smoothingLevel: Int { didSet { defaults.set(smoothingLevel, forKey: Keys.smoothingLevel) } }
    @Published var liveMeshStyle: LiveMeshStyle { didSet { defaults.set(liveMeshStyle.rawValue, forKey: Keys.liveMeshStyle) } }
    @Published var hapticsEnabled: Bool { didSet { defaults.set(hapticsEnabled, forKey: Keys.hapticsEnabled) } }
    @Published var defaultExportFormat: ExportFormat { didSet { defaults.set(defaultExportFormat.rawValue, forKey: Keys.exportFormat) } }
    @Published var exportScale: ExportScale { didSet { defaults.set(exportScale.rawValue, forKey: Keys.exportScale) } }
    @Published var exportZUp: Bool { didSet { defaults.set(exportZUp, forKey: Keys.exportZUp) } }
    @Published var exportCenterModel: Bool { didSet { defaults.set(exportCenterModel, forKey: Keys.exportCenter) } }
    @Published var exportIncludeColors: Bool { didSet { defaults.set(exportIncludeColors, forKey: Keys.exportColors) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        userName = defaults.string(forKey: Keys.userName) ?? ""
        unit = LengthUnit(rawValue: defaults.string(forKey: Keys.unit) ?? "") ?? .centimeters
        quality = ScanQuality(rawValue: defaults.string(forKey: Keys.quality) ?? "") ?? .balanced
        textureEnabled = defaults.object(forKey: Keys.textureEnabled) as? Bool ?? true
        smoothingLevel = defaults.object(forKey: Keys.smoothingLevel) as? Int ?? 1
        liveMeshStyle = LiveMeshStyle(rawValue: defaults.string(forKey: Keys.liveMeshStyle) ?? "") ?? .fill
        hapticsEnabled = defaults.object(forKey: Keys.hapticsEnabled) as? Bool ?? true
        defaultExportFormat = ExportFormat(rawValue: defaults.string(forKey: Keys.exportFormat) ?? "") ?? .usdz
        exportScale = ExportScale(rawValue: defaults.string(forKey: Keys.exportScale) ?? "") ?? .meters
        exportZUp = defaults.object(forKey: Keys.exportZUp) as? Bool ?? false
        exportCenterModel = defaults.object(forKey: Keys.exportCenter) as? Bool ?? true
        exportIncludeColors = defaults.object(forKey: Keys.exportColors) as? Bool ?? true
    }

    var smoothingTitle: String {
        switch smoothingLevel {
        case 0: return "Wyłączone"
        case 1: return "Lekkie"
        case 2: return "Średnie"
        default: return "Mocne"
        }
    }

    func exportOptions(format: ExportFormat? = nil) -> ExportOptions {
        ExportOptions(
            format: format ?? defaultExportFormat,
            scale: exportScale,
            zUp: exportZUp,
            centerOnOrigin: exportCenterModel,
            includeColors: exportIncludeColors,
            includeTexture: exportIncludeColors,
            preferOriginalModel: true
        )
    }
}
