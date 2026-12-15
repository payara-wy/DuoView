// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 payara

import CoreAudio

/// A sound output device, used to detect Bluetooth headphones and speakers.
struct AudioOutput: Identifiable, Equatable {
    var id: AudioObjectID

    var isBluetooth: Bool { Self.isBluetooth(id) }

    static func transportType(of device: AudioObjectID) -> UInt32? {
        number(device, kAudioDevicePropertyTransportType)
    }

    static func isBluetooth(_ device: AudioObjectID) -> Bool {
        let transport = transportType(of: device) ?? 0
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    static func bluetoothSymbol(forName name: String) -> String {
        let name = name.lowercased()
        if name.contains("airpods max") { return "airpodsmax" }
        if name.contains("airpods pro") { return "airpodspro" }
        if name.contains("airpods") { return "airpods" }
        return "headphones"
    }

    /// Every audio device currently reported by CoreAudio. Returns nil when CoreAudio
    /// could not be queried, distinguishing that from a valid empty device list.
    static func allDeviceIDs() -> [AudioObjectID]? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var devices = audioAddress(kAudioHardwarePropertyDevices)
        let idSize = UInt32(MemoryLayout<AudioObjectID>.size)

        for _ in 0..<3 {
            var size = UInt32(0)
            guard AudioObjectGetPropertyDataSize(system, &devices, 0, nil, &size) == noErr,
                  size % idSize == 0 else { return nil }
            guard size >= idSize else { return [] }
            let capacity = size
            var ids = [AudioObjectID](repeating: 0, count: Int(capacity / idSize))
            let result = ids.withUnsafeMutableBufferPointer { buffer in
                AudioObjectGetPropertyData(system, &devices, 0, nil, &size, buffer.baseAddress!)
            }
            guard result == noErr, size % idSize == 0 else { return nil }

            var checkSize = UInt32(0)
            if size == capacity,
               AudioObjectGetPropertyDataSize(system, &devices, 0, nil, &checkSize) == noErr,
               checkSize > capacity {
                continue
            }

            return Array(ids.prefix(Int(size / idSize)))
        }
        return nil
    }

    static func canBeDefaultOutput(_ device: AudioObjectID) -> Bool? {
        guard let value = number(device, kAudioDevicePropertyDeviceCanBeDefaultDevice,
                                 kAudioObjectPropertyScopeOutput) else { return nil }
        return value == 1
    }

    static func isHiddenOutput(_ device: AudioObjectID) -> Bool? {
        guard let value = number(device, kAudioDevicePropertyIsHidden) else { return nil }
        return value == 1
    }

    /// Every device macOS accepts as the default output. Returns nil when CoreAudio
    /// could not be queried, distinguishing that from a valid empty device list.
    static func all() -> [AudioOutput]? {
        guard let ids = allDeviceIDs() else { return nil }
        return ids.compactMap { id in
            guard canBeDefaultOutput(id) == true,
                  isHiddenOutput(id) != true else { return nil }
            return AudioOutput(id: id)
        }
    }

    static func uid(of device: AudioObjectID) -> String? {
        var property = audioAddress(kAudioDevicePropertyDeviceUID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &property, 0, nil, &size, &value) == noErr,
              size == MemoryLayout<Unmanaged<CFString>?>.size else {
            return nil
        }
        return value?.takeRetainedValue() as String?
    }

    static func name(of device: AudioObjectID) -> String {
        var property = audioAddress(kAudioObjectPropertyName)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &property, 0, nil, &size, &value) == noErr,
              size == MemoryLayout<Unmanaged<CFString>?>.size else { return "" }
        return value?.takeRetainedValue() as String? ?? ""
    }

    private static func number(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector,
                               _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var property = audioAddress(selector, scope)
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &property, 0, nil, &size, &value) == noErr,
              size == MemoryLayout<UInt32>.size else { return nil }
        return value
    }
}

func audioAddress(_ selector: AudioObjectPropertySelector,
                  _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}
