import IOBluetooth
import MicDeskCore

struct BluetoothPeer: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let model: MicModel
    let connected: Bool
}

enum BluetoothLink {
    // The synchronous IOBluetooth calls may wait for the page timeout. Never
    // block the UI or pass an IOBluetoothDevice between threads.
    static func change(_ peer: BluetoothPeer) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice],
                  let device = paired.first(where: { $0.addressString == peer.id }),
                  let name = device.name, MicModel.bluetoothCandidate(name) == peer.model else { return false }
            if peer.connected && !device.isConnected() { return true }
            let status = peer.connected ? device.closeConnection()
                : device.openConnection(nil, withPageTimeout: 8192, authenticationRequired: true)
            return status == kIOReturnSuccess
        }.value
    }
}
