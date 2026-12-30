import Foundation
import MicDeskCore
import simd

extension Instrument {
    func housing(_ g: Sculpt, face: Float, cut: Float, bare: Bool) {
        let body = Surface(shell,.opal,0.385)
        if model == .mini {
            miniHousing(g)
        } else if model == .original {
            g.box("Unibody",.zero,V3(width,height,depth),corner,originalLip,
                  Surface(shell,.ribbed,0.36),segments:16,rearRoll:4.39,
                  upperRadius:originalShoulder,endRoll:SIMD2(originalRoll,6.22))
        } else if hasCrown {
            // Dark inner wall beneath the optical panel.
            g.box("Liner", V3(0,long ? -1.34 : 0,face-cut-0.13),
                  V3(width-(long ? 1.57 : 0.49),height-(long ? 5.5 : 0.49),0.23),
                  corner-0.15,0.07,.seam,segments:12)
            circuit(g,at:face-cut)
        } else {
            g.box("Frame",V3(0,0,-cut/2),V3(width,height,depth-cut),corner,0.14,body,segments:16,
                  rearRoll:4.38)
            let edge = Surface(model == .mini2S || model == .mini2 ? 0xadb0b4 : 0x111215,.soft,0.12)
            g.box("Window seal",V3(0,0,face-cut),V3(width+0.015,height+0.015,0.105),corner,0.045,edge,segments:14)
            if model == .mini2 && !bare {
                g.box("Magnetic cover",V3(0,0,face-cut+0.24),V3(width-0.91,height-0.91,0.36),corner-0.56,0.14,
                      Surface(0x363438,.satin,0.28),segments:14)
                for d in [-Float(1),1] {
                    g.disc("Magnetic insert",V3(d*7.81,d*7.81,face-cut+0.61),5.36,0.42,.black,fine:true)
                }
            } else {
                circuit(g,at:face-cut)
            }
        }
    }

    func emblem(_ g: Sculpt, at z: Float, light: Bool) {
        let graphite = model == .mini || model == .original
        // On a pale lens use matte white so the mark doesn't turn grey
        // when a specular highlight slides off the front.
        let badge = light ? Surface(0xffffff,.soft,0.24)
            : Surface(graphite ? 0xaaa9a8 : 0xe5e4e2,.metal,graphite ? 0.56 : 0.44)
        // Preserve the height of each original imprint. The 16 × 14 mark
        // is squarer than the manufacturer's artwork, so it uses less width.
        let size = width * (graphite ? 0.27 : (model == .second ? 0.305 : 0.325))
        let x: Float = model == .mini ? width*0.122 : 0
        for shape in Faceplate.micDock {
            shape.lay(on:g,center:V3(x,0,z),width:size,material:badge)
        }
        if model == .second || model == .mini2S {
            let text = model == .second ? "MIC TX" : "MINI 2S"
            let x: Float = model == .second ? -5.41 : 5.59
            let y: Float = model == .second ? -17.42 : -9.24
            g.base = Basis(origin:V3(x,y,z+0.015))
            g.legend(text,height:model == .second ? 1.48 : 1.43,accent:true,
                     ink:Surface(model == .second ? 0xb3b2ae : 0x74777c,.ink))
            g.base = Basis()
        }
    }

