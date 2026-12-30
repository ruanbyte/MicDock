import Foundation
import simd

extension Instrument {
    // The Mini's outward face bows over almost the full height. The back
    // plate turns in within the last two millimetres. They meet on a narrow
    // side wall which carries the buttons, not on a symmetrical fillet.
    private func miniFace(_ y: Float) -> EndCurve {
        let upper = y > height/2-10.3
        let span: Float = upper ? 10.3 : 15
        let t = max(0,(upper ? y : -y)-height/2+span)
        return EndCurve(depth:upper ? t : -t,halfDepth:span,rise:upper ? 4.29 : 3.39,
                        exponent:upper ? 2.50 : 2.30)
    }

    func miniHousing(_ g: Sculpt) {
        let first = g.mesh.vertices.count, start = g.mesh.indices.count
        let half = height/2
        let material = Surface(shell,.faceted,0.36)
        let codes = V4(Float(material.finish.rawValue),material.polish,0,0)
        let steps = 14, ring = UInt32(4*(steps+1))
        let rows = 72

        func section(_ y: Float) -> (x:Float,front:Float,back:Float,lip:Float,heel:Float) {
            let d = max(0,half-abs(y))
            let cornerCut = corner - sqrt(max(0,corner*corner-pow(max(0,corner-d),2)))
            let x = width/2-cornerCut
            let front = depth/2-miniFace(y).fall
            let back = -depth/2+EndCurve(depth:max(0,2.42-d),halfDepth:2.42,rise:1.56,exponent:2).fall
            let f = min(1,(front-back)/6.3)
            return (x,front,back,3.84*f,1.76*f)
        }
        func point(_ s:(x:Float,front:Float,back:Float,lip:Float,heel:Float),
                   _ quadrant: Int, _ u: Float, _ v:Float) -> SIMD2<Float> {
            let r = quadrant < 2 ? s.lip : s.heel
            let x = (quadrant == 0 || quadrant == 3 ? 1 : -1)*(s.x-r)
            let z = quadrant < 2 ? s.front-r : s.back+r
            return SIMD2(x+r*u,z+r*v)
        }
        let epsilon: Float = 0.002
        for row in 0...rows {
            let y = -half*cos(Float(row) * .pi/Float(rows))
            let s = section(y), low = section(max(-half,y-epsilon)), high = section(min(half,y+epsilon))
            let base = UInt32(g.mesh.vertices.count)
            for quadrant in 0..<4 {
                for k in 0...steps {
                    let a = (Float(quadrant)+Float(k)/Float(steps)) * .pi/2
                    let u = cos(a), v = sin(a)
                    let p = point(s,quadrant,u,v)
                    let speed = (point(high,quadrant,u,v)-point(low,quadrant,u,v))/(2*epsilon)
                    let n = row == 0 || row == rows ? V3(0,row == 0 ? -1 : 1,0)
                        : normalize(V3(u,-dot(speed,SIMD2(u,v)),v))
                    g.mesh.vertices.append(Vertex(p:V3(p.x,y,p.y),n:n,color:material.color,codes:codes))
                }
            }
            if row == 0 { continue }
            for k in 0..<ring {
                let a = base+k, b = base+(k+1)%ring
                g.mesh.indices += [a-ring,a,b-ring, a,b,b-ring]
            }
        }
        for sign: Float in [-1,1] {
            let center = UInt32(g.mesh.vertices.count)
            let base = UInt32(first) + (sign < 0 ? 0 : UInt32(rows)*ring)
            g.mesh.vertices.append(Vertex(p:V3(0,sign*half,0),n:V3(0,sign,0),color:material.color,codes:codes))
            for k in 0..<ring {
                let a = base+k, b = base+(k+1)%ring
                g.mesh.indices += sign < 0 ? [center,a,b] : [center,b,a]
            }
        }
        g.mesh.parts.append(Part(name:"Unibody",material:material,key:nil,lamp:0,
                                 vertices:first..<g.mesh.vertices.count,indices:start..<g.mesh.indices.count))
    }

    func followMiniFace(_ g:Sculpt, from start:Int) {
        for i in start..<g.mesh.vertices.count {
            var v = g.mesh.vertices[i]
            let curve = miniFace(v.p.y)
            v.p.z -= curve.fall
            v.n = normalize(v.n+V3(0,v.n.z*curve.slope,0))
            g.mesh.vertices[i] = v
        }
    }
}
