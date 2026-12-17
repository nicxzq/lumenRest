import Foundation
import AppKit
import CoreGraphics
import CoreAudio
import CoreMediaIO
import QuartzCore
import Darwin
import LumenCore

// MARK: - Helpers

func currentPhysFootprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
    let kr = withUnsafeMutablePointer(to: &info) { ptr -> kern_return_t in
        ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
        }
    }
    guard kr == KERN_SUCCESS else { return -1.0 }
    return Double(info.phys_footprint) / (1024.0 * 1024.0)
}

struct LUTSample {
    let err: CGError
    let sampleCount: UInt32
    let rLast: CGGammaValue
    let gLast: CGGammaValue
    let bLast: CGGammaValue
}

func readMainDisplayLUT() -> LUTSample {
    let displayID = CGMainDisplayID()
    var r = [CGGammaValue](repeating: 0, count: 256)
    var g = [CGGammaValue](repeating: 0, count: 256)
    var b = [CGGammaValue](repeating: 0, count: 256)
    var sampleCount: UInt32 = 0
    let err = CGGetDisplayTransferByTable(displayID, 256, &r, &g, &b, &sampleCount)
    let idx = max(0, Int(sampleCount) - 1)
    return LUTSample(err: err, sampleCount: sampleCount, rLast: r[idx], gLast: g[idx], bLast: b[idx])
}

func applyWarmLUT(kelvin: Int, brightness: Double) -> CGError {
    let displayID = CGMainDisplayID()
    let rgb = EyeShieldModel.kelvinToRGB(kelvin: kelvin)
    let count = 256
    var r = [CGGammaValue](repeating: 0, count: count)
    var g = [CGGammaValue](repeating: 0, count: count)
    var b = [CGGammaValue](repeating: 0, count: count)
    for i in 0..<count {
        let t = Double(i) / Double(count - 1)
        r[i] = CGGammaValue(t * rgb.r * brightness)
        g[i] = CGGammaValue(t * rgb.g * brightness)
        b[i] = CGGammaValue(t * rgb.b * brightness)
    }
    return CGSetDisplayTransferByTable(displayID, UInt32(count), r, g, b)
}

func formatLUT(_ s: LUTSample) -> String {
    String(
        format: "err=%d samples=%u RGB_last=(%.4f, %.4f, %.4f)",
        s.err.rawValue, s.sampleCount, s.rLast, s.gLast, s.bLast
    )
}

// MARK: - Subcommand 1: Gamma Child (waits for SIGKILL)

func runGammaChild() {
    let err = applyWarmLUT(kelvin: 2700, brightness: 0.85)
    let readback = readMainDisplayLUT()
    print("CHILD_LUT_APPLIED setErr=\(err.rawValue) \(formatLUT(readback))")
    fflush(stdout)
    // Stay alive until parent kills us with SIGKILL.
    while true {
        sleep(1)
    }
}

// MARK: - Subcommand 2: Gamma kill -9 & Restore Verification

func runGammaTest() {
    defer {
        CGDisplayRestoreColorSyncSettings()
    }

    print("=== Spike 1: CGSetDisplayTransferByTable + kill -9 + CGDisplayRestoreColorSyncSettings ===")
    let baseline = readMainDisplayLUT()
    print("[1/5] Baseline LUT: \(formatLUT(baseline))")

    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    proc.arguments = ["--gamma-child"]
    let pipe = Pipe()
    proc.standardOutput = pipe
    proc.standardError = pipe

    do {
        try proc.run()
    } catch {
        print("[ERROR] Failed to launch gamma child: \(error)")
        exit(1)
    }

    // Wait for CHILD_LUT_APPLIED line
    let handle = pipe.fileHandleForReading
    var buffer = Data()
    while true {
        let chunk = handle.availableData
        if chunk.isEmpty { break }
        buffer.append(chunk)
        if let str = String(data: buffer, encoding: .utf8), str.contains("CHILD_LUT_APPLIED") {
            print("[2/5] Child reported: \(str.trimmingCharacters(in: .whitespacesAndNewlines))")
            break
        }
    }

    let whileAlive = readMainDisplayLUT()
    print("[3/5] Parent readback while child alive: \(formatLUT(whileAlive))")

    // Force-kill child with SIGKILL (kill -9)
    let pid = proc.processIdentifier
    kill(pid, SIGKILL)
    proc.waitUntilExit()
    print("[4/5] Sent SIGKILL to child pid=\(pid), terminationStatus=\(proc.terminationStatus), reason=\(proc.terminationReason.rawValue)")

    // Wait 1.5s to observe whether macOS 12.7.6 auto-restores Gamma after SIGKILL
    Thread.sleep(forTimeInterval: 1.5)
    let afterKill = readMainDisplayLUT()
    print("[4b/5] Readback 1.5s after kill -9: \(formatLUT(afterKill))")

    let autoRestored = abs(afterKill.bLast - baseline.bLast) < 0.05 && abs(afterKill.rLast - baseline.rLast) < 0.05
    print("       -> Auto-restored by macOS after kill -9? \(autoRestored ? "YES" : "NO (warm LUT persisted)")")

    // Unconditionally restore ColorSync settings and verify
    CGDisplayRestoreColorSyncSettings()
    Thread.sleep(forTimeInterval: 0.25)
    let afterRestore = readMainDisplayLUT()
    print("[5/5] Readback after CGDisplayRestoreColorSyncSettings(): \(formatLUT(afterRestore))")
    let restoredOK = abs(afterRestore.bLast - baseline.bLast) < 0.02 && abs(afterRestore.rLast - baseline.rLast) < 0.02
    print("       -> Restored to baseline? \(restoredOK ? "YES" : "NO")")
}

