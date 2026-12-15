import CoreAudio

/// Reports Bluetooth headphones and speakers as they connect. It watches the system's list of
/// audio devices, so it needs no Bluetooth permission.
final class BluetoothAudio {
    /// Called on the main queue with the SF Symbol for the device that just connected.
    var onConnect: ((String) -> Void)?

    private let system = AudioObjectID(kAudioObjectSystemObject)
    private var known: Set<AudioObjectID> = []
    private lazy var devicesListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.devicesChanged()
    }

    init() {
        known = Self.connected()
        var devices = Self.devicesAddress
        AudioObjectAddPropertyListenerBlock(system, &devices, .main, devicesListener)
    }

    deinit {
        var devices = Self.devicesAddress
        AudioObjectRemovePropertyListenerBlock(system, &devices, .main, devicesListener)
    }

    private static var devicesAddress: AudioObjectPropertyAddress {
        audioAddress(kAudioHardwarePropertyDevices)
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