    func circuit(_ g: Sculpt, at plane: Float) {
        g.base = Basis(origin:V3(0,0,plane))
        let white = model == .mini2S || model == .mini2
        let w = width - 2.7, h = height - 2.7
        let solder = Surface(0xb4ada1,.trace,0.58)
        let board = Surface(white ? 0x999da4 : 0x242326,.soft,0.13)
        let frame = Surface(white ? 0x9399a4 : (long ? 0x454448 : 0x908988),.metal,0.36)
        let silicon = Surface(white ? 0x7b8088 : 0x18181a,.soft,0.22)
        let resin = Surface(white ? 0x888e98 : 0x313033,.resin,0.26)
        g.box("Board",V3(0,long ? -1.45 : 0,0.18),V3(w,h-(long ? 3.76 : 0),0.24),corner-1.25,0.09,board,segments:12)
        let boardWidth: Float = long ? 21.1 : 16.5
        let y: Float = long ? 4.21 : 0
        g.box("Shield rim",V3(0,y,0.43),V3(boardWidth,long ? 21.8 : 15.2,0.24),1.14,0.11,frame)
        g.box("RF shield",V3(0,y,0.59),V3(boardWidth-(long ? 0.5 : 0.81),long ? 21.3 : 14.43,0.18),1.0,0.08,resin)
        func chip(_ x: Float,_ y: Float,_ w: Float,_ h: Float,_ pins: Int) {
            let p = V3(x,y,0.81)
            g.box("DSP",p,V3(w,h,0.34),0.14,0.049,silicon,segments:2)
            g.disc("Identifier",p+V3(w*0.34,h*0.34,0.18),0.23,0.041,frame)
            for k in 0..<pins {
                let f = (Float(k)+0.5)/Float(pins)-0.5
                for sign in [-Float(1),1] {
                    g.box("Lead",p+V3(f*w*0.88,sign*(h/2+0.19),0),V3(0.17,0.33,0.092),0.021,0.016,solder,segments:1)
                    if pins>5 {
                        g.box("Lead",p+V3(sign*(w/2+0.174),f*h*0.92,0),V3(0.28,0.145,0.092),0.021,0.016,solder,segments:1)
                    }
                }
            }
        }
        func part(_ x: Float,_ y: Float,_ scale: Float, _ horizontal: Bool, _ variant: Int) {
            let saved = g.base
            g.base = saved.shifted(V3(x,y,0.843)).turned(horizontal ? 0 : .pi/2)
            let color = [0xa5937d,0x736353,0x292726,0x696769][variant%4]
            g.box("Capacitor",.zero,V3(scale,0.51*scale,0.21),0.029,0.02,Surface(color,.resin,0.31),segments:1)
            for side in [-Float(1),1] {
                g.box("Solder",V3(side*0.486*scale,0,0.02),V3(scale*0.22,scale*0.5,0.229),
                      0.023,0.02,solder,segments:1)
            }
            g.base = saved
        }
        if model == .second {
            chip(-6.0,11.04,4.09,4.16,10)
            chip(3.94,10.78,2.48,3.69,5)
            chip(7.15,10.78,2.48,3.69,5)
            chip(-6.4,3.72,3.86,4.01,7)
            for i in 0..<14 {
                let row = Float(i)
                part(-9.66,13.66-row*1.155,0.789,true,i)
                part(-8.76,13.66-row*0.93,0.53,true,i+2)
                part(-2.82+Float(i%2)*1.09,13.66-Float(i/2)*0.89,0.72,true,i)
                part(-0.52+Float(i%3)*0.81,13.23-Float(i/3)*1.25,0.81,false,i+1)
                part(9.41,13.57-row*0.449,0.51,true,i+1)
                if i < 9 { part(-8.82+row*1.09,14.37,0.73,false,i) }
            }
            for i in 0..<6 { part(-8.99+Float(i%3)*1.47,-2.44-Float(i/3)*1.44,1.11,false,i+2) }
            g.box("Ribbon frame",V3(0,-11.29,0.58),V3(20.62,9.88,0.36),1.32,0.16,silicon)
            g.box("Ribbed insulator",V3(0,-11.29,0.82),V3(20.05,9.62,0.21),1.24,0.088,
                  Surface(0x414144,.ribbed,0.29))
            for p in [V3(-12.64,9,0.64),V3(12.56,-8.1,0.64)] {
                g.disc("Seat",p,3.92,0.64,.bezel)
                g.disc("Post",p+V3(0,0,0.35),2.67,0.33,resin)
            }
        } else {
            chip(-9.32,1.7,1.3,2.03,3)
            for i in 0..<6 {
                part(-9.59,Float(i)*2.09-6.16,0.89,false,i)
                part(9.3,Float(i)*1.93-5.9,1.12,true,i+3)
            }
            if white {
                for d in [-Float(1),1] {
                    let p = V3(7.61*d,7.61*d,1.15)
                    g.box("Magnet well",p,V3(5.77,5.77,0.53),2.35,0.21,Surface(0x545659,.soft,0.29),segments:9)
                    g.disc("Magnetic insert",p+V3(0,0,0.32),4.06,0.33,Surface(0xc6c7c8,.satin,0.55),fine:true)
                }
                if model == .mini2S {
                    g.box("Slider",V3(-12.06,0,0.67),V3(1.2,4.9,0.75),0.34,0.24,Surface(0xff7840,.resin))
                }
            } else {
                for xy in [V3(-11.29,-1.6,0.67),V3(-4.99,-8.9,0.67),V3(8.32,9.02,0.67)] {
                    g.disc("Via",xy,1.08,0.28,Surface(0xb18a4d,.metal),fine:true)
                    g.disc("Bore",xy+V3(0,0,0.16),0.58,0.09,silicon)
                }
                g.disc("Contact",V3(8.4,-9.0,0.57),3.0,0.39,Surface(0x916b3e,.metal))
                g.disc("Pin",V3(8.4,-9.0,0.81),2.36,0.19,silicon)
                g.box("Ribbon",V3(0,9.77,0.61),V3(5.31,1.55,0.47),0.42,0.12,Surface(0xc2683c,.satin))
            }
        }
        if !white {
            let p = long ? V3(5.36,-18.64,1.13) : V3(-0.14,-9.08,1.12)
            g.box("Rubber edge",p,V3(6.9,3.99,0.63),1,0.28,silicon)
            g.box("Seal",p+V3(0,0,0.36),V3(6.32,3.51,0.21),0.83,0.089,long ? board : Surface(0x414043,.resin,0.19))
        }
        g.base = Basis()
    }
}

