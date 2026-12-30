import AppKit
import simd
import MicDeskCore
import Testing
@testable import MicDeskStudio

/// Optional full-turn review in the same renderer that the desktop uses.
/// Keep oblique rear angles in the audit. Cardinal views alone hide gaps.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MICDESK_ORBIT"] != nil))
@MainActor func orbitInspection() throws {
    let root = URL(fileURLWithPath:try #require(ProcessInfo.processInfo.environment["MICDESK_ORBIT"]))
    let renderer = try StudioRenderer()
    let edge = 512
    for model in MicModel.allCases {
        let slug = Instrument(model).slug
        let path = root.appendingPathComponent(slug)
        try FileManager.default.createDirectory(at:path,withIntermediateDirectories:true)
        let object = try renderer.object(model)
        var frames = 0
        for elevation in [0,40,-40,72,-72,90,-90] {
            let step = abs(elevation) == 90 ? 360 : abs(elevation) == 72 ? 60 : 15
            for angle in stride(from:0,to:360,by:step) {
                try autoreleasepool {
                    let pose = Pose(yaw:-Float(angle) * .pi/180, pitch:Float(elevation) * .pi/180)
                    let scene = RenderState(model:model,pose:pose,state:.connected)
                    let image = try renderer.bitmap(object,state:scene,edge:edge)
                    let data = try #require(image.dataProvider?.data)
                    try withExtendedLifetime(data) {
                        let p = try #require(CFDataGetBytePtr(data))
                        var area = 0, edgePixels = 0
                        for y in 0..<edge {
                            let row = p.advanced(by:image.bytesPerRow*y)
                            for x in 0..<edge where row[4*x+3] > 10 {
                                area += 1
                                if x == 0 || y == 0 || x+1 == edge || y+1 == edge { edgePixels += 1 }
                            }
                        }
                        #expect(edgePixels == 0 && area > 16000, "\(slug) pitch \(elevation) yaw \(angle)")
                    }
                    let bytes = try #require(NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]))
                    let name = String(format:"%d_%03d.png",elevation,angle)
                    try bytes.write(to:path.appendingPathComponent(name),options:.atomic)
                    frames += 1
                }
            }
        }
        #expect(frames == 86)
        print("Inspected \(slug): \(frames) frames")
    }
}

@Test(arguments: MicModel.allCases)
func checkBores(_ model: MicModel) throws {
    let tx = Instrument(model)
    let m = tx.build()
    var checks = 0
    for p in m.parts where ["Gold pad","Intake","Socket","Inlet","Windscreen latch","Mic grille"].contains(p.name) {
        let view: Pose = p.name == "Gold pad" ? .bottom : .top
        let points = m.vertices[p.vertices].map { view.matrix * $0.p }
        let hi = points.reduce(V3(repeating:-.infinity),simd_max)
        let lo = points.reduce(V3(repeating: .infinity),simd_min)
        let mid = (hi+lo)/2
        let hit = try #require(m.intersection(SIMD2(mid.x,mid.y),pose:view))
        #expect(hit.part.name == p.name, "model=\(model) p=\(mid)")
        #expect(abs(hit.z-hi.z) < 0.06)
        checks += 1
    }
    #expect(checks > 4)
}

@Test(arguments:[MicModel.original, .second])
func recessedUSB(_ model: MicModel) throws {
    let instrument = Instrument(model)
    let mesh = instrument.build()
    let port = try #require(mesh.parts.first { $0.name == "USB-C rim" })
    let points = mesh.vertices[port.vertices].map { Pose.left.matrix * $0.p }
    let mid = (points.reduce(V3(repeating:-.infinity),simd_max)
               + points.reduce(V3(repeating:.infinity),simd_min))/2
    let arrow = mesh.parts.filter { $0.name == "USB arrow" }
    #expect(arrow.count == 2)
    for stroke in arrow {
        #expect(mesh.vertices[stroke.vertices].allSatisfy { $0.p.y < mid.y-0.9 })
    }
    let tongue = try #require(mesh.intersection(SIMD2(mid.x,mid.y),pose:.left))
    let recess = try #require(mesh.intersection(SIMD2(mid.x+0.95,mid.y),pose:.left))
    #expect(tongue.part.name == "USB tongue")
    #expect(tongue.z < instrument.width/2 - 0.4)
    #expect(recess.part.name == "USB-C shell")
    #expect(recess.z < tongue.z-1)
}

@Test(arguments:[MicModel.second, .third])
func closedShoulders(_ model: MicModel) throws {
    // Before machining, every edge must meet exactly one opposite edge.
    // Compare positions across material boundaries, not vertex indices.
    struct Edge: Hashable {
        let a,b: V3
        var reverse: Self { Edge(a:b,b:a) }
    }
    let instrument = Instrument(model)
    let sculpt = Sculpt()
    let addWindow = instrument.wrapShoulder(sculpt,split:instrument.depth/2-2.98)
    addWindow(sculpt)
    let mesh = sculpt.mesh
    var edges = Set<Edge>()
    for i in stride(from:0,to:mesh.indices.count,by:3) {
        for j in 0..<3 {
            let p = mesh.vertices[Int(mesh.indices[i+j])].p
            let q = mesh.vertices[Int(mesh.indices[i+(j+1)%3])].p
            if !edges.insert(Edge(a:p,b:q)).inserted {
                Issue.record("Duplicate edge in \(model) at \(p)")
                return
            }
        }
    }
    let open = edges.filter { !edges.contains($0.reverse) }
    #expect(open.count == 0, "Unmatched edges in \(model): \(open.count)")
}

@Test(arguments:MicModel.allCases)
func zoomAtObliqueAngles(_ model: MicModel) {
    let mesh = Instrument(model).build()
    let canvas = CGSize(width:400,height:400)
    var croppedWithoutFit = false
    for yaw in stride(from:0,to:360,by:15) {
        for pitch in [-70,-45,0,45,70] {
            let pose = Pose(yaw:Float(yaw) * .pi/180,pitch:Float(pitch) * .pi/180)
            let scene = RenderState(model:model,pose:pose,zoom:1.16)
            let fit = scene.fitted(to:mesh,canvas:canvas)
            var bound: Float = 0
            let matrix = pose.matrix
            for vertex in mesh.vertices {
                let p = matrix*vertex.p
                bound = max(bound,abs(p.x),abs(p.y))
            }
            if bound*scene.size(400,400) >= 200 { croppedWithoutFit = true }
            #expect(bound*fit.size(400,400) < 192)
            #expect((1...scene.zoom).contains(fit.zoom))
        }
    }
    if model == .mini2 || model == .third { #expect(croppedWithoutFit) }
}

@Test func powerMarkOrientation() throws {
    for model in [MicModel.original, .second, .mini, .mini2] {
        let mesh = Instrument(model).build()
        let stem = try #require(mesh.parts.first { $0.name == "Power" })
        let center = try #require(mesh.keys[.power])
        let points = mesh.vertices[stem.vertices].map { $0.p - center }
        // In the left elevation of the original the stem points to the
        // right (+Z). The other printed power symbols point up (+Y).
        if model == .original {
            #expect(points.allSatisfy { $0.z >= -0.01 })
            #expect(points.contains { $0.z > 1 })
        } else {
            #expect(points.allSatisfy { $0.y >= -0.01 })
            #expect(points.contains { $0.y > 1 })
        }
    }
}

@Test func secondGenerationDetails() throws {
    let mesh = Instrument(.second).build()
    #expect(mesh.parts.filter { $0.name == "Intake" }.count == 20)
    // The serial label area on the left is flush. Only the right-hand
    // charging block is recessed, and all four contacts stay within it.
    let left = try #require(mesh.intersection(SIMD2(-5,0),pose:.bottom))
    #expect(left.part.name == "Frame")
    let block = try #require(mesh.parts.first { $0.name == "Charge insulator" })
    #expect(mesh.vertices[block.vertices].allSatisfy { $0.p.x > 2 })
    let socket = try #require(mesh.intersection(SIMD2(5.52,0),pose:.top))
    #expect(socket.part.name == "Socket")
}

/// Vertical drop from each end of the case at selected depths. These
/// generous bands describe the photographic silhouettes, not tolerances
/// from a mechanical drawing. Sample the actual triangles at each plane,
/// including the optical return. Ignore the clip, switch caps and mesh.
@Test(arguments:MicModel.allCases)
func sideProfile(_ model: MicModel) {
    let instrument = Instrument(model)
    let mesh = instrument.build()
    let targets: [(z: Float, top: Float, bottom: Float, tolerance: Float)]
    switch model {
    case .original:
        targets = [(0.40,1.16,1.28,0.42),(-0.39,0.95,0.95,0.46)]
    case .second:
        targets = [(0.25,0.62,0.18,0.23),(0.39,1.73,0.98,0.28),
                   (-0.39,1.77,1.05,0.28),(-0.45,3.12,2.18,0.40)]
    case .third:
        targets = [(0.40,1.65,1.63,0.26),(-0.40,1.65,1.68,0.27)]
    case .mini:
        targets = [(0.40,2.10,2.52,0.42),(-0.40,0.20,0.21,0.22)]
    case .mini2,.mini2S:
        targets = [(0.40,1.45,1.32,0.40),(-0.40,1.23,1.24,0.38)]
    }
    let skins = ["Unibody","Crown","Smoked window","Frame","Crown seam"]
    for sample in targets {
        let depth = sample.z * instrument.depth
        var hi = -Float.infinity, lo = Float.infinity
        for part in mesh.parts where skins.contains(part.name) {
            for i in stride(from:part.indices.lowerBound,to:part.indices.upperBound,by:3) {
                for j in 0..<3 {
                    let a = mesh.vertices[Int(mesh.indices[i+j])].p
                    let b = mesh.vertices[Int(mesh.indices[i+(j+1)%3])].p
                    guard a.z <= depth, b.z >= depth, b.z > a.z else { continue }
                    let y = a.y + (b.y-a.y)*((depth-a.z)/(b.z-a.z))
                    hi = max(hi,y)
                    lo = min(lo,y)
                }
            }
        }
        let top = instrument.height/2 - hi
        let bottom = instrument.height/2 + lo
        #expect(abs(top-sample.top) < sample.tolerance, "\(model) z=\(depth), top \(top)")
        #expect(abs(bottom-sample.bottom) < sample.tolerance, "\(model) z=\(depth), bottom \(bottom)")
    }
}

@Test(arguments:[MicModel.mini2, .mini2S])
func hardwareFollowsCorners(_ model:MicModel) throws {
    let mesh = Instrument(model).build()
    for p in mesh.parts where p.name == "Windscreen latch" {
        let far = try #require(mesh.vertices[p.vertices].max { abs($0.p.x) < abs($1.p.x) })
        let x = abs(far.p.x)
        let lip = try #require(mesh.intersection(SIMD2(x,0),pose:.top,housingOnly:true))
        let highest = try #require(mesh.vertices[p.vertices].map { $0.p.y }.max())
        #expect(highest < lip.z)
    }
    if model == .mini2S {
        let printParts = mesh.parts.filter { $0.name == "Legend" && $0.material.finish == .ink }
        #expect(!printParts.isEmpty)
        for p in printParts {
            let a = mesh.vertices[p.vertices.lowerBound].p
            let surface = try #require(mesh.intersection(SIMD2(a.x,a.y),pose:.front,opticalOnly:true))
            #expect(abs(a.z-surface.z) < 0.065)
        }
    }
}
