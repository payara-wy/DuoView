// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 payara

import AudioToolbox
import CoreAudio

struct AudioSnapshot: Equatable {
    var level: Double?
    var isMuted: Bool
    var isBluetooth: Bool
}

/// Reads and observes the volume/mute state of the default output device on a private queue.
final class AudioVolume {
    private let callbackLock = NSLock()
    private var _onChange: (() -> Void)?

    var onChange: (() -> Void)? {
        get {
            callbackLock.lock()
            defer { callbackLock.unlock() }
            return _onChange
        }
        set {
            callbackLock.lock()
            _onChange = newValue
            callbackLock.unlock()
        }
    }

    private let system = AudioObjectID(kAudioObjectSystemObject)
    private let queue = DispatchQueue(label: "DuoView.AudioVolume", qos: .utility)
    private let stateLock = NSLock()
    private var state = AudioSnapshot(level: nil, isMuted: false, isBluetooth: false)
    private var observedDevice = AudioObjectID(kAudioObjectUnknown)
    private var registeredVolumeAddresses: [AudioObjectPropertyAddress] = []
    private var registeredOwnedObjects = false
    private var registeredPreferredStereo = false
    private var registeredMuteElements: Set<UInt32> = []
    private var registeredSystemListeners: Set<UInt32> = []
    private var listenerRetryAttempts = 0
    private var deviceListenerRetryAttempts = 0
    private var deviceRetryGeneration = 0
    private var deviceListenerRetryPending = false

