import CoreAudio

/// Reports Bluetooth headphones and speakers as they connect. It watches the system's list of
/// audio devices, so it needs no Bluetooth permission.
final class BluetoothAudio {
    /// Called on the main queue with the SF Symbol for the device that just connected.
    var onConnect: ((String) -> Void)?

    private let system = AudioObjectID(kAudioObjectSystemObject)
    private var known: Set<AudioObjectID> = []

    init() {
        known = Self.connected()
        var devices = audioAddress(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(system, &devices, .main) { [weak self] _, _ in self?.devicesChanged() }
    }

    private func devicesChanged() {
        let current = Self.connected()
        let added = current.subtracting(known)
        known = current
        if let device = added.first { onConnect?(AudioOutput.bluetoothSymbol(forName: AudioOutput.name(of: device))) }
    }

    private static func connected() -> Set<AudioObjectID> {
        Set(AudioOutput.all().filter(\.isBluetooth).map(\.id))
    }
}
