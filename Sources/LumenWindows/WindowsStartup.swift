import Foundation
import WinSDK

enum WindowsStartup {
    private static let key = "Software\\Microsoft\\Windows\\CurrentVersion\\Run"
    private static let name = "LumenRest"
    private static let currentUser = HKEY(bitPattern: Int(Int32(bitPattern: 0x80000001)))

    static var isEnabled: Bool {
        guard let expected = command else { return false }
        var buffer = [WCHAR](repeating: 0, count: 32_768)
        var size = DWORD(buffer.count * MemoryLayout<WCHAR>.stride)
        let result = wide(key) { subkey in
            wide(name) { name in
                buffer.withUnsafeMutableBytes {
                    RegGetValueW(currentUser, subkey, name, DWORD(RRF_RT_REG_SZ), nil, $0.baseAddress, &size)
                }
            }
        }
        return result == ERROR_SUCCESS &&
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF16.self)
                .caseInsensitiveCompare(expected) == .orderedSame
    }

    static func setEnabled(_ enabled: Bool) -> Bool {
        if !enabled {
            let result = wide(key) { subkey in
                wide(name) { RegDeleteKeyValueW(currentUser, subkey, $0) }
            }
            return result == ERROR_SUCCESS || result == ERROR_FILE_NOT_FOUND
        }
        guard let command = command else { return false }
        let value = Array(command.utf16) + [0]
        let result = wide(key) { subkey in
            wide(name) { name in
                value.withUnsafeBytes {
                    RegSetKeyValueW(currentUser, subkey, name, DWORD(REG_SZ), $0.baseAddress, DWORD($0.count))
                }
            }
        }
        return result == ERROR_SUCCESS
    }

    private static var command: String? {
        var buffer = [WCHAR](repeating: 0, count: 32_768)
        let count = buffer.withUnsafeMutableBufferPointer {
            GetModuleFileNameW(nil, $0.baseAddress, DWORD($0.count))
        }
        guard count > 0, Int(count) < buffer.count else { return nil }
        let executable = String(decoding: buffer.prefix(Int(count)), as: UTF16.self)
        return "\"\(executable)\""
    }
}
