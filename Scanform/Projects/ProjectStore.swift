import Foundation
import SwiftUI
import UIKit

enum ProjectStoreError: LocalizedError {
    case notFound
    case insufficientStorage(Int64)

    var errorDescription: String? {
        switch self {
        case .notFound: return "Nie znaleziono projektu."
        case .insufficientStorage(let free): return "Za mało miejsca na urządzeniu (wolne: \(Fmt.bytes(free)))."
        }
    }
}

/// JSON coders for project metadata (nonisolated so they can be used off the main actor).
enum ProjectCoding {
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

/// Local, persistent library of scans.
///
/// Each project lives in `Documents/Projects/<uuid>/`:
/// `project.json` (metadata), `mesh.bin` (editable geometry), `texture.jpg` (optional atlas),
/// `original.usdz` (optional RoomPlan / Object Capture model) and `thumbnail.jpg`.
@MainActor
final class ProjectStore: ObservableObject {
    @Published private(set) var projects: [ScanProject] = []
    @Published private(set) var isLoaded = false

    let rootURL: URL

    init(rootURL: URL = FileStorage.projectsRoot) {
        self.rootURL = rootURL
        try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        Task { await reload() }
    }

    // MARK: - Paths

    func folder(for id: UUID) -> URL { rootURL.appendingPathComponent(id.uuidString, isDirectory: true) }
    func metadataURL(for id: UUID) -> URL { folder(for: id).appendingPathComponent("project.json") }
    func meshURL(for id: UUID) -> URL { folder(for: id).appendingPathComponent("mesh.bin") }
    func textureURL(for id: UUID) -> URL { folder(for: id).appendingPathComponent("texture.jpg") }
    func originalModelURL(for id: UUID) -> URL { folder(for: id).appendingPathComponent("original.usdz") }
    func thumbnailURL(for id: UUID) -> URL { folder(for: id).appendingPathComponent("thumbnail.jpg") }

    func project(with id: UUID) -> ScanProject? {
        projects.first { $0.id == id }
    }

    // MARK: - Loading

    func reload() async {
        let root = rootURL
        let loaded = await Task.detached(priority: .userInitiated) { () -> [ScanProject] in
            let fm = FileManager.default
            guard let folders = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
            var result: [ScanProject] = []
            for folder in folders {
                let metadata = folder.appendingPathComponent("project.json")
                guard let data = try? Data(contentsOf: metadata),
                      let project = try? ProjectCoding.decoder.decode(ScanProject.self, from: data),
                      fm.fileExists(atPath: folder.appendingPathComponent("mesh.bin").path) else { continue }
                result.append(project)
            }
            return result.sorted { $0.createdAt > $1.createdAt }
        }.value
        projects = loaded
        isLoaded = true
    }

    // MARK: - Creating

