import simd
import AppKit
import MetalKit
import MicDeskCore
import SwiftUI

@MainActor
private final class InstrumentView: MTKView {
    var object: StudioRenderer.Object? {
        didSet { if oldValue?.vertices !== object?.vertices { needsDisplay = true } }
    }
    var scene: RenderState? {
        didSet { if oldValue != scene { needsDisplay = true } }
    }
    // MTKView is event-driven. Keep the presented frame and mesh but return
    // offscreen depth and glass textures after an idle period.
    private var trim: Task<Void, Never>?
    private var lastDraw = 0.0
    private func releaseWhenIdle() {
        lastDraw = ProcessInfo.processInfo.systemUptime
        guard trim == nil else { return }
        trim = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self else { return }
                if ProcessInfo.processInfo.systemUptime - self.lastDraw >= 0.95 {
                    StudioRenderer.shared?.releaseTargets()
                    self.trim = nil
                    return
                }
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let object, let scene, let renderer = StudioRenderer.shared,
              let frame = currentDrawable,
              let commands = try? renderer.encode(object,state:scene,output:frame.texture) else { return }
        commands.present(frame)
        commands.commit()
        releaseWhenIdle()
    }
}

private struct MetalObject: NSViewRepresentable {
    let object: StudioRenderer.Object
    let state: RenderState
    func makeNSView(context: Context) -> InstrumentView {
        let v = InstrumentView(frame: .zero, device: StudioRenderer.shared?.device)
        v.isPaused = true
        v.enableSetNeedsDisplay = true
        v.colorPixelFormat = StudioRenderer.format
        v.clearColor = MTLClearColorMake(0,0,0,0)
        v.layer?.isOpaque = false
        v.object = object
        v.scene = state
        return v
    }
    static func dismantleNSView(_ view: InstrumentView, coordinator: ()) {
        view.object = nil
        view.releaseDrawables()
    }
    func updateNSView(_ v: InstrumentView, context: Context) {
        v.object = object
        v.scene = state
    }
}

public struct DeviceStage: View {
    let model: MicModel
    let chinese: Bool
    let state: LampState
    public init(model: MicModel, chinese: Bool, state: LampState) {
        self.model = model
        self.chinese = chinese
        self.state = state
    }
    public var body: some View {
        Turntable(model:model,zh:chinese,live:state,selected:nil,testPress:0,press:nil).id(model)
    }
}

struct TransmitterPreview: View {
    let model: MicModel
    let chinese: Bool
    let highlighted: MicTwoKey?
    let testPress: Int
    let onPress: (MicTwoKey)->Void
    var body: some View {
        Turntable(model:model,zh:chinese,live:.idle,selected:highlighted,testPress:testPress,press:onPress).id(model)
    }
}

struct KeyStroke: Equatable {
    let key: MicTwoKey
    let start: Date
    var release: Date?

    // Very short clicks still reach the bottom before the cap returns.
    func depth(at date: Date, reduce: Bool) -> Float {
        let t = max(0, date.timeIntervalSince(start))
        if reduce { return 1 }
        if t < 0.065 { return Float(1 - pow(1 - t/0.065, 3)) }
        guard let release else { return 1 }
        let elapsed = t - max(0.095, release.timeIntervalSince(start))
        let x = min(1, max(0, elapsed/0.16))
        return Float(1 - x*x*(3 - 2*x))
    }
}

struct KeyTracking {
    var stroke: KeyStroke?
    private(set) var dragging = false

    mutating func begin(_ key: MicTwoKey?, at time: Date) {
        dragging = false
        stroke = key.map { KeyStroke(key:$0,start:time) }
    }
    mutating func move(_ delta: CGSize) {
        if hypot(delta.width,delta.height) >= 3 {
            dragging = true
            stroke = nil
        }
    }
    mutating func finish(_ delta: CGSize, at time: Date) -> MicTwoKey? {
        move(delta)
        stroke?.release = time
        return stroke?.key
    }
    mutating func cancel() {
        dragging = false
        if stroke?.release == nil { stroke = nil }
    }
}

