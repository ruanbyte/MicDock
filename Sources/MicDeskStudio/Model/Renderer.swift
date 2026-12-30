import Foundation
import MicDeskCore
import MetalKit
import simd

struct RenderState: Equatable {
    let model: MicModel
    var pose: Pose
    var key: MicTwoKey? = nil
    var state: LampState = .idle
    var pulse: Float = 1
    var zoom: Float = 1
    var depression: Float = 0
    var reducedMotion = false

    func size(_ w: Float, _ h: Float) -> Float {
        min(w,h)/Instrument(model).span * zoom
    }

    /// Use one scale for the GPU, the touch targets and the lamp overlays.
    /// At high pitch the far end of a removable clip can otherwise be cut off.
    func fitted(to mesh: some MeshPositions, canvas: CGSize) -> Self {
        guard zoom > 1, canvas.width > 0, canvas.height > 0 else { return self }
        let rotation = pose.matrix
        var extent = V3.zero
        for i in 0..<mesh.vertexCount {
            extent = simd_max(extent,simd_abs(rotation * mesh.position(at:i)))
        }
        let width = Float(canvas.width), height = Float(canvas.height)
        let limit = 0.478 * min(width/extent.x,height/extent.y)
        var copy = self
        copy.zoom = min(zoom,limit*Instrument(model).span/min(width,height))
        return copy
    }

    var connectionColor: V3 {
        if state == .idle { return .zero }
        return model == .original ? V3(0.04,0.95,0.28) : V3(0.048,0.42,1.45)
    }
    var recordingColor: V3 {
        guard model != .mini && model != .mini2 else { return .zero }
        switch state {
        case .idle, .connected: return .zero
        case .recording: return V3(1.3,0.028,0.007)
        case .paused: return V3(1.15,0.019,0.004)*pulse
        }
    }

    func position(_ p: V3, canvas: CGSize) -> CGPoint {
        let v = pose.matrix * p * size(Float(canvas.width),Float(canvas.height))
        return CGPoint(x:canvas.width/2+CGFloat(v.x), y:canvas.height/2-CGFloat(v.y))
    }
}

private struct Uniforms {
    let matrix: simd_float3x3
    let scale: V4
    var key: V4
    let status, record, statusPoint, recordPoint, optics: V4
}

@MainActor
final class StudioRenderer {
    enum Failure: Error { case unsupported, allocation, encoding, rendering }
    let device: MTLDevice
    let sampleCount: Int
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    let depth: MTLDepthStencilState
    let substrate: MTLRenderPipelineState
    private let geometryDepth: MTLRenderPipelineState
    private var silhouette: MTLTexture?
    private let placeholder: MTLTexture
    private var underlay: (color: MTLTexture, depth: MTLTexture)?
    static let format = MTLPixelFormat.bgra8Unorm_srgb
    static let shared = try? StudioRenderer()

