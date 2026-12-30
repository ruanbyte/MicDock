import Foundation
import MicDeskCore
import simd

extension Instrument {
    func inlet(_ g: Sculpt) {
        g.base = .cap(1,V3(0,height/2,0))
        defer { g.base = Basis() }
        var cuts: [Bore] = []
        if long {
            if model == .original {
                cuts.append(Bore(-6.42,0,8.48,8.48,4.24,depth:0.82))
                g.disc("Mic seat",V3(-6.42,0,-0.69),8.73,0.33,.black,fine:true)
                g.disc("Mic grille",V3(-6.42,0,-0.39),5.68,0.332,Surface(0xb6b6b6,.mesh,0.41),fine:true)
            } else {
                // Nine pairs of slots straddle a narrow spine. The socket
                // shortens three pairs. The last slot on each side is continuous.
                for sign: Float in [-1,1] {
                    let x = sign*13.12
                    cuts.append(Bore(x,0,1.16,8.06,0.51,depth:3.89))
                    g.box("Intake",V3(x,0,-3.92),V3(1.26,8.16,0.11),0.55,0.04,
                          Surface(0x37373b,.mesh,0.28))
                }
                for col in -4...4 {
                    let x = Float(col)*2.76
                    let inside: Float = col == 2 ? 3.37 : (col == 1 || col == 3 ? 2.07 : 0.75)
                    let end: Float = abs(col) == 4 ? 5.32 : 5.99
                    for face: Float in [-1,1] {
                        let y = face*(inside+end)/2
                        cuts.append(Bore(x,y,1.48,end-inside,0.41,depth:2.71))
                        g.box("Intake",V3(x,y,-2.73),V3(1.61,end-inside+0.13,0.11),0.45,0.04,
                              Surface(0x37373b,.mesh,0.28))
                    }
                }
            }
            let x: Float = model == .second ? 5.52 : 5.48
            let size: Float = model == .second ? 4.88 : 6.89
            cuts.append(Bore(x,0,size,size,size/2,depth:2.4))
            // The center bore remains open through the trim rings.
            g.disc("Socket",V3(x,0,-2.43),size+0.06,0.12,.black,fine:true)
            let ring = g.mesh.vertices.count
            g.socketRing(x:x,outer:size/2,inner:1.80,top:-0.055,bottom:-0.51,material:.bezel)
            g.socketRing(x:x,outer:1.82,inner:1.70,top:-0.45,bottom:-0.62,material:Surface(0x92744b,.metal,0.49))
            if model == .second {
                for i in ring..<g.mesh.vertices.count {
                    var vertex = g.mesh.vertices[i]
                    let curve = micTwoEnd(vertex.p.z,top:true)
                    vertex.p.y -= curve.fall
                    vertex.n = normalize(vertex.n+V3(0,0,vertex.n.y*curve.slope))
                    g.mesh.vertices[i] = vertex
                }
            }
        } else {
            let fine = model == .third
            let light = model == .mini2 || model == .mini2S
            let metal = Surface(light ? 0xe1e0df : 0x6b6969,.metal,0.42)
            if fine {
                // Roll the shield before punching so all cut edges coincide
                // with the curved surface, including at oblique angles.
                let start = g.mesh.vertices.count
                g.box("Perforated plate",V3(0,0,-0.162),V3(10.42,5.44,0.415),1.29,0.161,metal,segments:9)
                let rise: Float = 0.281, halfWidth: Float = 2.72
                for i in start..<g.mesh.vertices.count {
                    var v = g.mesh.vertices[i]
                    let t = v.p.z/halfWidth
                    v.p.y += rise*(1-t*t)
                    v.n = normalize(v.n+V3(0,0,2*rise*t*v.n.y/halfWidth))
                    g.mesh.vertices[i] = v
                }
            }
            let diameter: Float = fine ? 0.679 : (light ? 1.4 : 1.34)
            for row in 0..<(fine ? 5 : 3) {
                let n = (fine ? 9 : 3) + row%2
                for i in 0..<n {
                    let x = (Float(i)-Float(n-1)*0.5)*(fine ? 0.951 : (light ? 2.09 : 1.93))
                    let y = Float(row-(fine ? 2 : 1))*(fine ? 0.904 : (light ? 1.92 : 1.71))
                    cuts.append(Bore(x,y,diameter,diameter,diameter/2,depth:0.64))
                    g.disc("Inlet",V3(x,y,-0.655),diameter+0.096,0.11,Surface(light ? 0xa7a6a4 : 0x38373a,.mesh,0.28))
                }
            }
            for sign: Float in [-1,1] {
                let x = sign*(fine ? 8.21 : (model == .mini ? 5.64 : 8.33))
                let w: Float = model == .mini ? 2.23 : 2.02
                let h: Float = model == .mini ? 2.78 : 4.16
                // A wider spacing places the outer lip lower on the fillet.
                // Keep the entire latch floor beneath that lip.
                let seat: Float = light ? 1.46 : 0.86
                cuts.append(Bore(x,0,w,h,0.84,depth:seat))
                g.box("Windscreen latch",V3(x,0,-seat),V3(w+0.19,h+0.18,0.19),0.82,0.068,
                      Surface(0x1c1c20,.soft,0.22))
            }
        }
        g.drill(cuts,at:.intake,wall:Surface(model == .mini2 || model == .mini2S ? 0xa3a5a8 : 0x242426,.satin,0.33))
    }

