import Testing
@testable import MicDeskCore

@Test func modelBoundaries() {
    #expect(MicModel.bluetoothCandidate("DJI-MIC2-A1BC23") == .second)
    #expect(MicModel.bluetoothCandidate("DJI Mic 3-11FF33") == .third)
    #expect(MicModel.bluetoothCandidate("DJI Mic Mini-2AAC99") == .mini)
    #expect(MicModel.bluetoothCandidate("DJIMicMini (123abc)") == .mini)
    #expect(MicModel.bluetoothCandidate("DJI Mic Mini 2-217700") == .mini2)
    #expect(MicModel.bluetoothCandidate("DJI Mic Mini 2S-100099") == .mini2S)
}

@Test func uncertainIdentityDoesNotImplySupport() {
    for label in ["DJI Mic", "DJI Mic 20", "DJI Mic Mini 2S-other", "DJI Mic Mini Pro", "USB Mic"] {
        #expect(MicModel.bluetoothCandidate(label) == nil)
    }
    #expect(EndpointHint.classify(name: "DJI Mic 3 RX", bluetooth: false, usb: true) == .usbReceiver)
    #expect(EndpointHint.classify(name: "Wireless Microphone RX", bluetooth: false, usb: true) == .usbReceiver)
    #expect(EndpointHint.classify(name: "DJI Mic 2", bluetooth: false, usb: true) == .unknownDJI)
    #expect(EndpointHint.classify(name: "Office headphones", bluetooth: true, usb: false) == nil)
}

@Test func redactSuffix() {
    let hint = EndpointHint.classify(name: "DJI Mic Mini-ABC123", bluetooth: true, usb: false)
    #expect(hint?.label == "DJI Mic Mini")
}

@Test func formatIdentifiers() {
    #expect(CodecEvidence.fourCC(0x61616320) == "aac ")
    #expect(CodecEvidence.fourCC(1) == "0x00000001")
    #expect(CodecEvidence.suggestsLC3("LC-3 Plus"))
    #expect(CodecEvidence.suggestsLC3("Low Complexity Communication Codec"))
    #expect(!CodecEvidence.suggestsLC3("AAC-LC"))
}

@Test func pairedNameSeparatorsPreserveGeneration() {
    #expect(MicModel.bluetoothCandidate("DJI Mic Mini - 2ABCDE") == .mini)
    #expect(MicModel.bluetoothCandidate("DJI Mic Mini 2 - ABCDEF") == .mini2)
    #expect(MicModel.bluetoothCandidate("DJI Mic Mini 2S - ABCDEF") == .mini2S)
    #expect(MicModel.bluetoothCandidate("DJI-MIC-MINI2-A1B2C3") == .mini2)
    #expect(MicModel.bluetoothCandidate("DJI-MIC-MINI2S-A1B2C3") == .mini2S)
    #expect(MicModel.bluetoothCandidate("DJI Mic Mini - 2ABCD") == nil)
    #expect(MicModel.bluetoothCandidate("DJI Mic Mini - 2ABCDE)") == nil)
    #expect(MicModel.bluetoothCandidate("DJI Mic Mini 2S") == .mini2S)
    #expect(MicModel.bluetoothCandidate("DJI Mic Mini 2S-ABCDEF-ABCDEF") == nil)
}
