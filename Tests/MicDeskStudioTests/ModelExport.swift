import Foundation
import MicDeskCore
import Testing
import simd
@testable import MicDeskStudio

// An optional, offline export of the app's actual model data. No renderer,
// device permissions, external geometry or external textures are needed.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MICDESK_EXPORT"] != nil))
func exportMicDeskModels() throws {
    let path = try #require(ProcessInfo.processInfo.environment["MICDESK_EXPORT"])
    try #require(path.hasPrefix("/") && !path.isEmpty)
    let folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let instruments = MicModel.allCases.map(Instrument.init)
    try #require(instruments.count == 6 && Set(instruments.map(\.slug)).count == instruments.count)
    for instrument in instruments {
        let mesh = instrument.build()
        try #require(mesh.parts.contains { $0.material.finish == .glass } == instrument.smoked)
        try #require(mesh.parts.filter { $0.name == "Inlay" }.count == 8)
        let stage = try scene(mesh, yaw: instrument.model == .mini ? 29 : -29)
        let url = folder.appendingPathComponent(instrument.slug + ".usda")
        try Data(stage.utf8).write(to: url, options: .withoutOverwriting)
        print("\(instrument.slug): \(mesh.parts.count) parts, \(mesh.vertices.count) vertices, \(mesh.indices.count / 3) triangles")
    }
}

private func tuple(_ v: V3) -> String { "(\(v.x),\(v.y),\(v.z))" }

private func linear(_ c: Float) -> Float {
    c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
}

private func material(_ surface: Surface, _ name: String) -> String {
    let rgb = surface.color
    let color = V3(linear(rgb.x), linear(rgb.y), linear(rgb.z))
    let metal: Float
    switch surface.finish {
    case .metal: metal = 0.78
    case .trace, .mesh: metal = 0.48
    default: metal = 0
    }
    let glass = surface.finish == .glass
    let frosted = glass && rgb.x > 0.22
    let opacity: Float = glass ? (frosted ? (rgb.x > 0.6 ? 0.67 : 0.855) : 0.42) : 1
    let roughness: Float = glass ? (frosted ? 0.46 : 0.21) : max(0.1, 1 - surface.polish)
    return """
        def Material "\(name)"
        {
            token outputs:surface.connect = </MicDock/Materials/\(name)/PBR.outputs:surface>
            def Shader "PBR"
            {
                uniform token info:id = "UsdPreviewSurface"
                color3f inputs:diffuseColor = \(tuple(color))
                float inputs:metallic = \(metal)
                float inputs:ior = \(glass ? (frosted ? 1.49 : 1.51) : 1.5)
                float inputs:roughness = \(roughness)
                float inputs:opacity = \(opacity)
                token outputs:surface
            }
        }

    """
}

// The initial three-quarter pose reveals the controls and avoids a direct
// reflection of the viewer's headlight in the glass. No vertices are baked.
private func scene(_ mesh: ModelMesh, yaw: Int) throws -> String {
    var text = """
    #usda 1.0
    (
        defaultPrim = "MicDock"
        metersPerUnit = 0.001
        upAxis = "Y"
    )
    def Xform "MicDock"
    {
        float3 xformOp:rotateXYZ = (15,\(yaw),-6)
        uniform token[] xformOpOrder = ["xformOp:rotateXYZ"]
        def Scope "Materials"
        {

    """
    var surfaces: [Surface: String] = [:]
    for part in mesh.parts where surfaces[part.material] == nil {
        let name = "M\(surfaces.count)_\(part.material.finish)"
        surfaces[part.material] = name
        text += material(part.material, name)
    }
    text += "    }\n"
    for (i, part) in mesh.parts.enumerated() {
        let points = mesh.vertices[part.vertices]
        let faces = mesh.indices[part.indices]
        try #require(!points.isEmpty && !faces.isEmpty && faces.count.isMultiple(of: 3))
        try #require(faces.allSatisfy { part.vertices.contains(Int($0)) })
        let label = String(part.name.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" })
        let role = part.key?.rawValue ?? (part.lamp > 0 ? "lamp\(part.lamp)" : "body")
        let surface = try #require(surfaces[part.material])
        var lower = V3(repeating: .infinity), upper = V3(repeating: -.infinity)
        for vertex in points {
            lower = simd_min(lower, vertex.p)
            upper = simd_max(upper, vertex.p)
        }
        // Each USD Mesh is a distinct named part with its own local index
        // space. Leave every triangle intact, including the PCB below glass.
        let counts = String(repeating: "3,", count: faces.count / 3 - 1) + "3"
        let indices = faces.map { String(Int($0) - part.vertices.lowerBound) }.joined(separator: ",")
        text += """
            def Mesh "P\(i)_\(role)_\(label)" (
                prepend apiSchemas = ["MaterialBindingAPI"]
            )
            {
                rel material:binding = </MicDock/Materials/\(surface)>
                uniform token subdivisionScheme = "none"
                float3[] extent = [\(tuple(lower)), \(tuple(upper))]
                point3f[] points = [\(points.map { tuple($0.p) }.joined(separator: ","))]
                normal3f[] normals = [\(points.map { tuple($0.n) }.joined(separator: ","))] (
                    interpolation = "vertex"
                )
                int[] faceVertexCounts = [\(counts)]
                int[] faceVertexIndices = [\(indices)]
            }

        """
    }
    return text + "}\n"
}
