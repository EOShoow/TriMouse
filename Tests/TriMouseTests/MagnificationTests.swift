import AppKit
import CoreGraphics
import Testing
@testable import TriMouseCore

@MainActor
struct MagnificationTests {
    @Test(arguments: [0.125, -0.087, 0.001])
    func roundTripThroughAppKit(_ amount: Double) throws {
        let point = CGPoint(x: -41.5, y: 72.25)
        let target: pid_t = 121
        let events = try #require(Magnification.sequence(amount, at: point, to: target))
        let expected: [NSEvent.Phase] = [.began, .changed, .ended]
        #expect(events.count == expected.count)
        for (event, phase) in zip(events, expected) {
            #expect(event.location == point)
            #expect(event.flags.isEmpty)
            #expect(event.getIntegerValueField(.eventTargetUnixProcessID) == Int64(target))
            #expect(event.getIntegerValueField(.eventSourceUserData) == EventOutput.marker)
            let data = try #require(event.data)
            let copy = try #require(CGEvent(withDataAllocator: nil, data: data))
            for value in [event, copy] {
                let decoded = try #require(NSEvent(cgEvent: value))
                try #require(decoded.type == .magnify)
                #expect(decoded.phase == phase)
                #expect(abs(decoded.magnification - (phase == .changed ? amount : 0)) < 1e-6)
            }
        }
    }

    @Test func continuousGestureAndCancellation() throws {
        let begin = try #require(Magnification.event(0.15, phase: .began, at: .zero, to: 11))
        let cancel = try #require(Magnification.event(0, phase: .cancelled, at: .zero, to: 11))
        let first = try #require(NSEvent(cgEvent: begin))
        try #require(first.type == .magnify)
        #expect(first.phase == .began)
        #expect(abs(first.magnification - 0.15) < 1e-6)
        #expect(NSEvent(cgEvent: cancel)?.phase == .cancelled)
    }

    @Test func invalidEventsAreRejected() {
        #expect(Magnification.sequence(0.1, at: .zero, to: 0) == nil)
        #expect(Magnification.sequence(.nan, at: .zero, to: 1) == nil)
        #expect(Magnification.sequence(-1, at: .zero, to: 1) == nil)
        #expect(Magnification.sequence(0, at: .zero, to: 1) == nil)
        #expect(Magnification.event(0, phase: .none, at: .zero, to: 1) == nil)
    }
}
