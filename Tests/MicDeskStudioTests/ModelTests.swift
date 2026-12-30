import AppKit
import Metal
import MicDeskCore
import simd
import Testing
@testable import MicDeskStudio

private let ordered: [MicModel] = [.original,.second,.third,.mini,.mini2,.mini2S]
private let views: [Pose] = [.front,.left,.right,.rear,.top,.bottom]

@Test(arguments: MicModel.allCases)
func meshIntegrity(_ model: MicModel) throws {
    let instrument = Instrument(model)
    let mesh = instrument.build()
    #expect(mesh.keys.count == MicTwoKey.available(for:model).count)
    #expect(mesh.lights.count == 2)
    #expect(mesh.lightNormals.count == 2)
    let pads = mesh.parts.filter { $0.name == "Gold pad" }
    #expect(pads.count == (instrument.long || model == .mini ? 4 : 6))
    if !instrument.long {
        #expect(mesh.parts.filter { $0.name == "Inlet" }.count == (model == .third ? 47 : 10))
    }
    if instrument.long {
        let port = try #require(mesh.parts.first { $0.name == "USB-C rim" })
        let bounds = mesh.vertices[port.vertices].map { $0.p.z }
        #expect(abs((bounds.max()!+bounds.min()!)/2 - (model == .second ? 1.29 : -1.12)) < 0.01)
    }
    let marks = mesh.parts.filter { $0.name == "Inlay" }
    #expect(marks.count == 8)
    for view in [Pose.front,Pose.rear] {
        let projected = marks.map { part in
            mesh.vertices[part.vertices].map { view.matrix * $0.p }
        }.filter { $0.allSatisfy { $0.z > 0 } }
        try #require(projected.count == 4)
        let boxes = projected.map {
            ($0.reduce(V3(repeating:.infinity),simd_min),$0.reduce(V3(repeating:-.infinity),simd_max))
        }
        let tray = boxes[3]
        let width = tray.1.x-tray.0.x
        if view == .front {
            let height = boxes[1].1.y - tray.0.y
            let originalHeight: Float = switch model {
            case .original, .mini: 0.236
            case .second: 0.266
            case .third, .mini2, .mini2S: 0.284
            }
            #expect(abs(height/instrument.width-originalHeight) < 0.005)
        } else {
            #expect((0.19...0.28).contains(width/instrument.width))
        }
        #expect(boxes[1].1.y > boxes[0].1.y && boxes[0].0.y > tray.1.y)
        for (index,box) in boxes.enumerated() {
            let (lo,hi) = box
            let center = SIMD2((lo.x+hi.x)/2,(lo.y+hi.y)/2)
            // The centre of the open tray is empty. Sample its bottom stroke.
            let sample = center - SIMD2(0,index == 3 ? width*0.125 : 0)
            let hit = try #require(mesh.intersection(sample,pose:view))
            #expect(hit.part.name == "Inlay")
            if instrument.smoked && view == .front {
                let lens = try #require(mesh.intersection(sample,pose:.front,opticalOnly:true))
                #expect((0.01...0.10).contains(hit.z-lens.z))
            }
        }
    }
    if model == .second {
        let blade = try #require(mesh.parts.first { $0.name == "Spring clip" })
        #expect(blade.material.color.max() < 0.20)
    }
    // Compare the projected center lines, independently of the layout code.
    for side in [Pose.left,Pose.right] {
        let aligned = mesh.parts.filter { ["Keycap","LED lens","Port gasket"].contains($0.name) }
        let centers = aligned.map { part -> V3 in
            let positions = mesh.vertices[part.vertices].map { side.matrix * $0.p }
            return (positions.reduce(V3(repeating:.infinity),simd_min) +
                    positions.reduce(V3(repeating:-.infinity),simd_max)) * 0.5
        }.filter { $0.z > 0 }
        let expectedX: Float = model == .mini ? (side == .left ? -1.45 : 1.45) : 0
        #expect(centers.allSatisfy { abs($0.x-expectedX) < 0.01 })
    }
    for lamp in mesh.lights.values {
        let sign: Float = lamp.x > 0 ? 1 : -1
        if model == .original {
            let p = SIMD2(lamp.x,lamp.y)
            let lens = try #require(mesh.intersection(p,pose:.front))
            let shell = try #require(mesh.intersection(p,pose:.front,housingOnly:true))
            #expect(lens.part.name == "Corner lens")
            #expect((0.12...0.45).contains(lens.z-shell.z))
            #expect(abs(lamp.x) > 12 && lamp.y > 20 && lamp.z > 6)
            continue
        }
        let side: Pose = sign > 0 ? .right : .left
        let center = SIMD2(-sign*lamp.z,lamp.y)
        let base = try #require(mesh.intersection(center,pose:side,housingOnly:true))
        let visible = try #require(mesh.intersection(center,pose:side))
        #expect(visible.part.name == "LED lens")
        #expect(abs((abs(lamp.x)-base.z) - 0.125) < 0.01)
        for dy: Float in [-0.55,0,0.55] {
            let p = center + SIMD2(0,dy)
            let shell = try #require(mesh.intersection(p,pose:side,housingOnly:true))
            let lens = try #require(mesh.intersection(p,pose:side))
            #expect(lens.part.name == "LED lens")
            #expect((0.025...0.18).contains(lens.z-shell.z))
        }
    }
    #expect(mesh.parts.last?.material.finish == .glass || !instrument.smoked)
    #expect(mesh.parts.contains { $0.name == "DSP" } == (instrument.smoked && model != .mini2))
    #expect(mesh.indices.count.isMultiple(of:3))
    try #require(mesh.parts.allSatisfy { part in
        !part.vertices.isEmpty && part.indices.count.isMultiple(of: 3) &&
            mesh.indices[part.indices].allSatisfy { part.vertices.contains(Int($0)) }
    })
    #expect(mesh.vertices.allSatisfy {
        length($0.p).isFinite && abs(length($0.n) - 1) < 0.001
    })
    var invalid = 0, mixedMaterial = 0
    for i in stride(from:0,to:mesh.indices.count,by:3) {
        let a = mesh.vertices[Int(mesh.indices[i])]
        let b = mesh.vertices[Int(mesh.indices[i+1])]
        let c = mesh.vertices[Int(mesh.indices[i+2])]
        if a.color != b.color || a.color != c.color || a.codes != b.codes || a.codes != c.codes ||
           a.movable != b.movable || a.movable != c.movable { mixedMaterial += 1 }
        let n = cross(b.p-a.p,c.p-a.p)
        if length(n) == 0 || dot(n,a.n+b.n+c.n) <= 0 { invalid += 1 }
    }
    #expect(invalid == 0)
    #expect(mixedMaterial == 0)
    let radius = mesh.vertices.map { length($0.p) }.max()!
    #expect(radius*2 < instrument.span)
    for pose in views + [.hero(model)] {
        let rot = pose.matrix
        #expect(abs(rot.determinant-1) < 0.0001)
        let expected: MicTwoKey?
        if pose == .left && model == .original { expected = .power }
        else if pose == .right && model == .original { expected = .record }
        else if model == .mini2 && pose == .right { expected = .link }
        else if (model == .mini2S || model == .third || model == .second) && pose == .right { expected = .power }
        else { expected = nil }
        #expect(mesh.hit(.zero,pose:pose) == expected)
        #expect(mesh.hit(SIMD2(0,-instrument.height*0.345),pose:pose) == nil)
        #expect(mesh.hit(SIMD2(instrument.span*0.49,0),pose:pose) == nil)
    }
    print("\(instrument.slug) parts=\(mesh.parts.count) verts=\(mesh.vertices.count) tris=\(mesh.indices.count/3) anchors=\(mesh.keys.count) radius=\(radius)")
}

