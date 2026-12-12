import CoreGraphics
import Foundation
import Testing
@testable import TriMouseCore

@MainActor
private final class MockForeground {
    var pid: pid_t? = 7
}

@MainActor
struct ShortcutTests {
    @Test(arguments: [123, 124, 125, 126] as [CGKeyCode])
    func controlArrow(_ key: CGKeyCode) {
        let events = EventOutput.shortcut(key, .maskControl)
        #expect(events.allSatisfy { $0.getIntegerValueField(.eventSourceUserData) == EventOutput.marker })
        #expect(events.allSatisfy { $0.getIntegerValueField(.eventSourceStateID) == 1 })
        #expect(events.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [59, Int64(key), Int64(key), 59])
        #expect(events.map(\.type) == [.flagsChanged, .keyDown, .keyUp, .flagsChanged])
        #expect(events.map { $0.flags.rawValue } == [0x40101, 0xA40101, 0xA40101, 0x100])
    }

    @Test func ordinaryShortcutReleasesInReverseOrder() {
        let events = EventOutput.shortcut(6, [.maskCommand, .maskShift, .maskAlternate, .maskSecondaryFn, .maskNumericPad])
        #expect(events.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [58, 56, 55, 6, 6, 55, 56, 58])
        #expect(events.map(\.type) == [.flagsChanged, .flagsChanged, .flagsChanged, .keyDown,
                                       .keyUp, .flagsChanged, .flagsChanged, .flagsChanged])
        #expect(events.map { $0.flags.rawValue } == [
            0x80120, 0xA0122, 0x1A012A, 0x1A012A, 0x1A012A, 0xA0122, 0x80120, 0x100
        ])
        let held = CGEventFlags(rawValue: 0x42000) // 用户实际按住右 Control
        let existing = EventOutput.shortcut(6, [.maskControl, .maskCommand], held: held)
        #expect(existing.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [55, 6, 6, 55])
        #expect(existing.last?.flags == .maskNonCoalesced) // 实体位由播放器逐次叠加
    }

    @Test func explicitAndLegacyDesktopRouting() {
        let actions: [BindingAction] = [.init(.desktopLeft), .init(.desktopRight),
            .init(.shortcut, keyCode: 123, flags: 0xA40101), .init(.shortcut, keyCode: 124, flags: 0x40000),
            .init(.shortcut, keyCode: 123, flags: 0x60000)]
        var keys: [CGKeyCode] = []
        var flags: [CGEventFlags] = []
        for action in actions {
            EventOutput.perform(action, play: { keys.append($0); flags.append($1) },
                                missionControl: { _ in Issue.record("不应打开调度中心") })
        }
        #expect(keys == [123, 124, 123, 124, 123])
        #expect(flags == [.maskControl, .maskControl, .maskControl, .maskControl, [.maskControl, .maskShift]])
        #expect(actions.map(\.supportsClickThrough) == [false, false, false, false, true])
    }

    @Test func missionControlTogglesAndFallsBackOnlyOnLauncherFailure() {
        var launches = 0
        var fallback = 0
        for _ in 0..<3 {
            EventOutput.perform(.init(.missionControl), play: { key, flags in
                #expect(key == 126 && flags == .maskControl)
                fallback += 1
            }, missionControl: { fail in
                launches += 1
                if launches == 3 { fail() }
            })
        }
        #expect(launches == 3)
        #expect(fallback == 1)
    }

    @Test func playerSerializesTimestampsAndStopsWithBalancedModifiers() async throws {
        let player = ShortcutPlayer()
        var events: [CGEvent] = []
        player.held = { [] }
        player.send = { event, location in
            #expect(location == .cghidEventTap)
            events.append(event)
        }
        player.enqueue(124, .maskControl)
        player.enqueue(8, .maskCommand)
        #expect(events.count == 1)
        let limit = ContinuousClock.now + .seconds(2)
        while events.count < 8 && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
        #expect(events.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [59,124,124,59,55,8,8,55])
        #expect(zip(events, events.dropFirst()).allSatisfy { $0.timestamp < $1.timestamp })
        player.stop()
        events.removeAll()
        player.enqueue(8, [.maskControl, .maskCommand])
        player.enqueue(6, .maskShift)
        player.stop()
        try await Task.sleep(for: .milliseconds(30))
        #expect(events.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [59,59])
        #expect(events.last?.flags == .maskNonCoalesced)
    }

    @Test func queuedCloseSkipsChangedForeground() async throws {
        let player = ShortcutPlayer()
        player.held = { [] }
        let front = MockForeground()
        let target = ShortcutTarget(targetPID: 7, frontPID: { front.pid })
        var codes: [Int64] = []
        player.send = { event, _ in codes.append(event.getIntegerValueField(.keyboardEventKeycode)) }
        player.enqueue(124, .maskControl)
        player.enqueue(13, .maskCommand, target: target) // ⌘W
        front.pid = 8
        player.enqueue(6, [], target: ShortcutTarget(targetPID: 8, frontPID: { front.pid }))
        let limit = ContinuousClock.now + .seconds(2)
        while codes.count < 6 && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
        #expect(codes == [59, 124, 124, 59, 6, 6])
        player.stop()
    }

    @Test(arguments: [1, 2])
    func focusLossReleasesOnlySynthesizedModifiers(_ after: Int) async throws {
        let player = ShortcutPlayer()
        var events: [CGEvent] = []
        let front = MockForeground()
        player.held = { CGEventFlags(rawValue: 0x42000) } // 实体右 Control
        player.send = { event, _ in
            events.append(event)
            if events.count == after { front.pid = nil }
        }
        player.enqueue(13, [.maskControl, .maskShift, .maskCommand],
                       target: ShortcutTarget(targetPID: 7, frontPID: { front.pid }))
        let limit = ContinuousClock.now + .seconds(2)
        while events.count < after * 2 && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
        let codes = events.map { $0.getIntegerValueField(.keyboardEventKeycode) }
        #expect(codes == (after == 1 ? [56, 56] : [56, 55, 55, 56]))
        #expect(events.allSatisfy { $0.type == .flagsChanged })
        #expect(events.last?.flags.rawValue == 0x42100)
        player.stop()
    }

    @Test func boundedQueueAndSynchronousStopAreBalanced() async throws {
        let player = ShortcutPlayer()
        player.held = { [] }
        var codes: [Int64] = []
        player.send = { event, _ in codes.append(event.getIntegerValueField(.keyboardEventKeycode)) }
        player.enqueue(8, .maskCommand)
        let accepted = (0..<100).filter { _ in player.enqueue(13, .maskCommand) }
        #expect(accepted.count == ShortcutPlayer.queueLimit)
        player.stop()
        #expect(codes == [55,55])
        codes.removeAll()
        player.send = { [weak player] event, _ in
            codes.append(event.getIntegerValueField(.keyboardEventKeycode))
            if codes.count == 1 {
                player?.stop()
                player?.enqueue(6, [])
            } else if codes.count == 2 {
                player?.stop() // 释放事件本身也发生同步重入
            }
        }
        player.enqueue(13, .maskCommand)
        let limit = ContinuousClock.now + .seconds(2)
        while codes.count < 4 && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(30))
        #expect(codes == [55,55,6,6])
        player.stop()
    }

    @Test(arguments: [false, true])
    func physicalReleaseIsResampledBeforePosting(_ required: Bool) async throws {
        let player = ShortcutPlayer()
        var physical = CGEventFlags(rawValue: 0x42000)
        player.held = { physical }
        var events: [CGEvent] = []
        player.send = { event, _ in
            events.append(event)
            physical = []
        }
        player.enqueue(8, required ? [.maskCommand, .maskControl] : .maskCommand)
        let limit = ContinuousClock.now + .seconds(2)
        while events.count < (required ? 2 : 4) && ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(events.first?.flags.rawValue == 0x142108)
        #expect(events.dropFirst().allSatisfy { $0.flags.rawValue & 0x42000 == 0 })
        #expect(events.last?.flags == .maskNonCoalesced)
        #expect(events.map(\.type) == (required ? [.flagsChanged, .flagsChanged] : [.flagsChanged, .keyDown, .keyUp, .flagsChanged]))
        player.stop()
    }

    @Test func applicationToggleNeedsVisibleWindowToHide() {
        #expect(EventOutput.appToggle(active: true, hidden: false, visibleWindow: true) == .hide)
        #expect(EventOutput.appToggle(active: false, hidden: false, visibleWindow: true) == .activate)
        #expect(EventOutput.appToggle(active: true, hidden: false, visibleWindow: false) == .reopen)
        #expect(EventOutput.appToggle(active: false, hidden: true, visibleWindow: false) == .reopen)
    }
}

