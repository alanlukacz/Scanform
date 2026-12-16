import Foundation

/// Formatting of measurements, sizes and durations (locale aware: decimal comma in Polish).
enum Fmt {
    static func length(_ meters: Float, _ unit: LengthUnit) -> String {
        let value = Double(meters) / unit.metersPerUnit
        let digits: Int
        switch unit {
        case .millimeters: digits = abs(value) < 100 ? 1 : 0
        case .centimeters: digits = abs(value) < 1000 ? 1 : 0
        case .meters: digits = abs(value) < 10 ? 3 : 2
        }
        return number(value, digits) + " " + unit.symbol
    }

    static func area(_ squareMeters: Float, _ unit: LengthUnit) -> String {
        let factor = unit.metersPerUnit * unit.metersPerUnit
        let value = Double(squareMeters) / factor
        let digits = value < 10 ? 2 : (value < 1000 ? 1 : 0)
        return number(value, digits) + " " + unit.symbol + "²"
    }

    static func volume(_ cubicMeters: Float, _ unit: LengthUnit) -> String {
        let factor = unit.metersPerUnit * unit.metersPerUnit * unit.metersPerUnit
        let value = Double(cubicMeters) / factor
        let digits = value < 10 ? 3 : (value < 1000 ? 1 : 0)
        let liters = Double(cubicMeters) * 1000
        let litersText = liters < 10 ? number(liters, 2) : number(liters, 1)
        return number(value, digits) + " " + unit.symbol + "³ (" + litersText + " l)"
    }

    static func number(_ value: Double, _ digits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(digits)))
    }

    static func count(_ value: Int) -> String {
        value.formatted(.number)
    }

    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    static func duration(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    static func date(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    static func shortDate(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }
}