extension Sculpt {
    // Small single-line pad-printed legends. Strokes stay legible at grazing angles.
    func legend(_ text: String, height: Float, accent: Bool = false, ink: Surface) {
        let paths: [Character:[Int]] = [
            "R":[0,6,8,5,3,-1,4,2],"E":[8,6,0,2,-1,3,5],"C":[8,6,0,2],
            "M":[0,6,4,8,2],"I":[1,7],"T":[6,8,-1,7,1],"X":[6,2,-1,8,0],
            "N":[0,6,2,8],"2":[6,8,5,0,2],"S":[8,6,3,5,2,0]
        ]
        let start = -Float(text.count-1)*0.49
        for (i,c) in text.enumerated() {
            guard let path = paths[c] else { continue }
            func p(_ j:Int) -> SIMD2<Float> {
                SIMD2(start+Float(i)*0.98+Float(j%3-1)*0.35,Float(j/3-1)*0.50)*height
            }
            if c == "S" {
                let xy = p(4)
                var a = SIMD2<Float>(0.30,0.39)
                for b in [SIMD2<Float>(0.18,0.5),SIMD2(-0.16,0.5),SIMD2(-0.32,0.36),SIMD2(-0.32,0.19),
                          SIMD2(-0.17,0.055),SIMD2(0.18,-0.055),SIMD2(0.31,-0.18),SIMD2(0.31,-0.35),
                          SIMD2(0.16,-0.5),SIMD2(-0.2,-0.5),SIMD2(-0.30,-0.39)] {
                    stroke("Legend",from:xy+a*height,to:xy+b*height,z:0,width:height*0.11,material:Surface(0xff7234,.ink))
                    a = b
                }
                continue
            }
            for (a,b) in zip(path,path.dropFirst()) where a>=0 && b>=0 {
                stroke("Legend",from:p(a),to:p(b),z:0,width:height*0.091,
                       material:accent && i>=text.count-2 ? Surface(0xff7234,.ink) : ink)
            }
        }
    }
}
