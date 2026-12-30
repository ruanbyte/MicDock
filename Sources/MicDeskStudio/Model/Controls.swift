import Foundation
import MicDeskCore
import simd

extension Instrument {
    private var column: Float { model == .mini ? -1.45 : 0 }

    // A single machining datum for side controls, lens and port cutouts.
    private func sideMount(_ sign: Float, _ y: Float) -> Basis {
        Basis.side(sign,V3(sign*width/2,y,column))
    }

    func controls(_ g: Sculpt) {
        // Side as seen from the transmitter face. The order changes between
        // generations, even for models with the same footprint.
        switch model {
        case .original:
            key(g,.power,-1,-0.32,5.34,5.34)
            key(g,.link,1,12.5,3.55,6.72)
            key(g,.record,1,-1.4,3.70,9.38)
            usb(g,side:-1,y:12.45)
            cornerLamp(g,-1,1)
            cornerLamp(g,1,2)
        case .second:
            key(g,.link,1,6.72,5.72,5.72)
            key(g,.power,1,-2.56,5.72,5.72)
            key(g,.record,-1,-7.25,5.73,5.73)
            usb(g,side:-1,y:2.48)
            lamp(g,-1,13.07,2)
            lamp(g,1,13.07,1)
        case .mini, .mini2:
            let side: Float = model == .mini ? -1 : 1
            key(g,.link,side,model == .mini ? 3.79 : 2.76,model == .mini ? 2.94 : 3.92,7.17)
            key(g,.power,side,model == .mini ? -5.4 : -5.12,model == .mini ? 2.96 : 3.94,4.87)
            let y: Float = model == .mini ? 10.63 : 10.06
            lamp(g,side,y,1)
            lamp(g,-side,y,3)
        case .mini2S, .third:
            let miniS = model == .mini2S
            key(g,.power,1,miniS ? 3.02 : 2.83,3.63,6.96)
            key(g,.link,1,miniS ? -5.35 : -5.90,3.64,4.93)
            let y: Float = miniS ? 10.83 : 10.11
            lamp(g,1,y,1)
            lamp(g,-1,y,2)
        }
        g.base = Basis()
    }

    private func usb(_ g: Sculpt, side: Float, y: Float) {
        g.base = sideMount(side,y)
        let axis: Float = model == .second ? 1 : -1
        let mount = g.base
        g.box("Port gasket",.zero,V3(6.56,9.79,0.16),1.21,0.07,.seam,segments:10)
        g.box("Port inset",V3(0,0,0.077),V3(6.26,9.56,0.067),1.1,0.03,.key,segments:9)
        g.base = mount.shifted(V3(-1.62*axis,0,0.125))
        // On both left elevations the arrow points down. The port and
        // square terminal change sides together between generations.
        let ink = Surface(0xd0d0d2,.ink)
        g.stroke("USB",from:SIMD2(0,1.15),to:SIMD2(0,-1.07),z:0,width:0.156,material:ink)
        g.disc("USB",V3(0,1.17,0),0.62,0.048,ink)
        for sign in [-Float(1),1] {
            let x = sign*0.69, dy = -sign*axis*0.18
            g.stroke("USB",from:SIMD2(0,0.42+dy),to:SIMD2(x,0.05+dy),z:0,width:0.13,material:ink)
            g.stroke("USB",from:SIMD2(x,0.05+dy),to:SIMD2(x,-0.48+dy),z:0,width:0.13,material:ink)
            g.box("USB terminal",V3(x,-0.48+dy,0),V3(0.48,0.48,0.049),sign == axis ? 0.03 : 0.24,0.014,ink)
            g.stroke("USB arrow",from:SIMD2(sign*0.21,-1.014),to:SIMD2(0,-1.36),z:0,width:0.15,material:ink)
        }
        // Cut through all four layers so the near lip hides the pins
        // progressively when the viewer rotates away from the port.
        g.base = mount.shifted(V3(model == .second ? 1.29 : -1.12,0,0))
        g.box("USB-C rim",V3(0,0,0.112),V3(3.47,9.07,0.12),1.70,0.043,.bezel,segments:11)
        g.drill([Bore(0,0,3.12,8.71,1.55,depth:2.24)],at:.port,wall:Surface(0x383839,.metal,0.4))
        g.box("USB-C shell",V3(0,0,-2.23),V3(3.36,8.96,0.16),1.63,0.068,.black,segments:12)
        g.box("USB tongue",V3(0,0,-1.38),V3(0.62,6.45,1.66),0.24,0.11,Surface(0x323235,.satin,0.45))
        for side in [-Float(1),1] {
            for end in [-Float(1),1] {
                g.box("Port spring",V3(side*1.46,end*1.67,-1.19),V3(0.55,1.05,0.64),
                      0.26,0.19,Surface(0x7c7a78,.metal,0.58),segments:6)
            }
            for j in 0..<12 {
                g.box("Pin",V3(side*0.31,(Float(j)-5.5)*0.5,-1.43),V3(0.056,0.16,1.11),0.026,0.018,
                      Surface(0x958359,.metal),segments:2)
            }
        }
    }

