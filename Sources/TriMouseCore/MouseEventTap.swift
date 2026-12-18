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
    var perform: @MainActor (BindingAction, ShortcutTarget?) -> Void = { EventOutput.perform($0, target: $1) }
    var pinch: @MainActor (Double, CGGesturePhase, CGPoint, pid_t) -> Bool = { Magnification.post($0, phase: $1, at: $2, to: $3) }
    var zoom: @MainActor (Double, CGPoint, pid_t) -> Bool = { Magnification.post($0, at: $1, to: $2) }
    var pan: @MainActor (CGPoint, ScrollTarget) -> Void = { EventOutput.pixel($0, target: $1) }
}

@MainActor
public final class MouseEventTap {
    public var config = TriMouseConfig() {
        didSet {
            animator.cancel()
            lastWheel = nil
            if oldValue.chromeCorner != config.chromeCorner { hotCorner.reset() }
            if oldValue.middleClick != config.middleClick {
                middle.reset()
                syncTrackpad()
            }
            if oldValue.cursor != config.cursor { cursor = CursorEngine() }
            if running && oldValue.keyboard.shortcuts.isEmpty != config.keyboard.shortcuts.isEmpty {
                stop()
                _ = start()
            }
        }
    }
    private let trackpad = TrackpadSource()
    let middle = MiddleClick()
    var hotCorner = ChromeHotCorner()
    private var externalMiddle = false
    private var externalCorner = false
    public var trackpadRunning: Bool { trackpad.running }
    public var cornerEnabled: Bool { config.chromeCorner.enabled && !externalCorner }

    public func setCompanions(middleClick: Bool, hammerspoon: Bool) {
        if externalCorner != hammerspoon {
            externalCorner = hammerspoon
            hotCorner.reset()
        }
        if externalMiddle != middleClick {
            externalMiddle = middleClick
            middle.reset()
        }
        syncTrackpad()
    }

