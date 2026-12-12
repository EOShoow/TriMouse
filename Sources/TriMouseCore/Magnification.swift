import AppKit
import CoreGraphics

@MainActor
enum Magnification {
    // CGEvent 公共接口没有命名这些手势字段。每次在内存中验证 AppKit 解析结果，
    // 系统版本不兼容时不给目标应用发送无法识别的事件。
    static func event(_ amount: Double, phase: CGGesturePhase, at point: CGPoint, to pid: pid_t) -> CGEvent? {
        let expected: NSEvent.Phase
        switch phase {
        case .began: expected = .began
        case .changed: expected = .changed
        case .ended: expected = .ended
        case .cancelled: expected = .cancelled
        default: return nil
        }
        guard pid > 0, amount > -1, Float(amount).isFinite, point.x.isFinite, point.y.isFinite,
              let gesture = CGEventType(rawValue: UInt32(NSEvent.EventType.gesture.rawValue)),
              let subtype = CGEventField(rawValue: 110), let increment = CGEventField(rawValue: 113),
              let stage = CGEventField(rawValue: 132), let event = CGEvent(source: nil) else { return nil }
        event.type = gesture
        event.location = point
        event.flags = []
        event.setIntegerValueField(subtype, value: 8)
        event.setDoubleValueField(increment, value: amount)
        event.setIntegerValueField(stage, value: Int64(phase.rawValue))
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid))
        event.setIntegerValueField(.eventSourceUserData, value: EventOutput.marker)

        guard let decoded = NSEvent(cgEvent: event), decoded.type == .magnify,
              decoded.phase == expected, Float(decoded.magnification) == Float(amount) else { return nil }
        return event
    }

    // 为单次缩放完整构造三个阶段后再依次投递，避免构造中途失败留下悬空的手势。
    static func sequence(_ amount: Double, at point: CGPoint, to pid: pid_t) -> [CGEvent]? {
        guard amount != 0,
              let begin = event(0, phase: .began, at: point, to: pid),
              let update = event(amount, phase: .changed, at: point, to: pid),
              let end = event(0, phase: .ended, at: point, to: pid) else { return nil }
        return [begin, update, end]
    }

    // 直接投递给进程时 AppKit 收到的 windowNumber 为 0，目标 NSView 收不到捏合。
    // 先核对指针落点所属进程，再经 WindowServer 解析目标窗口。目标已换则丢弃。
    static func owns(_ point: CGPoint, pid: pid_t) -> Bool {
        WindowLookup.visibleWindows().first(where: { $0.0.contains(point) })?.1 == pid
    }

    @discardableResult
    static func post(_ amount: Double, at point: CGPoint, to pid: pid_t) -> Bool {
        guard let events = sequence(amount, at: point, to: pid), owns(point, pid: pid) else { return false }
        for event in events { event.post(tap: .cgSessionEventTap) }
        return true
    }

    @discardableResult
    static func post(_ amount: Double, phase: CGGesturePhase, at point: CGPoint, to pid: pid_t) -> Bool {
        guard let event = event(amount, phase: phase, at: point, to: pid), owns(point, pid: pid) else { return false }
        event.post(tap: .cgSessionEventTap)
        return true
    }
}
