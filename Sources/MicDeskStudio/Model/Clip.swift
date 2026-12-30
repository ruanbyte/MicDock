import Foundation
import MicDeskCore
import simd

// Dimensions in the rear view, the centre of the back wall is z = 0.
// Positive z is towards the clip. The plate, stop pads and axle share
// one side elevation so the hinge cannot float when the rake changes.
private struct ClipShape {
    let width, height, radius, y, tilt, skin, centre, pivotY, pivotZ: Float
    let plate: Surface
    init(_ model: MicModel) {
        switch model {
        case .original:
            (width,height,radius,y,tilt,skin,centre,pivotY,pivotZ) = (19.1,36.2,3.08,4.42,0.062,0.97,3.57,14.17,2.32)
            plate = Surface(0x4b494a,.metal,0.49)
        case .second:
            (width,height,radius,y,tilt,skin,centre,pivotY,pivotZ) = (19.65,35.62,3.23,2.07,0.054,0.92,3.82,12.09,2.22)
            // Shadow Black. Bright catalogue reflections belong in the
            // lighting response, not in the base colour of the blade.
            plate = Surface(0x232426,.metal,0.28)
        case .mini:
            (width,height,radius,y,tilt,skin,centre,pivotY,pivotZ) = (14.92,26.00,3.36,0,0.052,1.02,3.53,3.19,2.07)
            plate = Surface(0x626165,.metal,0.35)
        case .third:
            (width,height,radius,y,tilt,skin,centre,pivotY,pivotZ) = (18.38,28.94,4.58,0,0.076,1.40,7.03,6.65,5.47)
            plate = Surface(0x302f32,.resin,0.32)
        case .mini2, .mini2S:
            (width,height,radius,y,tilt,skin,centre,pivotY,pivotZ) = (17.55,28.48,4.32,-0.08,0.073,1.26,6.42,6.43,4.85)
            plate = Surface(0x535457,.resin,0.33)
        }
    }
    func inner(_ y: Float) -> Float {
        centre + (y-self.y)*tan(tilt) - skin*0.5/cos(tilt)
    }
}

extension Instrument {
    func clip(_ g: Sculpt, attached: Bool) {
        let shape = ClipShape(model)
        let rear = Basis(origin:V3(0,0,-depth/2),axes:simd_float3x3(diagonal:V3(-1,1,-1)))
        g.base = rear
        defer { g.base = Basis() }
        // The detachable carrier and the registration ring on the
        // transmitter are different pieces, visible separately edge-on.
        let seat: Float = removableClip ? (model == .third ? 3.65 : 3.03) : 0
        if removableClip {
            magnet(g,rear:rear)
            guard attached else { return }
            let edge = Surface(0x303033,.satin,0.35)
            let span: Float = model == .third ? 18 : 17.08
            let center = (seat+0.27)/2
            g.box("Magnetic clip base",V3(0,0,center),V3(span,25.12,seat-0.27),4.94,0.96,edge,segments:12)
            g.box("Carrier edge",V3(0,0,center+0.12),V3(span+0.08,25.17,1.12),4.98,0.18,.bezel,segments:10)
            g.box("Clamp bed",V3(0,-4.80,seat-0.02),V3(12.96,11.72,0.20),1.82,0.087,.seam,segments:7)
        }
        var blade = rear.shifted(V3(0,shape.y,shape.centre))
        blade.axes = rear.axes * simd_float3x3(simd_quatf(angle:shape.tilt,axis:V3(1,0,0)))
        g.base = blade
        let w = shape.width, l = shape.height, r = shape.radius
        let skin = shape.skin
        // Fine outside edge break and a more pronounced inside shoulder
        // give the folded blade a knife-thin rim without a squared edge.
        g.box("Spring clip",.zero,V3(w,l,skin),r,0.16,shape.plate,segments:12,
              rearRoll:skin*0.64,frontRoll:skin*0.18)
        let lining = Surface(model == .mini ? 0x787779 : 0x2c2b2d,.satin,0.32)
        let deep = model == .second
        // The dark lining behind the blade rolls back at both tips.
        let liner: Float = deep ? 1.05 : 0.235
        // Orient the working face into the clamp so the end radii
        // describe the slopes on the inside, leaving the blade flat.
        g.base.axes = blade.axes * simd_float3x3(diagonal:V3(-1,1,-1))
        g.box("Inside plate",V3(0,0,skin*0.5+liner*0.5-0.04),V3(w-1.35,l-(deep ? 0.54 : 1.58),liner+0.08),
              r-0.48,0.14,lining,segments:10,frontRoll:deep ? 0.98 : 0.14,
              endRoll:deep ? SIMD2(3.44,3.35) : nil)
        let upper: Float = long ? 0 : (removableClip ? -2.33 : -7.15)
        let lower: Float = long ? (deep ? -9.27 : -9.74) : (removableClip ? -8.67 : upper)
        let mid = (upper + lower)*0.5 + (deep ? 1.26 : 0)
        let padH = upper-lower + (deep ? 8.39 : (long ? 5.9 : 4.9))
        let stiffener = Surface(model == .mini ? 0x79797b : 0x262528,.resin,0.38)
        let offset: Float = deep ? 2.11 : 0.975
        let shoulder = offset-liner+0.08
        g.box("Clamp insert",V3(0,(mid-shape.y)/cos(shape.tilt),skin*0.5+offset-shoulder/2),
              V3(w-3.4,padH,shoulder),1.66,0.16,stiffener,segments:9,frontRoll:deep ? 0.97 : 0.55,
              endRoll:deep ? SIMD2(1.92,1.92) : nil)
        g.base = rear
        for sy in (upper == lower ? [upper] : [upper,lower]) {
            let top = shape.inner(sy)-offset+0.24
            let high = top-seat
            for side in [-Float(1),1] {
                let x = side*w*0.285
                let pad = Surface(model == .mini ? 0x676669 : 0x202023,.soft,0.25)
                g.disc("Grip",V3(x,sy,seat+high*0.5),model == .mini ? 2.05 : 1.57,high+0.085,pad,fine:true)
                g.disc("Rubber foot",V3(x,sy,seat+0.17),model == .mini ? 1.95 : 1.52,0.45,.seam)
                g.disc("Grip root",V3(x,sy,top-0.16),model == .mini ? 2.47 : 1.96,0.57,pad)
            }
        }
        hinge(g,rear:rear,shape:shape,seat:seat)
        g.base = blade
        if removableClip {
            g.box("Thumb recess",V3(0,l*0.393,skin/2),V3(8.45,1.35,0.09),0.66,0.039,.seam,segments:8)
            g.box("Finger ridge",V3(0,l*0.393,skin/2+0.15),V3(7.92,1.09,0.44),0.54,0.21,
                  Surface(0x343336,.satin,0.42),segments:8)
        }
        // Printed silver on the fixed clips, tone-on-tone on the moulded
        // magnetic ones. Keep the tray upright when looking at the back.
        let mark = removableClip
            ? Surface(model == .third ? 0x19191b : 0x363639,.soft,0.24)
            : Surface(model == .second ? 0xbdbdc1 : 0xc7c5c5,.satin,0.35)
        for stroke in Faceplate.micDock {
            stroke.lay(on:g,center:V3(0,0,skin*0.5),width:w*0.41,material:mark)
        }
    }