@Test(arguments: MicModel.allCases)
func visibleButtonsOnly(_ model: MicModel) throws {
    let mesh = Instrument(model).build()
    for k in MicTwoKey.available(for:model) {
        let anchor = try #require(mesh.keys[k])
        let side: Float = anchor.x > 0 ? -1 : 1
        for yaw: Float in [0.83,1.12,1.57] {
            let visible = Pose(yaw:side*yaw,pitch:0.10,roll:-0.14)
            let p = visible.matrix * anchor
            let hit = mesh.hit(SIMD2(p.x,p.y),pose:visible)
            #expect(hit == k)
        }
        let hidden = Pose(yaw:-side*1.15,pitch:0.07)
        let p = hidden.matrix * anchor
        #expect(mesh.hit(SIMD2(p.x,p.y),pose:hidden) != k)
    }
}

@Test @MainActor func transparentPanelsAndAccessories() throws {
    // Compile the live Metal shader in the normal test run. Only the
    // contact sheets and file exports are opt-in.
    guard MTLCreateSystemDefaultDevice() != nil else { return }
    let renderer = try StudioRenderer()
    for model in [MicModel.third,.mini2,.mini2S] {
        let attached = try renderer.object(model)
        let detached = try renderer.object(model,attached:false,bare:true)
        #expect(attached.mesh.parts.contains { $0.name == "Spring clip" })
        #expect(!detached.mesh.parts.contains { $0.name == "Spring clip" })
        #expect(detached.mesh.parts.filter { $0.name == "Inlay" }.count == 4)
        #expect(detached.mesh.parts.contains { $0.name == "Magnet" })
        let rear = RenderState(model:model,pose:.rear)
        let original = try renderer.bitmap(attached,state:rear,edge:180)
        let bare = try renderer.bitmap(detached,state:rear,edge:180)
        #expect(original.dataProvider?.data as Data? != bare.dataProvider?.data as Data?)
        if model == .mini2 {
            let front = RenderState(model:model,pose:.front)
            let dark = try renderer.bitmap(attached,state:front,edge:180)
            let light = try renderer.bitmap(detached,state:front,edge:180)
            func brightness(_ im: CGImage) throws -> Int {
                let pixels = try #require(im.dataProvider?.data)
                let p = try #require(CFDataGetBytePtr(pixels))
                return withExtendedLifetime(pixels) { Int(p[63*im.bytesPerRow+90*4+1]) }
            }
            #expect(try brightness(light) - brightness(dark) > 60)
        }
    }
}