    func createProject(_ result: ScanResult) async throws -> ScanProject {
        if let free = FileStorage.availableBytes(), free < 80 * 1_048_576 {
            throw ProjectStoreError.insufficientStorage(free)
        }
        let id = UUID()
        let folder = folder(for: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let meshURL = meshURL(for: id)
        let textureURL = textureURL(for: id)
        let originalURL = originalModelURL(for: id)
        let mesh = result.mesh
        let texture = result.textureJPEG
        let source = result.sourceModelURL
        let providedAnalysis = result.analysis

        do {
            let analysis = try await Task.detached(priority: .userInitiated) { () throws -> MeshAnalysisReport in
                try mesh.write(to: meshURL)
                if let texture { try texture.write(to: textureURL, options: .atomic) }
                if let source, FileManager.default.fileExists(atPath: source.path) {
                    try FileManager.default.moveItem(at: source, to: originalURL)
                }
                return providedAnalysis ?? MeshAnalyzer.analyze(mesh)
            }.value

            let textureImage = texture.flatMap { UIImage(data: $0) }
            if let thumbnail = ThumbnailRenderer.render(mesh: mesh, texture: textureImage) {
                try? thumbnail.write(to: thumbnailURL(for: id), options: .atomic)
            }

            let now = Date()
            var project = ScanProject(
                id: id,
                name: result.name,
                createdAt: now,
                modifiedAt: now,
                mode: result.mode,
                method: result.method,
                scanDuration: result.duration,
                analysis: analysis,
                roomSummary: result.roomSummary,
                measurements: [],
                hasTexture: texture != nil && mesh.hasUVs,
                hasVertexColors: mesh.hasColors,
                hasOriginalModel: source != nil && FileManager.default.fileExists(atPath: originalURL.path),
                isEdited: false,
                fileSizeBytes: 0
            )
            project.fileSizeBytes = FileStorage.directorySize(folder)
            try writeMetadata(project)
            projects.insert(project, at: 0)
            return project
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    // MARK: - Updating

    func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var project = project(with: id) else { return }
        project.name = String(trimmed.prefix(80))
        project.modifiedAt = Date()
        persist(project)
    }

    func updateMeasurements(_ id: UUID, measurements: [SavedMeasurement]) {
        guard var project = project(with: id) else { return }
        project.measurements = measurements
        project.modifiedAt = Date()
        persist(project)
    }

    /// Saves an edited mesh. The original RoomPlan / Object Capture model no longer matches the geometry,
    /// so it is removed; the texture atlas stays valid (UVs are stored per triangle corner).
    func saveEditedMesh(_ id: UUID, mesh: ScanMesh, measurements: [SavedMeasurement]) async throws -> ScanProject {
        guard var project = project(with: id) else { throw ProjectStoreError.notFound }
        let meshURL = meshURL(for: id)
        let originalURL = originalModelURL(for: id)
        let analysis = try await Task.detached(priority: .userInitiated) { () throws -> MeshAnalysisReport in
            try mesh.write(to: meshURL)
            try? FileManager.default.removeItem(at: originalURL)
            return MeshAnalyzer.analyze(mesh)
        }.value

        let texture = project.hasTexture ? UIImage(contentsOfFile: textureURL(for: id).path) : nil
        if let thumbnail = ThumbnailRenderer.render(mesh: mesh, texture: texture) {
            try? thumbnail.write(to: thumbnailURL(for: id), options: .atomic)
        }
        project.analysis = analysis
        project.measurements = measurements
        project.hasOriginalModel = false
        project.hasTexture = project.hasTexture && mesh.hasUVs
        project.hasVertexColors = mesh.hasColors
        project.isEdited = true
        project.modifiedAt = Date()
        project.fileSizeBytes = FileStorage.directorySize(folder(for: id))
        persist(project)
        return project
    }

    func loadMesh(_ id: UUID) async throws -> ScanMesh {
        let url = meshURL(for: id)
        return try await Task.detached(priority: .userInitiated) { try ScanMesh.read(from: url) }.value
    }

    func loadTexture(_ id: UUID) async -> UIImage? {
        guard project(with: id)?.hasTexture == true else { return nil }
        let url = textureURL(for: id)
        return await Task.detached(priority: .userInitiated) { UIImage(contentsOfFile: url.path) }.value
    }

    func textureData(_ id: UUID) -> Data? {
        guard project(with: id)?.hasTexture == true else { return nil }
        return try? Data(contentsOf: textureURL(for: id))
    }

    func thumbnail(for id: UUID) -> UIImage? {
        UIImage(contentsOfFile: thumbnailURL(for: id).path)
    }

    // MARK: - Deleting

    func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: folder(for: id))
        projects.removeAll { $0.id == id }
    }

    func deleteAll() {
        for project in projects {
            try? FileManager.default.removeItem(at: folder(for: project.id))
        }
        projects.removeAll()
    }

    var totalBytes: Int64 {
        projects.reduce(0) { $0 + $1.fileSizeBytes }
    }

    // MARK: - Persistence

    private func persist(_ project: ScanProject) {
        do {
            try writeMetadata(project)
        } catch {
            return
        }
        if let index = projects.firstIndex(where: { $0.id == project.id }) {
            projects[index] = project
        }
    }

    private func writeMetadata(_ project: ScanProject) throws {
        let data = try ProjectCoding.encoder.encode(project)
        try data.write(to: metadataURL(for: project.id), options: .atomic)
    }
}
