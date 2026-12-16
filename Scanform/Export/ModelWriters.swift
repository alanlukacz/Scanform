import Foundation
import simd

/// Wavefront OBJ (+ optional MTL with texture). Vertex colours use the widely supported `v x y z r g b` extension.
enum OBJWriter {
    static func write(
        mesh: ScanMesh,
        to url: URL,
        transform: ExportTransform,
        includeColors: Bool,
        materialLibrary: String?,
        progress: (Double) -> Void
    ) throws {
        let sink = try FileSink(url: url)
        let decimals = transform.decimals
        let withColors = includeColors && mesh.hasColors
        let withUVs = materialLibrary != nil && mesh.hasUVs
        sink.buffer.append("# Scanform 3D scan\n# vertices: \(mesh.vertexCount), triangles: \(mesh.triangleCount)\n")
        if let materialLibrary { sink.buffer.append("mtllib \(materialLibrary)\n") }
        sink.buffer.append("o Scan\n")

        for i in 0..<mesh.vertexCount {
            let p = transform.point(mesh.positions[i])
            sink.buffer.append("v ")
            sink.buffer.appendFloat(p.x, decimals: decimals); sink.buffer.appendByte(32)
            sink.buffer.appendFloat(p.y, decimals: decimals); sink.buffer.appendByte(32)
            sink.buffer.appendFloat(p.z, decimals: decimals)
            if withColors {
                let c = mesh.colors[i]
                sink.buffer.appendByte(32); sink.buffer.appendFloat(c.x, decimals: 4)
                sink.buffer.appendByte(32); sink.buffer.appendFloat(c.y, decimals: 4)
                sink.buffer.appendByte(32); sink.buffer.appendFloat(c.z, decimals: 4)
            }
            sink.buffer.appendByte(10)
            if i & 0x3FFF == 0 {
                try sink.flushIfNeeded()
                try Task.checkCancellation()
                progress(0.3 * Double(i) / Double(max(1, mesh.vertexCount)))
            }
        }
        if withUVs {
            for (k, uv) in mesh.cornerUVs.enumerated() {
                sink.buffer.append("vt ")
                sink.buffer.appendFloat(uv.x, decimals: 6); sink.buffer.appendByte(32)
                sink.buffer.appendFloat(uv.y, decimals: 6); sink.buffer.appendByte(10)
                if k & 0x3FFF == 0 { try sink.flushIfNeeded() }
            }
        }
        let hasNormals = mesh.hasNormals
        if hasNormals {
            for (i, normal) in mesh.normals.enumerated() {
                let n = transform.normal(normal)
                sink.buffer.append("vn ")
                sink.buffer.appendFloat(n.x, decimals: 4); sink.buffer.appendByte(32)
                sink.buffer.appendFloat(n.y, decimals: 4); sink.buffer.appendByte(32)
                sink.buffer.appendFloat(n.z, decimals: 4); sink.buffer.appendByte(10)
                if i & 0x3FFF == 0 { try sink.flushIfNeeded() }
            }
        }
        progress(0.6)
        if materialLibrary != nil { sink.buffer.append("usemtl ScanMaterial\n") }
        for t in 0..<mesh.triangleCount {
            sink.buffer.append("f")
            for k in 0..<3 {
                let corner = t * 3 + k
                let v = Int(mesh.indices[corner]) + 1
                sink.buffer.appendByte(32)
                sink.buffer.appendInt(v)
                if withUVs {
                    sink.buffer.appendByte(47)
                    sink.buffer.appendInt(corner + 1)
                    if hasNormals { sink.buffer.appendByte(47); sink.buffer.appendInt(v) }
                } else if hasNormals {
                    sink.buffer.appendByte(47); sink.buffer.appendByte(47)
                    sink.buffer.appendInt(v)
                }
            }
            sink.buffer.appendByte(10)
            if t & 0x3FFF == 0 {
                try sink.flushIfNeeded()
                try Task.checkCancellation()
                progress(0.6 + 0.4 * Double(t) / Double(max(1, mesh.triangleCount)))
            }
        }
        try sink.close()
    }

