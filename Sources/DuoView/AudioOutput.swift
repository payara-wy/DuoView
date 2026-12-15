// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 payara

import CoreAudio

/// A sound output device, used to detect Bluetooth headphones and speakers.
struct AudioOutput: Identifiable, Equatable {
    var id: AudioObjectID

    var isBluetooth: Bool { Self.isBluetooth(id) }

    static func isBluetooth(_ device: AudioObjectID) -> Bool {
        let transport = number(device, kAudioDevicePropertyTransportType) ?? 0
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    static func bluetoothSymbol(forName name: String) -> String {
        let name = name.lowercased()
        if name.contains("airpods max") { return "airpodsmax" }
        if name.contains("airpods pro") { return "airpodspro" }
        if name.contains("airpods") { return "airpods" }
        return "headphones"
    }

    /// Every device macOS accepts as the default output.
    static func all() -> [AudioOutput] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var devices = audioAddress(kAudioHardwarePropertyDevices)
        var size = UInt32(0)
        let idSize = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyDataSize(system, &devices, 0, nil, &size) == noErr,
              size >= idSize, size % idSize == 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / Int(idSize))
        let result = ids.withUnsafeMutableBufferPointer { buffer in
            AudioObjectGetPropertyData(system, &devices, 0, nil, &size, buffer.baseAddress!)
        }
        guard result == noErr, size % idSize == 0 else { return [] }
        return ids.prefix(Int(size) / Int(idSize)).compactMap { id in
            guard number(id, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeOutput) == 1,
                  number(id, kAudioDevicePropertyIsHidden) != 1 else { return nil }
            return AudioOutput(id: id)
        }
    }

    static func uid(of device: AudioObjectID) -> String? {
        var property = audioAddress(kAudioDevicePropertyDeviceUID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &property, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value?.takeRetainedValue() as String?
    }

    static func name(of device: AudioObjectID) -> String {
        var property = audioAddress(kAudioObjectPropertyName)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &property, 0, nil, &size, &value) == noErr else { return "" }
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
