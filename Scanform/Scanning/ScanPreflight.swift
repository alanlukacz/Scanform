import Foundation

/// Checks performed before a scan session starts.
enum PreflightResult: Equatable {
    case ready
    case warning(String)
    case blocked(title: String, message: String, canOpenSettings: Bool)
}

@MainActor
enum ScanPreflight {
    static func check(mode: ScanMode, method: CaptureMethod, device: DeviceCapabilities) async -> PreflightResult {
        guard device.hasLiDAR else {
            return .blocked(
                title: "Brak skanera LiDAR",
                message: "To urządzenie nie ma sensora LiDAR. Skanowanie wymaga iPhone'a 12 Pro lub nowszego modelu Pro.",
                canOpenSettings: false
            )
        }
        if method == .roomPlan && !device.supportsRoomPlan {
            return .blocked(title: "RoomPlan niedostępny", message: "To urządzenie nie obsługuje RoomPlan. Wybierz metodę „Siatka LiDAR”.", canOpenSettings: false)
        }
        if method == .objectCapture && !device.supportsObjectCapture {
            return .blocked(title: "Object Capture niedostępny", message: "To urządzenie nie obsługuje Object Capture. Wybierz metodę „Siatka LiDAR”.", canOpenSettings: false)
        }
        let cameraGranted = await CameraPermission.request()
        guard cameraGranted else {
            return .blocked(
                title: "Brak dostępu do kamery",
                message: "Zezwól aplikacji na dostęp do kamery w Ustawieniach systemu, aby skanować.",
                canOpenSettings: true
            )
        }
        if let free = FileStorage.availableBytes() {
            if free < FileStorage.minimumFreeBytesToScan {
                return .blocked(
                    title: "Za mało miejsca",
                    message: "Na urządzeniu zostało \(Fmt.bytes(free)). Zwolnij co najmniej \(Fmt.bytes(FileStorage.minimumFreeBytesToScan)), aby zapisać skan.",
                    canOpenSettings: false
                )
            }
            let required: Int64 = method == .objectCapture ? 2 * FileStorage.lowFreeBytesWarning : FileStorage.lowFreeBytesWarning
            if free < required {
                return .warning("Mało wolnego miejsca (\(Fmt.bytes(free))). Duży skan może się nie zapisać.")
            }
        }
        switch device.thermalState {
        case .critical:
            return .blocked(title: "Urządzenie jest przegrzane", message: "Odczekaj, aż telefon ostygnie, i spróbuj ponownie.", canOpenSettings: false)
        case .serious:
            return .warning("Telefon jest bardzo ciepły – skanowanie może zostać wstrzymane.")
        default:
            break
        }
        if device.isLowPowerMode {
            return .warning("Tryb niskiego zużycia energii jest włączony – podgląd będzie odświeżany rzadziej.")
        }
        return .ready
    }
}
