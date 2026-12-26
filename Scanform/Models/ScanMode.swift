import Foundation
import SwiftUI

enum ScanMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case object, room, space, custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .object: return "Object Scan"
        case .room: return "Room Scan"
        case .space: return "Space Scan"
        case .custom: return "Custom Scan"
        }
    }

    var subtitle: String {
        switch self {
        case .object: return "Części samochodowe, przedmioty, meble"
        case .room: return "Ściany, drzwi, okna i wyposażenie"
        case .space: return "Duże przestrzenie i obszary"
        case .custom: return "Swobodne skanowanie z własnymi ustawieniami"
        }
    }

    var systemImage: String {
        switch self {
        case .object: return "cube.transparent"
        case .room: return "sofa"
        case .space: return "map"
        case .custom: return "slider.horizontal.3"
        }
    }

    var tint: Color {
        switch self {
        case .object: return Theme.accent
        case .room: return Color(red: 0.45, green: 0.62, blue: 1.0)
        case .space: return Color(red: 0.32, green: 0.78, blue: 0.95)
        case .custom: return Color(red: 0.62, green: 0.56, blue: 1.0)
        }
    }

    var supportedMethods: [CaptureMethod] {
        switch self {
        case .object: return [.lidarMesh, .objectCapture]
        case .room: return [.roomPlan, .lidarMesh]
        case .space: return [.lidarMesh]
        case .custom: return [.lidarMesh]
        }
    }

    var defaultMethod: CaptureMethod { supportedMethods[0] }

    /// Distance range (m) at which the LiDAR mesh is most accurate for this mode.
    var recommendedDistance: ClosedRange<Float> {
        switch self {
        case .object: return 0.2...0.8
        case .room: return 0.7...4.5
        case .space: return 0.7...5.0
        case .custom: return 0.25...5.0
        }
    }

    func instructions(for method: CaptureMethod) -> [String] {
        switch (self, method) {
        case (_, .objectCapture):
            return [
                "Połóż część na matowym podłożu z wyraźnym wzorem (np. gazeta). Błyszczący metal zmatów kredą w sprayu lub suchym szamponem.",
                "Wyceluj w obiekt i dostosuj ramkę wykrywania.",
                "Obejdź obiekt powoli dookoła – zdjęcia robią się automatycznie.",
                "Po pełnym okrążeniu zrób kolejne z innej wysokości lub odwróć obiekt."
            ]
        case (_, .roomPlan):
            return [
                "Stań w rogu pomieszczenia i skieruj telefon na ściany.",
                "Poruszaj się powoli wzdłuż ścian, obejmując podłogę i sufit.",
                "Zeskanuj drzwi, okna i meble – są rozpoznawane automatycznie.",
                "Po obejściu całego pomieszczenia dotknij „Zakończ”."
            ]
        case (.object, _):
            return [
                "Wyceluj w część i dotknij jej – ramka dopasuje się sama.",
                "Sprawdź, czy ramka obejmuje całą część, i w razie potrzeby popraw suwakami.",
                "Obejdź część powoli z odległości 25–50 cm: raz nisko, raz z góry. Nie ruszaj jej w trakcie.",
                "Niebieska powłoka rośnie na zeskanowanych miejscach – zakończ, gdy pokryje całość."
            ]
        case (.room, _):
            return [
                "Skanuj ściany pasami: od podłogi do sufitu.",
                "Trzymaj telefon 1–4 m od powierzchni i poruszaj się płynnie.",
                "Wróć w miejsca oznaczone jako niekompletne.",
                "Zakończ, gdy niebieska siatka pokrywa całe pomieszczenie."
            ]
        case (.space, _):
            return [
                "Przechodź powoli przez przestrzeń, kierując telefon przed siebie.",
                "Obejmuj podłogę, ściany i obiekty z kilku kierunków.",
                "Duże skany są automatycznie upraszczane do budżetu urządzenia.",
                "Przy przegrzaniu skanowanie zostanie wstrzymane."
            ]
        case (.custom, _):
            return [
                "Skanuj dowolnie – ustawienia przetwarzania wybierasz powyżej.",
                "Możesz włączyć ramkę obiektu i usuwanie podłoża.",
                "Pauza zachowuje siatkę – wznów, by dołączyć kolejne fragmenty.",
                "Jakość i pokrycie widać w czasie rzeczywistym."
            ]
        }
    }
}