    func charging(_ g: Sculpt) {
        g.base = .cap(-1,V3(0,-height/2,0))
        defer { g.base = Basis() }
        let light = model == .mini2 || model == .mini2S
        let w: Float, h: Float, offset: Float, pitch: Float, separation: Float, diameter: Float
        switch model {
        case .original: (w,h,offset,pitch,separation,diameter) = (5.11,6.32,0,2.32,3.49,1.58)
        case .second: (w,h,offset,pitch,separation,diameter) = (6.04,4.91,5.72,3.46,2.60,1.72)
        case .mini: (w,h,offset,pitch,separation,diameter) = (9.48,2.58,0,2.18,0,1.59)
        case .third: (w,h,offset,pitch,separation,diameter) = (6.67,4.77,0,2.05,2.05,1.48)
        case .mini2: (w,h,offset,pitch,separation,diameter) = (6.25,4.26,0,2.02,2.03,1.51)
        case .mini2S: (w,h,offset,pitch,separation,diameter) = (6.46,4.37,0,2.12,2.11,1.55)
        }
        let corner: Float = long ? 1.22 : 0.83
        let insert = Surface(model == .mini2S ? 0xe1dfd8 : (light ? 0x383635 : 0x242427),.resin,0.33)
        g.base = g.base.shifted(V3(offset,0,0))
        g.drill([Bore(0,0,w,h,corner,depth:0.52)],at:.charge,wall:light ? .steel : .seam)
        g.box("Charge recess",V3(0,0,-0.397),V3(w+0.13,h+0.13,0.36),corner+0.035,0.071,.seam)
        g.box("Charge insulator",V3(0,0,-0.209),V3(w-0.21,h-0.21,0.182),corner-0.11,0.076,insert)
        let cols = long ? 2 : (model == .mini ? 4 : 3)
        let rows: [Float] = separation == 0 ? [0] : [-separation/2,separation/2]
        for col in 0..<cols {
            for dy in rows {
                let x = pitch*(Float(col)-Float(cols-1)/2)
                g.disc("Charging boss",V3(x,dy,-0.109),diameter+(light ? 0.21 : 0.326),0.158,model == .mini2S ? .steel : .black)
                let start = g.mesh.vertices.count
                let pad = V3(x,dy,-0.138)
                g.disc("Gold pad",pad,diameter,0.204,Surface(0xc48f43,.metal,0.91),fine:true)
                // Slightly convex contact faces reflect a travelling highlight.
                for i in start..<g.mesh.vertices.count {
                    var v = g.mesh.vertices[i]
                    let q = (v.p-g.base.place(pad))*V3(1,0,1)/(diameter/2)
                    v.p.y -= 0.092*(1-length_squared(q))
                    v.n = normalize(v.n - q*(v.n.y*0.368/diameter))
                    g.mesh.vertices[i] = v
                }
            }
        }
    }
}

