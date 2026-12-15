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
    private var known: Set<String> = []
    private lazy var devicesListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.queue.async { [weak self] in self?.devicesChanged() }
    }
    private lazy var restartListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.queue.async { [weak self] in
            guard let self else { return }
            self.known = Set(Self.connected().keys)
        }
    }

    init() {
        known = Set(Self.connected().keys)
        var devices = Self.devicesAddress
        var restart = Self.serviceRestartAddress
        AudioObjectAddPropertyListenerBlock(system, &devices, queue, devicesListener)
        AudioObjectAddPropertyListenerBlock(system, &restart, queue, restartListener)
    }

    deinit {
        var devices = Self.devicesAddress
        var restart = Self.serviceRestartAddress
        AudioObjectRemovePropertyListenerBlock(system, &devices, queue, devicesListener)
        AudioObjectRemovePropertyListenerBlock(system, &restart, queue, restartListener)
    }

    private static var devicesAddress: AudioObjectPropertyAddress {
        audioAddress(kAudioHardwarePropertyDevices)
    }

    private static var serviceRestartAddress: AudioObjectPropertyAddress {
        audioAddress(kAudioHardwarePropertyServiceRestarted, kAudioObjectPropertyScopeGlobal)
    }

    private func devicesChanged() {
        let current = Self.connected()
        let currentKeys = Set(current.keys)
        let addedKeys = currentKeys.subtracting(known)
        known = currentKeys
        if let key = addedKeys.first, let device = current[key] {
            let symbol = AudioOutput.bluetoothSymbol(forName: AudioOutput.name(of: device))
            DispatchQueue.main.async { [weak self] in self?.onConnect?(symbol) }
        }
    }

    private static func connected() -> [String: AudioObjectID] {
        var result: [String: AudioObjectID] = [:]
        for output in AudioOutput.all() where output.isBluetooth {
            let key = AudioOutput.uid(of: output.id) ?? "id:\(output.id)"
            result[key] = output.id
        }
        return result
    }
}
