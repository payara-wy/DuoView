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
    private var registeredSystemListeners: Set<UInt32> = []
    private var listenerRetryAttempts = 0
    private var knownInitGeneration = 0
    private lazy var devicesListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.queue.async { [weak self] in self?.devicesChanged() }
    }
    private lazy var restartListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.queue.async { [weak self] in
            guard let self else { return }
            self.uidCache.removeAll()
            if let current = self.connected() {
                self.known = Set(current.keys)
                self.hasInitializedKnown = true
            } else {
                self.known.removeAll()
                self.hasInitializedKnown = false
                self.startKnownInitialization()
            }
        }
    }

    init() {
        queue.async { [weak self] in
            guard let self else { return }
            self.registerSystemListeners()
            self.startKnownInitialization()
        }
    }

    deinit {
        unregisterSystemListeners()
    }

    private func registerSystemListeners() {
        let entries: [(UInt32, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = [
            (Self.devicesAddress.mSelector, Self.devicesAddress, devicesListener),
            (Self.serviceRestartAddress.mSelector, Self.serviceRestartAddress, restartListener)
        ]
        for (selector, address, listener) in entries where !registeredSystemListeners.contains(selector) {
            var mutable = address
            if AudioObjectAddPropertyListenerBlock(system, &mutable, queue, listener) == noErr {
                registeredSystemListeners.insert(selector)
            }
        }
        if registeredSystemListeners.count < entries.count {
            scheduleListenerRetry()
        } else {
            listenerRetryAttempts = 0
        }
    }

    private func unregisterSystemListeners() {
        let entries: [(UInt32, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = [
            (Self.devicesAddress.mSelector, Self.devicesAddress, devicesListener),
            (Self.serviceRestartAddress.mSelector, Self.serviceRestartAddress, restartListener)
        ]
        for (selector, address, listener) in entries where registeredSystemListeners.contains(selector) {
            var mutable = address
            AudioObjectRemovePropertyListenerBlock(system, &mutable, queue, listener)
            registeredSystemListeners.remove(selector)
        }
    }

    private func startKnownInitialization() {
        knownInitGeneration += 1
        attemptKnownInitialization(generation: knownInitGeneration, attempt: 0)
    }

    private func attemptKnownInitialization(generation: Int, attempt: Int) {
        guard generation == knownInitGeneration, !hasInitializedKnown else { return }
        if let current = connected() {
            known = Set(current.keys)
            hasInitializedKnown = true
            return
        }
        guard attempt < 5 else { return }
        let delay = min(4.0, 0.5 * pow(2.0, Double(attempt)))
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.attemptKnownInitialization(generation: generation, attempt: attempt + 1)
        }
    }

    private func scheduleListenerRetry() {
        guard listenerRetryAttempts < 5 else { return }
        let delay = min(4.0, 0.5 * pow(2.0, Double(listenerRetryAttempts)))
        listenerRetryAttempts += 1
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.registerSystemListeners()
            if self.listenerRetryAttempts == 0 && !self.hasInitializedKnown, let initial = self.connected() {
                self.known = Set(initial.keys)
                self.hasInitializedKnown = true
            }
        }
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
        if let key = addedKeys.sorted().first, let device = current[key] {
            let symbol = AudioOutput.bluetoothSymbol(forName: AudioOutput.name(of: device))
            DispatchQueue.main.async { [weak self] in self?.onConnect?(symbol) }
        }
    }

    private func connected() -> [String: AudioObjectID]? {
        guard let outputs = AudioOutput.all() else { return nil }
        let presentIDs = Set(outputs.map(\.id))
        uidCache = uidCache.filter { presentIDs.contains($0.key) }
        var result: [String: AudioObjectID] = [:]
        for output in outputs {
            if let transport = AudioOutput.transportType(of: output.id) {
                let isBT = transport == kAudioDeviceTransportTypeBluetooth
                    || transport == kAudioDeviceTransportTypeBluetoothLE
                if isBT {
                    guard let uid = AudioOutput.uid(of: output.id) ?? uidCache[output.id] else { continue }
                    uidCache[output.id] = uid
                    result[uid] = output.id
                } else {
                    uidCache[output.id] = nil
                }
            } else if let cachedUID = uidCache[output.id] {
                result[cachedUID] = output.id
            }
        }
        return result
    }
}