// A convex cutter in local end-face coordinates. The four straight sides
// come first so corner planes only split small polygons near the opening.
struct Bore {
    let center, half: SIMD2<Float>
    let depth: Float
    let planes: [V3]
    init(_ x: Float,_ y: Float,_ width: Float,_ height: Float,_ radius: Float,depth: Float) {
        center = SIMD2(x,y)
        half = SIMD2(width,height)*0.5
        self.depth = depth
        let steps = radius > 1.5 ? 11 : 4
        var cutters = [V3]()
        for i in 0..<steps {
            for q in 0..<4 {
                let t = (Float(q)+Float(i)/Float(steps))*Float.pi/2
                let n = SIMD2<Float>(cos(t),sin(t))
                let support = dot(n,center)+dot(simd_abs(n),half-radius)+radius
                cutters.append(V3(n,-support))
            }
        }
        planes = cutters
    }
}

extension Sculpt {
    enum Well: String {
        case intake = "Intake wells"
        case charge = "Charging well"
        case port = "USB-C well"
    }

    // Subtract each bore from the actual case triangles. Extrude the cut
    // edge down to its floor, following the curved shoulder even at the ends
    // of a slot. All dimensions are in the local mounting plane.
    func drill(_ holes: [Bore], at site: Well, wall: Surface) {
        let normal = base.axes.columns.2
        func planar(_ p: V3) -> SIMD2<Float> {
            let d = p-base.origin
            return SIMD2(dot(d,base.axes.columns.0),dot(d,base.axes.columns.1))
        }
        let plate = mesh.parts.contains { $0.name == "Perforated plate" }
        let portLayers = ["Port gasket","Port inset","USB-C rim"]
        let shell = site == .port ? ["Unibody","Frame"] + portLayers : ["Unibody","Crown","Frame","Perforated plate"]
        var walls = [(V3,V3,Float)]()
        var result = ModelMesh()
        result.lights = mesh.lights
        result.lightNormals = mesh.lightNormals
        result.keys = mesh.keys
        for part in mesh.parts {
            let first = result.vertices.count, start = result.indices.count
            result.vertices.append(contentsOf:mesh.vertices[part.vertices])
            let shift = first-part.vertices.lowerBound
            let shape = shell.contains(part.name)
            let outer = site == .port ? part.name == "USB-C rim" :
                part.name != "Frame" || site != .intake || !mesh.parts.contains { $0.name == "Crown" }
            for k in stride(from:part.indices.lowerBound,to:part.indices.upperBound,by:3) {
                let a = Int(mesh.indices[k]), b = Int(mesh.indices[k+1]), c = Int(mesh.indices[k+2])
                let va = mesh.vertices[a], vb = mesh.vertices[b], vc = mesh.vertices[c]
                func keep() { result.indices += [UInt32(a+shift),UInt32(b+shift),UInt32(c+shift)] }
                guard shape, max(dot(va.p,normal),dot(vb.p,normal),dot(vc.p,normal)) > dot(base.origin,normal)-(site == .intake ? 4.4 : 3) else {
                    keep()
                    continue
                }
                // The inside of the pressed shield is embedded in the crown.
                // Its back face must not seal the holes for hit testing.
                guard dot(cross(vb.p-va.p,vc.p-va.p),normal) > 0 else {
                    if part.name != "Perforated plate" && !portLayers.contains(part.name) { keep() }
                    continue
                }
                let lower = simd_min(planar(va.p),simd_min(planar(vb.p),planar(vc.p)))
                let upper = simd_max(planar(va.p),simd_max(planar(vb.p),planar(vc.p)))
                func overlaps(_ hole: Bore, _ lo: SIMD2<Float>,_ hi: SIMD2<Float>) -> Bool {
                    let u = hole.center+hole.half, l = hole.center-hole.half
                    return lo.x < u.x && lo.y < u.y && hi.x > l.x && hi.y > l.y
                }
                let candidates = holes.filter { overlaps($0,lower,upper) }
                guard !candidates.isEmpty else { keep(); continue }
                var fragments = [[va,vb,vc]]
                for hole in candidates {
                    var next = [[Vertex]]()
                    for patch in fragments {
                        let xy = patch.map { planar($0.p) }
                        guard overlaps(hole,xy.reduce(upper,simd_min),xy.reduce(lower,simd_max)) else {
                            next.append(patch)
                            continue
                        }
                        var inner = patch
                        let previous = next.count
                        for plane in hole.planes {
                            var wallSide = [Vertex](), core = [Vertex]()
                            var last = inner.last!
                            var d = dot(plane,V3(planar(last.p),1))
                            for v in inner {
                                let e = dot(plane,V3(planar(v.p),1))
                                if (d > 0) != (e > 0) {
                                    var split = v
                                    let t = d/(d-e)
                                    split.p = last.p+(v.p-last.p)*t
                                    split.n = normalize(last.n+(v.n-last.n)*t)
                                    core.append(split)
                                    wallSide.append(split)
                                }
                                if e > 0 { wallSide.append(v) } else { core.append(v) }
                                last = v
                                d = e
                            }
                            inner = core
                            if wallSide.count > 2 { next.append(wallSide) }
                            if inner.count < 3 { break }
                        }
                        if inner.count < 3 {
                            next.removeSubrange(previous...)
                            next.append(patch)
                        } else if outer && !(part.name == "Crown" && plate && abs(hole.center.x) < 5.3) {
                            for i in inner.indices {
                                let v = inner[i].p, w = inner[(i+1)%inner.count].p
                                guard distance_squared(v,w) > 0.00000001 else { continue }
                                let p = V3(planar((v+w)/2),1)
                                if hole.planes.contains(where:{ abs(dot($0,p)) < 0.00002 }) {
                                    walls.append((v,w,hole.depth))
                                }
                            }
                        }
                    }
                    fragments = next
                }
                for patch in fragments {
                    let i = UInt32(result.vertices.count)
                    result.vertices.append(contentsOf:patch)
                    for j in 1..<(patch.count-1) {
                        let p = patch[0], q = patch[j], r = patch[j+1]
                        let direction = cross(q.p-p.p,r.p-p.p)
                        if dot(direction,p.n+q.n+r.n) > 0 {
                            result.indices += [i,i+UInt32(j),i+UInt32(j+1)]
                        }
                    }
                }
            }
            result.parts.append(Part(name:part.name,material:part.material,key:part.key,lamp:part.lamp,
                                     vertices:first..<result.vertices.count,indices:start..<result.indices.count))
        }
        mesh = result
        let first = mesh.vertices.count, start = mesh.indices.count
        let codes = V4(Float(wall.finish.rawValue),wall.polish,0,0)
        for (p,q,depth) in walls {
            let floorZ = dot(base.origin,normal)-depth
            let baseP = p+normal*(floorZ-dot(p,normal)), baseQ = q+normal*(floorZ-dot(q,normal))
            let axis = cross(normal,q-p)
            guard length_squared(axis)>0.00000001, dot(p-baseP,normal)>0, dot(q-baseQ,normal)>0 else { continue }
            let n = normalize(axis)
            let i = UInt32(mesh.vertices.count)
            for v in [p,q,baseP,baseQ] {
                mesh.vertices.append(Vertex(p:v,n:n,color:wall.color,codes:codes))
            }
            mesh.indices += [i,i+1,i+2,i+2,i+1,i+3]
        }
        if start < mesh.indices.count {
            mesh.parts.append(Part(name:site.rawValue,material:wall,key:nil,lamp:0,
                                   vertices:first..<mesh.vertices.count,indices:start..<mesh.indices.count))
        }
    }