// 只把内存事件交给同步回调，不安装 tap，不激活真实应用，不向系统投递事件。
@MainActor
struct EventTapTests {
    private func mouse(_ type: CGEventType, button: Int64 = 3, x: CGFloat = 0) throws -> CGEvent {
        let event = try #require(CGEvent(source: nil))
        event.type = type
        event.location = CGPoint(x: x, y: 0)
        event.setIntegerValueField(.mouseEventButtonNumber, value: button)
        event.timestamp = DispatchTime.now().uptimeNanoseconds
        return event
    }

    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    enum TargetChange: CaseIterable { case replaced, missing, appearedLate, foreground, duringActivation }

    @Test(arguments: TargetChange.allCases)
    func clickThroughRejectsUncertainTarget(_ change: TargetChange) async throws {
        let tap = MouseEventTap()
        let owner = MockForeground(), front = MockForeground()
        if change == .missing || change == .appearedLate { owner.pid = nil }
        if change == .duringActivation { front.pid = 5 }
        tap.config.buttons[3]?.click = .init(.shortcut, keyCode: 13, flags: 0x100000, clickThrough: true)
        var activated: [pid_t] = []
        var enqueued: [pid_t?] = []
        tap.output.frontPID = { front.pid }
        tap.output.ownerPID = { _ in owner.pid }
        tap.output.activate = { pid in
            activated.append(pid)
            front.pid = pid
            if change == .duringActivation { owner.pid = 11 }
            return true
        }
        tap.output.perform = { _, target in enqueued.append(target?.targetPID) }
        for type in [CGEventType.otherMouseDown, .otherMouseUp] {
            let event = try mouse(type)
            #expect(tap.consume(type, event))
        }
        // 同步回调已结束，主队列尚未执行激活或投递。
        if change == .replaced || change == .appearedLate { owner.pid = 11 }
        if change == .foreground { front.pid = 11 }
        await drainMainQueue()
        #expect(activated == (change == .duringActivation ? [7] : []))
        #expect(enqueued.isEmpty)
        tap.stop()
    }