private struct Turntable: View {
    let model: MicModel
    let zh: Bool
    let live: LampState
    let selected: MicTwoKey?
    let testPress: Int
    let press: ((MicTwoKey)->Void)?
    @State private var object: StudioRenderer.Object?
    private static let proof = ProcessInfo.processInfo.environment["MICDESK_STAGE_BITMAP"] == "1"
    // Snapshotting a layer-backed Metal view through cacheDisplay omits
    // the drawable. Only UI proofs use the synchronized offscreen pass.
    private var proofObject: StudioRenderer.Object? {
        Self.proof ? try? StudioRenderer.shared?.object(model) : nil
    }
    @State private var pose = Pose.front
    @State private var origin: Pose?
    @GestureState private var tracking = false
    @State private var motion = KeyTracking()
    @State private var seated = false
    private var stroke: KeyStroke? { motion.stroke }
    @State private var preview = LampState.idle
    @State private var hovering = false
    private enum Tool { case viewpoint, zoom, reset }
    @FocusState private var focusedTool: Tool?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    private var showsTools: Bool { hovering || focusedTool != nil || voiceOver }
    private var angleLabel: String { zh ? "视角和模型选项" : "Viewpoint and model options" }
    private var zoomLabel: String { scale > 1 ? (zh ? "缩小" : "Zoom out") : (zh ? "放大" : "Zoom in") }
    private var resetLabel: String { zh ? "重置视角和缩放" : "Reset angle and zoom" }
    @State private var focused: MicTwoKey?
    @State private var zoom: Float = 1
    @GestureState private var magnification: CGFloat = 1
    @State private var rotation: Task<Void,Never>?
    private var scale: Float { min(1.52,max(0.72,zoom*Float(magnification))) }
    @State private var attached = true
    @State private var bare = false
    @State private var failed = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.colorScheme) private var scheme
    private var compact: Bool { press != nil }
    private var effective: LampState { live == .idle ? preview : live }
    private var dark: Bool { scheme == .dark }
    private var highlighted: MicTwoKey? { focused ?? selected }

    var body: some View {
        ZStack {
            GeometryReader { bounds in
                RadialGradient(colors: dark ?
                    [Color(red:0.239,green:0.245,blue:0.255), Color(red:0.105,green:0.112,blue:0.126)] :
                    [Color(red:1,green:0.998,blue:0.99), Color(red:0.932,green:0.928,blue:0.918)],
                    center:.center,startRadius:4,endRadius:max(5,min(bounds.size.width,bounds.size.height)*0.49))
            }
            if let object = object ?? proofObject {
                TimelineView(.animation(minimumInterval:stroke == nil || seated ? 1/20 : 1/60,
                                        paused:reduce || (effective != .paused && (stroke == nil || seated)))) { clock in
                    let phase = effective != .paused ? 1.0 : (reduce ? 0.55 : 0.59 + sin(clock.date.timeIntervalSinceReferenceDate * 4.8)*0.4)
                    canvas(object:object, pulse:Float(phase), depth:seated && stroke != nil ? 1 : (stroke?.depth(at:clock.date,reduce:reduce) ?? 0))
                }
            } else if failed {
                Label(zh ? "无法启动 Metal 渲染器" : "Metal rendering unavailable",systemImage:"exclamationmark.triangle")
            } else {
                ProgressView().controlSize(.small)
            }
            chrome
        }
        .clipShape(RoundedRectangle(cornerRadius:compact ? 14 : 0))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onAppear {
            pose = .hero(model)
            do {
                guard let renderer = StudioRenderer.shared else { throw StudioRenderer.Failure.unsupported }
                object = try renderer.object(model)
                if let selected { show(selected, tap:false) }
                else if live != .idle { pose = lampPose(live) }
            } catch { failed = true }
        }
        .onChange(of:testPress) { _, _ in
            guard let selected else { return }
            show(selected,tap:false)
            let now = Date()
            motion.stroke = KeyStroke(key:selected,start:now,release:now)
        }
        .onChange(of:tracking) { _, active in
            if !active {
                origin = nil
                motion.cancel()
            }
        }
        .task(id:stroke) {
            seated = false
            guard let current = stroke else { return }
            if current.release == nil {
                do { try await Task.sleep(for:.milliseconds(80)) } catch { return }
                if current == stroke { seated = true }
                return
            }
            do { try await Task.sleep(for:.milliseconds(reduce ? 150 : 280)) } catch { return }
            if current == stroke { motion.stroke = nil }
        }
        .onChange(of:selected) { _, key in if let key { show(key, tap:false) } }
        .onChange(of:live) { old, new in
            preview = .idle
            // Only turn a default presentation. Respect an angle the user chose.
            if pose == .hero(model) || pose == lampPose(old) { setPose(lampPose(new)) }
        }
        .onDisappear {
            hovering = false
            rotation?.cancel()
            motion = KeyTracking()
            object = nil
            StudioRenderer.shared?.releaseTargets()
        }
    }

    @ViewBuilder
    private func canvas(object: StudioRenderer.Object, pulse: Float, depth: Float) -> some View {
        GeometryReader { proxy in
            let size = proxy.size
            let side = min(size.width,size.height)
            let body = Instrument(model)
            let pose = Self.proof && self.object == nil ? Pose.hero(model) : self.pose
            let matrix = pose.matrix
            let scene = RenderState(model:model,pose:pose,key:stroke?.key ?? highlighted,state:effective,pulse:pulse,zoom:scale,
                                    depression:depth,reducedMotion:reduce)
                .fitted(to:object.mesh,canvas:size)
            let ratio = CGFloat(scene.size(Float(size.width),Float(size.height)))
            let width = ratio * CGFloat(simd_length(matrix.transpose * SIMD3<Float>(1,0,0) * SIMD3<Float>(body.width,body.height,body.depth)))
            let height = ratio * CGFloat(simd_length(matrix.transpose * SIMD3<Float>(0,1,0) * SIMD3<Float>(body.width,body.height,body.depth)))
            ZStack {
                // Blend the contact pool into a wider penumbra. The projected
                // footprint follows pitch and scale, including top-down views.
                // Shape the falloff explicitly so cacheDisplay and live
                // content agree, without an extra offscreen blur texture.
                RadialGradient(colors:[.black.opacity(dark ? 0.54 : 0.20),
                                       .black.opacity(dark ? 0.28 : 0.075),
                                       .black.opacity(0)],
                               center:.center,startRadius:0,endRadius:width*0.78)
                    .frame(width:width*1.56,height:width*1.56)
                    .scaleEffect(x:1,y:0.141)
                    .offset(x:side*0.024,y:min(side*0.428,height*0.54+side*0.039))
                if Self.proof {
                    if size.width > 0 && size.height > 0,
                       let image = try? StudioRenderer.shared?.bitmap(object,state:scene,
                            width:Int(size.width*2),height:Int(size.height*2)) {
                        Image(decorative:image,scale:2).resizable()
                            .frame(width:size.width,height:size.height)
                            .allowsHitTesting(false)
                    }
                } else {
                    MetalObject(object:object,state:scene)
                        .allowsHitTesting(false)
                }
                ForEach([1,2],id:\.self) { id in
                    if let p = object.mesh.lights[id], let normal = object.mesh.lightNormals[id] {
                        let brightness = (pose.matrix * normal).z
                        let tint = id == 1 ? scene.connectionColor : scene.recordingColor
                        if brightness > 0.04 && tint.x + tint.y + tint.z > 0 {
                            let color: Color = id == 2 ? .red : (model == .original ? .green : .cyan)
                            Circle()
                                .fill(RadialGradient(colors:[color.opacity(0.77),color.opacity(0.22),.clear],
                                                     center:.center,startRadius:0,endRadius:side*0.068))
                                .frame(width:side*0.14,height:side*0.14)
                                .opacity(min(1,Double(brightness)*1.6) * (id == 2 ? Double(pulse) : 1))
                                .position(scene.position(p,canvas:size))
                                .allowsHitTesting(false)
                        }
                    }
                }
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance:0)
                        .updating($tracking) { _, active, _ in active = true }
                        .onChanged { event in
                            if origin == nil {
                                rotation?.cancel()
                                origin = pose
                                let start = event.startLocation
                                let xy = SIMD2(Float(start.x-size.width/2),Float(size.height/2-start.y))
                                let scale = scene.size(Float(size.width),Float(size.height))
                                let key = scale > 0 ? object.mesh.hit(xy/scale,pose:pose) : nil
                                motion.begin(key,at:Date())
                            }
                            let delta = event.translation
                            motion.move(delta)
                            guard let initial = origin, motion.dragging else { return }
                            self.pose.yaw = (initial.yaw + Float(delta.width)*0.014).remainder(dividingBy:2 * .pi)
                            self.pose.pitch = min(1.57,max(-1.57,initial.pitch+Float(delta.height)*0.014))
                            self.pose.roll = initial.roll
                        }.onEnded { event in
                            origin = nil
                            if let key = motion.finish(event.translation,at:Date()) {
                                show(key,tap:true)
                            } else if !motion.dragging { focused = nil }
                        })
                    .simultaneousGesture(MagnifyGesture()
                        .updating($magnification) { event, value, _ in value = event.magnification }
                        .onEnded { event in
                            zoom = min(1.52,max(0.72,zoom*Float(event.magnification)))
                        })
            }
            .frame(width:size.width,height:size.height)
            .accessibilityElement(children:.ignore)
            .accessibilityLabel(model.displayName + (zh ? " 三维模型" : " 3D model"))
            .accessibilityHint(zh ? "拖动旋转或使用视角菜单" : "Drag to rotate or use the view menu")
        }
    }

    private func show(_ key: MicTwoKey, tap: Bool) {
        focused = key
        if !tap, let point = object?.mesh.keys[key] {
            rotate(to:Pose(yaw:point.x < 0 ? 0.99 : -0.99,pitch:0.11))
        }
        if tap { press?(key) }
    }

    private func title(_ state: LampState) -> String {
        switch state {
        case .idle: zh ? "熄灭" : "Off"
        case .connected: zh ? "连接" : "Linked"
        case .recording: zh ? "录音" : "Recording"
        case .paused: zh ? "暂停" : "Paused"
        }
    }

    private func updateAccessories() {
        guard let next = try? StudioRenderer.shared?.object(model,attached:attached,bare:bare) else { return }
        object = next
        setPose(pose)
    }

    private func lampPose(_ state: LampState) -> Pose {
        let id = state == .recording || state == .paused ? 2 : 1
        guard state != .idle, let position = object?.mesh.lights[id] else { return .hero(model) }
        return .init(yaw:position.x < 0 ? 0.87 : -0.87,pitch:0.23,roll:-0.1)
    }

    private func setPose(_ preset: Pose) {
        motion = KeyTracking()
        rotate(to:preset)
        origin = nil
        focused = nil
        zoom = 1
    }

    // Move through the shortest arc. Dragging interrupts the flight at the
    // angle currently shown, with picking continuously tied to the same pose.
    private func rotate(to target: Pose) {
        rotation?.cancel()
        let start = pose
        guard !reduce, start != target else { pose = target; return }
        let yaw = (target.yaw-start.yaw).remainder(dividingBy:2 * .pi)
        rotation = Task { @MainActor in
            let startTime = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                let fraction = Float((ProcessInfo.processInfo.systemUptime-startTime)/0.32)
                if fraction >= 1 { pose = target; return }
                let t = fraction*fraction*(3-2*fraction)
                pose = .init(yaw:start.yaw+yaw*t,
                             pitch:start.pitch+(target.pitch-start.pitch)*t,
                             roll:start.roll+(target.roll-start.roll)*t)
                do { try await Task.sleep(for:.milliseconds(16)) } catch { return }
            }
        }
    }

    private var viewMenu: some View {
        Menu {
            Section(zh ? "视角" : "Viewpoint") {
                Button(zh ? "正面" : "Front") { setPose(.front) }
                Button(zh ? "背面" : "Back") { setPose(.rear) }
                Menu(zh ? "更多视角" : "More angles") {
                    Button(zh ? "左侧" : "Left") { setPose(.left) }
                    Button(zh ? "右侧" : "Right") { setPose(.right) }
                    Button(zh ? "拾音网" : "Grille") { setPose(.top) }
                    Button(zh ? "充电触点" : "Charging pins") { setPose(.bottom) }
                }
            }
            Menu(zh ? "查看按键" : "Inspect buttons") {
                ForEach(MicTwoKey.available(for:model),id:\.self) { k in
                    Button(k.controlName(zh)) { show(k,tap:false) }
                }
            }
            if !compact && live == .idle {
                Menu(zh ? "灯效预览" : "Preview lights") {
                    ForEach(LampState.allCases,id:\.self) { state in
                        Button {
                            preview = state
                            setPose(lampPose(state))
                        } label: {
                            if state == preview { Label(title(state),systemImage:"checkmark") }
                            else { Text(title(state)) }
                        }
                    }
                }
            }
            if Instrument(model).removableClip {
                Divider()
                Button(attached ? (zh ? "卸下背夹" : "Detach clip") : (zh ? "装上背夹" : "Attach clip")) {
                    attached.toggle()
                    updateAccessories()
                    setPose(.rear)
                }
                if model == .mini2 {
                    Button(bare ? (zh ? "装上黑色前盖" : "Attach black cover") : (zh ? "卸下黑色前盖" : "Detach black cover")) {
                        bare.toggle()
                        updateAccessories()
                        setPose(.hero(model))
                    }
                }
            }
        } label: {
            Image(systemName: "rotate.3d")
                .frame(width: 32, height: 28).contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .fixedSize().frame(width: 32, height: 28)
        .focused($focusedTool, equals: .viewpoint)
        .accessibilityLabel(angleLabel).help(angleLabel)
    }

    private var chrome: some View {
        VStack(alignment:.leading) {
            if preview != .idle {
                Button {
                    preview = .idle
                    setPose(.hero(model))
                } label: {
                    Label((zh ? "预览 · " : "Preview · ")+title(preview),systemImage:"xmark.circle.fill")
                }
                .buttonStyle(.plain).padding(.horizontal,10).frame(height:26)
                .background(.regularMaterial,in:Capsule())
            }
            Spacer()
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    viewMenu
                    Divider().frame(height: 13)
                    Button {
                        zoom = zoom > 1 ? 1 : 1.22
                    } label: {
                        Image(systemName:scale > 1 ? "minus.magnifyingglass" : "plus.magnifyingglass")
                            .frame(width:32,height:28).contentShape(Rectangle())
                    }
                    .focused($focusedTool, equals: .zoom)
                    .accessibilityLabel(zoomLabel).help(zoomLabel)
                    Divider().frame(height:13)
                    Button {
                        setPose(.hero(model))
                    } label: {
                        Image(systemName:"arrow.counterclockwise")
                            .frame(width:32,height:28).contentShape(Rectangle())
                    }
                    .focused($focusedTool, equals: .reset)
                    .accessibilityLabel(resetLabel).help(resetLabel)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .background(.regularMaterial,in:Capsule())
                .opacity(showsTools ? 1 : 0)
                .allowsHitTesting(showsTools)
                .animation(reduce ? nil : .easeOut(duration: 0.14), value: showsTools)
            }
        }
        .font(.callout.weight(.medium))
        .controlSize(.small).padding(compact ? 10 : 14)
    }
}