    static func writeMaterial(to url: URL, textureFileName: String) throws {
        let text = """
        # Scanform material
        newmtl ScanMaterial
        Ka 1.000 1.000 1.000
        Kd 1.000 1.000 1.000
        Ks 0.000 0.000 0.000
        d 1.0
        illum 1
        map_Kd \(textureFileName)

        """
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}

/// Binary little-endian PLY with normals and optional RGB vertex colours.
enum PLYWriter {
    static func write(mesh: ScanMesh, to url: URL, transform: ExportTransform, includeColors: Bool, progress: (Double) -> Void) throws {
        let sink = try FileSink(url: url)
        let withColors = includeColors && mesh.hasColors
        var header = "ply\nformat binary_little_endian 1.0\ncomment Scanform 3D scan\n"
        header += "element vertex \(mesh.vertexCount)\n"
        header += "property float x\nproperty float y\nproperty float z\n"
        header += "property float nx\nproperty float ny\nproperty float nz\n"
        if withColors { header += "property uchar red\nproperty uchar green\nproperty uchar blue\n" }
        header += "element face \(mesh.triangleCount)\nproperty list uchar int vertex_indices\nend_header\n"
        sink.buffer.append(header)

        let hasNormals = mesh.hasNormals
        for i in 0..<mesh.vertexCount {
            let p = transform.point(mesh.positions[i])
            let n = hasNormals ? transform.normal(mesh.normals[i]) : SIMD3<Float>(0, 0, 0)
            sink.buffer.appendFloatLE(p.x); sink.buffer.appendFloatLE(p.y); sink.buffer.appendFloatLE(p.z)
            sink.buffer.appendFloatLE(n.x); sink.buffer.appendFloatLE(n.y); sink.buffer.appendFloatLE(n.z)
            if withColors {
                let c = simd_clamp(mesh.colors[i], SIMD3<Float>(repeating: 0), SIMD3<Float>(repeating: 1)) * 255
                sink.buffer.appendByte(UInt8(c.x.rounded()))
                sink.buffer.appendByte(UInt8(c.y.rounded()))
                sink.buffer.appendByte(UInt8(c.z.rounded()))
            }
            if i & 0x7FFF == 0 {
                try sink.flushIfNeeded()
                try Task.checkCancellation()
                progress(0.5 * Double(i) / Double(max(1, mesh.vertexCount)))
            }
        }
        for t in 0..<mesh.triangleCount {
            sink.buffer.appendByte(3)
            sink.buffer.appendLE(Int32(mesh.indices[t * 3]))
            sink.buffer.appendLE(Int32(mesh.indices[t * 3 + 1]))
            sink.buffer.appendLE(Int32(mesh.indices[t * 3 + 2]))
            if t & 0x7FFF == 0 {
                try sink.flushIfNeeded()
                progress(0.5 + 0.5 * Double(t) / Double(max(1, mesh.triangleCount)))
            }
        }
        try sink.close()
    }
}

/// Binary STL (geometry only), the standard for 3D printing.
enum STLWriter {
    static func write(mesh: ScanMesh, to url: URL, transform: ExportTransform, progress: (Double) -> Void) throws {
        let sink = try FileSink(url: url)
        var header = Array("Scanform binary STL".utf8)
        header.append(contentsOf: [UInt8](repeating: 32, count: 80 - header.count))
        sink.buffer.appendBytes(header)
        sink.buffer.appendLE(UInt32(mesh.triangleCount))
        for t in 0..<mesh.triangleCount {
            let a = transform.point(mesh.positions[Int(mesh.indices[t * 3])])
            let b = transform.point(mesh.positions[Int(mesh.indices[t * 3 + 1])])
            let c = transform.point(mesh.positions[Int(mesh.indices[t * 3 + 2])])
            let n = simd_cross(b - a, c - a).safeNormalized(fallback: SIMD3<Float>(0, 0, 0))
            for v in [n, a, b, c] {
                sink.buffer.appendFloatLE(v.x)
                sink.buffer.appendFloatLE(v.y)
                sink.buffer.appendFloatLE(v.z)
            }
            sink.buffer.appendLE(UInt16(0))
            if t & 0x7FFF == 0 {
                try sink.flushIfNeeded()
                try Task.checkCancellation()
                progress(Double(t) / Double(max(1, mesh.triangleCount)))
            }
        }
        try sink.close()
    }
}

/// USDZ = uncompressed ZIP with 64-byte aligned files and a USD layer first.
/// The layer is written as USDA text with a UsdPreviewSurface material (textured when an atlas exists).
enum USDZWriter {
    static func write(
        mesh: ScanMesh,
        texture: Data?,
        to url: URL,
        transform: ExportTransform,
        metersPerUnit: Double,
        includeColors: Bool,
        progress: (Double) -> Void
    ) throws {
        let staging = url.deletingLastPathComponent().appendingPathComponent("usdz-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        let layerURL = staging.appendingPathComponent("model.usda")
        let useTexture = texture != nil && mesh.hasUVs
        try writeLayer(mesh: mesh, to: layerURL, transform: transform, metersPerUnit: metersPerUnit, textureName: useTexture ? "texture.jpg" : nil, includeColors: includeColors, progress: { progress($0 * 0.9) })

        var entries = [ZipStoreWriter.Entry(name: "model.usda", url: layerURL)]
        if useTexture, let texture {
            let textureURL = staging.appendingPathComponent("texture.jpg")
            try texture.write(to: textureURL)
            entries.append(ZipStoreWriter.Entry(name: "texture.jpg", url: textureURL))
        }
        try ZipStoreWriter.write(entries: entries, to: url)
        progress(1)
    }

    static func writeLayer(
        mesh: ScanMesh,
        to url: URL,
        transform: ExportTransform,
        metersPerUnit: Double,
        textureName: String?,
        includeColors: Bool,
        progress: (Double) -> Void
    ) throws {
        let sink = try FileSink(url: url)
        let decimals = transform.decimals
        var bounds = BoundingBox.empty
        let transformed = mesh.positions.map { transform.point($0) }
        for p in transformed { bounds.include(p) }

        func vec3(_ v: SIMD3<Float>, _ places: Int) {
            sink.buffer.appendByte(40)
            sink.buffer.appendFloat(v.x, decimals: places); sink.buffer.append(", ")
            sink.buffer.appendFloat(v.y, decimals: places); sink.buffer.append(", ")
            sink.buffer.appendFloat(v.z, decimals: places)
            sink.buffer.appendByte(41)
        }

        sink.buffer.append("#usda 1.0\n(\n    defaultPrim = \"Scan\"\n    metersPerUnit = \(metersPerUnit)\n    upAxis = \"\(transform.zUp ? "Z" : "Y")\"\n    doc = \"Scanform 3D scan\"\n)\n\n")
        sink.buffer.append("def Xform \"Scan\" (\n    kind = \"component\"\n)\n{\n")
        sink.buffer.append("    def Mesh \"Mesh\" (\n        prepend apiSchemas = [\"MaterialBindingAPI\"]\n    )\n    {\n")
        sink.buffer.append("        float3[] extent = [")
        vec3(bounds.lower, decimals); sink.buffer.append(", "); vec3(bounds.upper, decimals)
        sink.buffer.append("]\n")

        sink.buffer.append("        int[] faceVertexCounts = [")
        for t in 0..<mesh.triangleCount {
            sink.buffer.append(t == 0 ? "3" : ", 3")
            if t & 0x7FFF == 0 { try sink.flushIfNeeded() }
        }
        sink.buffer.append("]\n        int[] faceVertexIndices = [")
        for (k, index) in mesh.indices.enumerated() {
            if k > 0 { sink.buffer.append(", ") }
            sink.buffer.appendUInt(UInt64(index))
            if k & 0x7FFF == 0 {
                try sink.flushIfNeeded()
                try Task.checkCancellation()
            }
        }
        sink.buffer.append("]\n")
        progress(0.25)

        sink.buffer.append("        point3f[] points = [")
        for (i, p) in transformed.enumerated() {
            if i > 0 { sink.buffer.append(", ") }
            vec3(p, decimals)
            if i & 0x3FFF == 0 { try sink.flushIfNeeded() }
        }
        sink.buffer.append("]\n")
        progress(0.45)

        if mesh.hasNormals {
            sink.buffer.append("        normal3f[] normals = [")
            for (i, n) in mesh.normals.enumerated() {
                if i > 0 { sink.buffer.append(", ") }
                vec3(transform.normal(n), 4)
                if i & 0x3FFF == 0 { try sink.flushIfNeeded() }
            }
            sink.buffer.append("] (\n            interpolation = \"vertex\"\n        )\n")
        }
        progress(0.6)

        if textureName != nil {
            sink.buffer.append("        texCoord2f[] primvars:st = [")
            for (k, uv) in mesh.cornerUVs.enumerated() {
                if k > 0 { sink.buffer.append(", ") }
                sink.buffer.appendByte(40)
                sink.buffer.appendFloat(uv.x, decimals: 6); sink.buffer.append(", ")
                sink.buffer.appendFloat(uv.y, decimals: 6)
                sink.buffer.appendByte(41)
                if k & 0x3FFF == 0 { try sink.flushIfNeeded() }
            }
            sink.buffer.append("] (\n            interpolation = \"faceVarying\"\n        )\n")
        }
        progress(0.8)

        if includeColors && mesh.hasColors {
            sink.buffer.append("        color3f[] primvars:displayColor = [")
            for (i, c) in mesh.colors.enumerated() {
                if i > 0 { sink.buffer.append(", ") }
                vec3(c, 4)
                if i & 0x3FFF == 0 { try sink.flushIfNeeded() }
            }
            sink.buffer.append("] (\n            interpolation = \"vertex\"\n        )\n")
        }

        sink.buffer.append("        uniform token subdivisionScheme = \"none\"\n")
        sink.buffer.append("        uniform bool doubleSided = 1\n")
        sink.buffer.append("        rel material:binding = </Scan/Materials/ScanMaterial>\n    }\n\n")

        sink.buffer.append("    def Scope \"Materials\"\n    {\n        def Material \"ScanMaterial\"\n        {\n")
        sink.buffer.append("            token outputs:surface.connect = </Scan/Materials/ScanMaterial/Surface.outputs:surface>\n\n")
        sink.buffer.append("            def Shader \"Surface\"\n            {\n                uniform token info:id = \"UsdPreviewSurface\"\n")
        if textureName != nil {
            sink.buffer.append("                color3f inputs:diffuseColor.connect = </Scan/Materials/ScanMaterial/DiffuseTexture.outputs:rgb>\n")
        } else {
            sink.buffer.append("                color3f inputs:diffuseColor = (0.78, 0.78, 0.8)\n")
        }
        sink.buffer.append("                float inputs:roughness = 0.9\n                float inputs:metallic = 0\n                token outputs:surface\n            }\n")
        if let textureName {
            sink.buffer.append("\n            def Shader \"STReader\"\n            {\n                uniform token info:id = \"UsdPrimvarReader_float2\"\n                string inputs:varname = \"st\"\n                float2 outputs:result\n            }\n")
            sink.buffer.append("\n            def Shader \"DiffuseTexture\"\n            {\n                uniform token info:id = \"UsdUVTexture\"\n")
            sink.buffer.append("                asset inputs:file = @\(textureName)@\n")
            sink.buffer.append("                float2 inputs:st.connect = </Scan/Materials/ScanMaterial/STReader.outputs:result>\n")
            sink.buffer.append("                token inputs:sourceColorSpace = \"sRGB\"\n")
            sink.buffer.append("                token inputs:wrapS = \"clamp\"\n                token inputs:wrapT = \"clamp\"\n")
            sink.buffer.append("                float3 outputs:rgb\n            }\n")
        }
        sink.buffer.append("        }\n    }\n}\n")
        try sink.close()
        progress(1)
    }
}