    private func cornerLamp(_ g: Sculpt, _ side: Float, _ id: Int) {
        let radial = V3(side,1,0) / sqrt(Float(2))
        let normal = (radial + V3(0,0,1)) / sqrt(Float(2))
        let tangent = V3(radial.y,-radial.x,0)
        let corner = originalShoulder
        let center = V3(side*(width/2-corner),height/2-corner,depth/2-originalLip)
        func bent(_ p: V3, _ n: V3, _ angle: Float) -> (V3,V3) {
            let dy = (originalLip-originalRoll)*(1-cos(angle))
            let gradient = (originalRoll/originalLip-1)*tan(angle)
            return (p+V3(0,dy,0),normalize(n+V3(0,0,gradient*n.y)))
        }
        let point = center + radial*(corner-originalLip) + normal*originalLip
        // The corner is the product of two radii. Sweep a round-ended
        // diffuser along both curves, including its tangents and normals.
        func ribbon(_ name: String, width r: Float, lift: Float, material: Surface, lamp: Int) {
            let first = g.mesh.vertices.count, start = g.mesh.indices.count
            let codes = V4(Float(material.finish.rawValue),material.polish,0,Float(lamp))
            let half: Float = 1.55
            let radius = corner-originalLip + originalLip/sqrt(Float(2))
            let steps = 32, across = 12
            let up = V3(0,0,1)
            for i in 0...steps {
                let x = (2*Float(i)/Float(steps)-1)*(half+r*0.9999)
                let beyond = x - max(-half,min(x,half))
                let f = sqrt(1-beyond*beyond/(r*r))
                let a = x/radius
                let direction = radial*cos(a) + tangent*sin(a)
                let along = tangent*cos(a) - radial*sin(a)
                for j in 0...across {
                    let t = Float.pi*(Float(j)/Float(across)-0.5)
                    let b = Float.pi/4 + r*f*sin(t)/originalLip
                    let n = direction*sin(b) + up*cos(b)
                    let transverse = direction*cos(b) - up*sin(b)
                    let z = lift*f*cos(t)-0.059
                    let p = center + direction*(corner-originalLip) + n*(originalLip+z)
                    let surface = normalize(n*(f*cos(t)) + (along*(beyond/r)+transverse*(f*sin(t)))*(lift/r))
                    let idx = UInt32(g.mesh.vertices.count), row = UInt32(across+1)
                    let (pos,normal) = bent(p,surface,b)
                    g.mesh.vertices.append(Vertex(p:pos,n:normal,color:material.color,codes:codes))
                    if i > 0 && j > 0 {
                        g.mesh.indices += [idx-row-1,idx-1,idx,idx-row-1,idx,idx-row]
                    }
                }
            }
            g.mesh.parts.append(Part(name:name,material:material,key:nil,lamp:lamp,
                                     vertices:first..<g.mesh.vertices.count,indices:start..<g.mesh.indices.count))
        }
        ribbon("Corner surround",width:0.84,lift:0.145,material:.seam,lamp:0)
        ribbon("Corner lens",width:0.574,lift:0.278,material:Surface(0x757677,.lamp,0.21),lamp:id)
        let (anchor,facing) = bent(point+normal*0.219,normal,.pi/4)
        g.mesh.lights[id] = anchor
        g.mesh.lightNormals[id] = facing
    }

    private func lamp(_ g: Sculpt, _ side: Float, _ y: Float, _ id: Int) {
        g.base = sideMount(side,y)
        // Project the mounting strip onto the actual shell. A constant x
        // leaves the light suspended in space on a rounded shoulder.
        let view: Pose = side > 0 ? .right : .left
        let samples = (-4...4).map { i in
            g.mesh.intersection(SIMD2(-side*column,y+Float(i)*0.22),pose:view,housingOnly:true)?.z ?? width/2
        }
        let start = g.mesh.vertices.count
        let length: Float = model == .second ? 4.56 : 3.36
        g.box("LED surround",V3(0,0,-0.075),V3(length+0.32,1.63,0.285),0.76,0.065,.seam,segments:9)
        g.box("LED lens",V3(0,0,0.071),V3(length,1.36,0.108),0.63,0.05,Surface(0xa4a5a9,.lamp,0.6),
              segments:10,lamp:id)
        for i in start..<g.mesh.vertices.count {
            var v = g.mesh.vertices[i]
            let f = (v.p.y-y)/0.22 + 4
            let a = min(7,max(0,Int(f)))
            let delta = samples[a+1] - samples[a]
            v.p.x += side * (samples[a] + delta*(f-Float(a)) - width/2)
            v.n = normalize(v.n-V3(0,side*v.n.x*delta/0.22,0))
            g.mesh.vertices[i] = v
        }
        g.mesh.lights[id]?.x = side * (samples[4] + 0.125)
        g.mesh.lightNormals[id] = normalize(V3(side,-(samples[5]-samples[3])/0.44,0))
    }

