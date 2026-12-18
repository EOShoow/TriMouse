import Foundation
import CoreGraphics
import IOKit.hid

extension Double {
    func limited(_ range: ClosedRange<Double>) -> Double { min(range.upperBound, max(range.lowerBound, self)) }
}

public struct ScrollEngine {
    public struct Output {
        // 普通滚动以行为单位，平滑滚动以每个 1/60 秒基准帧的像素数为单位。
        public let delta: CGPoint
        public let flags: CGEventFlags
        public let smooth: Bool
        public let forwardToWindow: Bool
    }

    public init() {}
    // nil 表示放行原事件，包含所有连续设备和系统缩放事件。
    public func process(delta: CGPoint, continuous: Bool, flags: CGEventFlags,
                        inactive: Bool, settings s: ScrollSettings, interval: TimeInterval? = nil) -> Output? {
        guard !continuous, s.enabled,
              !(s.controlPass && flags.contains(.maskControl)), delta != .zero else { return nil }
        var flags = flags
        let shift = s.shiftHorizontal && flags.contains(.maskShift) && delta.y != 0
        let boost = s.commandBoost && flags.contains(.maskCommand)
        if shift {
            flags.subtract([.maskShift, CGEventFlags(rawValue: UInt64(NX_DEVICELSHIFTKEYMASK | NX_DEVICERSHIFTKEYMASK))])
        }
        if boost {
            flags.subtract([.maskCommand, CGEventFlags(rawValue: UInt64(NX_DEVICELCMDKEYMASK | NX_DEVICERCMDKEYMASK))])
        }
        let speed = s.smooth ? s.smoothSpeed : s.speed
        let acc = s.smooth ? s.smoothAcceleration : s.acceleration
        let gain = boost ? s.commandGain.limited(0.1...20) : 1
        func curve(_ raw: Double, _ scale: Double) -> Double {
            // 对每格只发一个单位的滚轮，转动越密集，速度越快。
            let cadence = interval.map { (0.12 / max(0.015, $0) - 1).limited(0...7) } ?? 0
            let extra = max(cadence, abs(raw) - 1)
            return (raw * scale.limited(0.01...100) * gain * (1 + acc.limited(0...4) * min(extra, 10)))
                .limited(-1000...1000)
        }
        // 水平滚轮的速度和方向仅作用于物理横滚。Shift 使用独立方向。
        let horizontalGain = (s.horizontalSpeed / 5).limited(0.2...10)
        let horizontal = curve(delta.x, horizontalGain * (s.smooth ? 10 : 1))
        let vertical = curve(delta.y, speed)
        let x = horizontal * (s.horizontalReverse ? -1 : 1) + (shift ? vertical * (s.shiftReverse ? -1 : 1) : 0)
        let y = shift ? 0 : vertical * (s.verticalReverse ? -1 : 1)
        return Output(delta: CGPoint(x: x, y: y), flags: flags, smooth: s.smooth, forwardToWindow: inactive)
    }
}

extension ScrollEngine.Output {
    func apply(to event: CGEvent) {
        event.flags = self.flags
        // 同步三种表示，避免不同 App 分别读取行、像素和定点字段时方向相反。
        func axis(_ value: CGFloat, _ line: CGEventField, _ point: CGEventField, _ fixed: CGEventField) {
            let integer = value == 0 ? 0 : (value > 0 ? max(1, value.rounded()) : min(-1, value.rounded()))
            event.setIntegerValueField(line, value: Int64(integer))
            event.setIntegerValueField(point, value: Int64((value * 10).rounded()))
            event.setDoubleValueField(fixed, value: value)
        }
        axis(self.delta.y, .scrollWheelEventDeltaAxis1, .scrollWheelEventPointDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1)
        axis(self.delta.x, .scrollWheelEventDeltaAxis2, .scrollWheelEventPointDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2)
    }
}

public struct CursorEngine {
    private var start: CGPoint?
    private var residue = CGPoint.zero
    public init() {}
    public mutating func leftDown(at point: CGPoint) { start = point }
    public mutating func leftUp() { start = nil }
    public mutating func suppressDrag(at point: CGPoint, deadzone: Double) -> Bool {
        guard let start else { return false }
        if hypot(point.x - start.x, point.y - start.y) < deadzone.limited(0...100) { return true }
        self.start = nil
        return false
    }
    public mutating func scaled(_ delta: CGPoint, settings: CursorSettings) -> CGPoint {
        guard settings.enabled else { residue = .zero; return delta }
        let rate = min(1, hypot(delta.x, delta.y) / 30)
        let scale = settings.gain.limited(0.1...4) * (1 + rate * settings.acceleration.limited(0...3))
        let x = delta.x * scale + residue.x, y = delta.y * scale + residue.y
        let output = CGPoint(x: x.rounded(), y: y.rounded())
        residue = CGPoint(x: x - output.x, y: y - output.y)
        return output
    }
}

public struct ButtonGestureEngine {
    public enum Effect: Equatable {
        case perform(BindingAction)
        case magnify(Double)
        case pan(CGPoint)
        case inertia(CGPoint)
    }
    private enum Phase { case pending, longPressFired, gestureActive, pan }
    private struct Press {
        let rule: ButtonRule
        let deadline: TimeInterval
        let threshold: Double
        let deadzone: Double
        var anchor: CGPoint
        var location: CGPoint
        var lastTime: TimeInterval
        var phase: Phase = .pending
        var lastPan = CGPoint.zero
        var fired = Set<Direction>()
        // 锁定首次触发的轴，反向移动时捏合方向随之反转。
        var zoomAxis: (horizontal: Bool, sign: Double)?
    }
    private var presses: [Int: Press] = [:]
    public init() {}
    public func owns(_ button: Int) -> Bool { presses[button] != nil }
    func location(_ button: Int) -> CGPoint? { presses[button]?.location }
    func longPressDeadline(_ button: Int) -> TimeInterval? {
        guard let s = presses[button], s.phase == .pending, s.rule.longPress.kind != .none else { return nil }
        return s.deadline
    }

