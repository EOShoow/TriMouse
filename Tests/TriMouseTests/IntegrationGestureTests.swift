import AppKit
import Testing
@testable import TriMouseCore

@MainActor
struct IntegrationGestureTests {
    @MainActor private final class Fixture {
        let tap = MouseEventTap()
        var middle: MiddleClick { tap.middle }
        var settings: MiddleClickSettings { tap.config.middleClick }
        var pid: pid_t = 21
        var busy = false
        var sent: [CGEvent] = []
        var point = CGPoint(x: 123, y: 456)

        init() {
            tap.config.middleClick.enabled = true
            middle.front = { [unowned self] in (pid, "org.example.test") }
            middle.pressed = { [unowned self] in busy }
            middle.pointer = { [unowned self] in point }
            middle.post = { [unowned self] in sent.append($0) }
        }

        func frame(_ count: Int, _ time: Double, x: Double = 0) {
            let points = (0..<count).map { CGPoint(x: 0.2 + Double($0) * 0.1 + x, y: 0.5) }
            middle.frame(.init(device: 1, time: time, points: points), settings: settings)
        }

        func mouse(_ type: CGEventType, at time: Double) -> CGEvent {
            let e = CGEvent(source: nil)!
            e.type = type
            e.flags = .maskAlternate
            e.location = point
            _ = middle.remap(type, e, now: time, settings: settings)
            return e
        }
    }