    func socketRing(x: Float, outer: Float, inner: Float, top: Float, bottom: Float, material: Surface) {
        let start = mesh.vertices.count, first = mesh.indices.count
        let codes = V4(Float(material.finish.rawValue),material.polish,0,0)
        let steps = 44
        for i in 0..<steps {
            let angle = Float(i)*2*Float.pi/Float(steps)
            let r = V3(cos(angle),sin(angle),0)
            let points: [(Float,Float,V3)] = [
                (outer*1.018,top,V3(0,0,1)),(inner+0.061,top,V3(0,0,1)),
                (inner,top-0.065,normalize(V3(0,0,1)-r)),(inner,bottom,-r)
            ]
            for (d,h,n) in points {
                let p = base.place(V3(x,0,h)+r*d)
                mesh.vertices.append(Vertex(p:p,n:base.axes*n,color:material.color,codes:codes))
            }
            for j in 0..<3 {
                let a = UInt32(start+i*4+j), b = UInt32(start+(i+1)%steps*4+j)
                mesh.indices += [a,b,a+1,a+1,b,b+1]
            }
        }
        mesh.parts.append(Part(name:"TRS collar",material:material,key:nil,lamp:0,
                               vertices:start..<mesh.vertices.count,indices:first..<mesh.indices.count))
    }
}
