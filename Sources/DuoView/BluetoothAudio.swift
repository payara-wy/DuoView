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
    private var hasInitializedKnown = false
    private var uidCache: [AudioObjectID: String] = [:]
    private lazy var devicesListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.queue.async { [weak self] in self?.devicesChanged() }
    }
    private lazy var restartListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.queue.async { [weak self] in
            guard let self else { return }
            if let current = self.connected() {
                self.known = Set(current.keys)
                self.hasInitializedKnown = true
            }
        }
    }

    init() {
        if let initial = connected() {
            known = Set(initial.keys)
            hasInitializedKnown = true
        }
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
        guard let current = connected() else { return }
        let currentKeys = Set(current.keys)
        guard hasInitializedKnown else {
            known = currentKeys
            hasInitializedKnown = true
            return
        }
        let addedKeys = currentKeys.subtracting(known)
        known = currentKeys
        if let key = addedKeys.first, let device = current[key] {
            let symbol = AudioOutput.bluetoothSymbol(forName: AudioOutput.name(of: device))
            DispatchQueue.main.async { [weak self] in self?.onConnect?(symbol) }
        }
    }

    private func connected() -> [String: AudioObjectID]? {
        guard let outputs = AudioOutput.all() else { return nil }
        var activeIDs = Set<AudioObjectID>()
        var result: [String: AudioObjectID] = [:]
        for output in outputs where output.isBluetooth {
            activeIDs.insert(output.id)
            guard let uid = AudioOutput.uid(of: output.id) ?? uidCache[output.id] else { continue }
            uidCache[output.id] = uid
            result[uid] = output.id
        }
        uidCache = uidCache.filter { activeIDs.contains($0.key) }
        return result
    }
}
