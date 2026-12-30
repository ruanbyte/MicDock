import Foundation
import MicDeskCore
import simd

/// One continuous surface for the hard top, rear shell and optical panel.
/// In each depth slice the two outlines terminate on the same parting line.
/// All panels share the fillet normals, including at the front shoulders.
private struct SkinPoint {
    var p, n: V3
}
private struct Strip {
    var vertices: [SkinPoint] = []
    var indices: [UInt32] = []

    mutating func join(_ a: [SkinPoint], _ b: [SkinPoint]) {
        let start = UInt32(vertices.count)
        for (u,v) in zip(a,b) { vertices.append(u); vertices.append(v) }
        for i in 1..<a.count {
            let j = start + UInt32((i-1)*2)
            indices += [j,j+2,j+1, j+1,j+2,j+3]
        }
    }

    mutating func cap(_ path: [SkinPoint], rear: Bool) {
        let base = UInt32(vertices.count)
        let center = path.reduce(V3.zero) { $0 + $1.p } / Float(path.count)
        let n = V3(0,0,rear ? -1 : 1)
        vertices.append(SkinPoint(p:center,n:n))
        vertices += path.map { SkinPoint(p:$0.p,n:n) }
        for i in path.indices {
            let a = base+1+UInt32(i)
            let b = base+1+UInt32((i+1)%path.count)
            indices += rear ? [base,b,a] : [base,a,b]
        }
    }

    func apply(_ g: Sculpt, name: String, surface: Surface) {
        let v = g.mesh.vertices.count, j = g.mesh.indices.count
        let codes = V4(Float(surface.finish.rawValue),surface.polish,0,0)
        g.mesh.vertices += vertices.map { Vertex(p:$0.p,n:$0.n,color:surface.color,codes:codes) }
        g.mesh.indices += indices.map { $0 + UInt32(v) }
        g.mesh.parts.append(Part(name:name,material:surface,key:nil,lamp:0,
                                 vertices:v..<g.mesh.vertices.count,indices:j..<g.mesh.indices.count))
    }
}

private struct Profile {
    let z: Float
    let upper, lower, port, starboard: [SkinPoint]
    var seam: [SkinPoint] { [lower.last!,upper.first!,upper.last!,lower.first!] }
}

/// A superellipse in the depth/elevation plane. The slope also defines
/// the shading normal. The radio cover and the charging end roll off
/// differently, even though they share the same side walls.
struct EndCurve {
    let fall, slope: Float

    init(depth z: Float, halfDepth h: Float, rise: Float, exponent n: Float) {
        let u = min(1,abs(z)/h)
        let v = pow(max(0,1-pow(u,n)),1/n)
        fall = rise*(1-v)
        slope = (z < 0 ? -1 : 1)*(rise/h)*pow(u/max(v,0.0001),n-1)
    }
    // Mic 3 has a much longer transition out of the straight side wall.
    // Blend a fourth-order crown and a circular edge to keep the final
    // tangent vertical without narrowing the visible front window.
    init(compactDepth z: Float, halfDepth h: Float) {
        let u = min(1,abs(z)/h)
        let v = sqrt(max(0,1-u*u))
        fall = 3.53*pow(u,4.75) + 1.18*(1-v)
        slope = (z < 0 ? -1 : 1)*(3.53*4.75*pow(u,3.75)+1.18*u/max(0.0001,v))/h
    }
}

extension Instrument {
    func micTwoEnd(_ z: Float, top: Bool) -> EndCurve {
        let back = z < 0
        if top {
            return EndCurve(depth:z,halfDepth:depth/2,rise:back ? 7.15 : 5.32,exponent:back ? 2.48 : 2.19)
        }
        return EndCurve(depth:z,halfDepth:depth/2,rise:back ? 6.27 : 5.85,exponent:3.18)
    }

    var hasCrown: Bool { model == .second || model == .third }

