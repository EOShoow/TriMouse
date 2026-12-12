import AppKit
import CoreGraphics

// 滚轮事件短时复用窗口列表，侧键动作触发时单独查询。
@MainActor
struct WindowLookup {
    private var windows: [(CGRect, pid_t)] = []
    private var updated: TimeInterval = -.infinity

    static func visibleWindows() -> [(CGRect, pid_t)] {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return (info as? [[String: Any]] ?? []).compactMap { w in
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = w[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), !frame.isEmpty else { return nil }
            return (frame, pid)
        }
    }

    mutating func owner(at point: CGPoint, time: TimeInterval) -> NSRunningApplication? {
        if time - updated > 0.15 {
            updated = time
            windows = Self.visibleWindows()
        }
        guard let (_, pid) = windows.first(where: { $0.0.contains(point) }) else { return nil }
        return NSRunningApplication(processIdentifier: pid)
    }
}

@MainActor
struct ButtonOutput {
    // 在动作触发位置重新查询，不复用按下时的窗口或滚轮缓存。
    var ownerPID: @MainActor (CGPoint) -> pid_t? = { point in
        WindowLookup.visibleWindows().first { $0.0.contains(point) }?.1
    }
    var frontPID: @MainActor () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var activate: @MainActor (pid_t) -> Bool = { NSRunningApplication(processIdentifier: $0)?.activate() ?? false }
    var perform: @MainActor (BindingAction) -> Void = EventOutput.perform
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
    private var holds: [Int: DispatchSourceTimer] = [:]
    private var generation = 0
    var output = ButtonOutput()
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
        generation &+= 1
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

    func consume(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            resetInput()
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        }
        guard event.getIntegerValueField(.eventSourceUserData) != EventOutput.marker else { return false }
        let now = Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
        switch type {
        case .scrollWheel:
            return wheel(event, now)
        case .otherMouseDown, .otherMouseDragged, .otherMouseUp:
            let time = event.timestamp == 0 ? now : min(now, Double(event.timestamp) / 1_000_000_000)
            if side(type, event, time) { return true }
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
            var active = config
            if config.profiles.values.contains(where: { $0.buttons != nil }) {
                let owner = windows.owner(at: event.location, time: now)
                active = PerAppProfileResolver.resolve(config, underPointer: owner?.bundleIdentifier,
                                                        frontmost: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
            }
            guard buttons.down(number, at: event.location, time: now, config: active) else { return false }
            animator.cancel()
            holds.removeValue(forKey: number)?.cancel()
            if let deadline = buttons.longPressDeadline(number) { scheduleHold(number, deadline: deadline) }
            return true
        }
        guard buttons.owns(number) else { return false }
        let effects = type == .otherMouseUp ? buttons.up(number, at: event.location, time: now)
                                            : buttons.drag(number, to: event.location, time: now)
        if buttons.longPressDeadline(number) == nil { holds.removeValue(forKey: number)?.cancel() }
        apply(effects, at: event.location)
        return true
    }

    private func scheduleHold(_ number: Int, deadline: TimeInterval) {
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        let fire = DispatchTime(uptimeNanoseconds: UInt64((deadline * 1_000_000_000).rounded(.up)))
        timer.schedule(deadline: fire, leeway: .nanoseconds(0))
        timer.setEventHandler { [weak self] in
            guard let self, self.buttons.longPressDeadline(number) == deadline,
                  let point = self.buttons.location(number) else { return }
            self.holds.removeValue(forKey: number)?.cancel()
            let now = Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
            // 即使系统提前唤醒，也不能丢失这次长按。
            guard now >= deadline else { self.scheduleHold(number, deadline: deadline); return }
            self.apply(self.buttons.tick(number, time: now), at: point)
        }
        holds[number] = timer
        timer.resume()
    }

    private func apply(_ effects: [ButtonGestureEngine.Effect], at point: CGPoint) {
        let target = ScrollTarget(pid: nil, location: point, flags: [], owner: nil)
        for effect in effects {
            switch effect {
            case .perform(let action):
                // 激活窗口和唤出应用可能较慢，先退出同步 event tap 回调。
                DispatchQueue.main.async { [weak self, generation] in
                    guard let self, self.generation == generation else { return }
                    if action.clickThrough, let pid = self.output.ownerPID(point), pid != self.output.frontPID() {
                        guard self.output.activate(pid) else { return }
                        self.performWhenActive(action, pid: pid, generation: generation, retries: 20)
                    } else {
                        self.output.perform(action)
                    }
                }
            case .pan(let delta): EventOutput.pixel(delta, target: target)
            case .inertia(let delta): animator.feed(delta, target: target)
            }
        }
    }

    // activate() 只表示系统受理请求。等前台 PID 一致再发送，避免将快捷键发给原窗口。
    private func performWhenActive(_ action: BindingAction, pid: pid_t, generation: Int, retries: Int) {
        guard self.generation == generation else { return }
        if output.frontPID() == pid { output.perform(action); return }
        guard retries > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(10)) { [weak self] in
            self?.performWhenActive(action, pid: pid, generation: generation, retries: retries - 1)
        }
    }
}
