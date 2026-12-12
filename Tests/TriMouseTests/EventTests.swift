import CoreGraphics
import Foundation
import Testing
@testable import TriMouseCore

@MainActor
struct ShortcutTests {
    @Test(arguments: [123, 124, 125, 126] as [CGKeyCode])
    func controlArrow(_ key: CGKeyCode) {
        var events: [CGEvent] = []
        EventOutput.shortcut(key, .maskControl) { event, tap in
            #expect(tap == .cghidEventTap)
            #expect(event.getIntegerValueField(.eventSourceUserData) == EventOutput.marker)
            events.append(event)
        }
        let arrow: CGEventFlags = [.maskControl, .maskNumericPad, .maskSecondaryFn]
        #expect(events.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [59, Int64(key), Int64(key), 59])
        #expect(events.map(\.type) == [.flagsChanged, .keyDown, .keyUp, .flagsChanged])
        #expect(events.map(\.flags) == [.maskControl, arrow, arrow, []])
    }

    @Test func ordinaryShortcutReleasesInReverseOrder() {
        var events: [CGEvent] = []
        // 将导入的方向键改为普通键后，不能带出 NumericPad / Fn。
        EventOutput.shortcut(6, [.maskCommand, .maskShift, .maskSecondaryFn, .maskNumericPad]) { event, tap in
            #expect(tap == .cghidEventTap)
            #expect(event.getIntegerValueField(.eventSourceUserData) == EventOutput.marker)
            events.append(event)
        }
        let both: CGEventFlags = [.maskShift, .maskCommand]
        #expect(events.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [56, 55, 6, 6, 55, 56])
        #expect(events.map(\.flags) == [.maskShift, both, both, both, .maskShift, []])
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

    @Test func clickThroughConsumesWholePressAndWaitsForFocus() async throws {
        let tap = MouseEventTap()
        tap.config.buttons[3]?.click.clickThrough = true
        var actions = [String]()
        tap.output.ownerPID = { point in
            #expect(point.x == 2)
            return 7
        }
        tap.output.frontPID = { 5 }
        tap.output.activate = { pid in actions.append("activate \(pid)"); return true }
        tap.output.perform = { actions.append("key \($0.keyCode)") }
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
        tap.output.ownerPID = { _ in 10 }
        tap.output.frontPID = { 10 }
        tap.output.activate = { _ in Issue.record("不应请求激活"); return false }
        var actions = [BindingAction]()
        tap.output.perform = { actions.append($0) }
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

    @Test func markerAndUnboundButtonBypassCapture() throws {
        let tap = MouseEventTap()
        tap.output.perform = { _ in Issue.record("不应触发动作") }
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
        tap.config.buttons[4]?.click.clickThrough = true
        tap.output.ownerPID = { _ in 7 }
        tap.output.frontPID = { 5 }
        var attempts = 0
        tap.output.activate = { _ in
            attempts += 1
            return attempts == 2
        }
        tap.output.perform = { _ in Issue.record("激活失败或暂停后不应发送快捷键") }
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
        tap.output.perform = { actions.append($0) }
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
        tap.output.perform = { actions.append($0) }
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
}
