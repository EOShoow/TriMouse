import Foundation
import CoreGraphics

extension Double {
    func limited(_ range: ClosedRange<Double>) -> Double { min(range.upperBound, max(range.lowerBound, self)) }
}

public struct ScrollEngine {
    public struct Output {
        public let delta: CGPoint
        public let flags: CGEventFlags
        public let smooth: Bool
        public let forwardToWindow: Bool
    }

    public init() {}
    // nil 表示放行原事件，包含所有连续设备和系统缩放事件。
    public func process(delta: CGPoint, continuous: Bool, flags: CGEventFlags,
                        inactive: Bool, settings s: ScrollSettings, interval: TimeInterval? = nil) -> Output? {
        guard !continuous, s.enabled, !inactive || s.scrollThrough,
              !(s.controlPass && flags.contains(.maskControl)), delta != .zero else { return nil }
        var flags = flags
        let shift = s.shiftHorizontal && flags.contains(.maskShift) && delta.y != 0
        let boost = s.commandBoost && flags.contains(.maskCommand)
        if shift { flags.remove(.maskShift) }
        if boost { flags.remove(.maskCommand) }
        let speed = s.smooth ? s.smoothSpeed : s.speed
        let acc = s.smooth ? s.smoothAcceleration : s.acceleration
        let gain = boost ? s.commandGain.limited(0.1...20) : 1
        func curve(_ raw: Double, _ scale: Double) -> Double {
            // 对每格只发一个单位的滚轮，转动越密集，速度越快。
            let cadence = interval.map { (0.12 / max(0.015, $0) - 1).limited(0...7) } ?? 0
            let extra = max(cadence, abs(raw) - 1)
            return (raw * scale.limited(0.01...20) * gain * (1 + acc.limited(0...4) * min(extra, 10)))
                .limited(-1000...1000)
        }
        let horizontal = delta.x + (shift ? delta.y * (s.shiftReverse ? -1 : 1) : 0)
        let x = curve(horizontal, s.horizontalSpeed / 5) * (s.horizontalReverse ? -1 : 1)
        let y = shift ? 0 : curve(delta.y, speed / (s.smooth ? 10 : 3)) * (s.verticalReverse ? -1 : 1)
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
        case pan(CGPoint)
        case inertia(CGPoint)
        case replayClick
    }
    private enum Phase { case pending, long, gesture, pan }
    private struct Press {
        let rule: ButtonRule
        let deadline: TimeInterval
        let threshold: Double
        let deadzone: Double
        var anchor: CGPoint
        var lastTime: TimeInterval
        var phase: Phase = .pending
        var lastPan = CGPoint.zero
        var fired = Set<Direction>()
    }
    private var presses: [Int: Press] = [:]
    public init() {}
    public func owns(_ button: Int) -> Bool { presses[button] != nil }
    @discardableResult
    public mutating func down(_ button: Int, at point: CGPoint, time: TimeInterval, config: TriMouseConfig) -> Bool {
        guard button >= 2, let rule = config.buttons[button], rule.active else { return false }
        presses[button] = Press(rule: rule,
            deadline: time + config.longPressPeriod.limited(0.05...3),
            threshold: config.gestureThreshold.limited(3...500), deadzone: config.panDeadzone.limited(1...100),
            anchor: point, lastTime: time)
        return true
    }

    public mutating func tick(_ button: Int, time: TimeInterval) -> [Effect] {
        guard let state = presses[button], state.phase == .pending,
              state.rule.longPress.kind != .none, time >= state.deadline else { return [] }
        presses[button]?.phase = .long
        return [.perform(state.rule.longPress)]
    }

    public mutating func drag(_ button: Int, to point: CGPoint, time: TimeInterval) -> [Effect] {
        let due = tick(button, time: time)
        guard var s = presses[button], s.phase != .long else { return due }
        let dx = point.x - s.anchor.x, dy = point.y - s.anchor.y
        if s.rule.pan {
            guard s.phase == .pan || hypot(dx, dy) > s.deadzone else { return [] }
            let sign = s.rule.panInvert ? -1.0 : 1.0
            s.phase = .pan
            s.anchor = point
            s.lastPan = CGPoint(x: -dx * sign, y: dy * sign)
            s.lastTime = time
            presses[button] = s
            return [.pan(s.lastPan)]
        }
        guard max(abs(dx), abs(dy)) >= s.threshold,
              s.rule.moves.values.contains(where: { $0.kind != .none }) else { return [] }
        let direction: Direction = abs(dx) > abs(dy) ? (dx > 0 ? .right : .left) : (dy > 0 ? .down : .up)
        s.phase = .gesture
        s.anchor = point
        var effects: [Effect] = []
        if let action = s.rule.moves[direction.rawValue], action.kind != .none,
           action.multiShot || !s.fired.contains(direction) {
            effects.append(.perform(action))
            s.fired.insert(direction)
        }
        presses[button] = s
        return effects
    }

    public mutating func up(_ button: Int, time: TimeInterval) -> [Effect] {
        let due = tick(button, time: time)
        guard let s = presses.removeValue(forKey: button) else { return [] }
        switch s.phase {
        case .pending:
            var result: [Effect] = []
            if s.rule.click.kind == .none || s.rule.click.clickThrough { result.append(.replayClick) }
            if s.rule.click.kind != .none { result.append(.perform(s.rule.click)) }
            return result
        case .pan:
            if s.rule.panInertia && time - s.lastTime < 0.08 {
                return [.inertia(CGPoint(x: s.lastPan.x * 3, y: s.lastPan.y * 3))]
            }
            return []
        case .long, .gesture: return due
        }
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
