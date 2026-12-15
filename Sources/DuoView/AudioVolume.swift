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
    var onChange: (() -> Void)?

    private let system = AudioObjectID(kAudioObjectSystemObject)
    private let queue = DispatchQueue(label: "DuoView.AudioVolume", qos: .utility)
    private let stateLock = NSLock()
    private var state = AudioSnapshot(level: nil, isMuted: false, isBluetooth: false)
    private var observedDevice = AudioObjectID(kAudioObjectUnknown)
    private var registeredVolume = false
    private var registeredOwnedObjects = false
    private var registeredPreferredStereo = false
    private var registeredMuteElements: Set<UInt32> = []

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
            self.reconcileObservedDevice()
            self.refreshState()
        }
    }

    init() {
        var defaultDevice = Self.defaultDeviceAddress
        var deviceList = Self.deviceListAddress
        var restarted = Self.serviceRestartAddress
        AudioObjectAddPropertyListenerBlock(system, &defaultDevice, queue, deviceListener)
        AudioObjectAddPropertyListenerBlock(system, &deviceList, queue, deviceListener)
        AudioObjectAddPropertyListenerBlock(system, &restarted, queue, serviceRestartListener)
        queue.async { [weak self] in
            guard let self else { return }
            self.reconcileObservedDevice()
            self.refreshState()
        }
    }

    deinit {
        var defaultDevice = Self.defaultDeviceAddress
        var deviceList = Self.deviceListAddress
        var restarted = Self.serviceRestartAddress
        AudioObjectRemovePropertyListenerBlock(system, &defaultDevice, queue, deviceListener)
        AudioObjectRemovePropertyListenerBlock(system, &deviceList, queue, deviceListener)
        AudioObjectRemovePropertyListenerBlock(system, &restarted, queue, serviceRestartListener)
        removeDeviceListeners()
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

    private static func muteAddress(_ element: UInt32) -> AudioObjectPropertyAddress {
        var address = audioAddress(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)
        address.mElement = element
        return address
    }

    private var currentDevice: AudioObjectID {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = Self.defaultDeviceAddress
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &device) == noErr else {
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

    private static func muteTargets(for device: AudioObjectID) -> [AudioObjectPropertyAddress] {
        guard device != kAudioObjectUnknown else { return [] }
        let main = muteAddress(kAudioObjectPropertyElementMain)
        if hasProperty(device, main) { return [main] }

        let rawElements = preferredStereoElements(device) ?? [1, 2]
        var seen = Set<UInt32>()
        let uniqueElements = rawElements.filter { seen.insert($0).inserted }
        return uniqueElements
            .map { muteAddress($0) }
            .filter { hasProperty(device, $0) }
    }

    private func removeDeviceListeners() {
        guard observedDevice != kAudioObjectUnknown else {
            registeredOwnedObjects = false
            registeredPreferredStereo = false
            registeredVolume = false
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
        if registeredVolume {
            var volume = Self.volumeAddress
            AudioObjectRemovePropertyListenerBlock(observedDevice, &volume, queue, levelListener)
        }
        for element in registeredMuteElements {
            var mutable = Self.muteAddress(element)
            AudioObjectRemovePropertyListenerBlock(observedDevice, &mutable, queue, levelListener)
        }
        registeredOwnedObjects = false
        registeredPreferredStereo = false
        registeredVolume = false
        registeredMuteElements.removeAll()
    }

    private func reconcileObservedDevice() {
        let device = currentDevice
        if device != observedDevice {
            removeDeviceListeners()
            observedDevice = device
        }
        guard device != kAudioObjectUnknown else { return }

        if !registeredOwnedObjects {
            var owned = Self.ownedObjectsAddress
            if Self.hasProperty(device, owned),
               AudioObjectAddPropertyListenerBlock(device, &owned, queue, deviceListener) == noErr {
                registeredOwnedObjects = true
            }
        }

        let hasPreferredStereo = Self.hasProperty(device, Self.preferredStereoAddress)
        if hasPreferredStereo && !registeredPreferredStereo {
            var mutable = Self.preferredStereoAddress
            if AudioObjectAddPropertyListenerBlock(device, &mutable, queue, deviceListener) == noErr {
                registeredPreferredStereo = true
            }
        } else if !hasPreferredStereo && registeredPreferredStereo {
            var mutable = Self.preferredStereoAddress
            AudioObjectRemovePropertyListenerBlock(device, &mutable, queue, deviceListener)
            registeredPreferredStereo = false
        }

        let hasVolume = Self.hasProperty(device, Self.volumeAddress)
        if hasVolume && !registeredVolume {
            var mutable = Self.volumeAddress
            if AudioObjectAddPropertyListenerBlock(device, &mutable, queue, levelListener) == noErr {
                registeredVolume = true
            }
        } else if !hasVolume && registeredVolume {
            var mutable = Self.volumeAddress
            AudioObjectRemovePropertyListenerBlock(device, &mutable, queue, levelListener)
            registeredVolume = false
        }

        let desiredElements = Set(Self.muteTargets(for: device).map { $0.mElement })
        for removed in registeredMuteElements.subtracting(desiredElements) {
            var mutable = Self.muteAddress(removed)
            AudioObjectRemovePropertyListenerBlock(device, &mutable, queue, levelListener)
            registeredMuteElements.remove(removed)
        }
        for added in desiredElements.subtracting(registeredMuteElements) {
            var mutable = Self.muteAddress(added)
            if AudioObjectAddPropertyListenerBlock(device, &mutable, queue, levelListener) == noErr {
                registeredMuteElements.insert(added)
            }
        }
    }

    private func refreshState() {
        let device = currentDevice
        guard device != kAudioObjectUnknown else {
            publish(AudioSnapshot(level: nil, isMuted: false, isBluetooth: false))
            return
        }

        var level: Double?
        var value = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        var volume = Self.volumeAddress
        if AudioObjectGetPropertyData(device, &volume, 0, nil, &size, &value) == noErr,
           size == MemoryLayout<Float32>.size, value.isFinite {
            level = Double(min(max(value, 0), 1))
        }

        var muted = false
        let targets = Self.muteTargets(for: device)
        if !targets.isEmpty {
            muted = true
            for address in targets {
                var mutable = address
                var muteValue = UInt32(0)
                var muteSize = UInt32(MemoryLayout<UInt32>.size)
                let status = AudioObjectGetPropertyData(device, &mutable, 0, nil, &muteSize, &muteValue)
                if status != noErr || muteSize != MemoryLayout<UInt32>.size || muteValue == 0 {
                    muted = false
                    break
                }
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
        DispatchQueue.main.async { [weak self] in self?.onChange?() }
    }
}
