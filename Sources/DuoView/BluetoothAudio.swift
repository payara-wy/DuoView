// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 payara

import CoreAudio

/// Reports Bluetooth headphones and speakers as they connect. It watches the system's list of
/// audio devices, so it needs no Bluetooth permission.
final class BluetoothAudio {
    private let callbackLock = NSLock()
    private var _onConnect: ((String) -> Void)?

    /// Called on the main queue with the SF Symbol for the device that just connected.
    var onConnect: ((String) -> Void)? {
        get {
            callbackLock.lock()
            defer { callbackLock.unlock() }
            return _onConnect
        }
        set {
            callbackLock.lock()
            _onConnect = newValue
            callbackLock.unlock()
        }
    }

    private let system = AudioObjectID(kAudioObjectSystemObject)
    private let queue = DispatchQueue(label: "DuoView.BluetoothAudio", qos: .utility)
    private var known: Set<String> = []
    private var hasInitializedKnown = false
    private var uidCache: [AudioObjectID: String] = [:]
    private var registeredSystemListeners: Set<UInt32> = []
    private var listenerRetryAttempts = 0
    private var knownInitGeneration = 0
    private var suppressConnectUntil: DispatchTime?
    private var hasSuppressionBaseline = false
    private var isPaused = false
    private lazy var devicesListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.queue.async { [weak self] in self?.devicesChanged() }
    }
    private lazy var restartListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.queue.async { [weak self] in
            guard let self else { return }
            self.uidCache.removeAll()
            self.known.removeAll()
            self.hasInitializedKnown = false
            self.hasSuppressionBaseline = false
            if !self.isPaused {
                self.suppressConnectUntil = .now() + .seconds(2)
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
        let sys = system
        let q = queue
        var removals: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
        if registeredSystemListeners.contains(Self.devicesAddress.mSelector) {
            removals.append((Self.devicesAddress, devicesListener))
        }
        if registeredSystemListeners.contains(Self.serviceRestartAddress.mSelector) {
            removals.append((Self.serviceRestartAddress, restartListener))
        }
        guard !removals.isEmpty else { return }
        q.async {
            for (addr, block) in removals {
                var mutable = addr
                AudioObjectRemovePropertyListenerBlock(sys, &mutable, q, block)
            }
        }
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

    private func startKnownInitialization() {
        knownInitGeneration += 1
        attemptKnownInitialization(generation: knownInitGeneration, attempt: 0)
    }

    private func attemptKnownInitialization(generation: Int, attempt: Int) {
        guard !isPaused, generation == knownInitGeneration, !hasInitializedKnown else { return }
        if let current = connected() {
            if let deadline = suppressConnectUntil, DispatchTime.now() < deadline {
                known = Set(current.keys)
                hasSuppressionBaseline = true
                queue.asyncAfter(deadline: deadline) { [weak self] in
                    guard let self,
                          !self.isPaused,
                          self.knownInitGeneration == generation,
                          !self.hasInitializedKnown,
                          self.suppressConnectUntil != nil else { return }
                    if let refreshed = self.connected() {
                        self.known = Set(refreshed.keys)
                        self.suppressConnectUntil = nil
                        self.hasSuppressionBaseline = false
                        self.hasInitializedKnown = true
                    } else {
                        self.suppressConnectUntil = nil
                        self.hasSuppressionBaseline = false
                        self.attemptKnownInitialization(generation: generation, attempt: 0)
                    }
                }
            } else {
                suppressConnectUntil = nil
                known = Set(current.keys)
                hasInitializedKnown = true
            }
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
            if self.listenerRetryAttempts == 0 && !self.hasInitializedKnown && !self.isPaused {
                self.startKnownInitialization()
            }
        }
    }

    private static var devicesAddress: AudioObjectPropertyAddress {
        audioAddress(kAudioHardwarePropertyDevices)
    }

    private static var serviceRestartAddress: AudioObjectPropertyAddress {
        audioAddress(kAudioHardwarePropertyServiceRestarted, kAudioObjectPropertyScopeGlobal)
    }

    func setPaused(_ paused: Bool) {
        queue.async { [weak self] in
            guard let self, self.isPaused != paused else { return }
            self.isPaused = paused
            if paused {
                self.knownInitGeneration += 1
                self.suppressConnectUntil = nil
                self.hasSuppressionBaseline = false
            } else {
                self.hasInitializedKnown = false
                self.hasSuppressionBaseline = false
                self.suppressConnectUntil = .now() + .seconds(5)
                self.startKnownInitialization()
            }
        }
    }

    private func devicesChanged() {
        guard !isPaused, let current = connected() else { return }
        let currentKeys = Set(current.keys)
        if let deadline = suppressConnectUntil {
            if DispatchTime.now() < deadline {
                known = currentKeys
                hasSuppressionBaseline = true
                return
            }
            suppressConnectUntil = nil
            hasInitializedKnown = true
            let hadBaseline = hasSuppressionBaseline
            hasSuppressionBaseline = false
            if !hadBaseline {
                known = currentKeys
                return
            }
            // With a suppression baseline, continue to the diff below.
        }
        guard hasInitializedKnown else {
            known = currentKeys
            hasInitializedKnown = true
            return
        }
        let addedKeys = currentKeys.subtracting(known)
        known = currentKeys
        if let key = addedKeys.sorted().first, let device = current[key] {
            let symbol = AudioOutput.bluetoothSymbol(forName: AudioOutput.name(of: device))
            DispatchQueue.main.async { [weak self] in self?.notifyConnect(symbol) }
        }
    }

    private func connected() -> [String: AudioObjectID]? {
        guard let ids = AudioOutput.allDeviceIDs() else { return nil }
        let presentIDs = Set(ids)
        uidCache = uidCache.filter { presentIDs.contains($0.key) }
        var result: [String: AudioObjectID] = [:]
        for id in ids {
            guard let canBeDefault = AudioOutput.canBeDefaultOutput(id) else {
                if let cachedUID = uidCache[id] { result[cachedUID] = id }
                continue
            }
            guard canBeDefault, AudioOutput.isHiddenOutput(id) != true else {
                uidCache[id] = nil
                continue
            }
            if let transport = AudioOutput.transportType(of: id) {
                let isBT = transport == kAudioDeviceTransportTypeBluetooth
                    || transport == kAudioDeviceTransportTypeBluetoothLE
                if isBT {
                    guard let uid = AudioOutput.uid(of: id) ?? uidCache[id] else { continue }
                    uidCache[id] = uid
                    result[uid] = id
                } else {
                    uidCache[id] = nil
                }
            } else if let cachedUID = uidCache[id] {
                result[cachedUID] = id
            }
        }
        return result
    }

    private func notifyConnect(_ symbol: String) {
        callbackLock.lock()
        let callback = _onConnect
        callbackLock.unlock()
        callback?(symbol)
    }
}