@Test func micDockVectorGeometry() throws {
    // Stroke bounds in the approved 16 × 16 artwork, including round caps.
    let bounds: [V4] = [V4(3.5,3.5,5.5,8.5),V4(7,1,9,11),V4(10.5,3.5,12.5,8.5),V4(0,9,16,15)]
    try #require(Faceplate.micDock.count == bounds.count)
    for (stroke,expected) in zip(Faceplate.micDock,bounds) {
        let svg = stroke.points.map { SIMD2(8+16*$0.x,8-16*$0.y) }
        let lo = svg.reduce(SIMD2<Float>(repeating:.infinity),simd_min)
        let hi = svg.reduce(SIMD2<Float>(repeating:-.infinity),simd_max)
        #expect(distance(V4(lo.x,lo.y,hi.x,hi.y),expected) < 0.001)
        #expect(stroke.faces.count == (stroke.points.count-2)*3)
    }
}

@Test @MainActor func clipAndPaleLensContrast() throws {
    guard MTLCreateSystemDefaultDevice() != nil else { return }
    let renderer = try StudioRenderer()
    // Check the visible finish after studio lighting, including the pale
    // lens exposed when the Mini 2 cover is removed.
    for model in [MicModel.second,.mini2,.mini2S] {
        let clip = model == .second
        let object = try renderer.object(model,bare:model == .mini2)
        let state = RenderState(model:model,pose:clip ? .rear : .front)
        let image = try renderer.bitmap(object,state:state,edge:320)
        let data = try #require(image.dataProvider?.data)
        let bytes = try #require(CFDataGetBytePtr(data))
        let row = clip ? 149 : 160
        withExtendedLifetime(data) {
            func green(_ x: Int) -> Int { Int(bytes[row*image.bytesPerRow+x*4+1]) }
            let printLevel = green(160)
            let base = (green(120)+green(200))/2
            if clip { #expect(base < 75) }
            #expect(printLevel-base > (clip ? 65 : 12), "\(model) mark \(printLevel), base \(base)")
        }
    }
}

@Test func lightMapping() {
    for model in ordered {
        var scene = RenderState(model:model,pose:.hero(model))
        #expect(scene.connectionColor == .zero && scene.recordingColor == .zero)
        scene.state = .connected
        #expect(scene.connectionColor != .zero && scene.recordingColor == .zero)
        scene.state = .recording
        let hasRed = model != .mini && model != .mini2
        #expect((scene.recordingColor.x > 1) == hasRed)
        scene.state = .paused
        scene.pulse = 0.24
        #expect(scene.recordingColor.x < 0.40)
    }
}

@MainActor private func save(_ image: CGImage, _ url: URL) throws {
    let bitmap = NSBitmapImageRep(cgImage:image)
    let data = try #require(bitmap.representation(using:.png,properties:[:]))
    try data.write(to:url, options:.atomic)
}

@MainActor
private func sheet(width: Int, height: Int, at url: URL, paint: () throws -> Void) throws {
    let image = try #require(NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:width,pixelsHigh:height,
            bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,
            bytesPerRow:0,bitsPerPixel:0))
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:image)
    NSColor(calibratedWhite:0.95,alpha:1).setFill()
    NSRect(x:0,y:0,width:width,height:height).fill()
    try paint()
    let png = try #require(image.representation(using:.png,properties:[:]))
    try png.write(to:url,options:.atomic)
}