    private lazy var deviceListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        guard let self else { return }
        self.queue.async { [weak self] in
            guard let self else { return }
            self.reconcileObservedDevice()
            self.refreshState()
        }
    }
    private lazy var levelListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.queue.async { [weak self] in self?.refreshState() }
    }
    private lazy var serviceRestartListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        guard let self else { return }
        self.queue.async { [weak self] in
            guard let self else { return }
            self.removeDeviceListeners()
            self.observedDevice = AudioObjectID(kAudioObjectUnknown)
            self.deviceRetryGeneration += 1
            self.deviceListenerRetryAttempts = 0
            self.deviceListenerRetryPending = false
            self.reconcileObservedDevice(retryIfUnknown: true)
            self.refreshState()
        }
    }

    init() {
        queue.async { [weak self] in
            guard let self else { return }
            self.registerSystemListeners()
            self.reconcileObservedDevice(retryIfUnknown: true)
            self.refreshState()
        }
    }

    deinit {
        let sys = system
        let q = queue
        var sysRemovals: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
        if registeredSystemListeners.contains(Self.defaultDeviceAddress.mSelector) {
            sysRemovals.append((Self.defaultDeviceAddress, deviceListener))
        }
        if registeredSystemListeners.contains(Self.deviceListAddress.mSelector) {
            sysRemovals.append((Self.deviceListAddress, deviceListener))
        }
        if registeredSystemListeners.contains(Self.serviceRestartAddress.mSelector) {
            sysRemovals.append((Self.serviceRestartAddress, serviceRestartListener))
        }
        let dev = observedDevice
        let owned = registeredOwnedObjects
        let stereo = registeredPreferredStereo
        let volAddrs = registeredVolumeAddresses
        let muteElems = registeredMuteElements
        let devL: AudioObjectPropertyListenerBlock? = (owned || stereo) ? deviceListener : nil
        let lvlL: AudioObjectPropertyListenerBlock? = (!volAddrs.isEmpty || !muteElems.isEmpty) ? levelListener : nil
        guard !sysRemovals.isEmpty || dev != kAudioObjectUnknown else { return }
        q.async {
            for (addr, block) in sysRemovals {
                var mutable = addr
                AudioObjectRemovePropertyListenerBlock(sys, &mutable, q, block)
            }
            guard dev != kAudioObjectUnknown else { return }
            if owned, let devL {
                var mutable = Self.ownedObjectsAddress
                AudioObjectRemovePropertyListenerBlock(dev, &mutable, q, devL)
            }
            if stereo, let devL {
                var mutable = Self.preferredStereoAddress
                AudioObjectRemovePropertyListenerBlock(dev, &mutable, q, devL)
            }
            if let lvlL {
                for address in volAddrs {
                    var mutable = address
                    AudioObjectRemovePropertyListenerBlock(dev, &mutable, q, lvlL)
                }
                for element in muteElems {
                    var mutable = Self.muteAddress(element)
                    AudioObjectRemovePropertyListenerBlock(dev, &mutable, q, lvlL)
                }
            }
        }
    }

    private func registerSystemListeners() {
        let entries: [(UInt32, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = [
            (Self.defaultDeviceAddress.mSelector, Self.defaultDeviceAddress, deviceListener),
            (Self.deviceListAddress.mSelector, Self.deviceListAddress, deviceListener),
            (Self.serviceRestartAddress.mSelector, Self.serviceRestartAddress, serviceRestartListener)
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

    private func scheduleListenerRetry() {
        guard listenerRetryAttempts < 5 else { return }
        let delay = min(4.0, 0.5 * pow(2.0, Double(listenerRetryAttempts)))
        listenerRetryAttempts += 1
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.registerSystemListeners()
            self.reconcileObservedDevice()
            self.refreshState()
        }
    }

    var snapshot: AudioSnapshot {
        stateLock.lock()
        defer { stateLock.unlock() }
        return state
    }

    var level: Double? { snapshot.level }
    var isMuted: Bool { snapshot.isMuted }
    var isBluetooth: Bool { snapshot.isBluetooth }

    private static var defaultDeviceAddress: AudioObjectPropertyAddress {
        audioAddress(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)
    }

    private static var deviceListAddress: AudioObjectPropertyAddress {
        audioAddress(kAudioHardwarePropertyDevices)
    }

    private static var serviceRestartAddress: AudioObjectPropertyAddress {
        audioAddress(kAudioHardwarePropertyServiceRestarted, kAudioObjectPropertyScopeGlobal)
    }

    private static var volumeAddress: AudioObjectPropertyAddress {
        audioAddress(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
    }

    private static var ownedObjectsAddress: AudioObjectPropertyAddress {
        audioAddress(kAudioObjectPropertyOwnedObjects, kAudioObjectPropertyScopeGlobal)
    }

    private static var preferredStereoAddress: AudioObjectPropertyAddress {
        audioAddress(kAudioDevicePropertyPreferredChannelsForStereo, kAudioDevicePropertyScopeOutput)
    }

    private static func sameAddress(_ lhs: AudioObjectPropertyAddress, _ rhs: AudioObjectPropertyAddress) -> Bool {
        lhs.mSelector == rhs.mSelector && lhs.mScope == rhs.mScope && lhs.mElement == rhs.mElement
    }

    private static func volumeScalarAddress(_ element: UInt32) -> AudioObjectPropertyAddress {
        var address = audioAddress(kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyScopeOutput)
        address.mElement = element
        return address
    }

    private static func muteAddress(_ element: UInt32) -> AudioObjectPropertyAddress {
        var address = audioAddress(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)
        address.mElement = element
        return address
    }

    private var currentDevice: AudioObjectID {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = Self.defaultDeviceAddress
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &device) == noErr,
              size == MemoryLayout<AudioObjectID>.size else {
            return AudioObjectID(kAudioObjectUnknown)
        }
        return device
    }

    private static func hasProperty(_ device: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        guard device != kAudioObjectUnknown else { return false }
        var mutable = address
        return AudioObjectHasProperty(device, &mutable)
    }

    private static func preferredStereoElements(_ device: AudioObjectID) -> [UInt32]? {
        var address = audioAddress(kAudioDevicePropertyPreferredChannelsForStereo,
                                   kAudioDevicePropertyScopeOutput)
        var channels = [UInt32](repeating: 0, count: 2)
        var size = UInt32(MemoryLayout<UInt32>.size * channels.count)
        let status = channels.withUnsafeMutableBufferPointer { buffer in
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, buffer.baseAddress!)
        }
        guard status == noErr, size == UInt32(MemoryLayout<UInt32>.size * 2),
              channels[0] != kAudioObjectPropertyElementMain,
              channels[1] != kAudioObjectPropertyElementMain else { return nil }
        return channels
    }

    private static func muteTargetGroups(for device: AudioObjectID) -> [[AudioObjectPropertyAddress]] {
        guard device != kAudioObjectUnknown else { return [] }
        var groups: [[AudioObjectPropertyAddress]] = []
        let main = muteAddress(kAudioObjectPropertyElementMain)
        if hasProperty(device, main) { groups.append([main]) }

        let rawElements = preferredStereoElements(device) ?? [1, 2]
        var seen = Set<UInt32>()
        let uniqueElements = rawElements.filter { seen.insert($0).inserted }
        let stereo = uniqueElements
            .map { muteAddress($0) }
            .filter { hasProperty(device, $0) }
        if !stereo.isEmpty { groups.append(stereo) }
        return groups
    }

    private static func muteTargetElements(for device: AudioObjectID) -> Set<UInt32> {
        Set(muteTargetGroups(for: device).flatMap { $0.map(\.mElement) })
    }

    private static func volumeTargetGroups(for device: AudioObjectID) -> [[AudioObjectPropertyAddress]] {
        guard device != kAudioObjectUnknown else { return [] }
        var groups: [[AudioObjectPropertyAddress]] = []
        if hasProperty(device, volumeAddress) { groups.append([volumeAddress]) }
        let main = volumeScalarAddress(kAudioObjectPropertyElementMain)
        if hasProperty(device, main) { groups.append([main]) }
        let rawElements = preferredStereoElements(device) ?? [1, 2]
        var seen = Set<UInt32>()
        let uniqueElements = rawElements.filter { seen.insert($0).inserted }
        let stereo = uniqueElements.map(volumeScalarAddress).filter { hasProperty(device, $0) }
        if !stereo.isEmpty { groups.append(stereo) }
        return groups
    }

    private static func volumeTargets(for device: AudioObjectID) -> [AudioObjectPropertyAddress] {
        volumeTargetGroups(for: device).flatMap { $0 }
    }

    private static func readFloatProperty(_ device: AudioObjectID,
                                          _ address: AudioObjectPropertyAddress) -> Double? {
        var mutable = address
        var value = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &mutable, 0, nil, &size, &value) == noErr,
              size == MemoryLayout<Float32>.size, value.isFinite else { return nil }
        return Double(min(max(value, 0), 1))
    }

    private func removeDeviceListeners() {
        guard observedDevice != kAudioObjectUnknown else {
            registeredOwnedObjects = false
            registeredPreferredStereo = false
            registeredVolumeAddresses.removeAll()
            registeredMuteElements.removeAll()
            return
        }
        if registeredOwnedObjects {
            var owned = Self.ownedObjectsAddress
            AudioObjectRemovePropertyListenerBlock(observedDevice, &owned, queue, deviceListener)
        }
        if registeredPreferredStereo {
            var preferred = Self.preferredStereoAddress
            AudioObjectRemovePropertyListenerBlock(observedDevice, &preferred, queue, deviceListener)
        }
        for address in registeredVolumeAddresses {
            var mutable = address
            AudioObjectRemovePropertyListenerBlock(observedDevice, &mutable, queue, levelListener)
        }
        for element in registeredMuteElements {
            var mutable = Self.muteAddress(element)
            AudioObjectRemovePropertyListenerBlock(observedDevice, &mutable, queue, levelListener)
        }
        registeredOwnedObjects = false
        registeredPreferredStereo = false
        registeredVolumeAddresses.removeAll()
        registeredMuteElements.removeAll()
    }

    private func reconcileObservedDevice(retryIfUnknown: Bool = false) {
        let device = currentDevice
        if device != observedDevice {
            removeDeviceListeners()
            observedDevice = device
            deviceListenerRetryAttempts = 0
            deviceListenerRetryPending = false
            deviceRetryGeneration += 1
        }
        guard device != kAudioObjectUnknown else {
            if retryIfUnknown {
                scheduleDeviceListenerRetry(for: device, generation: deviceRetryGeneration)
            }
            return
        }

        var hadFailure = false
        if !registeredOwnedObjects {
            var owned = Self.ownedObjectsAddress
            if Self.hasProperty(device, owned) {
                if AudioObjectAddPropertyListenerBlock(device, &owned, queue, deviceListener) == noErr {
                    registeredOwnedObjects = true
                } else {
                    hadFailure = true
                }
            }
        }

        let hasPreferredStereo = Self.hasProperty(device, Self.preferredStereoAddress)
        if hasPreferredStereo && !registeredPreferredStereo {
            var mutable = Self.preferredStereoAddress
            if AudioObjectAddPropertyListenerBlock(device, &mutable, queue, deviceListener) == noErr {
                registeredPreferredStereo = true
            } else {
                hadFailure = true
            }
        } else if !hasPreferredStereo && registeredPreferredStereo {
            var mutable = Self.preferredStereoAddress
            AudioObjectRemovePropertyListenerBlock(device, &mutable, queue, deviceListener)
            registeredPreferredStereo = false
        }

        let desiredVolumeAddresses = Self.volumeTargets(for: device)
        for removed in registeredVolumeAddresses where !desiredVolumeAddresses.contains(where: { Self.sameAddress($0, removed) }) {
            var mutable = removed
            AudioObjectRemovePropertyListenerBlock(device, &mutable, queue, levelListener)
            registeredVolumeAddresses.removeAll { Self.sameAddress($0, removed) }
        }
        for added in desiredVolumeAddresses where !registeredVolumeAddresses.contains(where: { Self.sameAddress($0, added) }) {
            var mutable = added
            if AudioObjectAddPropertyListenerBlock(device, &mutable, queue, levelListener) == noErr {
                registeredVolumeAddresses.append(added)
            } else {
                hadFailure = true
            }
        }

        let desiredElements = Self.muteTargetElements(for: device)
        for removed in registeredMuteElements.subtracting(desiredElements) {
            var mutable = Self.muteAddress(removed)
            AudioObjectRemovePropertyListenerBlock(device, &mutable, queue, levelListener)
            registeredMuteElements.remove(removed)
        }
        for added in desiredElements.subtracting(registeredMuteElements) {
            var mutable = Self.muteAddress(added)
            if AudioObjectAddPropertyListenerBlock(device, &mutable, queue, levelListener) == noErr {
                registeredMuteElements.insert(added)
            } else {
                hadFailure = true
            }
        }

        if hadFailure {
            scheduleDeviceListenerRetry(for: device, generation: deviceRetryGeneration)
        } else {
            deviceRetryGeneration += 1
            deviceListenerRetryAttempts = 0
            deviceListenerRetryPending = false
        }
    }

    private func scheduleDeviceListenerRetry(for device: AudioObjectID, generation: Int) {
        guard !deviceListenerRetryPending, deviceListenerRetryAttempts < 5 else { return }
        let delay = min(4.0, 0.5 * pow(2.0, Double(deviceListenerRetryAttempts)))
        deviceListenerRetryAttempts += 1
        deviceListenerRetryPending = true
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.deviceRetryGeneration == generation,
                  self.observedDevice == device else { return }
            self.deviceListenerRetryPending = false
            self.reconcileObservedDevice(retryIfUnknown: true)
            self.refreshState()
        }
    }

    private func refreshState() {
        let device = currentDevice
        guard device != kAudioObjectUnknown else {
            publish(AudioSnapshot(level: nil, isMuted: false, isBluetooth: false))
            return
        }

        var level: Double?
        for group in Self.volumeTargetGroups(for: device) {
            let values = group.compactMap { Self.readFloatProperty(device, $0) }
            if let maxValue = values.max() {
                level = maxValue
                break
            }
        }

        var muted = false
        for group in Self.muteTargetGroups(for: device) {
            var allReadable = true
            var allMuted = true
            for address in group {
                var mutable = address
                var muteValue = UInt32(0)
                var muteSize = UInt32(MemoryLayout<UInt32>.size)
                let status = AudioObjectGetPropertyData(device, &mutable, 0, nil, &muteSize, &muteValue)
                guard status == noErr, muteSize == MemoryLayout<UInt32>.size else {
                    allReadable = false
                    break
                }
                if muteValue == 0 { allMuted = false }
            }
            if allReadable && allMuted {
                muted = true
                break
            }
        }

        publish(AudioSnapshot(level: level, isMuted: muted, isBluetooth: AudioOutput.isBluetooth(device)))
    }

    private func publish(_ next: AudioSnapshot) {
        stateLock.lock()
        let changed = state != next
        state = next
        stateLock.unlock()
        guard changed else { return }
        DispatchQueue.main.async { [weak self] in self?.notifyChange() }
    }

    private func notifyChange() {
        callbackLock.lock()
        let callback = _onChange
        callbackLock.unlock()
        callback?()
    }
}
