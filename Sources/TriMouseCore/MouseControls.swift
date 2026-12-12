import AppKit

// 只操作指针下匹配进程的可访问控件，不用第二次全局点击来实现穿透。
@MainActor
enum MouseControls {
    private static func hit(_ point: CGPoint, pid: pid_t) -> AXUIElement? {
        guard pid > 0, pid != getpid() else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.012)
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &element) == .success,
              let element else { return nil }
        var actual: pid_t = 0
        guard AXUIElementGetPid(element, &actual) == .success, actual == pid else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.012)
        return element
    }

    private static func attribute(_ key: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    static func slider(_ point: CGPoint, pid: pid_t, increment: Bool) -> Bool {
        guard let element = hit(point, pid: pid),
              attribute(kAXRoleAttribute, of: element) as? String == kAXSliderRole,
              attribute(kAXEnabledAttribute, of: element) as? Bool != false else { return false }
        let action = increment ? kAXIncrementAction : kAXDecrementAction
        return AXUIElementPerformAction(element, action as CFString) == .success
    }

    static func button(_ point: CGPoint, pid: pid_t) -> AXUIElement? {
        guard let element = hit(point, pid: pid),
              let role = attribute(kAXRoleAttribute, of: element) as? String,
              [kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole].contains(role),
              attribute(kAXEnabledAttribute, of: element) as? Bool != false else { return nil }
        return element
    }

    static func release(_ button: AXUIElement, at point: CGPoint, pid: pid_t) {
        guard let current = self.button(point, pid: pid), CFEqual(current, button) else { return }
        AXUIElementPerformAction(button, kAXPressAction as CFString)
    }
}

extension ScrollSettings {
    func sliderIncrement(_ delta: CGPoint, flags: CGEventFlags) -> Bool? {
        guard enabled, !(controlPass && flags.contains(.maskControl)) else { return nil }
        let shifted = shiftHorizontal && flags.contains(.maskShift) && delta.y != 0
        if shifted || abs(delta.x) > abs(delta.y) {
            let distance = shifted ? delta.y * (shiftReverse ? -1 : 1) : delta.x
            guard horizontalSliders, distance != 0 else { return nil }
            return (distance > 0) != horizontalSliderReverse
        }
        guard verticalSliders, delta.y != 0 else { return nil }
        return (delta.y > 0) != verticalSliderReverse
    }

    func gain(_ flags: CGEventFlags) -> Double {
        commandBoost && flags.contains(.maskCommand) ? commandGain.limited(0.1...20) : 1
    }

    func controlZoom(_ distance: Double, flags: CGEventFlags, pan: Bool) -> Double? {
        guard enabled, controlPass, flags.contains(.maskControl), (smooth || pan), distance != 0 else { return nil }
        let unit = pan ? 1.0 / 500 : 0.05
        return (distance * (controlReverse ? -unit : unit) * gain(flags)).limited(-0.5...0.5)
    }
}
