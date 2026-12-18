import Foundation
import ObjectiveC
import Darwin

/// Best-effort CoreBrightness integration. Use on the main thread.
public final class NightShiftMonitor {
    private static let framework: UnsafeMutableRawPointer? = dlopen(
        "/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY | RTLD_LOCAL
    )
    private lazy var client: NSObject? = {
        guard Self.framework != nil,
              let type = NSClassFromString("CBBlueLightClient") as? NSObject.Type else { return nil }
        return type.init()
    }()

    public init() {}

    /// False if the driver reports inactive or the private API is unavailable.
    public var isNightShiftActive: Bool { nightShiftActive ?? false }

    /// Nil indicates that the status could not be read safely.
    public var nightShiftActive: Bool? {
        let selector = NSSelectorFromString("getBlueLightStatus:")
        guard let client = client, let method = booleanMethod(on: client, selector: selector),
              let argument = method_copyArgumentType(method, 2) else { return nil }
        defer { free(argument) }
        // Accept only the known layout, including the optional trailing availability flag.
        let layout = String(cString: argument).replacingOccurrences(
            of: #"\{[^{}=]*="#, with: "{", options: .regularExpression
        )
        guard layout.range(
            of: #"^\^\{[cB]{3}i\{\{ii\}\{ii\}\}[QL][cB]?\}$"#, options: .regularExpression
        ) != nil else { return nil }

        typealias GetStatus = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer) -> ObjCBool
        let getStatus = unsafeBitCast(method_getImplementation(method), to: GetStatus.self)
        var status = [UInt64](repeating: 0, count: 8)
        return status.withUnsafeMutableBytes { buffer in
            guard let address = buffer.baseAddress, getStatus(client, selector, address).boolValue else { return nil }
            // Reverse-engineered layout: byte 0 is effective active state; byte 1 is enabled.
            guard buffer[0] <= 1, buffer[1] <= 1 else { return nil }
            return buffer[0] != 0
        }
    }

    /// Call only from a user action. Returns false if the private API is unavailable or rejects the change.
    @discardableResult
    public func setNightShiftEnabled(_ enabled: Bool) -> Bool {
        let selector = NSSelectorFromString("setEnabled:")
        guard let client = client, let method = booleanMethod(on: client, selector: selector),
              let argument = method_copyArgumentType(method, 2) else { return false }
        defer { free(argument) }
        guard ["c", "B"].contains(String(cString: argument)) else { return false }
        typealias SetEnabled = @convention(c) (AnyObject, Selector, ObjCBool) -> ObjCBool
        let setEnabled = unsafeBitCast(method_getImplementation(method), to: SetEnabled.self)
        return setEnabled(client, selector, ObjCBool(enabled)).boolValue
    }

    private func booleanMethod(on client: NSObject, selector: Selector) -> Method? {
        guard let method = class_getInstanceMethod(type(of: client), selector),
              method_getNumberOfArguments(method) == 3 else { return nil }
        let result = method_copyReturnType(method)
        defer { free(result) }
        return ["c", "B"].contains(String(cString: result)) ? method : nil
    }
}
