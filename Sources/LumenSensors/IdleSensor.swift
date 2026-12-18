import CoreGraphics

public struct IdleSensor {
    public init() {}

    public var idleSeconds: Double {
        let anyEvent = CGEventType(rawValue: UInt32.max)!
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyEvent)
    }

    public var secondsSinceLastKeystroke: Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
    }
}
