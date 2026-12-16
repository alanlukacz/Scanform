import Foundation

/// Produces the file(s) for a given format in a fresh temporary folder, ready for the share sheet.
enum ModelExporter {
    struct Input: Sendable {
        var name: String
        var mesh: ScanMesh
        var textureJPEG: Data?
        var originalModelURL: URL?
        var options: ExportOptions
    }

    static func export(_ input: Input, progress: (Double) -> Void) throws -> URL {
        let mesh = input.mesh
        guard !mesh.isEmpty else { throw ExportError.emptyMesh }
        let options = input.options
        let directory = try FileStorage.makeTempDirectory("export-\(UUID().uuidString)")
        let baseName = FileStorage.sanitizedFileName(input.name)
        let bounds = mesh.bounds()

        switch options.format {
        case .usdz:
            let url = directory.appendingPathComponent(baseName + ".usdz")
            if options.preferOriginalModel, let original = input.originalModelURL,
               FileManager.default.fileExists(atPath: original.path) {
                try FileManager.default.copyItem(at: original, to: url)
                progress(1)
                return url
            }
            // USDZ for Apple platforms stays Y-up; the unit is expressed through metersPerUnit.
            let transform = ExportTransform(bounds: bounds, options: options, allowZUp: false)
            try USDZWriter.write(
                mesh: mesh,
                texture: options.includeTexture ? input.textureJPEG : nil,
                to: url,
                transform: transform,
                metersPerUnit: options.scale.metersPerUnit,
                includeColors: options.includeColors,
                progress: progress
            )
            return url

        case .obj:
            let transform = ExportTransform(bounds: bounds, options: options)
            let textured = options.includeTexture && input.textureJPEG != nil && mesh.hasUVs
            if textured, let texture = input.textureJPEG {
                let bundle = directory.appendingPathComponent("bundle", isDirectory: true)
                try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
                let objURL = bundle.appendingPathComponent(baseName + ".obj")
                let mtlURL = bundle.appendingPathComponent(baseName + ".mtl")
                let textureURL = bundle.appendingPathComponent(baseName + "_texture.jpg")
                try OBJWriter.write(mesh: mesh, to: objURL, transform: transform, includeColors: options.includeColors, materialLibrary: mtlURL.lastPathComponent, progress: { progress($0 * 0.9) })
                try OBJWriter.writeMaterial(to: mtlURL, textureFileName: textureURL.lastPathComponent)
                try texture.write(to: textureURL)
                let zipURL = directory.appendingPathComponent(baseName + "_OBJ.zip")
                try ZipStoreWriter.write(
                    entries: [
                        ZipStoreWriter.Entry(name: objURL.lastPathComponent, url: objURL),
                        ZipStoreWriter.Entry(name: mtlURL.lastPathComponent, url: mtlURL),
                        ZipStoreWriter.Entry(name: textureURL.lastPathComponent, url: textureURL)
                    ],
                    to: zipURL,
                    alignment: 4
                )
                try? FileManager.default.removeItem(at: bundle)
                progress(1)
                return zipURL
            }
            let url = directory.appendingPathComponent(baseName + ".obj")
            try OBJWriter.write(mesh: mesh, to: url, transform: transform, includeColors: options.includeColors, materialLibrary: nil, progress: progress)
            return url

        case .ply:
            let url = directory.appendingPathComponent(baseName + ".ply")
            try PLYWriter.write(mesh: mesh, to: url, transform: ExportTransform(bounds: bounds, options: options), includeColors: options.includeColors, progress: progress)
            return url

        case .stl:
            let url = directory.appendingPathComponent(baseName + ".stl")
            try STLWriter.write(mesh: mesh, to: url, transform: ExportTransform(bounds: bounds, options: options), progress: progress)
            return url
        }
    }
}
