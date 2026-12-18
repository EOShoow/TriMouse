import Testing
import Foundation
import CoreGraphics
@testable import TriMouseCore

final class ScrollTests {
    let engine = ScrollEngine()
    let delta = CGPoint(x: 0, y: 1)
    func process(_ flags: CGEventFlags = [], continuous: Bool = false, inactive: Bool = false,
                 settings: ScrollSettings = .init()) -> ScrollEngine.Output? {
        engine.process(delta: delta, continuous: continuous, flags: flags, inactive: inactive, settings: settings)
    }

    @Test func testCGEventFieldsWithoutPosting() throws {
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line,
                                        wheelCount: 2, wheel1: 1, wheel2: 0, wheel3: 0))
        let output = try #require(process(.maskCommand))
        output.apply(to: event)
        #expect(event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == -9)
        #expect(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -95)
        #expect(abs(event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1) + 9.48) < 0.0001)
        #expect(!event.flags.contains(.maskCommand))
        try #require(process(.maskShift)).apply(to: event)
        #expect(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == 0)
        #expect(event.getIntegerValueField(.scrollWheelEventDeltaAxis2) == 3)
    }

    @Test func testSingleNotchCadence() throws {
        let fast = try #require(engine.process(delta: delta, continuous: false, flags: [],
                                      inactive: false, settings: .init(), interval: 0.02))
        #expect(fast.delta.y < -3)
        let slow = try #require(engine.process(delta: delta, continuous: false, flags: [],
                                      inactive: false, settings: .init(), interval: 1))
        #expect(slow.delta.y == -3)
    }

    @Test func testContinuousAlwaysPasses() {
        #expect(process([.maskShift, .maskCommand], continuous: true, inactive: true) == nil)
    }
    @Test func testVerticalReverse() {
        #expect(process()?.delta.y == -3)
        #expect(!process()!.smooth)
    }
    @Test func testShiftUsesHorizontalAxisAndRemovesShift() {
        let event = process([.maskShift, .maskAlternate])
        #expect(event?.delta == CGPoint(x: 3, y: 0))
        #expect(event?.flags == .maskAlternate)
        var settings = ScrollSettings()
        settings.horizontalReverse = true
        #expect(process(.maskShift, settings: settings)?.delta.x == 3)
        settings.shiftReverse = true
        #expect(process(.maskShift, settings: settings)?.delta.x == -3)
        let horizontal = engine.process(delta: CGPoint(x: 1, y: 0), continuous: false, flags: [],
                                        inactive: false, settings: settings)
        #expect(horizontal?.delta == CGPoint(x: -1, y: 0))
    }
    @Test func testCommandGain() {
        #expect(process(.maskCommand)?.delta.y == -9.48)
        #expect(process(.maskCommand)?.flags == [])
    }
    @Test func testControlPassBeatsModifiers() {
        #expect(process([.maskControl, .maskCommand, .maskShift]) == nil)
    }
    @Test func testInactiveWindow() {
        #expect(process(inactive: true)?.forwardToWindow == true)
        var s = ScrollSettings()
        s.scrollThrough = false
        #expect(process(inactive: true, settings: s)?.forwardToWindow == true)
        #expect(process(settings: s) != nil)
    }
    @Test func testCurveAndSmoothing() {
        var s = ScrollSettings()
        s.smooth = true
        s.smoothSpeed = 20
        s.smoothAcceleration = 0.5
        let output = engine.process(delta: CGPoint(x: 0, y: 2), continuous: false, flags: [], inactive: false, settings: s)
        #expect(output?.delta.y == -60)
        #expect(output?.smooth == true)
    }
    @Test func testUnderPointerPrecedesFrontmostAndDisablesScroll() {
        var c = TriMouseConfig()
        c.profiles["spot", default: AppProfile()].scrollEnabled = false
        c.profiles["screen", default: AppProfile()].smooth = true
        let blocked = PerAppProfileResolver.resolve(c, underPointer: "spot", frontmost: "screen")
        #expect(process(settings: blocked.scroll) == nil)
        let front = PerAppProfileResolver.resolve(c, underPointer: nil, frontmost: "screen")
        #expect(front.scroll.smooth)
        #expect(front.scroll.verticalReverse)
        #expect(PerAppProfileResolver.resolve(c, underPointer: "other", frontmost: "screen") == c)
    }
    @Test func testDampingStopsAndReverses() {
        var d = ScrollDamping()
        d.feed(CGPoint(x: 40, y: -12))
        var sum = CGPoint.zero
        for _ in 0..<100 {
            let frame = d.frame()
            sum.x += frame.x
            sum.y += frame.y
        }
        #expect(sum == CGPoint(x: 40, y: -12))
        #expect(!d.active)
        d.feed(CGPoint(x: 0, y: 55))
        d.feed(CGPoint(x: 0, y: -0.5))
        #expect(d.frame().y == -1)
        #expect(!d.active)
    }
}

