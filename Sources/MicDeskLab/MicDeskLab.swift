import MicDeskRadio
import SwiftUI

final class LabDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct MicDeskLab: App {
    @NSApplicationDelegateAdaptor(LabDelegate.self) private var delegate
    @State private var lab = LabController()

    var body: some Scene {
        Window("MicDesk · 蓝牙收音测试", id: "receiver") {
            LabView(lab: lab)
                .onDisappear { lab.clear() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    lab.clear()
                }
        }
        .windowResizability(.contentSize)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}