    @Test func clickThroughConsumesWholePressAndWaitsForFocus() async throws {
        let tap = MouseEventTap()
        tap.config.buttons[3]?.click = .init(.shortcut, keyCode: 124, flags: 0x60000, clickThrough: true)
        var actions = [String]()
        tap.output.ownerPID = { point in
            #expect(point.x == 2)
            return 7
        }
        tap.output.frontPID = { 5 }
        tap.output.activate = { pid in actions.append("activate \(pid)"); return true }
        tap.output.perform = { action, target in
            #expect(target?.targetPID == 7)
            actions.append("key \(action.keyCode)")
        }
        let down = try mouse(.otherMouseDown)
        let drag = try mouse(.otherMouseDragged, x: 1)
        let up = try mouse(.otherMouseUp, x: 2)
        #expect(tap.consume(.otherMouseDown, down))
        #expect(tap.consume(.otherMouseDragged, drag))
        #expect(tap.consume(.otherMouseUp, up))
        await drainMainQueue()
        #expect(actions == ["activate 7"])
        tap.output.frontPID = { 7 }
        let limit = ContinuousClock.now + .seconds(1)
        while actions.count < 2 && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
        #expect(actions == ["activate 7", "key 124"])
        #expect(!tap.running)
    }

    @Test func foregroundAndDisabledClickThroughNeverActivate() async throws {
        let tap = MouseEventTap()
        tap.config.buttons[4]?.click = .init(.shortcut, keyCode: 123, flags: 0x60000)
        tap.output.ownerPID = { _ in 10 }
        tap.output.frontPID = { 10 }
        tap.output.activate = { _ in Issue.record("不应请求激活"); return false }
        var actions = [BindingAction]()
        tap.output.perform = { action, _ in actions.append(action) }
        for through in [true, false] {
            tap.config.buttons[4]?.click.clickThrough = through
            if !through { tap.output.frontPID = { 9 } }
            for type in [CGEventType.otherMouseDown, .otherMouseUp] {
                let event = try mouse(type, button: 4)
                #expect(tap.consume(type, event))
            }
            await drainMainQueue()
        }
        #expect(actions.map(\.clickThrough) == [true, false])
        #expect(actions.map(\.keyCode) == [123, 123])
    }