final class GestureTests {
    var engine = ButtonGestureEngine()
    var config = TriMouseConfig()
    func press(_ n: Int) {
        #expect((engine.down(n, at: .zero, time: 0, config: config)) == true)
    }

    @Test func testClickAndUnbound() {
        #expect((!engine.down(5, at: .zero, time: 0, config: config)) == true)
        press(3)
        #expect(engine.up(3, time: 0.19) == [.perform(.init(.desktopRight))])
        #expect(engine.up(3, time: 0.2).isEmpty)
    }
    @Test func testClickThroughForAdditionalButton() {
        let action = BindingAction(.mute, clickThrough: true)
        config.buttons[6, default: ButtonRule()].click = action
        press(6)
        #expect(engine.up(6, time: 0.1) == [.perform(action)])
    }
    @Test func testNoClickOnHoldOnlyBinding() {
        config.buttons[3]?.click = .init()
        press(3)
        #expect(engine.up(3, time: 0.1).isEmpty)
    }
    @Test func testLongPressOnlyOnce() {
        config.buttons[3]?.moves["right"] = .init(.zoomIn, multiShot: true)
        press(3)
        #expect(engine.drag(3, to: CGPoint(x: 3, y: 4), time: 0.15).isEmpty)
        #expect(engine.tick(3, time: 0.19).isEmpty)
        #expect(engine.tick(3, time: 0.2) == [.perform(.init(.launchApp, app: "ChatGPT"))])
        #expect(engine.tick(3, time: 0.21).isEmpty)
        #expect(engine.drag(3, to: CGPoint(x: 90, y: 0), time: 0.22).isEmpty)
        #expect(engine.up(3, time: 1).isEmpty)
    }
    @Test(arguments: [2, 3, 4, 9], [true, false])
    func missionControlOnlyOnce(button: Int, pan: Bool) {
        var engine = ButtonGestureEngine()
        var config = TriMouseConfig()
        var rule = ButtonRule()
        rule.click = .init(.mute)
        rule.longPress = .init(.missionControl)
        rule.pan = pan
        rule.panInertia = false
        config.buttons[button] = rule
        engine.down(button, at: .zero, time: 0, config: config)
        #expect(engine.longPressDeadline(button) == 0.2)
        #expect(engine.drag(button, to: .init(x: 3, y: 4), time: 0.199).isEmpty)
        #expect(engine.tick(button, time: 0.2) == [.perform(rule.longPress)])
        #expect(engine.longPressDeadline(button) == nil)
        #expect(engine.tick(button, time: 0.4).isEmpty)
        #expect(engine.up(button, at: .init(x: 60, y: 4), time: 0.5).isEmpty)

        engine.down(button, at: .zero, time: 0, config: config)
        let move = engine.drag(button, to: .init(x: 6, y: 0), time: 0.199)
        #expect(move == (pan ? [.pan(.init(x: -6, y: 0))] : []))
        #expect(engine.longPressDeadline(button) == nil)
        #expect(engine.tick(button, time: 0.3).isEmpty)
        #expect(engine.up(button, time: 0.4).isEmpty)

        engine.down(button, at: .zero, time: 0, config: config)
        #expect(engine.up(button, time: 0.199) == [.perform(rule.click)])
        engine.down(button, at: .zero, time: 0, config: config)
        #expect(engine.up(button, time: 0.2) == [.perform(rule.longPress)])
        engine.down(button, at: .zero, time: 0, config: config)
        #expect(engine.drag(button, to: .init(x: 30, y: 0), time: 0.21) == [.perform(rule.longPress)])
        #expect(engine.up(button, time: 0.3).isEmpty)
    }