    @discardableResult
    public mutating func down(_ button: Int, at point: CGPoint, time: TimeInterval, config: TriMouseConfig) -> Bool {
        guard button >= 2, let rule = config.buttons[button], rule.active else { return false }
        let threshold = config.gestureThreshold.limited(3...500)
        let deadzone = rule.pan ? config.panDeadzone.limited(1...100)
                                : config.gestureDeadzone.limited(1...(threshold - 1))
        presses[button] = Press(rule: rule,
            deadline: time + config.longPressPeriod.limited(0.05...3),
            threshold: threshold, deadzone: deadzone,
            anchor: point, location: point, lastTime: time)
        return true
    }

    public mutating func tick(_ button: Int, time: TimeInterval) -> [Effect] {
        guard let deadline = longPressDeadline(button), time >= deadline, let state = presses[button] else { return [] }
        presses[button]?.phase = .longPressFired
        return [.perform(state.rule.longPress)]
    }

    public mutating func drag(_ button: Int, to point: CGPoint, time: TimeInterval) -> [Effect] {
        let due = tick(button, time: time)
        guard var s = presses[button], s.phase != .longPressFired else { return due }
        s.location = point
        defer { presses[button] = s }
        let dx = point.x - s.anchor.x, dy = point.y - s.anchor.y
        if s.phase == .pending {
            guard hypot(dx, dy) > s.deadzone,
                  s.rule.pan || s.rule.longPress.kind != .none || s.rule.moves.values.contains(where: { $0.kind != .none })
            else { return [] }
            // 越过死区即放弃单击和长按，首次方向动作仍须达到触发距离。
            s.phase = s.rule.pan ? .pan : .gestureActive
        }
        if s.phase == .pan {
            s.anchor = point
            s.lastPan = CGPoint(x: s.rule.panInvertHorizontal ? dx : -dx,
                                y: s.rule.panInvertVertical ? -dy : dy)
            s.lastTime = time
            return [.pan(s.lastPan)]
        }
        if let axis = s.zoomAxis {
            s.anchor = point
            let change = axis.sign * (axis.horizontal ? dx : dy) / 500
            return change == 0 ? [] : [.magnify(change)]
        }
        guard max(abs(dx), abs(dy)) >= s.threshold else { return [] }
        let direction: Direction = abs(dx) > abs(dy) ? (dx > 0 ? .right : .left) : (dy > 0 ? .down : .up)
        if let a = s.rule.moves[direction.rawValue], a.multiShot, a.kind == .zoomIn || a.kind == .zoomOut {
            guard max(abs(dx), abs(dy)) > s.threshold else { return [] }
            let horizontal = direction == .right || direction == .left
            let sign = a.kind == .zoomIn ? 1.0 : -1.0
            s.zoomAxis = (horizontal, sign * ((horizontal ? dx : dy) > 0 ? 1 : -1))
            s.anchor = point
            // 首次合并报告可能已跨过几十点，保留越过阈值的那部分。
            return [.magnify(sign * max(1, max(abs(dx), abs(dy)) - s.threshold) / 500)]
        }
        s.anchor = point
        var effects: [Effect] = []
        if let action = s.rule.moves[direction.rawValue], action.kind != .none,
           action.multiShot || !s.fired.contains(direction) {
            effects.append(.perform(action))
            s.fired.insert(direction)
        }
        return effects
    }

    public mutating func up(_ button: Int, at point: CGPoint? = nil, time: TimeInterval) -> [Effect] {
        // 快速拖动可能只收到抬起坐标，不能因此误判为单击。
        var effects: [Effect] = []
        if let point, let last = location(button), point != last {
            effects = drag(button, to: point, time: time)
        } else {
            effects = tick(button, time: time)
        }
        guard let s = presses.removeValue(forKey: button) else { return [] }
        switch s.phase {
        case .pending:
            if s.rule.click.kind != .none { effects.append(.perform(s.rule.click)) }
        case .pan:
            if s.rule.panInertia && time - s.lastTime < 0.08 {
                effects.append(.inertia(CGPoint(x: s.lastPan.x * 3, y: s.lastPan.y * 3)))
            }
        case .longPressFired, .gestureActive: break
        }
        return effects
    }
}

// 帧间保留小数余量，尾帧舍入。相同方向累积，反向立即刹车。
struct ScrollDamping {
    private(set) var remaining = CGPoint.zero
    var active: Bool { remaining != .zero }
    mutating func feed(_ delta: CGPoint) {
        func add(_ previous: Double, _ next: Double) -> Double {
            ((previous * next < 0 ? 0 : previous) + next).limited(-5000...5000)
        }
        remaining = CGPoint(x: add(remaining.x, delta.x), y: add(remaining.y, delta.y))
    }
    mutating func frame() -> CGPoint {
        func step(_ r: inout CGFloat) -> CGFloat {
            if abs(r) <= 1 { defer { r = 0 }; return r.rounded() }
            let value = r.sign == .minus ? min(-1, (r * 0.18).rounded()) : max(1, (r * 0.18).rounded())
            r -= value
            return value
        }
        return CGPoint(x: step(&remaining.x), y: step(&remaining.y))
    }
}
