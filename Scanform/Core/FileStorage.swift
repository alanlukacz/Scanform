import Foundation

/// File-system locations and storage helpers.
enum FileStorage {
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var projectsRoot: URL {
        documents.appendingPathComponent("Projects", isDirectory: true)
    }

    static var tempRoot: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Scanform", isDirectory: true)
    }

    /// Minimum free space required to start a new scan.
    static let minimumFreeBytesToScan: Int64 = 300 * 1_048_576
    /// Below this value the user is warned before scanning.
    static let lowFreeBytesWarning: Int64 = 1_024 * 1_048_576

    static func makeTempDirectory(_ name: String) throws -> URL {
        let url = tempRoot.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func availableBytes() -> Int64? {
        let values = try? documents.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    static func totalBytes() -> Int64? {
        let values = try? documents.resourceValues(forKeys: [.volumeTotalCapacityKey])
        return values?.volumeTotalCapacity.map { Int64($0) }
    }

    static func directorySize(_ url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }

    static func fileSize(_ url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    static func temporaryFilesSize() -> Int64 {
        directorySize(tempRoot)
    }

    static func clearTemporaryFiles() {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    /// Removes temporary folders older than one day (left over after a crash or a killed app).
    static func clearStaleTemporaryFiles() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: tempRoot, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let limit = Date().addingTimeInterval(-86_400)
        for item in items {
            let date = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if date < limit { try? fm.removeItem(at: item) }
        }
    }

    /// File names delivered to the user: letters, digits, spaces and `. _ -` only.
    static func sanitizedFileName(_ name: String) -> String {
        let allowedPunctuation = Set(" ._-")
        var result = ""
        for character in name {
            if character.isLetter || character.isNumber || allowedPunctuation.contains(character) {
                result.append(character)
            } else {
                result.append("_")
            }
        }
        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Scan" : String(trimmed.prefix(80))
    }
}
