import MicDeskCore
import simd
import Foundation

typealias V3 = SIMD3<Float>
typealias V4 = SIMD4<Float>

public enum LampState: String, CaseIterable, Sendable {
    case idle, connected, recording, paused
    var code: Float {
        switch self { case .idle: 0; case .connected: 1; case .recording: 2; case .paused: 3 }
    }
}

enum MicTwoKey: String, CaseIterable, Sendable {
    case link, power, record
    static func available(for model: MicModel) -> [Self] {
        model == .original || model == .second ? [.link,.power,.record] : [.link,.power]
    }
    var code: Float { self == .link ? 1 : (self == .power ? 2 : 3) }
}

enum Finish: Int, Sendable {
    case resin, satin, metal, soft, glass, ink, lamp, trace, mesh, ribbed, faceted, opal
}

struct Surface: Hashable, Sendable {
    let rgb: Int
    let finish: Finish
    let polish: Float
    init(_ hex: Int, _ finish: Finish = .satin, _ polish: Float = 0.5) {
        self.rgb = hex
        self.finish = finish
        self.polish = polish
    }
    var color: V3 { V3(Float(rgb >> 16), Float((rgb >> 8) & 255), Float(rgb & 255)) / 255 }
    static let seam = Surface(0x101116,.soft,0.22)
    static let bezel = Surface(0x282a2e,.metal,0.72)
    static let key = Surface(0x42454a,.resin,0.68)
    static let steel = Surface(0x787d85,.metal,0.87)
    static let print = Surface(0xdddfe3,.ink,0.42)
    static let black = Surface(0x080a0f,.soft,0.14)
    static let contact = Surface(0xd29b51,.metal,0.88)
}

struct Vertex: Sendable {
    // 32 bytes, shared with StudioLight.Vertex. Keep full-precision positions.
    var p: V3
    private var normal: SIMD4<Int16>
    private let tint, attributes: SIMD4<UInt8>

    init(p: V3, n: V3, color: V3, codes: V4, movable: Bool = false) {
        self.p = p
        normal = Self.pack(n)
        tint = SIMD4<UInt8>((V4(color, movable ? 1 : 0) * 255).rounded(.toNearestOrEven))
        attributes = SIMD4<UInt8>((codes * V4(1, 255, 1, 1)).rounded(.toNearestOrEven))
    }

    private static func pack(_ n: V3) -> SIMD4<Int16> {
        SIMD4<Int16>((simd_clamp(V4(n, 0), V4(repeating: -1), V4(repeating: 1)) * 32767).rounded(.toNearestOrEven))
    }
    var n: V3 {
        get { V3(Float(normal.x), Float(normal.y), Float(normal.z)) / 32767 }
        set { normal = Self.pack(newValue) }
    }
    var movable: Bool { tint.w != 0 }
    var color: V3 { V3(Float(tint.x), Float(tint.y), Float(tint.z)) / 255 }
    var codes: V4 { V4(attributes) / V4(1, 255, 1, 1) }
}

struct Part: Sendable {
    let name: String
    let material: Surface
    let key: MicTwoKey?
    let lamp: Int
    let vertices: Range<Int>
    let indices: Range<Int>
}

struct Basis: Sendable {
    var origin = V3.zero
    var axes = matrix_identity_float3x3
    func place(_ p: V3) -> V3 { origin + axes * p }
    func shifted(_ p: V3) -> Basis { Basis(origin: place(p), axes: axes) }
    func turned(_ angle: Float) -> Basis {
        Basis(origin: origin, axes: axes * simd_float3x3(simd_quatf(angle: angle, axis: V3(0,0,1))))
    }
    static func side(_ sign: Float, _ p: V3) -> Basis {
        Basis(origin: p, axes: simd_float3x3(columns: (V3(0,0,-sign),V3(0,1,0),V3(sign,0,0))))
    }
    static func cap(_ sign: Float, _ p: V3) -> Basis {
        Basis(origin: p, axes: simd_float3x3(columns: (V3(1,0,0),V3(0,0,-sign),V3(0,sign,0))))
    }
}