    @Test func tapOnceWhenAllFingersLift() {
        let f = Fixture()
        f.frame(1, 0)
        f.frame(3, 0.05)
        f.frame(3, 0.10, x: 0.007)
        f.frame(2, 0.14)
        #expect(f.sent.isEmpty)
        f.frame(0, 0.15)
        f.frame(0, 0.16)
        #expect(f.sent.map(\.type) == [.otherMouseDown, .otherMouseUp])
        #expect(f.sent.allSatisfy { $0.getIntegerValueField(.mouseEventButtonNumber) == 2 &&
            $0.getIntegerValueField(.mouseEventClickState) == 1 && $0.location == f.point })
    }

    @Test func swipesExtraFingerLongPressAndRetouchNeverTap() {
        let f = Fixture()
        for count in [2, 4] {
            f.frame(count, 0)
            if count == 4 { f.frame(3, 0.08) }
            f.frame(0, 0.13)
        }
        f.frame(3, 0)
        f.frame(3, 0.1, x: 0.08)
        f.frame(3, 0.13)
        f.frame(0, 0.14)
        f.frame(3, 0)
        f.frame(0, 0.31)
        f.frame(3, 0)
        f.frame(1, 0.08)
        f.frame(3, 0.11)
        f.frame(0, 0.14)
        #expect(f.sent.isEmpty)
    }

    @Test func appAndMouseSafety() {
        let f = Fixture()
        f.frame(3, 0)
        f.pid += 1
        f.frame(0, 0.1)
        f.frame(3, 0)
        f.busy = true
        f.frame(0, 0.1)
        f.busy = false
        for type in [CGEventType.scrollWheel, .otherMouseDown] {
            f.frame(3, 0)
            #expect(f.mouse(type, at: 0.02).type == type)
            f.frame(0, 0.04)
        }
        f.tap.config.middleClick.ignoredAppBundles = ["org.example.test"]
        f.frame(3, 0)
        #expect(f.mouse(.leftMouseDown, at: 0.03).type == .leftMouseDown)
        f.frame(0, 0.12)
        #expect(f.sent.isEmpty)
    }

    @Test func physicalClicksPairAfterLiftAndDoNotRepeat() {
        for left in [true, false] {
            let f = Fixture()
            f.frame(3, 1)
            let down = f.mouse(left ? .leftMouseDown : .rightMouseDown, at: 1.02)
            f.frame(0, 1.05)
            let drag = f.mouse(left ? .leftMouseDragged : .rightMouseDragged, at: 1.06)
            let up = f.mouse(left ? .leftMouseUp : .rightMouseUp, at: 1.3)
            #expect([down.type, drag.type, up.type] == [.otherMouseDown, .otherMouseDragged, .otherMouseUp])
            #expect([down, drag, up].allSatisfy {
                $0.flags.contains(.maskAlternate) && $0.getIntegerValueField(.mouseEventButtonNumber) == 2
            })
            #expect(f.sent.isEmpty)
            #expect(f.mouse(.leftMouseDown, at: 1.4).type == .leftMouseDown)
        }
    }

    @Test func customCountAndPhysicalOnly() {
        let f = Fixture()
        f.tap.config.middleClick.fingers = 4
        f.tap.config.middleClick.tapToClick = false
        f.frame(4, 0)
        f.frame(0, 0.1)
        #expect(f.sent.isEmpty)
        f.frame(3, 1)
        #expect(f.mouse(.leftMouseDown, at: 1.05).type == .leftMouseDown)
        f.frame(0, 1.1)
        f.frame(4, 2)
        #expect(f.mouse(.leftMouseDown, at: 2.05).type == .otherMouseDown)
        f.tap.stop()
        f.tap.stop()
        #expect(f.sent.map(\.type) == [.otherMouseUp])
    }

    @Test func companionsAndTimeoutCancelPendingActions() {
        let f = Fixture()
        f.tap.config.chromeCorner.enabled = true
        f.frame(3, 1)
        f.tap.setCompanions(middleClick: true, hammerspoon: false)
        f.frame(0, 1.05)
        #expect(f.tap.cornerEnabled && !f.tap.trackpadRunning)
        f.tap.setCompanions(middleClick: false, hammerspoon: true)
        #expect(!f.tap.cornerEnabled)
        f.frame(3, 2)
        _ = f.tap.consume(.tapDisabledByTimeout, CGEvent(source: nil)!)
        f.frame(0, 2.1)
        #expect(f.sent.isEmpty)
    }

    @Test func chromeDispatchAndCancellation() {
        let f = Fixture()
        let point = CGPoint(x: 99, y: 1)
        var jobs: [DispatchWorkItem] = []
        var actions: [BindingAction] = []
        f.tap.output.frontPID = { 44 }
        f.tap.output.perform = { action, target in
            #expect(target?.targetPID == 44)
            actions.append(action)
        }
        f.tap.hotCorner = ChromeHotCorner(environment: .init(
            displays: { [CGRect(x: 0, y: 0, width: 100, height: 100)] },
            pointer: { point }, frontChrome: { 44 }, buttonsPressed: { false },
            schedule: { _, job in jobs.append(job) }))
        f.tap.config.chromeCorner.enabled = true
        let e = CGEvent(source: nil)!
        e.location = point
        for i in 0..<4 {
            _ = f.tap.consume(.mouseMoved, e)
            if i == 0 {
                f.tap.setCompanions(middleClick: false, hammerspoon: true)
                _ = f.tap.consume(.mouseMoved, e)
                f.tap.setCompanions(middleClick: false, hammerspoon: false)
            }
            if i == 1 { f.tap.config.chromeCorner.dwell = 0.3 }
            if i == 2 { f.tap.stop() }
            jobs.last?.perform()
        }
        #expect(jobs.count == 4)
        #expect(actions == [BindingAction(.shortcut, keyCode: 31, flags: CGEventFlags([.maskShift, .maskCommand]).rawValue)])
    }

    @Test func decodeLegacyAndPartialSettings() throws {
        let old = try ConfigStore.decode(Data(#"{"version":1}"#.utf8))
        #expect(!old.middleClick.enabled && !old.chromeCorner.enabled)
        let data = Data(#"{"middleClick":{"enabled":true},"chromeCorner":{"enabled":true}}"#.utf8)
        let value = try ConfigStore.decode(data)
        #expect(value.middleClick.fingers == 3 && value.middleClick.tapToClick)
        #expect(value.chromeCorner.dwell == 0.2 && value.chromeCorner.size == 6)
        #expect(try ConfigStore.decode(JSONEncoder().encode(value)) == value)
        for json in [#"{"middleClick":{"fingers":1}}"#, #"{"chromeCorner":{"dwell":-42}}"#] {
            #expect(throws: ConfigStore.StoreError.self) { try ConfigStore.decode(Data(json.utf8)) }
        }
    }
}