    private func key(_ g: Sculpt, _ key: MicTwoKey, _ side: Float,
                     _ y: Float, _ w: Float, _ h: Float) {
        let bright = model == .mini2S || model == .mini2
        let mount = sideMount(side,y)
        g.base = mount
        let r = w/2
        let finish = bright ? Surface(0x88898b,.satin,0.47) : Surface.key
        g.key = key
        g.box("Button bed",.zero,V3(w+0.52,h+0.52,0.145),r+0.26,0.071,.seam,segments:9)
        g.box("Button collar",V3(0,0,0.15),V3(w+0.055,h+0.055,0.33),r+0.027,0.11,.bezel,segments:9)
        // Keep the bezel pickable but stationary. The first generation
        // prints REC and the link mark on the case, not on the cap.
        g.onKeycap = true
        defer { g.onKeycap = false }
        g.box("Keycap",V3(0,0,0.381),V3(w,h,0.61),r,0.215,finish,segments:10)
        g.mesh.keys[key] = mount.place(V3(0,0,0.686))
        let ink = Surface(0xd8d9da,.ink)
        var z: Float = 0.697
        if model == .original && key != .power {
            g.onKeycap = false
            if key == .record {
                g.base = mount.shifted(V3(0,-6.91,0.009)).turned(.pi/2)
                g.legend("REC",height:1.13,ink:ink)
                g.key = nil
                g.base = Basis()
                return
            }
            z = 0.01
        }
        func arc(_ center: SIMD2<Float>, _ radius: Float, _ start: Float, _ end: Float, width: Float) {
            let steps = 14
            func point(_ i: Int) -> SIMD2<Float> {
                let a = start + (end-start)*Float(i)/Float(steps)
                return center + radius * SIMD2(cos(a),sin(a))
            }
            for i in 0..<steps {
                g.stroke("Silk",from:point(i),to:point(i+1),z:z,width:width,material:ink)
            }
        }
        switch key {
        case .power where model == .third || model == .mini2S:
            g.box("Orange insert",V3(0,0,z),V3(1.63,4.82,0.086),0.801,0.04,
                  Surface(model == .mini2S ? 0xe6492b : 0xf57228,.resin,0.46),segments:9)
        case .power:
            if model == .original { g.base = mount.turned(-.pi/2) }
            let scale = model == .mini ? w/3.52 : w/4.5
            arc(SIMD2(0,-0.1),1.17*scale,2.2,7.24,width:0.28*scale)
            g.stroke("Power",from: SIMD2(0,1.38*scale),to: SIMD2(0,0.16*scale),z:z,width:0.31*scale,material:ink)
        case .record:
            g.disc("Record ring",V3(0,0,z),5.13,0.13,Surface(0xff8521,.resin),fine:true)
            let first = g.mesh.vertices.count
            g.disc("Record face",V3(0,0,z+0.083),4.12,0.108,finish,fine:true)
            for i in first..<g.mesh.vertices.count {
                var v = g.mesh.vertices[i]
                let q = (v.p-mount.origin)*V3(0,1,1)/2.06
                v.p.x += side*0.15*(1-length_squared(q))
                v.n = normalize(v.n+q*(side*v.n.x*0.146))
                g.mesh.vertices[i] = v
            }
        case .link:
            let d = model == .original ? Float(0.49) : min(h/6, 1.1)
            let mount = model == .original ? mount.shifted(V3(0,-5.28,0)) : mount
            for direction in [-Float(1),1] {
                g.base = direction < 0 ? mount.turned(.pi) : mount
                let r = min(0.77*d,0.75)
                let weight = min(0.295,0.31*d)
                let end = 1.35*d, link = 0.6*d
                arc(SIMD2(0,end),r,0,.pi,width:weight)
                arc(SIMD2(0,link),r,.pi,.pi*1.315,width:weight)
                arc(SIMD2(0,link),r,-0.315 * .pi,0,width:weight)
                for side in [-Float(1),1] {
                    g.stroke("Link",from: SIMD2(side*r,end),to: SIMD2(side*r,link),
                             z:z,width:weight,material:ink)
                }
            }
            g.base = mount
            g.stroke("Link bar",from: SIMD2(0,1.06*d),to: SIMD2(0,-1.06*d),z:z,width:min(0.29,0.31*d),material:ink)
        }
        g.key = nil
        g.base = Basis()
    }
}
