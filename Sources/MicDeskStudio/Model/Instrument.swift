import Foundation
import MicDeskCore
import simd

struct Instrument: Sendable {
    let model: MicModel
    let width, height, depth, corner: Float
    let shell: Int
    let smoked: Bool
    let long: Bool
    var span: Float {
        // Leave clearance for the lower edge of the magnetic clip at a diagonal.
        let margin: Float = long ? 1.32 : (removableClip ? 1.62 : 1.58)
        return max(height * margin,width * 1.46)
    }

    init(_ model: MicModel) {
        self.model = model
        long = model == .original || model == .second
        // Body depth excludes the sprung clip. New removable clips are
        // separate components. Nominal envelope sizes in Docs/Models.md.
        switch model {
        case .original: (width,height,depth,corner,shell,smoked) = (30.43,47.32,15.1,4.82,0x343436,false)
        case .second: (width,height,depth,corner,shell,smoked) = (30.96,46.06,15.64,6.0,0x49494a,true)
        case .mini: (width,height,depth,corner,shell,smoked) = (26.06,26.55,11.6,6.88,0x404043,false)
        case .mini2: (width,height,depth,corner,shell,smoked) = (28.04,28.58,13.52,8.32,0xd3d4d6,true)
        case .mini2S: (width,height,depth,corner,shell,smoked) = (28.04,28.58,13.52,8.32,0xebeef1,true)
        case .third: (width,height,depth,corner,shell,smoked) = (28.34,28.77,12.65,8.91,0x484747,true)
        }
    }

    var slug: String {
        switch model {
        case .original: "mic"
        case .second: "mic-2"
        case .mini: "mic-mini"
        case .mini2: "mic-mini-2"
        case .mini2S: "mic-mini-2s"
        case .third: "mic-3"
        }
    }

    func build(attached: Bool = true, bare: Bool = false) -> ModelMesh {
        let g = Sculpt()
        let face = depth/2
        let cut: Float = model == .mini2 || model == .mini2S ? 3.39 : 2.98
        let window = hasCrown ? wrapShoulder(g,split:face-cut) : nil
        housing(g,face:face,cut:cut,bare:bare)
        clip(g,attached:attached)
        inlet(g)
        charging(g)
        controls(g)
        // Drilling the ports rebuilds the vertex buffer. Only capture
        // the print range once the last cut has been made.
        g.base = Basis()
        let badge = g.mesh.vertices.count
        let light = model == .mini2S || (model == .mini2 && bare)
        emblem(g, at: face, light:light)
        let printRange = badge..<g.mesh.vertices.count
        if model == .mini { followMiniFace(g,from:badge) }
        if let window {
            window(g)
        } else if smoked {
            g.base = Basis()
            g.box("Smoked window",V3(0,0,face-cut/2),V3(width-0.063,height-0.063,cut),
                  corner-0.2,0.063,Surface(light ? 0xe2e7ee : 0x454140,.glass,0.91),
                  segments:16,frontRoll:cut-0.11,endRoll:SIMD2(6.59,6.25))
        }
        if model == .mini2S || model == .second {
            // Seat the silk screen on the actual curved lens. A constant
            // front plane can leave lettering suspended beyond the edge.
            for i in printRange where g.mesh.vertices[i].codes.x == Float(Finish.ink.rawValue) {
                let p = g.mesh.vertices[i].p
                if let hit = g.mesh.intersection(SIMD2(p.x,p.y),pose:.front,opticalOnly:true) {
                    g.mesh.vertices[i].p.z += hit.z-face
                }
            }
        }
        return g.mesh
    }

    // Both the corner diffuser and the mould lean back over the same crest.
    var originalLip: Float { 3.55 }
    var originalShoulder: Float { 5.57 }
    var originalRoll: Float { 5.86 }
    var removableClip: Bool { !long && model != .mini }
}