    @Test(arguments: [false, true])
    func mouseShortcutCarriesFocusThroughQueue(_ through: Bool) async throws {
        let tap = MouseEventTap()
        let player = ShortcutPlayer()
        player.held = { [] }
        let front = MockForeground()
        var keys: [Int64] = []
        var targets: [pid_t?] = []
        player.send = { event, _ in
            keys.append(event.getIntegerValueField(.keyboardEventKeycode))
            front.pid = 8
        }
        tap.output.frontPID = { front.pid }
        tap.output.ownerPID = { _ in 7 }
        tap.output.perform = { action, target in
            targets.append(target?.targetPID)
            EventOutput.perform(action, target: target, using: player)
        }
        tap.config.buttons[3]?.click = .init(.shortcut, keyCode: 13, flags: 0x100000, clickThrough: through)
        for type in [CGEventType.otherMouseDown, .otherMouseUp] {
            let event = try mouse(type)
            #expect(tap.consume(type, event))
        }
        await drainMainQueue()
        #expect(targets == [7])
        let limit = ContinuousClock.now + .seconds(2)
        while keys.count < 2 && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
        #expect(keys == [55, 55])
        player.stop()
    }

    @Test func importedDesktopClickDoesNotWaitForWindowActivation() async throws {
        let tap = MouseEventTap()
        var actions: [CGKeyCode] = []
        tap.output.ownerPID = { _ in Issue.record("系统桌面动作不应查找激活目标"); return nil }
        tap.output.perform = { action, target in
            #expect(target == nil)
            if let key = action.desktopKey { actions.append(key) }
        }
        for (button, key) in [(3, 124), (4, 123)] {
            tap.config.buttons[button]?.click = .init(.shortcut, keyCode: CGKeyCode(key), flags: 0xA40000, clickThrough: true)
            for type in [CGEventType.otherMouseDown, .otherMouseUp] {
                let event = try mouse(type, button: Int64(button))
                #expect(tap.consume(type, event))
            }
        }
        await drainMainQueue()
        #expect(actions == [124, 123])
    }

    @Test func markerAndUnboundButtonBypassCapture() throws {
        let tap = MouseEventTap()
        tap.output.perform = { _, _ in Issue.record("不应触发动作") }
        for type in [CGEventType.otherMouseDown, .otherMouseDragged, .otherMouseUp] {
            let unbound = try mouse(type, button: 8)
            #expect(!tap.consume(type, unbound))
            let marked = try mouse(type)
            marked.setIntegerValueField(.eventSourceUserData, value: EventOutput.marker)
            #expect(!tap.consume(type, marked))
        }
        let up = try mouse(.otherMouseUp)
        #expect(!tap.consume(.otherMouseUp, up))
    }

    @Test func rejectedActivationAndStopNeverSendToWrongApp() async throws {
        let tap = MouseEventTap()
        tap.config.buttons[4]?.click = .init(.shortcut, keyCode: 8, flags: 0x100000, clickThrough: true)
        tap.output.ownerPID = { _ in 7 }
        tap.output.frontPID = { 5 }
        var attempts = 0
        tap.output.activate = { _ in
            attempts += 1
            return attempts == 2
        }
        tap.output.perform = { _, _ in Issue.record("激活失败或暂停后不应发送快捷键") }
        for _ in 0..<2 {
            for type in [CGEventType.otherMouseDown, .otherMouseUp] {
                let event = try mouse(type, button: 4)
                #expect(tap.consume(type, event))
            }
            await drainMainQueue()
        }
        #expect(attempts == 2)
        tap.stop()
        tap.output.frontPID = { 7 }
        try await Task.sleep(for: .milliseconds(40))
    }

