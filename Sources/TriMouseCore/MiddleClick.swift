import AppKit

public struct MiddleClickSettings: Codable, Equatable, Sendable {
    public var enabled = false
    public var fingers = 3
    public var tapToClick = true
    public var ignoredAppBundles: [String] = []
    public init() {}
}

// 内置触控板一次只处理一组接触。以落下第一指计时，最后一指离开才发轻点。
// 滑动、滚动、额外手指、按键或中途离开应用均不能在抬手时补发一次中键。
@MainActor
final class MiddleClick {
    private struct Contact {
        var device: UInt64
        var start: TimeInterval
        var last: TimeInterval
        var count = 0
        var initial: [CGPoint] = []
        var lifting = false
        var cancelled = false
        var pid: pid_t?
    }
    private var contact: Contact?
    private var held: CGMouseButton?
    var front: @MainActor () -> (pid_t?, String?) = {
        let app = NSWorkspace.shared.frontmostApplication
        return (app?.processIdentifier, app?.bundleIdentifier)
    }
    var pointer: @MainActor () -> CGPoint? = { CGEvent(source: nil)?.location }
    var pressed: @MainActor () -> Bool = { NSEvent.pressedMouseButtons != 0 }
    var post: @MainActor (CGEvent) -> Void = { EventOutput.post($0) }

    func frame(_ frame: TouchFrame, settings: MiddleClickSettings) {
        guard settings.enabled else { contact = nil; return }
        let points = frame.points
        if points.isEmpty {
            defer { contact = nil }
            guard settings.tapToClick, let c = contact, !c.cancelled, !c.initial.isEmpty,
                  c.device == frame.device, frame.time >= c.last, frame.time - c.start <= 0.30,
                  held == nil, !pressed(), eligible(c, settings), let point = pointer(),
                  let down = event(.otherMouseDown, point), let up = event(.otherMouseUp, point)
            else { return }
            post(down)
            post(up)
            return
        }

        if contact == nil || contact?.device != frame.device {
            contact = Contact(device: frame.device, start: frame.time, last: frame.time)
        }
        guard var c = contact, !c.cancelled else { return }
        defer { contact = c }
        guard held == nil, frame.time >= c.last, points.count <= settings.fingers else {
            c.cancelled = true
            return
        }
        c.last = frame.time
        c.count = points.count
        if points.count < settings.fingers {
            if !c.initial.isEmpty { c.lifting = true }
            return
        }
        if c.initial.isEmpty {
            let (pid, bundle) = front()
            c.pid = pid
            c.cancelled = pid == nil || settings.ignoredAppBundles.contains(bundle ?? "") || pressed()
            c.initial = points
        } else {
            // 触点的枚举顺序可能变化。每一指都须留在原位置附近，避免捏合或滑动被当成轻点。
            c.cancelled = c.lifting || points.contains { p in
                !c.initial.contains { hypot($0.x - p.x, $0.y - p.y) < 0.05 }
            }
        }
    }

    private func eligible(_ c: Contact, _ settings: MiddleClickSettings) -> Bool {
        let (pid, bundle) = front()
        return pid == c.pid && !settings.ignoredAppBundles.contains(bundle ?? "")
    }

    // 原地转换，保留窗口号、修饰键、拖动位移和点击顺序。按下后即使手指提前离开也必须配对释放。
    func remap(_ type: CGEventType, _ event: CGEvent, now: TimeInterval, settings: MiddleClickSettings) -> Bool {
        switch type {
        case .leftMouseDown, .rightMouseDown:
            guard let c = contact else { return false }
            contact?.cancelled = true
            guard held == nil, !c.cancelled, c.count == settings.fingers,
                  !c.initial.isEmpty, (0...0.15).contains(now - c.last), eligible(c, settings)
            else { return false }
            held = type == .leftMouseDown ? .left : .right
            event.type = .otherMouseDown
        case .leftMouseDragged, .rightMouseDragged, .leftMouseUp, .rightMouseUp:
            let left = type == .leftMouseDragged || type == .leftMouseUp
            guard held == (left ? CGMouseButton.left : .right) else { return false }
            if type == .leftMouseUp || type == .rightMouseUp {
                held = nil
                event.type = .otherMouseUp
            } else {
                event.type = .otherMouseDragged
            }
        case .otherMouseDown, .scrollWheel:
            contact?.cancelled = true
            return false
        default: return false
        }
        event.setIntegerValueField(.mouseEventButtonNumber, value: 2)
        return true
    }

    private func event(_ type: CGEventType, _ location: CGPoint) -> CGEvent? {
        let value = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: location, mouseButton: .center)
        value?.flags = CGEventSource.flagsState(.hidSystemState)
        value?.setIntegerValueField(.mouseEventClickState, value: 1)
        return value
    }

    func reset(release: Bool = false) {
        contact = nil
        if release, held != nil {
            held = nil
            if let point = pointer(), let up = event(.otherMouseUp, point) { post(up) }
        }
    }
}