protocol MeshPositions {
    var parts: [Part] { get }
    var vertexCount: Int { get }
    func position(at vertex: Int) -> V3
    func vertexIndex(at index: Int) -> Int
}

struct ModelMesh: Sendable, MeshPositions {
    var vertices: [Vertex] = []
    var indices: [UInt32] = []
    var parts: [Part] = []
    var keys: [MicTwoKey: V3] = [:]
    var lights: [Int: V3] = [:]
    var lightNormals: [Int: V3] = [:]
    var opaqueCount: Int { parts.first { $0.material.finish == .glass }?.indices.lowerBound ?? indices.count }

    var vertexCount: Int { vertices.count }
    func position(at vertex: Int) -> V3 { vertices[vertex].p }
    func vertexIndex(at index: Int) -> Int { Int(indices[index]) }
}

extension MeshPositions {
    // Intersect the viewing ray with the same opaque triangles we draw. The
    // closest triangle wins, so a button cannot be pressed through the case.
    func hit(_ point: SIMD2<Float>, pose: Pose) -> MicTwoKey? {
        intersection(point,pose:pose)?.part.key
    }

    func intersection(_ point: SIMD2<Float>, pose: Pose, housingOnly: Bool = false, opticalOnly: Bool = false) -> (part: Part, z: Float)? {
        let inverse = pose.matrix.transpose
        let origin = inverse * V3(point.x, point.y, 100)
        let ray = inverse * V3(0,0,-1)
        var nearest = Float.infinity
        var result: Part?
        for part in parts where (part.material.finish == .glass) == opticalOnly {
            if housingOnly && !["Frame","Unibody","Crown","Crown seam"].contains(part.name) { continue }
            for i in stride(from: part.indices.lowerBound, to: part.indices.upperBound, by: 3) {
                let a = position(at: vertexIndex(at: i))
                let ab = position(at: vertexIndex(at: i+1)) - a
                let ac = position(at: vertexIndex(at: i+2)) - a
                let h = cross(ray, ac)
                let det = dot(ab, h)
                guard abs(det) > 0.0000001 else { continue }
                let s = origin - a
                let u = dot(s,h) / det
                guard u >= -0.0001, u <= 1.0001 else { continue }
                let q = cross(s,ab)
                let v = dot(ray,q) / det
                guard v >= -0.0001, u + v <= 1.0001 else { continue }
                let t = dot(ac,q) / det
                if t > 0 && t < nearest { nearest = t; result = part }
            }
        }
        return result.map { ($0,100-nearest) }
    }
}

struct Pose: Equatable, Sendable {
    var yaw: Float
    var pitch: Float
    var roll: Float = 0
    var matrix: simd_float3x3 {
        let y = simd_quatf(angle: yaw, axis: V3(0,1,0))
        let x = simd_quatf(angle: pitch, axis: V3(1,0,0))
        let z = simd_quatf(angle: roll, axis: V3(0,0,1))
        return simd_float3x3(z * x * y)
    }
    static func hero(_ model: MicModel) -> Pose {
        .init(yaw: model == .mini ? 0.63 : -0.63, pitch: 0.32, roll: -0.125)
    }
    static let front = Pose(yaw: 0, pitch: 0)
    static let rear = Pose(yaw: .pi, pitch: 0)
    static let left = Pose(yaw: .pi/2, pitch: 0)
    static let right = Pose(yaw: -.pi/2, pitch: 0)
    static let top = Pose(yaw: 0, pitch: .pi/2)
    static let bottom = Pose(yaw: 0, pitch: -.pi/2)
}

/// Millimetres. Rounded profile rings are tangent to both the side and
/// the cap. Corner radius and front/back edge roll are independent.
final class Sculpt {
    var mesh = ModelMesh()
    var key: MicTwoKey?
    var onKeycap = false
    var base = Basis()

