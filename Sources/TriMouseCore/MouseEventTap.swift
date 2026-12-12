import AppKit
import CoreGraphics

// 仅在主线程安装和移除。窗口列表短时复用，移动事件不查询窗口。
@MainActor
private struct WindowLookup {
    private var windows: [(CGRect, pid_t)] = []
    private var updated: TimeInterval = -.infinity
    mutating func owner(at point: CGPoint, time: TimeInterval) -> NSRunningApplication? {
        if time - updated > 0.15 {
            updated = time
            let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            windows = (info as? [[String: Any]] ?? []).compactMap { w in
                guard (w[kCGWindowLayer as String] as? Int) == 0,
                      (w[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                      let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                      let bounds = w[kCGWindowBounds as String] as? NSDictionary,
                      let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
                return (frame, pid)
            }
        }
        guard let (_, pid) = windows.first(where: { $0.0.contains(point) }) else { return nil }
        return NSRunningApplication(processIdentifier: pid)
    }
}

@MainActor
public final class MouseEventTap {
    public var config = TriMouseConfig() {
        didSet {
            animator.cancel()
            lastWheel = nil
            if oldValue.cursor != config.cursor { cursor = CursorEngine() }
        }
    }
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var windows = WindowLookup()
    private let animator = SmoothScrollAnimator()
    private var cursor = CursorEngine()
    private var buttons = ButtonGestureEngine()
    private var pending: [Int: CGEvent] = [:]
    private var holds: [Int: DispatchWorkItem] = [:]
    private let scroll = ScrollEngine()
    private var lastWheel: (time: TimeInterval, delta: CGPoint, pid: pid_t?)?
    public init() {}
    public var running: Bool { port.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    public func start() -> Bool {
        if running { return true }
        stop()
        let types: [CGEventType] = [.scrollWheel, .mouseMoved, .leftMouseDown, .leftMouseDragged,
            .leftMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseDragged, .otherMouseUp]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let tap = Unmanaged<MouseEventTap>.fromOpaque(context).takeUnretainedValue()
            // 回调同步运行于主 RunLoop，借用的事件指针不逃逸。
            nonisolated(unsafe) let borrowed = event
            let consumed = MainActor.assumeIsolated { tap.consume(type, borrowed) }
            return consumed ? nil : Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: mask, callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()),
            let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else { return false }
        port = tap
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return running
    }

    private func resetInput() {
        animator.cancel()
        for item in holds.values { item.cancel() }
        holds.removeAll()
        pending.removeAll()
        lastWheel = nil
        buttons = ButtonGestureEngine()
        cursor = CursorEngine()
    }

    public func stop() {
        if let port { CGEvent.tapEnable(tap: port, enable: false); CFMachPortInvalidate(port) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        source = nil
        port = nil
        resetInput()
    }

    private func consume(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            resetInput()
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        }
        guard event.getIntegerValueField(.eventSourceUserData) != EventOutput.marker else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        switch type {
        case .scrollWheel:
            return wheel(event, now)
        case .otherMouseDown, .otherMouseDragged, .otherMouseUp:
            if side(type, event, now) { return true }
            if type == .otherMouseDragged { adjust(event) }
        case .leftMouseDown:
            cursor.leftDown(at: event.location)
        case .leftMouseUp:
            cursor.leftUp()
        case .leftMouseDragged:
            if config.cursor.leftDragLimit && cursor.suppressDrag(at: event.location, deadzone: config.cursor.leftDragDeadzone) { return true }
            adjust(event)
        case .mouseMoved, .rightMouseDragged:
            adjust(event)
        default: break
        }
        return false
    }

    private func adjust(_ event: CGEvent) {
        guard config.cursor.enabled else { return }
        let dx = event.getDoubleValueField(.mouseEventDeltaX)
        let dy = event.getDoubleValueField(.mouseEventDeltaY)
        let scaled = cursor.scaled(CGPoint(x: dx, y: dy), settings: config.cursor)
        event.location = CGPoint(x: event.location.x + scaled.x - dx, y: event.location.y + scaled.y - dy)
        event.setDoubleValueField(.mouseEventDeltaX, value: scaled.x)
        event.setDoubleValueField(.mouseEventDeltaY, value: scaled.y)
    }

    private func wheel(_ event: CGEvent, _ now: TimeInterval) -> Bool {
        guard event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 else {
            lastWheel = nil
            animator.cancel()
            return false
        }
        let front = NSWorkspace.shared.frontmostApplication
        let owner = windows.owner(at: event.location, time: now)
        let effective = PerAppProfileResolver.resolve(config, underPointer: owner?.bundleIdentifier,
                                                      frontmost: front?.bundleIdentifier)
        let inactive = owner != nil && owner?.processIdentifier != front?.processIdentifier
        let delta = CGPoint(x: event.getDoubleValueField(.scrollWheelEventDeltaAxis2),
                            y: event.getDoubleValueField(.scrollWheelEventDeltaAxis1))
        let pid = owner?.processIdentifier ?? front?.processIdentifier
        var interval: TimeInterval?
        if let lastWheel, lastWheel.pid == pid,
           lastWheel.delta.x * delta.x + lastWheel.delta.y * delta.y > 0 {
            interval = now - lastWheel.time
        }
        guard let out = scroll.process(delta: delta, continuous: false, flags: event.flags,
                                       inactive: inactive, settings: effective.scroll, interval: interval) else {
            lastWheel = nil
            animator.cancel()
            return false
        }
        lastWheel = (now, delta, pid)
        let target = ScrollTarget(pid: out.forwardToWindow ? owner?.processIdentifier : nil,
            location: event.location, flags: out.flags, owner: owner?.bundleIdentifier ?? front?.bundleIdentifier)
        if out.smooth {
            animator.feed(CGPoint(x: out.delta.x * 10, y: out.delta.y * 10), target: target)
            return true
        }
        animator.cancel()
        out.apply(to: event)
        if let pid = target.pid { EventOutput.post(event, pid: pid); return true }
        return false
    }

    private func side(_ type: CGEventType, _ event: CGEvent, _ now: TimeInterval) -> Bool {
        let number = Int(event.getIntegerValueField(.mouseEventButtonNumber))
        if type == .otherMouseDown {
            let owner = windows.owner(at: event.location, time: now)
            let front = NSWorkspace.shared.frontmostApplication
            let active = PerAppProfileResolver.resolve(config, underPointer: owner?.bundleIdentifier,
                                                        frontmost: front?.bundleIdentifier)
            guard buttons.down(number, at: event.location, time: now, config: active) else { return false }
            animator.cancel()
            pending[number] = event.copy()
            holds[number]?.cancel()
            if active.buttons[number]?.longPress.kind != ActionKind.none {
                let item = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    let effects = self.buttons.tick(number, time: ProcessInfo.processInfo.systemUptime)
                    for case .perform(let action) in effects { EventOutput.perform(action) }
                }
                holds[number] = item
                DispatchQueue.main.asyncAfter(deadline: .now() + active.longPressPeriod.limited(0.05...3), execute: item)
            }
            return true
        }
        guard buttons.owns(number) else { return false }
        let released = type == .otherMouseUp
        let effects = released ? buttons.up(number, time: now) : buttons.drag(number, to: event.location, time: now)
        let target = ScrollTarget(pid: nil, location: event.location, flags: [], owner: nil)
        for effect in effects {
            switch effect {
            case .perform(let action):
                DispatchQueue.main.async { EventOutput.perform(action) }
            case .replayClick:
                if let down = pending[number], let up = event.copy() {
                    down.timestamp = up.timestamp
                    EventOutput.post(down)
                    EventOutput.post(up)
                }
            case .pan(let delta): EventOutput.pixel(delta, target: target)
            case .inertia(let delta): animator.feed(delta, target: target)
            }
        }
        if released {
            holds.removeValue(forKey: number)?.cancel()
            pending[number] = nil
        }
        return true
    }
}
