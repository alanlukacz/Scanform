import SceneKit
import UIKit
import simd

/// Measurement markers, lines and billboard labels drawn on top of the model.
@MainActor
enum SceneOverlays {
    static func label(_ text: String, height: Float, tint: UIColor = Theme.uiAccent) -> SCNNode {
        let image = labelImage(text, tint: tint)
        let aspect = Float(image.size.width / max(image.size.height, 1))
        let plane = SCNPlane(width: CGFloat(height * aspect), height: CGFloat(height))
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = image
        material.isDoubleSided = true
        material.readsFromDepthBuffer = false
        material.writesToDepthBuffer = false
        plane.materials = [material]
        let node = SCNNode(geometry: plane)
        node.constraints = [SCNBillboardConstraint()]
        node.renderingOrder = 1000
        return node
    }

    static func labelImage(_ text: String, tint: UIColor) -> UIImage {
        let font = UIFont.systemFont(ofSize: 42, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white]
        let textSize = (text as NSString).size(withAttributes: attributes)
        let padding: CGFloat = 26
        let size = CGSize(width: ceil(textSize.width + padding * 2), height: ceil(textSize.height + padding))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: rect.height / 2)
            UIColor(red: 0.04, green: 0.05, blue: 0.07, alpha: 0.88).setFill()
            path.fill()
            tint.setStroke()
            path.lineWidth = 4
            path.stroke()
            (text as NSString).draw(at: CGPoint(x: padding, y: padding / 2), withAttributes: attributes)
        }
    }

    static func measurementNode(_ measurement: SavedMeasurement, unit: LengthUnit, scale: Float, highlighted: Bool) -> SCNNode {
        let container = SCNNode()
        let color = highlighted ? UIColor.systemYellow : Theme.uiAccent
        let pointRadius = max(0.002, scale * 0.007)
        let lineRadius = max(0.0008, scale * 0.0022)
        let points = measurement.points

        for point in points {
            let sphere = SCNSphere(radius: CGFloat(pointRadius))
            sphere.materials = [overlayMaterial(.white)]
            let node = SCNNode(geometry: sphere)
            node.simdPosition = point
            node.renderingOrder = 900
            container.addChildNode(node)
        }

        var segments: [(SIMD3<Float>, SIMD3<Float>)] = []
        switch measurement.kind {
        case .distance:
            if points.count >= 2 { segments.append((points[0], points[1])) }
        case .height:
            if points.count >= 2 {
                let low = points[0].y < points[1].y ? points[0] : points[1]
                let high = points[0].y < points[1].y ? points[1] : points[0]
                let top = SIMD3<Float>(low.x, high.y, low.z)
                segments.append((low, top))
                segments.append((top, high))
            }
        case .area:
            if points.count >= 2 {
                for i in 0..<points.count {
                    let next = (i + 1) % points.count
                    if next == 0 && points.count < 3 { break }
                    segments.append((points[i], points[next]))
                }
            }
        }
        for (start, end) in segments {
            container.addChildNode(cylinder(from: start, to: end, radius: lineRadius, color: color))
        }

        if measurement.isComplete {
            let text = measurement.kind.title + ": " + measurement.formatted(unit)
            let labelNode = label(text, height: max(0.012, scale * 0.04), tint: color)
            labelNode.simdPosition = measurement.labelPosition + SIMD3<Float>(0, scale * 0.03, 0)
            container.addChildNode(labelNode)
        }
        return container
    }

    private static func cylinder(from start: SIMD3<Float>, to end: SIMD3<Float>, radius: Float, color: UIColor) -> SCNNode {
        let vector = end - start
        let length = simd_length(vector)
        let geometry = SCNCylinder(radius: CGFloat(radius), height: CGFloat(max(length, 0.0001)))
        geometry.materials = [overlayMaterial(color)]
        let node = SCNNode(geometry: geometry)
        node.simdPosition = (start + end) / 2
        if length > 1e-6 {
            node.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: vector / length)
        }
        node.renderingOrder = 900
        return node
    }

    private static func overlayMaterial(_ color: UIColor) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = color
        material.readsFromDepthBuffer = false
        return material
    }
}
