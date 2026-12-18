import CoreAudio
import CoreMediaIO
import Foundation

/// Detects occupied input hardware without opening an audio or video stream.
/// Run monitoring and its callbacks on the main thread.
public final class MeetingSensor {
    public var onChange: ((Bool) -> Void)?
    public private(set) var lastSample: Bool?

    private var timer: Timer?

    public init() {}
    deinit { stopMonitoring() }

    public func startMonitoring() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.sample() }
        timer.tolerance = 0.2
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        sample()
    }

    public func stopMonitoring() {
        timer?.invalidate()
        timer = nil
        lastSample = nil
    }

    public func isInMeeting() -> Bool { isMicrophoneInUse() || isCameraInUse() }

    private func sample() {
        let occupied = isInMeeting()
        guard lastSample != occupied else { return }
        lastSample = occupied
        onChange?(occupied)
    }

    private func isMicrophoneInUse() -> Bool {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var devicesAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &devicesAddress, 0, nil, &size) == noErr,
              size > 0, size % UInt32(MemoryLayout<AudioDeviceID>.stride) == 0 else { return false }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.stride)
        guard !devices.isEmpty,
              AudioObjectGetPropertyData(system, &devicesAddress, 0, nil, &size, &devices) == noErr else { return false }
        return devices.prefix(Int(size) / MemoryLayout<AudioDeviceID>.stride).contains { id in
            var streams = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr,
                  streamSize >= MemoryLayout<AudioStreamID>.stride else { return false }

            var running = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere, mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var value: UInt32 = 0
            var valueSize = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(id, &running, 0, nil, &valueSize, &value) == noErr && value != 0
        }
    }

    private func isCameraInUse() -> Bool {
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var devicesAddress = CMIOObjectPropertyAddress(
            mSelector: UInt32(kCMIOHardwarePropertyDevices), mScope: UInt32(kCMIOObjectPropertyScopeGlobal),
            mElement: UInt32(kCMIOObjectPropertyElementMain)
        )
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &devicesAddress, 0, nil, &size) == noErr,
              size > 0, size % UInt32(MemoryLayout<CMIODeviceID>.stride) == 0 else { return false }
        var devices = [CMIODeviceID](repeating: 0, count: Int(size) / MemoryLayout<CMIODeviceID>.stride)
        var used: UInt32 = 0
        guard !devices.isEmpty,
              CMIOObjectGetPropertyData(system, &devicesAddress, 0, nil, size, &used, &devices) == noErr else { return false }
        return devices.prefix(Int(used) / MemoryLayout<CMIODeviceID>.stride).contains { id in
            var streams = CMIOObjectPropertyAddress(
                mSelector: UInt32(kCMIODevicePropertyStreams), mScope: UInt32(kCMIODevicePropertyScopeInput),
                mElement: UInt32(kCMIOObjectPropertyElementMain)
            )
            var streamSize: UInt32 = 0
            guard CMIOObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr,
                  streamSize >= MemoryLayout<CMIOStreamID>.stride else { return false }
            var running = CMIOObjectPropertyAddress(
                mSelector: UInt32(kCMIODevicePropertyDeviceIsRunningSomewhere), mScope: UInt32(kCMIOObjectPropertyScopeGlobal),
                mElement: UInt32(kCMIOObjectPropertyElementMain)
            )
            var value: UInt32 = 0
            var valueSize: UInt32 = 0
            return CMIOObjectGetPropertyData(id, &running, 0, nil, UInt32(MemoryLayout<UInt32>.size), &valueSize, &value) == noErr
                && value != 0
        }
    }
}
