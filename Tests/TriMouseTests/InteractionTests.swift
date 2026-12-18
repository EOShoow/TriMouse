import Testing
import AppKit
@testable import TriMouseCore

@MainActor
struct InteractionTests {
    private func mouse(_ type: CGEventType, _ n: Int64 = 3, x: Double = 0, y: Double = 0,
                       flags: CGEventFlags = []) throws -> CGEvent {
        let e = try #require(CGEvent(source: nil))
        e.type = type
        e.flags = flags
        e.setIntegerValueField(.mouseEventButtonNumber, value: n)
        e.location = CGPoint(x: x, y: y)
        return e
    }

    @Test(arguments: [CGPoint(x: 1, y: 0), CGPoint(x: -1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 0, y: -1)])
    func dragZoom(_ unit: CGPoint) throws {
        let tap = MouseEventTap()
        tap.config.gestureThreshold = 40
        for direction in Direction.allCases {
            let zoomIn = direction == .up || direction == .right
            tap.config.buttons[3]?.moves[direction.rawValue] = .init(zoomIn ? .zoomIn : .zoomOut, multiShot: true)
        }
        var phases: [CGGesturePhase] = []
        var changes: [Double] = []
        tap.output.frontPID = { 50 }
        tap.output.ownerPID = { _ in 50 }
        tap.output.perform = { _, _ in Issue.record("缩放过程中不应触发单击或长按") }
        tap.output.pinch = { step, phase, point, pid in
            #expect(pid == 50 && point == CGPoint(x: 41 * unit.x, y: 41 * unit.y))
            changes.append(step)
            phases.append(phase)
            return true
        }
        for (type, distance) in [(CGEventType.otherMouseDown, 0.0), (.otherMouseDragged, 40),
                                 (.otherMouseDragged, 41), (.otherMouseDragged, 91), (.otherMouseDragged, 81),
                                 (.otherMouseUp, 81)] {
            let event = try mouse(type, x: unit.x * distance, y: unit.y * distance)
            #expect(tap.consume(type, event))
        }
        let sign = Double(unit.x - unit.y)
        #expect(phases == [.began, .changed, .changed, .changed, .ended])
        #expect(changes == [0, 0.002 * sign, 0.1 * sign, -0.02 * sign, 0])
    }

    @Test func panModifiersAndStop() throws {
        let tap = MouseEventTap()
        tap.config.scroll.commandGain = 3.162
        tap.config.buttons[4]?.pan = true
        var pans: [CGPoint] = []
        var phases: [CGGesturePhase] = []
        tap.output.ownerPID = { _ in 55 }
        tap.output.frontPID = { 66 }
        tap.output.activate = { _ in Issue.record("平移未启用穿透"); return false }
        tap.output.pan = { delta, _ in pans.append(delta) }
        tap.output.pinch = { _, phase, _, pid in
            #expect(pid == 55)
            phases.append(phase)
            return true
        }
        _ = tap.consume(.otherMouseDown, try mouse(.otherMouseDown, 4))
        _ = tap.consume(.otherMouseDragged, try mouse(.otherMouseDragged, 4, x: 10, flags: .maskCommand))
        _ = tap.consume(.otherMouseDragged, try mouse(.otherMouseDragged, 4, x: 10, y: 10, flags: .maskControl))
        tap.stop()
        #expect(pans == [CGPoint(x: -10 * 3.162, y: 0)])
        #expect(phases == [.began, .changed, .cancelled])
    }

    @Test(arguments: [true, false], [1, -1])
    func controlWheelPhysicalDirection(inverted: Bool, direction: Int) throws {
        let raw = direction * (inverted ? -1 : 1)
        let e = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2,
                                     wheel1: Int32(raw * 7), wheel2: -3, wheel3: 0))
        e.flags = .maskControl
        e.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(raw * 45))
        e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(raw) * 4.5)
        MouseEventTap.normalizeControlWheel(e, inverted: inverted)
        #expect(e.getIntegerValueField(.scrollWheelEventDeltaAxis1) == Int64(direction * 7))
        #expect(e.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == Int64(direction * 45))
        #expect(e.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1) == Double(direction) * 4.5)
        #expect(e.getIntegerValueField(.scrollWheelEventDeltaAxis2) == -3)
        #expect(e.flags.contains(.maskControl))
        var s = ScrollSettings()
        s.smooth = true
        #expect(s.controlZoom(MouseEventTap.notches(e).y, flags: e.flags, pan: false) == Double(direction) * 0.05)
    }

    @Test func wheelUnitAndControl() throws {
        let e = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2,
                                     wheel1: 7, wheel2: -3, wheel3: 0))
        #expect(MouseEventTap.notches(e) == CGPoint(x: -1, y: 1))
        var s = ScrollSettings()
        s.verticalSliders = true
        s.horizontalSliders = true
        let delta = CGPoint(x: 0, y: 1)
        #expect(s.sliderIncrement(delta, flags: .maskControl) == nil)
        #expect(s.sliderIncrement(delta, flags: .maskShift) == true)
        s.horizontalSliderReverse = true
        #expect(s.sliderIncrement(delta, flags: .maskShift) == false)
        #expect(s.sliderIncrement(delta, flags: []) == true)
        #expect(s.controlZoom(1, flags: .maskControl, pan: false) == nil)
        s.smooth = true
        #expect(s.controlZoom(1, flags: .maskControl, pan: false) == 0.05)
        #expect(s.controlZoom(-1, flags: [.maskControl, .maskCommand], pan: false) == -0.05 * s.commandGain)
    }

    @Test func distinctKeyboardScopesAndStaleName() throws {
        let a = KeyboardKey.home, b = KeyboardKey.rightOption, c = KeyboardKey.rightControl
        let devices: [[String: Any]] = [("K1", b), ("K2", c)].map { product, dest in
            ["name": ["product": product], "subItemsSrc": [a], "subItemsDst": [dest]]
        }
        let actions: [Any] = [2, ["actionSel": 24, "appName": "Old"], 3, ["actionSel": 43, "appName": "Example"]]
        let buttons: [Any] = [3, [0, [["LongPress": [String: String]()], Array(actions.prefix(2))] as [Any]] as [Any],
                              4, [0, [["LongPress": [String: String]()], Array(actions.suffix(2))] as [Any]] as [Any]]
        let root: [String: Any] = ["keyboards": ["subGlobalEn": true, "keyboards": devices] as [String: Any],
                                    "appitems": ["apps": ["": ["btn": buttons]]]]
        let data = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        let cfg = try #require(BetterMouseImporter.parse(data).config)
        #expect(cfg.keyboard.mappings.map(\.deviceProduct) == ["K1", "K2"])
        #expect(cfg.buttons[3]?.longPress.kind == .missionControl)
        #expect(cfg.buttons[4]?.longPress.app == "Example")
    }
}
