import SwiftUI
import UIKit

/// Visual language: black and graphite surfaces, subtle blue accents, soft translucency.
enum Theme {
    static let background = Color(red: 0.020, green: 0.024, blue: 0.031)
    static let backgroundTop = Color(red: 0.045, green: 0.055, blue: 0.075)
    static let surface = Color(red: 0.067, green: 0.075, blue: 0.090)
    static let surfaceElevated = Color(red: 0.098, green: 0.110, blue: 0.133)
    static let stroke = Color.white.opacity(0.07)
    static let strokeStrong = Color.white.opacity(0.14)

    static let accent = Color(red: 0.24, green: 0.55, blue: 1.0)
    static let accentSoft = Color(red: 0.24, green: 0.55, blue: 1.0).opacity(0.16)
    static let accentGlow = Color(red: 0.24, green: 0.55, blue: 1.0).opacity(0.35)

    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.62)
    static let textTertiary = Color.white.opacity(0.38)

    static let success = Color(red: 0.24, green: 0.84, blue: 0.56)
    static let warning = Color(red: 1.0, green: 0.74, blue: 0.26)
    static let danger = Color(red: 1.0, green: 0.37, blue: 0.37)

    static let cornerRadius: CGFloat = 18
    static let smallRadius: CGFloat = 12

    static let uiAccent = UIColor(red: 0.24, green: 0.55, blue: 1.0, alpha: 1)
    static let uiBackground = UIColor(red: 0.020, green: 0.024, blue: 0.031, alpha: 1)
    static let uiViewerBackground = UIColor(red: 0.043, green: 0.050, blue: 0.063, alpha: 1)
    static let uiDanger = UIColor(red: 1.0, green: 0.37, blue: 0.37, alpha: 1)

    static var screenGradient: LinearGradient {
        LinearGradient(colors: [backgroundTop, background, background], startPoint: .top, endPoint: .bottom)
    }

    static var accentGradient: LinearGradient {
        LinearGradient(
            colors: [Color(red: 0.33, green: 0.63, blue: 1.0), Color(red: 0.16, green: 0.42, blue: 0.95)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

extension Font {
    static func display(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .default)
    }

    static let monoSmall = Font.system(size: 12, weight: .medium, design: .monospaced)
    static let monoBody = Font.system(size: 15, weight: .semibold, design: .monospaced)
}