    @Test func realTimerFiresBeforeReleaseAndLocksLongPress() async throws {
        let tap = MouseEventTap()
        tap.config.buttons[3]?.moves["right"] = .init(.volumeUp, multiShot: true)
        tap.config.buttons[3]?.longPress.clickThrough = true
        var activationPoint: CGPoint?
        tap.output.ownerPID = { point in activationPoint = point; return 10 }
        tap.output.frontPID = { 10 }
        var actions = [BindingAction]()
        tap.output.perform = { action, _ in actions.append(action) }
        let down = try mouse(.otherMouseDown)
        #expect(tap.consume(.otherMouseDown, down))
        let jitter = try mouse(.otherMouseDragged, x: 3)
        #expect(tap.consume(.otherMouseDragged, jitter))
        let limit = ContinuousClock.now + .seconds(2)
        while actions.isEmpty && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
        #expect(activationPoint == CGPoint(x: 3, y: 0))
        #expect(actions == [.init(.launchApp, app: "ChatGPT", clickThrough: true)])
        for type in [CGEventType.otherMouseDragged, .otherMouseUp] {
            let event = try mouse(type, x: 50)
            #expect(tap.consume(type, event))
        }
        await drainMainQueue()
        #expect(actions.count == 1)
    }

    @Test func crossingDeadzoneCancelsTimerEvenBeforeMoveFires() async throws {
        let tap = MouseEventTap()
        tap.config.longPressPeriod = 0.08
        tap.config.buttons[3]?.moves["right"] = .init(.volumeUp, multiShot: true)
        var actions = [BindingAction]()
        tap.output.perform = { action, _ in actions.append(action) }
        let down = try mouse(.otherMouseDown)
        let drag = try mouse(.otherMouseDragged, x: 6)
        #expect(tap.consume(.otherMouseDown, down))
        #expect(tap.consume(.otherMouseDragged, drag))
        try await Task.sleep(for: .milliseconds(140))
        #expect(actions.isEmpty)
        let move = try mouse(.otherMouseDragged, x: 40)
        let up = try mouse(.otherMouseUp, x: 40)
        #expect(tap.consume(.otherMouseDragged, move))
        #expect(tap.consume(.otherMouseUp, up))
        await drainMainQueue()
        #expect(actions.map(\.kind) == [.volumeUp])
    }

    @Test(arguments: [2, 3, 4], [false, true])
    func stationaryMissionControlUsesTimerAndSkipsFocus(button: Int, pan: Bool) async throws {
        let tap = MouseEventTap()
        var rule = ButtonRule()
        rule.click = .init(.desktopLeft)
        rule.longPress = .init(.missionControl, clickThrough: true)
        rule.pan = pan
        tap.config.buttons[button] = rule
        tap.config.longPressPeriod = 0.07
        var actions = [ActionKind]()
        tap.output.ownerPID = { _ in Issue.record("系统动作无需激活窗口"); return nil }
        tap.output.perform = { action, _ in actions.append(action.kind) }
        tap.output.pan = { _, _ in Issue.record("静止长按不能平移") }
        for _ in 0..<2 {
            let down = try mouse(.otherMouseDown, button: Int64(button))
            let count = actions.count
            #expect(tap.consume(.otherMouseDown, down))
            let limit = ContinuousClock.now + .seconds(2)
            while actions.count == count && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
            #expect(actions.count == count + 1)
            #expect(tap.consume(.otherMouseDown, down))
            let up = try mouse(.otherMouseUp, button: Int64(button))
            #expect(tap.consume(.otherMouseUp, up))
            await drainMainQueue()
        }
        #expect(actions == [.missionControl, .missionControl])
    }

    @Test func panAndStopCancelMissionControlTimer() async throws {
        let tap = MouseEventTap()
        tap.config.longPressPeriod = 0.08
        tap.config.buttons[4]?.pan = true
        tap.config.buttons[4]?.panInertia = false
        tap.config.buttons[4]?.longPress = .init(.missionControl)
        tap.output.perform = { _, _ in Issue.record("平移或暂停后不能触发单击或长按") }
        var pans = [CGPoint]()
        tap.output.pan = { delta, _ in pans.append(delta) }
        let down = try mouse(.otherMouseDown, button: 4)
        let drag = try mouse(.otherMouseDragged, button: 4, x: 6)
        #expect(tap.consume(.otherMouseDown, down))
        #expect(tap.consume(.otherMouseDragged, drag))
        try await Task.sleep(for: .milliseconds(150))
        let up = try mouse(.otherMouseUp, button: 4, x: 6)
        #expect(tap.consume(.otherMouseUp, up))
        #expect(pans == [.init(x: -6, y: 0)])
        let next = try mouse(.otherMouseDown, button: 4)
        #expect(tap.consume(.otherMouseDown, next))
        tap.stop()
        try await Task.sleep(for: .milliseconds(150))
        #expect(!tap.consume(.otherMouseUp, up))
    }
}
