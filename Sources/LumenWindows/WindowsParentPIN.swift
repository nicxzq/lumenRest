import LumenCore
import LumenWindowsSystem
import WinSDK

/// Local app-level authentication. The modal dialog runs on the tray message thread.
final class WindowsParentPIN {
    private var failures = 0
    private var retryAfter = -Double.infinity
    private(set) var prompting = false

    enum Result {
        case approved, cancelled, wrongPIN, coolingDown
    }

    func authenticate(_ config: ParentLockConfig, owner: HWND, chinese: Bool,
                      now: () -> Double) -> Result {
        guard !prompting else { return .cancelled }
        guard now() >= retryAfter else { return .coolingDown }
        prompting = true
        defer { prompting = false }
        var output = [WCHAR](repeating: 0, count: 9)
        let submitted = output.withUnsafeMutableBufferPointer { output in
            wide(chinese ? "家长 PIN" : "Parent PIN") { title in
                wide(chinese ? "请输入家长 PIN 以继续。" : "Enter the parent PIN to continue.") { prompt in
                    lumen_windows_prompt_pin(UnsafeMutableRawPointer(owner), title, prompt, output.baseAddress, chinese)
                }
            }
        }
        guard submitted else { return .cancelled }
        let approved = config.verifyPin(String(decoding: output.prefix { $0 != 0 }, as: UTF16.self))
        if approved {
            failures = 0
            return .approved
        }
        failures += 1
        if failures >= 3 {
            failures = 0
            retryAfter = now() + 30
            return .coolingDown
        }
        return .wrongPIN
    }

    func cancel() {
        if prompting { lumen_windows_cancel_pin() }
    }
}