    private func syncTrackpad() {
        guard config.middleClick.enabled, !externalMiddle, running else {
            trackpad.stop()
            middle.reset()
            return
        }
        guard !trackpad.running else { return }
        middle.reset()
        trackpad.start { [weak self] frame in
            guard let self else { return }
            if ProcessInfo.processInfo.systemUptime - frame.time > 0.15 {
                self.middle.reset()
                return
            }
            self.middle.frame(frame, settings: self.config.middleClick)
        }
    }

    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var windows = WindowLookup()
    private let animator = SmoothScrollAnimator()
    private var cursor = CursorEngine()
    private var buttons = ButtonGestureEngine()
    private var keyBindings = KeyBindings()
    private var buttonHit: (AXUIElement, pid_t)?
    private struct Pinch {
        let button: Int
        let point: CGPoint
        let pid: pid_t
        let previous: pid_t?
        var pending = 0.0
        var began = false
        var released = false
    }
    private var pinch: Pinch?
    private var pinchTicket = 0
    private var heldScroll: [Int: ScrollSettings] = [:]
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
        var types: [CGEventType] = [.scrollWheel, .mouseMoved, .leftMouseDown, .leftMouseDragged,
            .leftMouseUp, .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseDragged, .otherMouseUp]
        if !config.keyboard.shortcuts.isEmpty { types += [.keyDown, .keyUp] }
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
        syncTrackpad()
        return running
    }

    private func resetInput() {
        hotCorner.reset()
        middle.reset(release: true)
        animator.cancel()
        EventOutput.stop()
        for item in holds.values { item.cancel() }
        holds.removeAll()
        generation &+= 1
        lastWheel = nil
        buttons = ButtonGestureEngine()
        keyBindings = KeyBindings()
        buttonHit = nil
        heldScroll.removeAll()
        finishPinch(.cancelled)
        cursor = CursorEngine()
    }

    public func stop() {
        trackpad.stop()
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
        if middle.remap(type, event, now: now, settings: config.middleClick) { return false }
        switch type {
        case .keyDown, .keyUp:
            return keyBindings.consume(type, event, settings: config.keyboard) { [output] action in
                guard let pid = output.frontPID(), pid > 0 else { return }
                output.perform(action, ShortcutTarget(targetPID: pid, frontPID: output.frontPID))
            }
        case .scrollWheel:
            return wheel(event, now)
        case .otherMouseDown, .otherMouseDragged, .otherMouseUp:
            let time = event.timestamp == 0 ? now : min(now, Double(event.timestamp) / 1_000_000_000)
            if side(type, event, time) { return true }
            if type == .otherMouseDragged { adjust(event) }
        case .leftMouseDown:
            buttonHit = nil
            cursor.leftDown(at: event.location)
            if config.cursor.leftClickThrough || config.profiles.values.contains(where: { $0.leftClickThrough == true }),
               event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty,
               let owner = windows.owner(at: event.location, time: now), owner.processIdentifier != output.frontPID(),
               PerAppProfileResolver.resolve(config, underPointer: owner.bundleIdentifier, frontmost: nil).cursor.leftClickThrough,
               let button = MouseControls.button(event.location, pid: owner.processIdentifier),
               output.activate(owner.processIdentifier) {
                buttonHit = (button, owner.processIdentifier)
                return true
            }
        case .leftMouseUp:
            cursor.leftUp()
            if let (button, pid) = buttonHit {
                buttonHit = nil
                let point = event.location
                DispatchQueue.main.async { [weak self, generation] in
                    guard let self, self.generation == generation, self.output.frontPID() == pid else { return }
                    MouseControls.release(button, at: point, pid: pid)
                }
                return true
            }
        case .leftMouseDragged:
            if buttonHit != nil { return true }
            if config.cursor.leftDragLimit && cursor.suppressDrag(at: event.location, deadzone: config.cursor.leftDragDeadzone) { return true }
            adjust(event)
        case .mouseMoved, .rightMouseDragged:
            adjust(event)
            if type == .mouseMoved, cornerEnabled {
                hotCorner.move(to: event.location, settings: config.chromeCorner) { [weak self] pid in
                    guard let self, self.cornerEnabled, self.output.frontPID() == pid else { return }
                    let action = BindingAction(.shortcut, keyCode: 31,
                        flags: CGEventFlags([.maskCommand, .maskShift]).rawValue)
                    self.output.perform(action, ShortcutTarget(targetPID: pid, frontPID: self.output.frontPID))
                }
            }
        default: break
        }
        return false
    }

    private func adjust(_ event: CGEvent) {
        guard config.cursor.enabled, !config.cursor.hardwareCalibration else { return }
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
        // 一个离散滚轮报告视为一格，避免将 macOS 已加速的行数再当成格数。
        if effective.scroll.enabled, effective.scroll.controlPass, event.flags.contains(.maskControl) {
            Self.normalizeControlWheel(event, inverted: NSEvent(cgEvent: event)?.isDirectionInvertedFromDevice ?? false)
        }
        let delta = Self.notches(event)
        let pid = owner?.processIdentifier ?? front?.processIdentifier
        let s = effective.scroll
        if s.enabled, let pid {
            if inactive && s.scrollThrough { _ = output.activate(pid) }
            if let zoom = s.controlZoom(delta.y, flags: event.flags, pan: false),
               output.zoom(zoom, event.location, pid) {
                lastWheel = nil
                animator.cancel()
                return true
            }
            if let inc = s.sliderIncrement(delta, flags: event.flags),
               MouseControls.slider(event.location, pid: pid, increment: inc) {
                lastWheel = nil
                animator.cancel()
                return true
            }
        }
        var interval: TimeInterval?
        if let lastWheel, lastWheel.pid == pid,
           lastWheel.delta.x * delta.x + lastWheel.delta.y * delta.y > 0 {
            interval = now - lastWheel.time
        }
        guard let out = scroll.process(delta: delta, continuous: false, flags: event.flags,
                                       inactive: inactive, settings: s, interval: interval) else {
            lastWheel = nil
            animator.cancel()
            return false
        }
        lastWheel = (now, delta, pid)
        let target = ScrollTarget(pid: out.forwardToWindow ? owner?.processIdentifier : nil,
            location: event.location, flags: out.flags, owner: owner?.bundleIdentifier ?? front?.bundleIdentifier)
        if out.smooth {
            animator.feedWheel(out.delta, target: target, settings: s)
            return true
        }
        animator.cancel()
        out.apply(to: event)
        // 保留原始事件的窗口路由信息，避免改投应用进程时丢失窗口号。
        return false
    }

    // 在捏合和原生转发分流前还原物理方向，保留各字段原有速度及横轴。
    static func normalizeControlWheel(_ event: CGEvent, inverted: Bool) {
        guard inverted else { return }
        // 写入行数会连带重算其余字段，先取齐原值。
        let lines = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let pixels = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
        let fixed = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 0 &- lines)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 0 &- pixels)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -fixed)
    }

    static func notches(_ event: CGEvent) -> CGPoint {
        func unit(_ field: CGEventField) -> Double {
            Double(event.getIntegerValueField(field).signum())
        }
        return CGPoint(x: unit(.scrollWheelEventDeltaAxis2), y: unit(.scrollWheelEventDeltaAxis1))
    }

    private func side(_ type: CGEventType, _ event: CGEvent, _ now: TimeInterval) -> Bool {
        let number = Int(event.getIntegerValueField(.mouseEventButtonNumber))
        if type == .otherMouseDown {
            // 重复 down 不重置同一次按住的计时，也不能使已触发的长按再次生效。
            if buttons.owns(number) { return true }
            if pinch?.released == true { finishPinch(.cancelled) }
            var active = config
            if !config.profiles.isEmpty {
                let owner = windows.owner(at: event.location, time: now)
                active = PerAppProfileResolver.resolve(config, underPointer: owner?.bundleIdentifier,
                                                        frontmost: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
            }
            guard buttons.down(number, at: event.location, time: now, config: active) else { return false }
            heldScroll[number] = active.scroll
            animator.cancel()
            holds.removeValue(forKey: number)?.cancel()
            if let deadline = buttons.longPressDeadline(number) { scheduleHold(number, deadline: deadline) }
            return true
        }
        guard buttons.owns(number) else { return false }
        let effects = type == .otherMouseUp ? buttons.up(number, at: event.location, time: now)
                                            : buttons.drag(number, to: event.location, time: now)
        if buttons.longPressDeadline(number) == nil { holds.removeValue(forKey: number)?.cancel() }
        apply(effects, at: event.location, number: number, flags: event.flags)
        if type == .otherMouseUp {
            heldScroll[number] = nil
            if pinch?.button == number { finishPinch(.ended) }
        }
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

    private func finishPinch(_ phase: CGGesturePhase) {
        guard let current = pinch else { return }
        if phase == .ended && !current.began {
            pinch?.released = true
            return
        }
        pinch = nil
        pinchTicket &+= 1
        if current.began { _ = output.pinch(0, phase, current.point, current.pid) }
    }

    private func beginPinch(ticket: Int, retries: Int) {
        guard ticket == pinchTicket, let current = pinch, !current.began else { return }
        if current.previous != nil {
            let front = output.frontPID()
            if front != current.pid {
                guard retries > 0, front == current.previous else { finishPinch(.cancelled); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(10)) { [weak self] in
                    self?.beginPinch(ticket: ticket, retries: retries - 1)
                }
                return
            }
            guard output.ownerPID(current.point) == current.pid else { finishPinch(.cancelled); return }
        }
        guard output.pinch(0, .began, current.point, current.pid) else { finishPinch(.cancelled); return }
        pinch?.began = true
        _ = output.pinch(current.pending, .changed, current.point, current.pid)
        if current.released { finishPinch(.ended) }
    }

    private func magnify(_ amount: Double, at point: CGPoint, button: Int, raise: Bool) {
        let step = amount.limited(-0.5...0.5)
        if let current = pinch {
            guard current.button == button else { return }
            if !current.began {
                pinch?.pending = (current.pending + step).limited(-0.5...0.5)
                return
            }
            if raise && output.frontPID() != current.pid { finishPinch(.cancelled); return }
            if !output.pinch(step, .changed, current.point, current.pid) { finishPinch(.cancelled) }
            return
        }
        let front = output.frontPID()
        guard let pid = output.ownerPID(point) ?? front, pid > 0 else { return }
        let activating = raise && front != pid
        if activating && (front == nil || !output.activate(pid)) { return }
        pinch = Pinch(button: button, point: point, pid: pid, previous: activating ? front : nil, pending: step)
        beginPinch(ticket: pinchTicket, retries: 20)
    }

    private func apply(_ effects: [ButtonGestureEngine.Effect], at point: CGPoint,
                       number: Int = -1, flags: CGEventFlags = []) {
        let scroll = heldScroll[number] ?? config.scroll
        let gain = scroll.gain(flags)
        let target = ScrollTarget(pid: nil, location: point, flags: [], owner: nil)
        for effect in effects {
            switch effect {
            case .perform(let action):
                // 穿透快捷键在动作确定时锁定窗口和前台。无法确认时不回退到原前台。
                let through = action.clickThrough && action.supportsClickThrough
                let pinned = through && action.needsShortcutTarget
                let initialFront = action.needsShortcutTarget ? output.frontPID() : nil
                let initialOwner = pinned ? output.ownerPID(point) : nil
                if pinned && ((initialOwner ?? 0) <= 0 || (initialFront ?? 0) <= 0) { continue }
                DispatchQueue.main.async { [weak self, generation] in
                    guard let self, self.generation == generation else { return }
                    guard through else { self.perform(action, pid: initialFront); return }
                    let owner = self.output.ownerPID(point)
                    let front = self.output.frontPID()
                    if pinned && (owner != initialOwner || front != initialFront) { return }
                    if let pid = owner, pid != front {
                        guard self.output.activate(pid) else { return }
                        self.performWhenActive(action, pid: pid, point: point, initialFront: initialFront,
                                               generation: generation, retries: 20)
                    } else { self.perform(action, pid: owner) }
                }
            case .magnify(let change):
                magnify(change * gain, at: point, button: number, raise: true)
            case .pan(let delta):
                if scroll.controlPass && flags.contains(.maskControl) {
                    if let amount = scroll.controlZoom(-delta.y, flags: flags, pan: true) {
                        magnify(amount, at: point, button: number, raise: false)
                    }
                } else {
                    if pinch?.button == number { finishPinch(.ended) }
                    output.pan(CGPoint(x: delta.x * gain, y: delta.y * gain), target)
                }
            case .inertia(let delta):
                if pinch?.button != number && !(scroll.controlPass && flags.contains(.maskControl)) {
                    animator.feed(CGPoint(x: delta.x * gain, y: delta.y * gain), target: target)
                }
            }
        }
    }

    private func perform(_ action: BindingAction, pid: pid_t?) {
        guard action.needsShortcutTarget else { output.perform(action, nil); return }
        guard let pid, pid > 0 else { return }
        output.perform(action, ShortcutTarget(targetPID: pid, frontPID: output.frontPID))
    }

    // activate() 只表示系统受理请求。等前台 PID 一致再发送，避免将快捷键发给原窗口。
    private func performWhenActive(_ action: BindingAction, pid: pid_t, point: CGPoint, initialFront: pid_t?,
                                   generation: Int, retries: Int) {
        guard self.generation == generation else { return }
        let front = output.frontPID()
        if front == pid {
            if action.needsShortcutTarget && output.ownerPID(point) != pid { return }
            perform(action, pid: pid)
            return
        }
        // 等待激活期间若另一个应用获得焦点，取消这次快捷键。
        if action.needsShortcutTarget && front != initialFront { return }
        guard retries > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(10)) { [weak self] in
            self?.performWhenActive(action, pid: pid, point: point, initialFront: initialFront,
                                    generation: generation, retries: retries - 1)
        }
    }
}

private extension BindingAction {
    var needsShortcutTarget: Bool {
        (kind == .shortcut && desktopKey == nil) || kind == .zoomIn || kind == .zoomOut
    }
}
