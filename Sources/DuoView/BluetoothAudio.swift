// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 payara

import CoreAudio

/// Reports Bluetooth headphones and speakers as they connect. It watches the system's list of
/// audio devices, so it needs no Bluetooth permission.
final class BluetoothAudio {
    /// Called on the main queue with the SF Symbol for the device that just connected.
    var onConnect: ((String) -> Void)?

    private let system = AudioObjectID(kAudioObjectSystemObject)
    private let queue = DispatchQueue(label: "DuoView.BluetoothAudio", qos: .utility)
    private var known: Set<AudioObjectID> = []
    private lazy var devicesListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.queue.async { [weak self] in self?.devicesChanged() }
    }

    init() {
        known = Self.connected()
        var devices = Self.devicesAddress
        AudioObjectAddPropertyListenerBlock(system, &devices, queue, devicesListener)
    }

    deinit {
        var devices = Self.devicesAddress
        AudioObjectRemovePropertyListenerBlock(system, &devices, queue, devicesListener)
    }

    private static var devicesAddress: AudioObjectPropertyAddress {
        audioAddress(kAudioHardwarePropertyDevices)
    }

    private func devicesChanged() {
        let current = Self.connected()
        let added = current.subtracting(known)
        known = current
        if let device = added.first {
            let symbol = AudioOutput.bluetoothSymbol(forName: AudioOutput.name(of: device))
            DispatchQueue.main.async { [weak self] in self?.onConnect?(symbol) }
        }
    }

    private static func connected() -> Set<AudioObjectID> {
        Set(AudioOutput.all().filter(\.isBluetooth).map(\.id))
    }
}