    /// Build and return the window separately for the final optical pass.
    func wrapShoulder(_ g: Sculpt, split: Float) -> (Sculpt) -> Void {
        let hw = width/2, hh = height/2, hz = depth/2
        let rearRoll: Float = long ? 4.82 : 4.37
        let frontRoll: Float = long ? 4.32 : 3.43
        let rTop: Float = long ? 6.48 : 7.84
        let rBase: Float = long ? 6.65 : 7.86
        let widthOfSeal: Float = 0.125
        func sample(_ z: Float) -> Profile {
            let rear = z < -hz+rearRoll
            let roll = rear ? rearRoll : frontRoll
            let k = rear ? (z+hz-rearRoll)/roll : max(0,(z-hz+frontRoll)/roll)
            let nz = max(-1,min(1,k))
            let radial = sqrt(max(0,1-nz*nz))
            let inset = roll*(1-radial)
            let rt = rTop-inset, rb = rBase-inset
            let wallSlope = nz/max(0.0001,radial)
            let cap = long ? micTwoEnd(z,top:true) : EndCurve(compactDepth:z,halfDepth:hz)
            let base = long ? micTwoEnd(z,top:false) : cap
            let mid = min(1,max(0,(z-split+0.41)/(hz-split+0.41)))
            let rise = mid*mid*(3-2*mid)
            let seam = hh - (long ? 8.20 : 7.12) + (long ? 3.19 : 3.47)*rise
            let tangent = hh - cap.fall - rt
            func edge(_ x:Float,_ y:Float,_ nx:Float,_ ny:Float) -> SkinPoint {
                let slope = ny >= 0 ? cap.slope : base.slope
                let dz = wallSlope * (1-abs(ny)) + slope * abs(ny)
                let normal = abs(z) >= hz-0.00001 ? V3(0,0,z > 0 ? 1 : -1) : normalize(V3(nx,ny,dz))
                return SkinPoint(p:V3(x,y,z),n:normal)
            }
            func mirror(_ q:SkinPoint) -> SkinPoint {
                SkinPoint(p:q.p * V3(-1,1,1),n:q.n * V3(-1,1,1))
            }
            // Parameterize the upper quadrant by arc length, continuing down
            // the vertical wall if the split falls below the tangent point.
            func arc(_ s: Float) -> SkinPoint {
                let theta = max(0,s)/rt
                let x = hw - rTop + rt*cos(theta)
                let y = tangent + rt*sin(theta) + min(s,0)
                return edge(x,y,cos(theta),sin(theta))
            }
            let join = seam-tangent
            let low = join-widthOfSeal/2
            let high = join+widthOfSeal/2
            var upper = [SkinPoint](), right = [SkinPoint]()
            for i in 0...18 {
                upper.append(arc(high + (rt * .pi/2-high)*Float(i)/18))
                let theta = (Float(i)/18-1) * .pi/2
                right.append(edge(hw-rBase+rb*cos(theta),-hh+base.fall+rb*(1+sin(theta)),cos(theta),sin(theta)))
            }
            // Include the tangent even in slices where the split wraps
            // around to the front, with no repeated zero-length edges.
            if low > 0.001 {
                for i in 0...12 { right.append(arc(low*Float(i)/12)) }
            } else {
                for i in 0...12 {
                    right.append(arc(low - (1-Float(i)/12)*1.28))
                }
            }
            let top = upper + upper.reversed().map(mirror)
            let bottom = right.reversed().map(mirror) + right
            return Profile(z:z,upper:top,lower:bottom,port:[top.last!,bottom.first!],
                           starboard:[bottom.last!,top.first!])
        }

        // Sample the middle as well. There is no flat band at the crest.
        var layers = (0...64).map { -hz*cos(Float($0) * .pi/64) }
        let backEdge = split-widthOfSeal/2
        let frontEdge = split+widthOfSeal/2
        layers = layers.filter { $0 < backEdge-0.016 || $0 > frontEdge+0.016 }
        layers += [backEdge,frontEdge]
        layers.sort()
        var frame = Strip(), glass = Strip(), roof = Strip(), seal = Strip()
        var previous = sample(layers[0])
        roof.cap(previous.upper,rear:true)
        frame.cap(previous.lower,rear:true)
        seal.cap(previous.seam,rear:true)
        for z in layers.dropFirst() {
            let q = sample(z)
            roof.join(previous.upper,q.upper)
            seal.join(previous.port,q.port)
            seal.join(previous.starboard,q.starboard)
            if z <= backEdge { frame.join(previous.lower,q.lower) }
            else if z <= frontEdge { seal.join(previous.lower,q.lower) }
            else { glass.join(previous.lower,q.lower) }
            previous = q
        }
        roof.cap(previous.upper,rear:false)
        glass.cap(previous.lower,rear:false)
        seal.cap(previous.seam,rear:false)
        let body = Surface(shell,.resin,0.46)
        frame.apply(g,name:"Frame",surface:body)
        roof.apply(g,name:"Crown",surface:body)
        seal.apply(g,name:"Crown seam",surface:Surface(0x17171a,.soft,0.19))
        let surface = Surface(long ? 0x222225 : 0x454140,.glass,0.91)
        return { target in glass.apply(target,name:"Smoked window",surface:surface) }
    }
}
