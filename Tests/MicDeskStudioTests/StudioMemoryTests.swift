import AppKit
import simd
import Testing
import MicDeskCore
@testable import MicDeskStudio

// Opt-in to keep GPU measurements isolated from parallel test cases.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MICDESK_PROFILE"] != nil))
@MainActor func studioMemoryProfile() throws {
    func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        precondition(status == KERN_SUCCESS)
        return info.phys_footprint
    }
    let root = URL(fileURLWithPath:try #require(ProcessInfo.processInfo.environment["MICDESK_PROFILE"]))
    print("PROFILE start",footprint())
    let renderer = try StudioRenderer()
    for cycle in 0..<3 {
        for model in MicModel.allCases {
            try autoreleasepool {
                let object = try renderer.object(model)
                let image = try renderer.bitmap(object,state:RenderState(model:model,pose:.hero(model),state:.connected),edge:600)
                let bytes = object.vertices.length + object.indices.length
                print("PROFILE",cycle,Instrument(model).slug,footprint(),renderer.device.currentAllocatedSize,bytes)
                if cycle == 0 {
                    let png = try #require(NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]))
                    try png.write(to:root.appendingPathComponent(Instrument(model).slug+".png"))
                }
            }
        }
        print("PROFILE end",cycle,footprint(),renderer.device.currentAllocatedSize)
        renderer.releaseTargets()
        print("PROFILE released",cycle,footprint(),renderer.device.currentAllocatedSize)
    }
}

// Catch CPU/Metal layout drift and ensure that the uploaded mesh still
// answers picking and framing queries exactly as the builder did.
@Test @MainActor func compactStudioMesh() throws {
    #expect(MemoryLayout<Vertex>.stride == 32)
    let renderer = try StudioRenderer()
    for model in MicModel.allCases {
        let built = Instrument(model).build()
        let object = try renderer.object(model)
        #expect(object.vertices.length + object.indices.length < 5 * 1024 * 1024)
        #expect(object.mesh.vertexCount == built.vertices.count)
        #expect(object.mesh.indexCount == built.indices.count)
        for pose in [Pose.front, .left, .right, .hero(model)] {
            for point in built.keys.values {
                let p = pose.matrix * point
                let location = SIMD2(p.x,p.y)
                #expect(object.mesh.hit(location,pose:pose) == built.hit(location,pose:pose))
            }
            let state = RenderState(model:model,pose:pose,zoom:2)
            let size = CGSize(width:500,height:400)
            #expect(state.fitted(to:object.mesh,canvas:size) == state.fitted(to:built,canvas:size))
        }
    }
}
