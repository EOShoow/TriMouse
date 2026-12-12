import Testing
import Foundation
import IOKit.hid
import CoreGraphics
@testable import TriMouseCore

struct WheelMotionTests {
    @Test(arguments: [60, 120, 144])
    func eightFramesAtAnyRefreshRate(_ hz: Int) throws {
        var settings = ScrollSettings()
        settings.smooth = true
        settings.lpfDura = 16
        let speed = try #require(ScrollEngine().process(delta: CGPoint(x: 0, y: 1),
            continuous: false, flags: [], inactive: false, settings: settings))
        #expect(speed.delta == CGPoint(x: 0, y: -10))
        var motion = WheelMotion(settings: settings)
        motion.feed(speed.delta, at: 10)
        var total = 0.0
        for frame in 1...Int(ceil(8 * Double(hz) / 60)) {
            #expect(motion.active)
            let output = motion.frame(at: 10 + Double(frame) / Double(hz))
            #expect(output.x == 0)
            if hz == 60 {
                if frame < 6 { #expect(output.y == -10) }
                else { #expect(output.y > -10 && output.y < 0) }
            }
            total += output.y
        }
        #expect(total == -65)
        #expect(!motion.active)
        #expect(motion.frame(at: 100) == .zero)
    }

    @Test func missingFramesAndReversalByAxis() {
        var motion = WheelMotion(settings: .init())
        motion.feed(CGPoint(x: 10, y: 10), at: 0)
        #expect(motion.frame(at: 1.0 / 60) == CGPoint(x: 10, y: 10))
        motion.feed(CGPoint(x: 10, y: -10), at: 1.0 / 60)
        #expect(motion.frame(at: 1) == CGPoint(x: 120, y: -65))
        #expect(!motion.active)
    }

    @Test func filteringSpreadsMotionWithoutExtraDistance() {
        var s = ScrollSettings()
        s.panelLpf = 4
        s.lpfDura = 16
        var motion = WheelMotion(settings: s)
        motion.feed(CGPoint(x: 0, y: 10), at: 0)
        let first = motion.frame(at: 8.0 / 60)
        #expect(first.y > 0 && first.y < 65)
        #expect(motion.active)
        #expect(first.y + motion.frame(at: 16.0 / 60).y == 65)
        #expect(!motion.active)
    }

    @Test func consumedModifiersIncludeLeftAndRightDeviceBits() throws {
        let modifiers = CGEventFlags(rawValue: UInt64(NX_DEVICELSHIFTKEYMASK | NX_DEVICERCMDKEYMASK))
        let output = try #require(ScrollEngine().process(delta: CGPoint(x: 0, y: 1),
            continuous: false, flags: [modifiers, .maskShift, .maskCommand, .maskAlternate],
            inactive: false, settings: .init()))
        #expect(output.flags == .maskAlternate)
        #expect(output.delta == CGPoint(x: 9.48, y: 0))
    }
}