    func box(_ name: String, _ p: V3, _ size: V3, _ radius: Float, _ bevel: Float,
             _ material: Surface, segments: Int = 5, lamp: Int = 0, rearRoll: Float? = nil, frontRoll: Float? = nil, upperRadius: Float? = nil,
             endRoll: SIMD2<Float>? = nil) {
        let start = mesh.vertices.count, index = mesh.indices.count
        let a = size.x / 2, b = size.y / 2, c = size.z / 2
        let r = min(radius, min(a,b) * 0.999)
        let common = min(bevel, min(r,c) * 0.99)
        let back = min(rearRoll ?? common, min(r*0.991,size.z * 0.965))
        let front = min(frontRoll ?? common,min(r*0.991,size.z-back-0.001))
        let edgeSteps = endRoll != nil ? 19 : (segments >= 12 ? 7 : (segments >= 5 ? 3 : 1))
        let center = base.place(p)
        if lamp > 0 {
            mesh.lights[lamp] = center + base.axes.columns.2 * c
            mesh.lightNormals[lamp] = base.axes.columns.2
        }
        let codes = V4(Float(material.finish.rawValue),material.polish,key?.code ?? 0,Float(lamp))
        let tint = material.color
        func vertex(_ offset: V3, _ normal: V3) {
            mesh.vertices.append(Vertex(p: center + base.axes * offset, n: base.axes * normal, color: tint, codes: codes, movable: onKeycap))
        }
        let ring = UInt32(4 * (segments + 1))
        for side in [-Float(1), Float(1)] {
            let f = side < 0 ? back : front
            for step in 0...edgeSteps {
                let t = Float(side < 0 ? edgeSteps-step : step) * .pi / (2 * Float(edgeSteps))
                let z = side * (c - f + f * sin(t))
                let begin = UInt32(mesh.vertices.count)
                for corner in 0..<4 {
                    let curve = corner < 2 ? (upperRadius ?? r) : r
                    let radial = curve - f * (1 - cos(t))
                    // The vertical radius may be longer than the available
                    // depth, particularly on a thin removable faceplate.
                    let drop = side > 0 ? (corner < 2 ? endRoll?.x : endRoll?.y) ?? f : f
                    let shift = (f-drop) * (1-cos(t)) * (corner < 2 ? 1 : -1)
                    let x0 = (corner == 0 || corner == 3 ? 1 : -1) * (a-curve)
                    let y0 = (corner < 2 ? 1 : -1) * (b-curve)
                    for k in 0...segments {
                        let angle = (Float(corner) + Float(k)/Float(segments)) * .pi/2
                        let dx = cos(angle), dy = sin(angle)
                        let nz = drop == f ? side*sin(t) : side*sin(t)*(1+(drop/f-1)*abs(dy))
                        let normal = V3(dx*cos(t),dy*cos(t),nz)
                        vertex(V3(x0+radial*dx,y0+radial*dy+shift,z),endRoll == nil ? normal : normalize(normal))
                    }
                }
                if Int(begin) != start {
                    for j in 0..<ring {
                        let i = begin+j, k = begin+(j+1)%ring
                        mesh.indices += [i-ring,k-ring,i, i,k-ring,k]
                    }
                }
            }
        }
        let cap = UInt32(mesh.vertices.count)
        vertex(V3(0,0,-c), V3(0,0,-1))
        vertex(V3(0,0,c), V3(0,0,1))
        for j in 0..<ring {
            let k = (j+1)%ring, s = UInt32(start)
            mesh.indices += [cap,s+k,s+j, cap+1,cap-ring+j,cap-ring+k]
        }
        mesh.parts.append(Part(name: name, material: material, key: key, lamp: lamp,
                               vertices: start..<mesh.vertices.count, indices: index..<mesh.indices.count))
    }

    func disc(_ name: String, _ p: V3, _ diameter: Float, _ depth: Float, _ material: Surface, fine: Bool = false) {
        box(name,p,V3(diameter,diameter,depth),diameter/2,depth*0.33,material,segments: fine ? 10 : 4)
    }

    func stroke(_ name: String, from a: SIMD2<Float>, to b: SIMD2<Float>,
                z: Float, width: Float, material: Surface) {
        let before = base
        let midpoint = (a+b)/2
        base = before.shifted(V3(midpoint.x,midpoint.y,z)).turned(atan2(b.y-a.y,b.x-a.x))
        box(name,.zero,V3(length(b-a)+width,width,0.038),width/2,0.012,material,segments: 2)
        base = before
    }
}
