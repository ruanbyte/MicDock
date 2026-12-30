import AppKit
import Testing
import MicDeskCore
@testable import MicDeskStudio

@Test func keyTravelAndCancellation() {
    let now = Date()
    var stroke = KeyStroke(key:.link,start:now)
    func depth(_ t: Double) -> Float { stroke.depth(at:now.addingTimeInterval(t),reduce:false) }
    #expect(depth(0) == 0)
    #expect(depth(0.04) > 0)
    #expect(depth(0.08) == 1)
    #expect(depth(4) == 1)
    stroke.release = now.addingTimeInterval(0.02)
    #expect(depth(0.09) == 1)
    #expect(depth(0.17) > 0 && depth(0.17) < 1)
    #expect(depth(0.27) == 0)
    #expect(stroke.depth(at:now,reduce:true) == 1)
    var gesture = KeyTracking()
    for _ in 0..<2 {
        gesture.begin(.link,at:now)
        #expect(gesture.finish(.zero,at:now) == .link)
    }
    gesture.begin(.link,at:now)
    gesture.move(CGSize(width:4,height:0))
    #expect(gesture.finish(.zero,at:now) == nil)
    #expect(gesture.stroke == nil)
    gesture.begin(.power,at:now)
    gesture.cancel()
    #expect(gesture.stroke == nil)
}

@Test @MainActor func buttonPressFrames() throws {
    let renderer = try StudioRenderer()
    for model in MicModel.allCases {
        let mesh = Instrument(model).build()
        let object = try renderer.object(model)
        for key in MicTwoKey.available(for:model) {
            try autoreleasepool {
                let point = try #require(mesh.keys[key])
                let pose = Pose(yaw:point.x < 0 ? 0.99 : -0.99,pitch:0.11)
                let parts = mesh.parts.filter { $0.key == key }
                #expect(parts.contains { $0.name == "Keycap" })
                for part in parts {
                    let moving = !["Button bed","Button collar"].contains(part.name)
                        && !(model == .original && key != .power && part.name != "Keycap")
                    #expect(mesh.vertices[part.vertices].allSatisfy { $0.movable == moving })
                }
                @MainActor func frame(_ depth: Float, reduced: Bool = false, selected: Bool = true) throws -> Data {
                    let scene = RenderState(model:model,pose:pose,key:selected ? key : nil,depression:depth,reducedMotion:reduced)
                    let image = try renderer.bitmap(object,state:scene,edge:420)
                    if let dir = ProcessInfo.processInfo.environment["MICDESK_KEY_FRAMES"], !reduced, selected {
                        let url = URL(fileURLWithPath:dir).appendingPathComponent("\(Instrument(model).slug)_\(key.rawValue)_\(Int(depth)).png")
                        try NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:])?.write(to:url)
                    }
                    return try #require(image.dataProvider?.data) as Data
                }
                let rest = try frame(0)
                let unselected = try frame(0,selected:false)
                #expect(rest == unselected)
                let down = try frame(1)
                let shadowOnly = try frame(1,reduced:true)
                #expect(rest != down)
                #expect(rest != shadowOnly)
                #expect(down != shadowOnly)
                let returned = try frame(0)
                if returned != rest {
                    let changes = zip(returned, rest).filter { $0 != $1 }
                    print("Return frame differs:", model, key, changes.count, "bytes, largest change",
                          changes.map { abs(Int($0) - Int($1)) }.max() ?? 0)
                }
                #expect(returned == rest)
                renderer.releaseTargets()
                let rebuilt = try frame(0)
                #expect(rebuilt == rest)
                if model == .mini && key == .power {
                    // The housing seam must remain still across independent
                    // render targets, including the first frame after a tap.
                    for _ in 0..<12 {
                        _ = try frame(1)
                        renderer.releaseTargets()
                        #expect(try frame(0) == rest)
                    }
                }
            }
        }
    }
}