    init() throws {
        guard let d = MTLCreateSystemDefaultDevice(), let commandQueue = d.makeCommandQueue() else {
            throw Failure.unsupported
        }
        device = d
        queue = commandQueue
        sampleCount = d.supportsTextureSampleCount(4) ? 4 : 1
        let library = try d.makeLibrary(source: StudioLight.source, options: nil)
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "shape")
        desc.fragmentFunction = library.makeFunction(name: "studio")
        desc.rasterSampleCount = sampleCount
        desc.depthAttachmentPixelFormat = .depth32Float
        let color = desc.colorAttachments[0]!
        color.pixelFormat = Self.format
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .sourceAlpha
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.sourceAlphaBlendFactor = .one
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try d.makeRenderPipelineState(descriptor: desc)
        desc.rasterSampleCount = 1
        substrate = try d.makeRenderPipelineState(descriptor: desc)
        let depthOnly = MTLRenderPipelineDescriptor()
        depthOnly.vertexFunction = library.makeFunction(name:"depthOnly")
        depthOnly.depthAttachmentPixelFormat = .depth32Float
        geometryDepth = try d.makeRenderPipelineState(descriptor:depthOnly)
        let single = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:Self.format,width:1,height:1,mipmapped:false)
        guard let dummy = d.makeTexture(descriptor:single) else { throw Failure.allocation }
        placeholder = dummy
        let stencil = MTLDepthStencilDescriptor()
        stencil.depthCompareFunction = .less
        stencil.isDepthWriteEnabled = true
        guard let depth = d.makeDepthStencilState(descriptor: stencil) else { throw Failure.allocation }
        self.depth = depth
    }

    // The buffers are immutable after upload. Picking and framing read the
    // same shared storage as Metal instead of retaining the builder arrays.
    struct UploadedMesh: MeshPositions {
        let vertices, indices: MTLBuffer
        let parts: [Part]
        let lights, lightNormals: [Int: V3]
        let keys: [MicTwoKey: V3]
        let opaqueCount: Int
        var vertexCount: Int { vertices.length / MemoryLayout<Vertex>.stride }
        var indexCount: Int { indices.length / MemoryLayout<UInt32>.stride }

        func position(at vertex: Int) -> V3 {
            precondition(vertex >= 0 && vertex < vertexCount)
            return vertices.contents().load(fromByteOffset: vertex * MemoryLayout<Vertex>.stride, as: Vertex.self).p
        }
        func vertexIndex(at index: Int) -> Int {
            precondition(index >= 0 && index < indexCount)
            return Int(indices.contents().load(fromByteOffset: index * MemoryLayout<UInt32>.stride, as: UInt32.self))
        }
    }

    struct Object {
        let mesh: UploadedMesh
        var vertices: MTLBuffer { mesh.vertices }
        var indices: MTLBuffer { mesh.indices }
    }

    func releaseTargets() {
        silhouette = nil
        underlay = nil
    }

    func object(_ model: MicModel, attached: Bool = true, bare: Bool = false) throws -> Object {
        let mesh = Instrument(model).build(attached:attached,bare:bare)
        guard let vs = mesh.vertices.withUnsafeBytes({ bytes in
            device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
        }), let ids = mesh.indices.withUnsafeBytes({ bytes in
            device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
        }) else { throw Failure.allocation }
        return Object(mesh: UploadedMesh(vertices: vs, indices: ids, parts: mesh.parts,
            lights: mesh.lights, lightNormals: mesh.lightNormals, keys: mesh.keys, opaqueCount: mesh.opaqueCount))
    }

    private func encode(_ object: Object, state: RenderState, pass: MTLRenderPassDescriptor,
                width: Int, height: Int) throws -> MTLCommandBuffer {
        guard width > 0 && height > 0,
              let commands = queue.makeCommandBuffer() else { throw Failure.encoding }
        let w = Float(width), h = Float(height)
        let ratio = state.size(w,h)
        let mesh = object.mesh
        // Visual calibration, not measured optical constants. The layers
        // use IOR, path thickness (mm), diffusion radius (mm) and roughness.
        let optics: V4
        switch state.model {
        case .second: optics = V4(1.51,0.74,0.047,0.21)
        case .third: optics = V4(1.50,0.89,0.35,0.50)
        case .mini2: optics = V4(1.49,0.79,0.39,0.56)
        case .mini2S: optics = V4(1.49,0.84,0.28,0.45)
        default: optics = .zero
        }
        var uniforms = Uniforms(matrix: state.pose.matrix,
            scale: V4(2*ratio/w,2*ratio/h,state.reducedMotion ? 0 : state.depression * 0.29,state.depression),
            key: V4(state.key?.code ?? 0,ratio,0,state.model == .mini2S ? 1.12 : 1),
            status: V4(state.connectionColor,0), record: V4(state.recordingColor,0),
            statusPoint: V4(mesh.lights[1] ?? .zero,0), recordPoint: V4(mesh.lights[2] ?? .zero,0),optics:optics)
        let count = mesh.opaqueCount
        let window = count < mesh.indexCount
        if !window { underlay = nil }
        // A geometry-only pass includes the optical cover as an occluder.
        // Reuse it across redraws and exclude it from the under-glass pass.
        if silhouette?.width != width || silhouette?.height != height {
            let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.depth32Float,width:width,
                                                               height:height,mipmapped:false)
            spec.storageMode = .private
            spec.usage = [.renderTarget,.shaderRead]
            silhouette = device.makeTexture(descriptor:spec)
        }
        guard let silhouette else { throw Failure.allocation }
        let prepass = MTLRenderPassDescriptor()
        prepass.depthAttachment.texture = silhouette
        prepass.depthAttachment.loadAction = .clear
        prepass.depthAttachment.clearDepth = 1
        prepass.depthAttachment.storeAction = .store
        guard let geometry = commands.makeRenderCommandEncoder(descriptor:prepass) else { throw Failure.encoding }
        geometry.setRenderPipelineState(geometryDepth)
        geometry.setDepthStencilState(depth)
        geometry.setFrontFacing(.counterClockwise)
        geometry.setCullMode(.back)
        geometry.setVertexBuffer(object.vertices,offset:0,index:0)
        geometry.setVertexBytes(&uniforms,length:MemoryLayout<Uniforms>.stride,index:1)
        geometry.drawIndexedPrimitives(type:.triangle,indexCount:mesh.indexCount,indexType:.uint32,
                                       indexBuffer:object.indices,indexBufferOffset:0)
        geometry.endEncoding()

        // A separate image of the substrate lets the lens sample nearby
        // rays without smearing the printed mark, keycaps or silhouette.
        if window {
            if underlay?.color.width != width || underlay?.color.height != height {
                func surface(_ format: MTLPixelFormat) throws -> MTLTexture {
                    let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:width,
                                                                       height:height,mipmapped:false)
                    spec.storageMode = format == .depth32Float && device.supportsFamily(.apple1) ? .memoryless : .private
                    spec.usage = format == .depth32Float ? .renderTarget : [.renderTarget,.shaderRead]
                    guard let texture = device.makeTexture(descriptor:spec) else { throw Failure.allocation }
                    return texture
                }
                underlay = try (surface(Self.format),surface(.depth32Float))
            }
            let base = MTLRenderPassDescriptor()
            base.colorAttachments[0].texture = underlay?.color
            base.colorAttachments[0].loadAction = .clear
            base.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,0)
            base.colorAttachments[0].storeAction = .store
            base.depthAttachment.texture = underlay?.depth
            base.depthAttachment.loadAction = .clear
            base.depthAttachment.clearDepth = 1
            base.depthAttachment.storeAction = .dontCare
            guard let pcb = commands.makeRenderCommandEncoder(descriptor:base) else { throw Failure.encoding }
            uniforms.key.z = 1
            configure(pcb,substrate,placeholder)
            uniforms.key.z = 0
            let end = mesh.parts.first { ["Inlay","Legend","Spring clip"].contains($0.name) }?.indices.lowerBound ?? count
            pcb.drawIndexedPrimitives(type:.triangle,indexCount:end,indexType:.uint32,indexBuffer:object.indices,indexBufferOffset:0)
            pcb.endEncoding()
        }
        guard let encoder = commands.makeRenderCommandEncoder(descriptor:pass) else { throw Failure.encoding }
        configure(encoder,pipeline,window ? underlay?.color ?? placeholder : placeholder)
        func configure(_ encoder: MTLRenderCommandEncoder, _ shader: MTLRenderPipelineState, _ texture: MTLTexture) {
            encoder.setRenderPipelineState(shader)
            encoder.setFragmentTexture(texture,index:0)
            encoder.setFragmentTexture(silhouette,index:1)
            encoder.setDepthStencilState(depth)
            encoder.setFrontFacing(.counterClockwise)
            encoder.setCullMode(.back)
            encoder.setVertexBuffer(object.vertices, offset: 0, index: 0)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        }
        for range in [0..<count, count..<mesh.indexCount] where !range.isEmpty {
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: range.count, indexType: .uint32,
                indexBuffer: object.indices, indexBufferOffset: range.lowerBound*4)
        }
        encoder.endEncoding()
        return commands
    }

    /// For inspection only. Render with exactly the same vertex buffers,
    /// fragment shader, projection, depth, and multisampling as the live view.
    // Both the live drawable and offline checks use the same render targets.
    // Multisample color and depth live only inside the tile on Apple GPUs.
    func encode(_ object: Object, state: RenderState, output result: MTLTexture) throws -> MTLCommandBuffer {
        func texture(_ format: MTLPixelFormat, samples: Int) throws -> MTLTexture {
            let t = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format, width:result.width,
                                                            height:result.height, mipmapped:false)
            if samples > 1 { t.textureType = .type2DMultisample }
            t.sampleCount = samples
            t.storageMode = device.supportsFamily(.apple1) ? .memoryless : .private
            t.usage = .renderTarget
            guard let texture = device.makeTexture(descriptor:t) else { throw Failure.allocation }
            return texture
        }
        let pass = MTLRenderPassDescriptor()
        let attachment = pass.colorAttachments[0]!
        if sampleCount > 1 {
            attachment.texture = try texture(Self.format,samples:sampleCount)
            attachment.resolveTexture = result
            attachment.storeAction = .multisampleResolve
        } else {
            attachment.texture = result
            attachment.storeAction = .store
        }
        attachment.clearColor = MTLClearColorMake(0,0,0,0)
        attachment.loadAction = .clear
        pass.depthAttachment.texture = try texture(.depth32Float,samples:sampleCount)
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        return try encode(object,state:state,pass:pass,width:result.width,height:result.height)
    }

    func bitmap(_ object: Object, state: RenderState, edge: Int) throws -> CGImage {
        try bitmap(object,state:state,width:edge,height:edge)
    }

    func bitmap(_ object: Object, state: RenderState, width: Int, height: Int) throws -> CGImage {
        guard width > 0, height > 0 else { throw Failure.allocation }
        let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:Self.format,width:width,height:height,mipmapped:false)
        spec.storageMode = .shared
        spec.usage = .renderTarget
        guard let result = device.makeTexture(descriptor:spec) else { throw Failure.allocation }
        let commands = try encode(object,state:state,output:result)
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed else { throw Failure.rendering }
        var pixel = Data(count: width*height*4)
        pixel.withUnsafeMutableBytes {
            result.getBytes($0.baseAddress!, bytesPerRow: width*4, from: MTLRegionMake2D(0,0,width,height), mipmapLevel: 0)
        }
        let info = CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue))
        guard let provider = CGDataProvider(data: pixel as CFData),
              let image = CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:width*4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo:info,provider:provider,
                  decode:nil,shouldInterpolate:true,intent:.defaultIntent) else { throw Failure.rendering }
        return image
    }
}