// MARK: - Subcommand 3: Sensors + NSVisualEffectView / NSPanel + Memory Footprint Baseline

func checkCoreAudioMicrophones() -> (inputDeviceCount: Int, anyRunning: Bool) {
    var propAddr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    var dataSize: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &propAddr, 0, nil, &dataSize) == noErr,
          dataSize > 0 else {
        return (0, false)
    }
    let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
    var devices = [AudioDeviceID](repeating: 0, count: count)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &propAddr, 0, nil, &dataSize, &devices) == noErr else {
        return (0, false)
    }

    var inputCount = 0
    var anyRunning = false
    for dev in devices {
        var streamAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var streamSize: UInt32 = 0
        if AudioObjectGetPropertyDataSize(dev, &streamAddr, 0, nil, &streamSize) == noErr, streamSize > 0 {
            inputCount += 1
            var runAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var isRunning: UInt32 = 0
            var runSize = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(dev, &runAddr, 0, nil, &runSize, &isRunning) == noErr, isRunning != 0 {
                anyRunning = true
            }
        }
    }
    return (inputCount, anyRunning)
}

func checkCoreMediaIOCameras() -> (cameraCount: Int, anyRunning: Bool) {
    var propAddr = CMIOObjectPropertyAddress(
        mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
        mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
        mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
    )
    var dataSize: UInt32 = 0
    var dataUsed: UInt32 = 0
    guard CMIOObjectGetPropertyDataSize(CMIOObjectID(kCMIOObjectSystemObject), &propAddr, 0, nil, &dataSize) == noErr,
          dataSize > 0 else {
        return (0, false)
    }
    let count = Int(dataSize) / MemoryLayout<CMIODeviceID>.size
    var devices = [CMIODeviceID](repeating: 0, count: count)
    guard CMIOObjectGetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &propAddr, 0, nil, dataSize, &dataUsed, &devices) == noErr else {
        return (0, false)
    }

    var anyRunning = false
    for dev in devices {
        var runAddr = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var isRunning: UInt32 = 0
        var runUsed: UInt32 = 0
        let status = CMIOObjectGetPropertyData(dev, &runAddr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &runUsed, &isRunning)
        if status == noErr && isRunning != 0 {
            anyRunning = true
        }
    }
    return (devices.count, anyRunning)
}

func runSensorsAndUI() {
    print("=== Spike 2: Idle Sensor, CoreAudio/CoreMediaIO, NSPanel + NSVisualEffectView Footprint ===")
    let memStart = currentPhysFootprintMB()
    print(String(format: "[Memory] Process start phys_footprint: %.2f MB", memStart))

    // 1. CGEventSource idle seconds
    let idleSec = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    print(String(format: "[Sensor] CGEventSource.secondsSinceLastEventType: %.3f s", idleSec))

    // 2. CoreAudio & CoreMediaIO
    let mic = checkCoreAudioMicrophones()
    print("[Sensor] CoreAudio input devices: \(mic.inputDeviceCount), anyRunning=\(mic.anyRunning)")

    let cam = checkCoreMediaIOCameras()
    print("[Sensor] CoreMediaIO camera devices: \(cam.cameraCount), anyRunning=\(cam.anyRunning)")

    // 3. AppKit NSApplication + NSPanel(.screenSaver, [.canJoinAllSpaces, .fullScreenAuxiliary]) + NSVisualEffectView(.fullScreenUI, .behindWindow)
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let memAfterApp = currentPhysFootprintMB()
    print(String(format: "[Memory] After NSApplication.shared(.accessory): %.2f MB", memAfterApp))

    let screenFrame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    autoreleasepool {
        let panel = NSPanel(
            contentRect: screenFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.alphaValue = 0.01 // Keep non-intrusive while exercising real WindowServer backing store

        let effectView = NSVisualEffectView(frame: NSRect(origin: .zero, size: screenFrame.size))
        effectView.material = .fullScreenUI
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true

        let gradient = CAGradientLayer()
        gradient.frame = effectView.bounds
        gradient.colors = [
            NSColor(calibratedRed: 0.12, green: 0.22, blue: 0.38, alpha: 0.35).cgColor,
            NSColor(calibratedRed: 0.08, green: 0.14, blue: 0.26, alpha: 0.55).cgColor
        ]
        effectView.layer?.addSublayer(gradient)
        panel.contentView = effectView

        panel.orderFrontRegardless()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))

        let memPeak = currentPhysFootprintMB()
        print(String(format: "[UI] NSPanel created: level=%d (screenSaver=%d), material=fullScreenUI, blendingMode=behindWindow, frame=%.0fx%.0f",
                     panel.level.rawValue, NSWindow.Level.screenSaver.rawValue, screenFrame.width, screenFrame.height))
        print(String(format: "[Memory] With active fullscreen NSPanel + NSVisualEffectView: %.2f MB", memPeak))

        panel.orderOut(nil)
        panel.contentView = nil
    }

    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
    let memAfterRelease = currentPhysFootprintMB()
    print(String(format: "[Memory] After releasing NSPanel: %.2f MB", memAfterRelease))
}

// MARK: - Main Entry

let args = Array(CommandLine.arguments.dropFirst())
if args.contains("--gamma-child") {
    runGammaChild()
} else if args.contains("--gamma-test") {
    runGammaTest()
} else if args.contains("--sensors-and-ui") {
    runSensorsAndUI()
} else {
    runGammaTest()
    print("")
    runSensorsAndUI()
}
