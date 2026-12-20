import Dispatch
import Foundation
import LumenWindowsAudio

final class WindowsMeetingSensor: @unchecked Sendable {
    private let lock = NSLock()
    private var nextSample = -Double.infinity
    private var sampling = false
    private var active = false

    func isMeetingCaptureActive(at now: Double) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if !sampling && now >= nextSample {
            sampling = true
            nextSample = now + 2
            DispatchQueue.global(qos: .utility).async { [self] in
                let result = lumen_windows_capture_is_active() || lumen_windows_camera_is_active()
                lock.lock()
                active = result
                sampling = false
                lock.unlock()
            }
        }
        return active
    }
}