@MainActor private func render(_ image: CGImage, in rect: CGRect) {
    NSImage(cgImage:image,size:rect.size).draw(in:rect)
}

@MainActor private func label(_ s:String, in r:CGRect, size:CGFloat) {
    let para = NSMutableParagraphStyle()
    para.alignment = .center
    (s as NSString).draw(in:r,withAttributes:[.font:NSFont.systemFont(ofSize:size,weight:.semibold),
         .foregroundColor:NSColor(calibratedWhite:0.18,alpha:1),.paragraphStyle:para])
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MICDESK_MODELS"] != nil))
@MainActor func renderedCollection() throws {
    let dir = URL(fileURLWithPath:try #require(ProcessInfo.processInfo.environment["MICDESK_MODELS"]))
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
    let renderer = try StudioRenderer()
    let inspection = dir.appendingPathComponent("Angles")
    try FileManager.default.createDirectory(at:inspection,withIntermediateDirectories:true)
    var heroes = [CGImage]()
    var checks = [[CGImage]]()
    var states = [CGImage]()
    for model in ordered {
        let object = try renderer.object(model)
        let instrument = Instrument(model)
        var state = RenderState(model:model,pose:.hero(model),state:.recording)
        let main = try renderer.bitmap(object,state:state,edge:960)
        let angles: [(String,Pose)] = [
            ("front",.front),("back",.rear),("left",.left),("right",.right),
            ("top",.top),("bottom",.bottom),("frontL",.init(yaw:0.50,pitch:0.04)),
            ("frontR",.init(yaw:-0.48,pitch:0.03)),("backR",.init(yaw:-2.61,pitch:0.05)),
            ("backL",.init(yaw:2.62,pitch:0.17,roll:-0.42)),("above",.init(yaw:-0.45,pitch:0.76,roll:-0.35)),
            ("below",.init(yaw:-0.51,pitch:-0.63,roll:-0.46)),("angled",.hero(model))]
        for (name,angle) in angles {
            let pose = RenderState(model:model,pose:angle,state:name == "angled" ? .connected : .idle)
            let img = try renderer.bitmap(object,state:pose,edge:600)
            try save(img,inspection.appendingPathComponent(instrument.slug+"_"+name+".png"))
        }
        if instrument.removableClip {
            let loose = try renderer.object(model,attached:false,bare:true)
            #expect(!loose.mesh.parts.contains { $0.name == "Spring clip" })
            for (name,angle) in [("noClip",Pose.rear),("bare",Pose.front),("bareRight",Pose.right),
                                 ("bareTop",Pose.top),("bareBottom",Pose.bottom)] {
                let img = try renderer.bitmap(loose,state:.init(model:model,pose:angle),edge:600)
                try save(img,inspection.appendingPathComponent(instrument.slug+"_"+name+".png"))
            }
        }
        if model == .mini2 {
            let white = try renderer.object(model,attached:true,bare:true)
            let img = try renderer.bitmap(white,state:.init(model:model,pose:.right),edge:600)
            try save(img,inspection.appendingPathComponent(instrument.slug+"_bareClip.png"))
        }
        heroes.append(main)
        try save(main,dir.appendingPathComponent(instrument.slug+".png"))
        if model == .second {
            for (lamp,mode,level) in [(1,LampState.idle,Float(1)),(1,.connected,1),(2,.recording,1),(2,.paused,0.20)] {
                let point = try #require(object.mesh.lights[lamp])
                let pose = Pose(yaw:point.x < 0 ? 0.99 : -0.99,pitch:0.18,roll:-0.05)
                let light = RenderState(model:model,pose:pose,state:mode,pulse:level)
                states.append(try renderer.bitmap(object,state:light,edge:720))
            }
        }
        var rendered: [CGImage] = []
        for view in views {
            state.pose = view
            let img = try renderer.bitmap(object,state:state,edge:360)
            let pixels = try #require(img.dataProvider?.data)
            let src = try #require(CFDataGetBytePtr(pixels))
            var count = 0, edge = 0
            for y in 0..<360 {
                for x in 0..<360 where src[y*img.bytesPerRow+x*4+3] > 10 {
                    count += 1
                    if x==0 || y==0 || x==359 || y==359 { edge += 1 }
                }
            }
            #expect(count > 9_000 && count < 105_000)
            #expect(edge == 0)
            rendered.append(img)
        }
        checks.append(rendered)
        for id in [1,2] where object.mesh.lights[id] != nil {
            let lamp = object.mesh.lights[id]!
            state.pose = model == .original ? .front : (lamp.x > 0 ? .right : .left)
            state.state = .idle
            let off = try renderer.bitmap(object,state:state,edge:256)
            state.state = id == 1 ? .connected : .recording
            let on = try renderer.bitmap(object,state:state,edge:256)
            let xy = state.position(lamp,canvas:CGSize(width:256,height:256))
            let p = Int(xy.y)*on.bytesPerRow+Int(xy.x)*4
            let a = try #require(off.dataProvider?.data)
            let b = try #require(on.dataProvider?.data)
            let old = try #require(CFDataGetBytePtr(a))
            let new = try #require(CFDataGetBytePtr(b))
            let channel = id == 2 ? 2 : (model == .original ? 1 : 0)
            #expect(Int(new[p+channel])-Int(old[p+channel]) > 50, "Lamp \(model) / \(id)")
            withExtendedLifetime((a,b)) {}
            // The opposite side must not light up through the housing.
            state.pose = model == .original ? .rear : (lamp.x > 0 ? .left : .right)
            state.state = id == 1 ? .idle : .connected
            let hiddenOff = try renderer.bitmap(object,state:state,edge:128)
            state.state = id == 1 ? .connected : .recording
            let hiddenOn = try renderer.bitmap(object,state:state,edge:128)
            #expect(hiddenOff.dataProvider?.data as Data? == hiddenOn.dataProvider?.data as Data?)
        }
    }
    try sheet(width:1600,height:466,at:dir.appendingPathComponent("Lights.png")) {
        for (i,name) in ["Off","Connected","Recording","Paused · low pulse"].enumerated() {
            render(states[i],in:NSRect(x:i*400,y:55,width:400,height:400))
            label(name,in:NSRect(x:i*400,y:14,width:400,height:35),size:20)
        }
    }
    try sheet(width:1536,height:1024,at:dir.appendingPathComponent("Collection.png")) {
        for i in ordered.indices {
            let x = CGFloat(i%3)*512, y = CGFloat(1-i/3)*512
            let tile = NSRect(x:x+12,y:y+12,width:488,height:488)
            let glow = NSGradient(starting:NSColor(white:1,alpha:1),ending:NSColor(white:0.898,alpha:1))
            glow?.draw(in:NSBezierPath(roundedRect:tile,xRadius:24,yRadius:24),relativeCenterPosition:.zero)
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 19
            shadow.shadowColor = NSColor(white:0,alpha:0.29)
            shadow.shadowOffset = .init(width:1900,height:0)
            shadow.set()
            NSColor.black.setFill()
            NSBezierPath(ovalIn:NSRect(x:x+141-1900,y:y+78,width:230,height:13)).fill()
            NSGraphicsContext.restoreGraphicsState()
            render(heroes[i],in:NSRect(x:x+31,y:y+52,width:450,height:450))
            label(ordered[i].displayName,in:NSRect(x:x,y:y+18,width:512,height:30),size:21)
        }
    }
    try sheet(width:1630,height:1510,at:dir.appendingPathComponent("Views.png")) {
        for (i,name) in ["Front","Left","Right","Back","Top","Bottom"].enumerated() {
            label(name,in:NSRect(x:190+i*240,y:1445,width:240,height:40),size:21)
        }
        for i in ordered.indices {
            label(ordered[i].displayName,in:NSRect(x:0,y:1300-i*240,width:190,height:34),size:19)
            for j in 0..<6 {
                let rect = NSRect(x:190+j*240,y:1200-i*240,width:240,height:240)
                render(checks[i][j],in:rect)
            }
        }
    }
    try sheet(width:1536,height:684,at:dir.appendingPathComponent("models.png")) {
        for i in ordered.indices {
            let x = CGFloat(i%3)*512, y = CGFloat(1-i/3)*342
            let tile = NSRect(x:x+10,y:y+10,width:492,height:322)
            NSColor(white:0.993,alpha:1).setFill()
            NSBezierPath(roundedRect:tile,xRadius:20,yRadius:20).fill()
            render(checks[i][0],in:NSRect(x:x+8,y:y+54,width:264,height:264))
            render(checks[i][3],in:NSRect(x:x+240,y:y+54,width:264,height:264))
            label(ordered[i].displayName,in:NSRect(x:x,y:y+23,width:512,height:30),size:20)
        }
    }
}
