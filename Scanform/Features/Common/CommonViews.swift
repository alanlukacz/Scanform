import SwiftUI
import UIKit

/// Thumbnail loaded from the project folder (decoded off the main thread).
struct ProjectThumbnail: View {
    let project: ScanProject
    var cornerRadius: CGFloat = 14
    @EnvironmentObject private var store: ProjectStore
    @State private var image: UIImage? = nil

    var body: some View {
        ZStack {
            LinearGradient(colors: [Theme.surfaceElevated, Theme.surface], startPoint: .topLeading, endPoint: .bottomTrailing)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            } else {
                Image(systemName: project.mode.systemImage)
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: project.modifiedAt) {
            let url = store.thumbnailURL(for: project.id)
            let loaded = await Task.detached(priority: .utility) { UIImage(contentsOfFile: url.path) }.value
            withAnimation(.easeOut(duration: 0.2)) { image = loaded }
        }
    }
}

/// Card shown when the device has no LiDAR scanner.
struct UnsupportedDeviceView: View {
    @EnvironmentObject private var device: DeviceCapabilities

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                IconBadge(systemName: "exclamationmark.triangle.fill", tint: Theme.warning, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Urządzenie nieobsługiwane")
                        .font(.system(size: 17, weight: .semibold))
                    Text(device.modelName)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            Text("Skanowanie wymaga fizycznego sensora LiDAR. Obsługiwane są iPhone 12 Pro / Pro Max i wszystkie nowsze modele Pro z LiDAR. Możesz nadal przeglądać zapisane projekty.")
                .font(.system(size: 15))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

/// Status card for the LiDAR sensor (Home screen).
struct LiDARStatusCard: View {
    @EnvironmentObject private var device: DeviceCapabilities

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill((device.hasLiDAR ? Theme.success : Theme.danger).opacity(0.15))
                    .frame(width: 44, height: 44)
                Image(systemName: device.hasLiDAR ? "dot.radiowaves.left.and.right" : "xmark")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(device.hasLiDAR ? Theme.success : Theme.danger)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(device.hasLiDAR ? "LiDAR aktywny" : "LiDAR niedostępny")
                    .font(.system(size: 16, weight: .semibold))
                Text(device.modelName + " · " + device.tier.title)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer()
            if device.hasLiDAR {
                VStack(alignment: .trailing, spacing: 4) {
                    if device.supportsRoomPlan { Pill(text: "RoomPlan", tint: Theme.accent) }
                    if device.supportsObjectCapture { Pill(text: "Object Capture", tint: Theme.accent) }
                }
            }
        }
        .card(padding: 14)
    }
}