    @Test func testGestureClaimsPressBeforeFirstAction() {
        config.buttons[3]?.moves["right"] = .init(.volumeUp, multiShot: true)
        press(3)
        #expect(engine.longPressDeadline(3) == 0.2)
        #expect(engine.drag(3, to: .init(x: 6, y: 0), time: 0.199).isEmpty)
        #expect(engine.longPressDeadline(3) == nil)
        #expect(engine.tick(3, time: 0.2).isEmpty)
        #expect(engine.drag(3, to: .init(x: 32, y: 0), time: 0.3) == [.perform(config.buttons[3]!.moves["right"]!)])
        #expect(engine.up(3, time: 0.4).isEmpty)
        press(3)
        #expect(engine.drag(3, to: .init(x: -6, y: 0), time: 0.05).isEmpty)
        #expect(engine.up(3, at: .zero, time: 0.1).isEmpty)
    }
    @Test func testLongPressOnReleaseWhenTimerDelayed() {
        press(3)
        #expect(engine.up(3, time: 0.3) == [.perform(config.buttons[3]!.longPress)])
    }
    @Test func testFourDirectionsAndRepeat() {
        let cases: [(Direction, CGPoint)] = [(.up, .init(x: 0, y: -40)), (.down, .init(x: 0, y: 40)),
            (.left, .init(x: -40, y: 0)), (.right, .init(x: 40, y: 0))]
        for (index, pair) in cases.enumerated() {
            let action = BindingAction(.shortcut, keyCode: UInt16(index), multiShot: true)
            config.buttons[3]?.moves[pair.0.rawValue] = action
            press(3)
            #expect(engine.drag(3, to: pair.1, time: 0.1) == [.perform(action)])
            let next = CGPoint(x: 2 * pair.1.x, y: 2 * pair.1.y)
            #expect(engine.drag(3, to: next, time: 0.3) == [.perform(action)])
            #expect(engine.up(3, time: 0.4).isEmpty)
        }
    }
    @Test func testSingleShotSuppressesLongPressAndClick() {
        config.buttons[3]?.moves["right"] = .init(.zoomIn)
        press(3)
        #expect(engine.drag(3, to: .init(x: 50, y: 1), time: 0.1) == [.perform(.init(.zoomIn))])
        #expect(engine.drag(3, to: .init(x: 100, y: 2), time: 0.15).isEmpty)
        #expect(engine.tick(3, time: 1).isEmpty)
        #expect(engine.up(3, time: 1.1).isEmpty)
    }
    @Test func testButtonFourWithinDeadzoneClicks() {
        config.buttons[4]?.pan = true
        press(4)
        #expect(engine.drag(4, to: CGPoint(x: 3, y: 4), time: 0.1).isEmpty)
        #expect(engine.up(4, time: 0.4) == [.perform(.init(.desktopLeft))])
    }
    @Test func testPanSuppressesClickAndProducesMomentum() {
        config.buttons[4]?.pan = true
        press(4)
        #expect(engine.drag(4, to: .init(x: 9, y: 2), time: 0.1) == [.pan(.init(x: -9, y: 2))])
        #expect(engine.up(4, time: 0.12) == [.inertia(.init(x: -27, y: 6))])
    }
    @Test func testPanAxesAndMomentum() {
        config.buttons[4]?.pan = true
        for horizontal in [true, false] {
            config.buttons[4]?.panInvertHorizontal = horizontal
            config.buttons[4]?.panInvertVertical = !horizontal
            press(4)
            let sign: CGFloat = horizontal ? 1 : -1
            #expect(engine.drag(4, to: .init(x: 9, y: -2), time: 0.1) == [.pan(.init(x: 9 * sign, y: -2 * sign))])
            #expect(engine.drag(4, to: .zero, time: 0.2) == [.pan(.init(x: -9 * sign, y: 2 * sign))])
            #expect(engine.up(4, time: 0.22) == [.inertia(.init(x: -27 * sign, y: 6 * sign))])
        }
    }
    @Test func testInvertedPanWithoutMomentum() {
        config.buttons[4]?.pan = true
        config.buttons[4]?.panInvertHorizontal = true
        config.buttons[4]?.panInvertVertical = true
        config.buttons[4]?.panInertia = false
        press(4)
        #expect(engine.drag(4, to: .init(x: 10, y: 6), time: 0.1) == [.pan(.init(x: 10, y: -6))])
        #expect(engine.up(4, time: 0.11).isEmpty)
    }
    @Test func testPanDeadzoneAndCoalescedRelease() {
        config.buttons[4]?.pan = true
        config.buttons[4]?.panInertia = false
        press(4)
        #expect(engine.up(4, at: .init(x: 3, y: 4), time: 0.1) == [.perform(config.buttons[4]!.click)])
        press(4)
        #expect(engine.up(4, at: .init(x: 6, y: 0), time: 0.1) == [.pan(.init(x: -6, y: 0))])
        press(4)
        #expect(engine.drag(4, to: .init(x: 6, y: 0), time: 0.1) == [.pan(.init(x: -6, y: 0))])
        #expect(engine.drag(4, to: .zero, time: 0.15) == [.pan(.init(x: 6, y: 0))])
        #expect(engine.up(4, time: 0.2).isEmpty)
    }
}

final class CursorTests {
    @Test func testDragDeadzoneReleasesPermanently() {
        var engine = CursorEngine()
        engine.leftDown(at: .zero)
        #expect((engine.suppressDrag(at: .init(x: 1, y: 1), deadzone: 4)) == true)
        #expect((!engine.suppressDrag(at: .init(x: 4, y: 1), deadzone: 4)) == true)
        #expect((!engine.suppressDrag(at: .zero, deadzone: 4)) == true)
    }
    @Test func testFractionalGainAndDisable() {
        var engine = CursorEngine(), settings = CursorSettings()
        settings.enabled = true
        settings.gain = 0.5
        let p = CGPoint(x: 1, y: 0)
        let first = engine.scaled(p, settings: settings)
        #expect(first.x + engine.scaled(p, settings: settings).x == 1)
        settings.enabled = false
        #expect(engine.scaled(p, settings: settings) == p)
    }
}