    private func magnet(_ g: Sculpt, rear: Basis) {
        let light = model != .third
        let flange = Surface(light ? 0xb3b4b7 : 0x38383a,.resin,0.41)
        let ring = Surface(light ? 0xc8c9cb : 0x525154,.satin,0.36)
        let insert = Surface(model == .mini2S ? 0xadaeae : (light ? 0x4a494e : 0x414044),.soft,0.3)
        g.disc("Magnetic seat",V3(0,0,0.01),19.96,0.34,flange,fine:true)
        g.disc("Registration ring",V3(0,0,0.19),19.04,0.39,ring,fine:true)
        g.disc("Insulator",V3(0,0,0.371),15.50,0.087,flange,fine:true)
        g.disc("Magnet",V3(0,0,0.415),15.12,0.095,insert,fine:true)
        for i in stride(from:0,to:4,by:light ? 2 : 1) {
            g.base = rear.turned(Float(i) * .pi/2)
            g.box("Catch seat",V3(0,9.29,0.29),V3(3.7,1.54,0.29),0.56,0.12,flange)
            g.box("Catch",V3(0,9.12,0.418),V3(3.16,1.15,0.21),0.48,0.1,ring)
        }
        g.base = rear
    }

    private func hinge(_ g: Sculpt, rear: Basis, shape c: ClipShape, seat: Float) {
        let py = c.pivotY, pz = c.pivotZ, length = c.width-1.19
        let metal = Surface(0x6d6b6b,.metal,0.71)
        let base = Surface(0x2c2d30,.resin,0.45)
        g.base = rear
        g.box("Pivot base",V3(0,py,seat+0.21),V3(length-1.9,6.54,0.61),1.24,0.25,base,segments:8)
        g.base = .side(1,rear.place(V3(0,py,pz)))
        g.disc("Axle",.zero,1.13,length,metal,fine:true)
        for side in [-Float(1),1] {
            let outer = length/2
            // Outer clevis ears belong to the blade. The inner clevis
            // pivots on the same axis but is integral with the body.
            for fixed in [false,true] {
                let x = side*(outer-(fixed ? 2.28 : 0.71))
                let half: Float = fixed ? 3.14 : 3.39
                let nose: Float = model == .mini ? 1.31 : 1.67
                let root: Float = fixed ? seat+0.23 : c.inner(py)-0.065
                let direction: Float = fixed ? -1 : 1
                let ear = fixed ? base : c.plate
                g.base = rear
                g.lug(x:x, y:py, z:pz, end:root, height:half, radius:nose, side:direction, finish:ear)
            }
            g.base = .side(-side,rear.place(V3(side*outer,py,pz)))
            g.disc("Hinge pin",.zero,1.72,0.207,.seam,fine:true)
            g.disc("Washer",V3(0,0,0.085),1.18,0.107,metal,fine:true)
            g.disc("Rivet",V3(0,0,0.138),0.87,0.098,.steel)
        }
        // A real continuous return spring wraps around the through pin.
        g.base = rear.shifted(V3(0,py,pz))
        g.winding()
        for s in [-Float(1),1] {
            let start = pz+s*0.92
            let drop: Float = long ? 5.2 : 4.2
            let end = s < 0 ? seat+0.07 : c.inner(py-drop)-0.09
            let angle = atan2(start-end,drop)
            g.base = rear.shifted(V3(s*2.16,py-drop/2,(start+end)/2))
            g.base.axes = rear.axes * simd_float3x3(simd_quatf(angle:angle,axis:V3(1,0,0)))
            g.box("Spring arm",.zero,V3(0.44,hypot(start-end,drop)+0.32,0.44),0.21,0.201,metal)
        }
    }
}