enum CaptureMethod: String, Codable, CaseIterable, Identifiable, Sendable {
    case lidarMesh, roomPlan, objectCapture

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lidarMesh: return "Siatka LiDAR"
        case .roomPlan: return "RoomPlan"
        case .objectCapture: return "Object Capture"
        }
    }

    var details: String {
        switch self {
        case .lidarMesh: return "Składa setki pomiarów LiDAR w jeden model. Działa też na gładkich, jednolitych częściach. Prawdziwe wymiary, od razu."
        case .roomPlan: return "Parametryczny model pomieszczenia: ściany, drzwi, okna, meble z wymiarami."
        case .objectCapture: return "Model ze zdjęć – najwięcej detali i najlepsza tekstura małych części. Przetwarzanie kilka minut."
        }
    }

    var systemImage: String {
        switch self {
        case .lidarMesh: return "point.3.connected.trianglepath.dotted"
        case .roomPlan: return "square.split.bottomrightquarter"
        case .objectCapture: return "camera.aperture"
        }
    }
}

/// Everything a mesh scan needs, resolved from the mode, the user settings and the device tier.
struct MeshScanOptions: Hashable, Sendable {
    var useTargetRegion: Bool
    var removeGround: Bool
    var smoothingIterations: Int
    var weldTolerance: Float
    var minComponentTriangles: Int
    var minComponentFraction: Float
    var textureEnabled: Bool
    var maxKeyframes: Int
    var keyframeLongSide: Int
    var atlasSize: Int
    var maxTexelsPerCell: Int
    var triangleBudget: Int
    var overlayRefreshInterval: Double
    var liveStyle: LiveMeshStyle
    var recommendedDistance: ClosedRange<Float>
    var lowPowerMode: Bool
    /// Grid size (m) and memory limit of the depth fusion used for object scans.
    var fusionVoxel: Float = 0.003
    var fusionMaxVoxels: Int = 8_000_000

    @MainActor
    static func make(mode: ScanMode, settings: AppSettings, device: DeviceCapabilities) -> MeshScanOptions {
        let quality = settings.quality
        let tier = device.tier
        let lowPower = device.isLowPowerMode

        let maxKeyframes: Int
        let longSide: Int
        let atlas: Int
        let texels: Int
        switch quality {
        case .performance: maxKeyframes = 40; longSide = 960; atlas = 2048; texels = 12
        case .balanced: maxKeyframes = 80; longSide = 1280; atlas = 4096; texels = 20
        case .maximum: maxKeyframes = tier == .standard ? 100 : 140; longSide = 1600; atlas = 4096; texels = 32
        }

        let budget: Int
        switch tier {
        case .standard: budget = 600_000
        case .high: budget = 1_000_000
        case .ultra: budget = 1_500_000
        }

        let baseSmoothing = [0, 2, 4, 7][max(0, min(3, settings.smoothingLevel))]

        var options = MeshScanOptions(
            useTargetRegion: false,
            removeGround: false,
            smoothingIterations: baseSmoothing,
            weldTolerance: 0.003,
            minComponentTriangles: 40,
            minComponentFraction: 0,
            textureEnabled: settings.textureEnabled,
            maxKeyframes: lowPower ? min(maxKeyframes, 40) : maxKeyframes,
            keyframeLongSide: longSide,
            atlasSize: atlas,
            maxTexelsPerCell: texels,
            triangleBudget: budget,
            overlayRefreshInterval: lowPower ? 1.0 : (quality == .performance ? 0.9 : (quality == .balanced ? 0.55 : 0.4)),
            liveStyle: settings.liveMeshStyle,
            recommendedDistance: mode.recommendedDistance,
            lowPowerMode: lowPower
        )

        options.fusionVoxel = quality == .performance ? 0.004 : (quality == .balanced ? 0.003 : 0.002)
        options.fusionMaxVoxels = tier == .standard ? 6_000_000 : (tier == .high ? 9_000_000 : 14_000_000)

        switch mode {
        case .object:
            if quality != .performance { options.keyframeLongSide = 1920 }
            options.useTargetRegion = true
            options.removeGround = true
            options.weldTolerance = 0.002
            options.minComponentTriangles = 30
            options.minComponentFraction = 0.08
        case .room:
            options.weldTolerance = 0.004
            options.minComponentTriangles = 60
        case .space:
            options.weldTolerance = 0.005
            options.minComponentTriangles = 80
            options.smoothingIterations = min(options.smoothingIterations, 3)
        case .custom:
            break
        }
        return options
    }
}

/// Parameters of a scan session started from the Scan tab.
struct ScanLaunch: Identifiable, Sendable {
    let id = UUID()
    var mode: ScanMode
    var method: CaptureMethod
    var options: MeshScanOptions
    /// Folder with photos picked from the library (Object Capture without live capture).
    var importDirectory: URL? = nil
}
