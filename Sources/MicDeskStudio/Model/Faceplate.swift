import Foundation
import simd

/// The four round-ended strokes of Resources/Brand/MicDock-Menu.svg.
/// Tessellate once in the SVG's 16-unit view box. The live renderer and
/// static exports share the same geometry, including the angled clip.
struct Faceplate: Sendable {
    typealias Point = SIMD2<Float>
    private typealias Sample = (point: Point, tangent: Point)
    let points: [Point]
    let faces: [UInt32]

    static let micDock: [Faceplate] = {
        let down = Point(0,1), right = Point(1,0)
        func bar(_ x: Float, _ y: Float, _ length: Float) -> Faceplate {
            // The middle station keeps the stroke seated on the Mini's bow.
            Faceplate([(Point(x,y),down),(Point(x,y+length/2),down),(Point(x,y+length),down)])
        }
        var tray: [Sample] = [(Point(1,10),down),(Point(1,11.5),down)]
        func quadratic(from start: Point, via control: Point, to end: Point) {
            for i in 1...10 {
                let t = Float(i)/10
                let a = start + t*(control-start), b = control + t*(end-control)
                tray.append((a+t*(b-a),normalize(b-a)))
            }
        }
        quadratic(from:Point(1,11.5),via:Point(1,14),to:Point(3.5,14))
        tray.append((Point(12.5,14),right))
        quadratic(from:Point(12.5,14),via:Point(15,14),to:Point(15,11.5))
        tray.append((Point(15,10),-down))
        return [bar(4.5,4.5,3),bar(8,2,8),bar(11.5,4.5,3),Faceplate(tray)]
    }()

    // A two-unit stroke has a unit offset on each side. Build the perimeter
    // in order so the rim can be extruded without seams at the bends.
    private init(_ path: [Sample]) {
        let steps = 12
        func normal(_ t: Point) -> Point { Point(-t.y,t.x) }
        func cap(_ sample: Sample, _ sign: Float) -> [Point] {
            let tangent = sample.tangent*sign, side = normal(tangent)
            return (1..<steps).map { i in
                let angle = Float(i) * .pi/Float(steps)
                return sample.point + cos(angle)*side + sin(angle)*tangent
            }
        }
        let last = path.count-1
        var rim = path.map { $0.point + normal($0.tangent) }
        rim += cap(path[last],1)
        rim += path.reversed().map { $0.point - normal($0.tangent) }
        rim += cap(path[0],-1)
        points = rim.map { Point($0.x-8,8-$0.y)/16 }

        // Join the two sides with a strip, then fan out each semicircle.
        var indices = [Int]()
        let opposite = last*2 + steps
        for i in 0..<last {
            let j = opposite-i
            indices += [i,i+1,j,i+1,j-1,j]
        }
        for anchor in [last,opposite] {
            for i in 1..<steps {
                indices += [anchor,anchor+i,(anchor+i+1)%rim.count]
            }
        }
        faces = indices.map(UInt32.init)
    }

    func lay(on g: Sculpt, center: V3, width: Float, material: Surface) {
        let start = g.mesh.vertices.count, index = g.mesh.indices.count
        let codes = V4(Float(material.finish.rawValue),material.polish,0,0)
        func vertex(_ pt: SIMD2<Float>, _ z: Float, _ n: V3) {
            g.mesh.vertices.append(Vertex(p:g.base.place(center+V3(pt*width,z)),n:g.base.axes*n,color:material.color,codes:codes))
        }
        let h: Float = 0.070
        for p in points { vertex(p,h,V3(0,0,1)) }
        for p in points { vertex(p,-0.01,V3(0,0,-1)) }
        g.mesh.indices += faces.map { UInt32(start)+$0 }
        g.mesh.indices += faces.reversed().map { UInt32(start+points.count)+$0 }
        for i in points.indices {
            let a = points[i], b = points[(i+1)%points.count]
            let n = normalize(V3(b.y-a.y,a.x-b.x,0))
            let k = UInt32(g.mesh.vertices.count)
            vertex(a,-0.01,n)
            vertex(b,-0.01,n)
            vertex(a,h,normalize(n+V3(0,0,0.55)))
            vertex(b,h,normalize(n+V3(0,0,0.55)))
            g.mesh.indices += [k,k+1,k+2,k+2,k+1,k+3]
        }
        g.mesh.parts.append(Part(name:"Inlay",material:material,key:nil,lamp:0,
                                 vertices:start..<g.mesh.vertices.count,indices:index..<g.mesh.indices.count))
    }
}