private extension Sculpt {
    // Two continuous webs in side elevation. Sampling the curved edge
    // gives the stamped tabs a round nose with a flared root.
    func lug(x: Float,y: Float,z: Float,end: Float,height: Float,radius: Float,side: Float,finish: Surface) {
        let start = mesh.vertices.count, index = mesh.indices.count
        let samples = 32
        let wall = Float(0.703)
        let codes = V4(Float(finish.finish.rawValue),finish.polish,0,0)
        func point(_ p: V3, _ n: V3) {
            mesh.vertices.append(Vertex(p:base.place(p),n:base.axes*n,color:finish.color,codes:codes))
        }
        func edge(_ t: Float) -> Float {
            let h = abs(t)
            if h < radius*0.81 { return z-side*sqrt(radius*radius-h*h) }
            let u = (h-radius*0.81)/(height-radius*0.81)
            let bend = 1-pow(max(0,1-u),2)
            return (z-side*radius*0.586)*(1-bend)+(end-side*0.21)*bend
        }
        for i in 0...samples {
            let t = height*(Float(i)/Float(samples)*2-1)
            let z0 = edge(t)
            let z1 = end+side*0.32
            let slope = (edge(t+0.001)-edge(t-0.001))*500
            let curved = normalize(V3(0,slope*side,-side))
            let flat = V3(0,0,side)
            let a = min(z0,z1), b = max(z0,z1)
            let lower = side > 0 ? curved : flat, upper = side > 0 ? flat : curved
            let k = UInt32(mesh.vertices.count)
            let u = V3(-1,0,0), v = -u
            let p = V3(x-wall,y+t,a), q = V3(x+wall,y+t,a)
            let r = V3(x+wall,y+t,b), s = V3(x-wall,y+t,b)
            point(p,lower); point(q,lower); point(q,v); point(r,v)
            point(r,upper); point(s,upper); point(s,u); point(p,u)
            if i > 0 {
                for j in stride(from:UInt32(0),to:8,by:2) {
                    let a = k+j, previous = a-(i == 1 ? 12 : 8)
                    mesh.indices += [previous,a,previous+1,previous+1,a,a+1]
                }
            }
            if i == 0 || i == samples {
                let e = UInt32(mesh.vertices.count), n = V3(0,i == 0 ? -1 : 1,0)
                point(p,n); point(q,n); point(r,n); point(s,n)
                if i == 0 { mesh.indices += [e,e+1,e+2,e,e+2,e+3] }
                else { mesh.indices += [e,e+2,e+1,e,e+3,e+2] }
            }
        }
        mesh.parts.append(Part(name:"Hinge cheek",material:finish,key:nil,lamp:0,
                              vertices:start..<mesh.vertices.count,indices:index..<mesh.indices.count))
    }

    func winding() {
        let material = Surface(0x767473,.metal,0.64)
        let start = mesh.vertices.count, index = mesh.indices.count
        let halfTurns = 17, steps = halfTurns*7, sides = 8
        let codes = V4(Float(material.finish.rawValue),material.polish,0,0)
        for i in 0...steps {
            let f = Float(i)/Float(steps)
            let theta = (f*Float(halfTurns)+1)*Float.pi
            let radial = V3(0,sin(theta),cos(theta))
            let core = V3(4.32*(f-0.5),0,0)+radial*0.92
            let tangent = normalize(V3(4.32/(Float(halfTurns)*Float.pi),0.92*cos(theta),-0.92*sin(theta)))
            let binormal = cross(tangent,radial)
            let ring = UInt32(mesh.vertices.count)
            for j in 0..<sides {
                let a = Float(j)/Float(sides)*2*Float.pi
                let n = radial*cos(a)+binormal*sin(a)
                mesh.vertices.append(Vertex(p:base.place(core+0.218*n),n:base.axes*n,color:material.color,codes:codes))
                if i > 0 {
                    let a = ring+UInt32(j), b = ring+UInt32((j+1)%sides)
                    let n = UInt32(sides)
                    mesh.indices += [a-n,b-n,a,a,b-n,b]
                }
            }
        }
        mesh.parts.append(Part(name:"Return spring",material:material,key:nil,lamp:0,
                               vertices:start..<mesh.vertices.count,indices:index..<mesh.indices.count))
    }
}
