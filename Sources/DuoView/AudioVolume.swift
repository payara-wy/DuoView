import AudioToolbox
import CoreAudio

/// Reads and observes the volume of the default output device.
final class AudioVolume {
    var onChange: (() -> Void)?

    private let system = AudioObjectID(kAudioObjectSystemObject)
    private var observedDevice = AudioObjectID(kAudioObjectUnknown)
    private var defaultDevice = audioAddress(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)
    private var deviceList = audioAddress(kAudioHardwarePropertyDevices)
    private var volume = audioAddress(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
    private var mute = audioAddress(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)

    private lazy var deviceListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.observeCurrentDevice()
        self?.onChange?()
    }
    private lazy var levelListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.onChange?()
    }

    init() {
        AudioObjectAddPropertyListenerBlock(system, &defaultDevice, .main, deviceListener)
        AudioObjectAddPropertyListenerBlock(system, &deviceList, .main, levelListener)
        observeCurrentDevice()
    }

    /// 0...1, or nil when the output has no software volume (some HDMI displays).
    var level: Double? {
        var value = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(currentDevice, &volume, 0, nil, &size, &value) == noErr else { return nil }
        return Double(value)
    }

    var isMuted: Bool {
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(currentDevice, &mute, 0, nil, &size, &value) == noErr else { return false }
        return value != 0
    }

    /// Whether the default output is a Bluetooth device.
    var isBluetooth: Bool { AudioOutput.isBluetooth(currentDevice) }

    private var currentDevice: AudioObjectID {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        AudioObjectGetPropertyData(system, &defaultDevice, 0, nil, &size, &device)
        return device
    }

    private func observeCurrentDevice() {
        let device = currentDevice
        guard device != observedDevice else { return }
        if observedDevice != kAudioObjectUnknown {
            AudioObjectRemovePropertyListenerBlock(observedDevice, &volume, .main, levelListener)
            AudioObjectRemovePropertyListenerBlock(observedDevice, &mute, .main, levelListener)
        }
        observedDevice = device
        guard device != kAudioObjectUnknown else { return }
        AudioObjectAddPropertyListenerBlock(device, &volume, .main, levelListener)
        AudioObjectAddPropertyListenerBlock(device, &mute, .main, levelListener)
    }
}
