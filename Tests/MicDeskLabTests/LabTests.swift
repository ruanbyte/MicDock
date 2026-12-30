@testable import MicDeskRadio
import AppKit
import AVFoundation
import CLc3
import IOBluetooth
import MicDeskAudio
import MicDeskCore
import SwiftUI
import Testing
@testable import MicDeskLab

@Test @MainActor func previewFormatDoesNotNeedAFile() throws {
    let signal = (0..<48_000).map { Float(sin(2 * Double.pi * 440 * Double($0) / 48_000)) }
    let wav = LabController.wav(signal)
    #expect(wav.count == 44 + 96_000)
    let decoded = try AVAudioPlayer(data: wav)
    #expect(decoded.numberOfChannels == 1)
    #expect(decoded.format.sampleRate == 48_000)
    #expect(abs(decoded.duration - 1) < 0.001)
    let limited = LabController.wav([-2, 2])
    #expect(Array(limited.suffix(4)) == [1, 128, 255, 127])
}

@Test func delegateLifecycleWithoutHardware() throws {
    let sink = try ChannelSink(profile: .mini, preview: true)
    #expect(sink.current == .opening)
    let storage = UnsafeMutableRawPointer.allocate(byteCount: Int(lc3_encoder_size(5_000, 48_000)), alignment: 16)
    defer { storage.deallocate() }
    let handle = try #require(lc3_setup_encoder(5_000, 48_000, 0, storage))
    let samples = [Float](repeating: 0.1, count: 240)
    var packet = [UInt8](repeating: 0, count: 129)
    packet[0] = 0xaa; packet[1] = 4; packet[9] = 0x55; packet[13] = 0x10; packet[128] = 0xa5
    let status = packet.withUnsafeMutableBytes { p in
        samples.withUnsafeBytes { input in
            lc3_encode(handle, LC3_PCM_FORMAT_FLOAT, input.baseAddress, 1, 111, p.baseAddress! + 16)
        }
    }
    try #require(status == 0)
    func send(_ start: Int, count: Int) {
        packet.withUnsafeMutableBytes { p in
            sink.rfcommChannelData(nil, data: p.baseAddress! + start, length: count)
        }
    }
    send(0, count: 129)
    #expect(sink.capture?.poll().stats.decoded == 0)
    sink.opened(success: true)
    #expect(sink.current == .open)
    send(0, count: 53)
    #expect(sink.capture?.poll().stats.decoded == 0)
    send(53, count: 76)
    #expect(sink.capture?.poll().stats.decoded == 1)
    let first = try #require(sink.detach())
    #expect(first.finish(keepPreview:true).count == 240)
    #expect(sink.capture == nil && sink.current == .open)
    send(0,count:129)
    #expect(first.poll().stats.duplicates == 0)
    let next = try Capture(profile:.mini,preview:true)
    #expect(sink.attach(next))
    #expect(!sink.attach(first))
    #expect(next.poll().stats.decoded == 0)
    send(0,count:129)
    #expect(next.poll().stats.decoded == 1)
    sink.rfcommChannelClosed(nil)
    sink.opened(success: true)
    send(0, count: 129)
    #expect(sink.current == .closed)
    #expect(sink.capture?.poll().stats.duplicates == 0)
    #expect(sink.capture?.finish(keepPreview: true).count == 240)
    _ = sink.detach()
    #expect(!sink.attach(first))
    let failed = try ChannelSink(profile: .mic2, preview: false)
    failed.rfcommChannelOpenComplete(nil, status: kIOReturnError)
    #expect(failed.current == .closed)
}

@Test @MainActor func labStartsIdleAndPrivate() {
    let lab = LabController()
    #expect(!lab.running && !lab.preview && !lab.playing && !lab.hasClip)
    lab.togglePlayback()
    lab.stop()
    lab.clear()
    #expect(lab.snapshot.stats.decoded == 0 && !lab.streaming && !lab.playing)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MICDESK_RENDER"] != nil))
@MainActor func renderLab() throws {
    _ = NSApplication.shared
    let path = try #require(ProcessInfo.processInfo.environment["MICDESK_RENDER"])
    let view = NSHostingView(rootView: LabView(lab: LabController()).background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .light))
    let size = view.fittingSize
    try #require(size.width == 500 && size.height > 300 && size.height < 800)
    view.frame = NSRect(origin: .zero, size: size)
    view.layoutSubtreeIfNeeded()
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    try png.write(to: URL(fileURLWithPath: path))
}

@Test func reusedLinkIsNeverClosed() {
    let lease = LinkLease(original: 42)
    #expect(lease.shouldClose(phase: .open, connected: true, handle: 42))
    #expect(lease.shouldClose(phase: .opening, connected: true, handle: 42))
    #expect(!lease.shouldClose(phase: .open, connected: true, handle: 43))
    #expect(!lease.shouldClose(phase: .open, connected: false, handle: 42))
    #expect(!lease.shouldClose(phase: .closed, connected: true, handle: 42))
}

@Test func recoveryWindowIsPinnedAndDoesNotSlide() {
    var window = RecoveryWindow()
    window.lost(at: 100)
    window.lost(at: 154)
    #expect(window.accepts("A", pinned: "A", at: 110))
    #expect(!window.accepts("B", pinned: "A", at: 110))
    #expect(!window.accepts("A", pinned: nil, at: 110))
    #expect(window.accepts("A", pinned: "A", at: 160))
    #expect(!window.accepts("A", pinned: "A", at: 160.001))
    window.reset()
    window.lost(at: 170)
    #expect(window.accepts("A", pinned: "A", at: 230))
}
