import CoreGraphics
import Foundation
import Testing
@testable import TriMouseCore

struct TrackpadSourceTests {
    private func decode(_ phases: [Int32], y: Float = 0.5) -> [CGPoint]? {
        var data = Data(count: 96 * phases.count)
        return data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            for (index, phase) in phases.enumerated() {
                let offset = 96 * index
                bytes.storeBytes(of: phase, toByteOffset: offset + 20, as: Int32.self)
                bytes.storeBytes(of: Float(index) / 8, toByteOffset: offset + 32, as: Float.self)
                bytes.storeBytes(of: y, toByteOffset: offset + 36, as: Float.self)
            }
            return TouchFrame.contacts(bytes.baseAddress, count: phases.count)
        }
    }

    @Test func keepNewAndHeldContactsIncludingStationaryTouches() {
        #expect(decode([2, 3, 4, 4, 5]) == [
            CGPoint(x: 0.125, y: 0.5), CGPoint(x: 0.25, y: 0.5), CGPoint(x: 0.375, y: 0.5)
        ])
        #expect(decode([4, 4, 4])?.count == 3)
    }

    @Test func liftAndZeroCountBothDeliverEmptyFrame() {
        #expect(decode([0, 1, 2, 5, 6, 7]) == [])
        #expect(TouchFrame.contacts(nil, count: 0) == [])
    }

    @Test func malformedFramesAreNotMistakenForRelease() {
        #expect(TouchFrame.contacts(nil, count: 3) == nil)
        #expect(decode(Array(repeating: 4, count: 33)) == nil)
        #expect(decode([8]) == nil)
        #expect(decode([4, 4, 4], y: .nan) == nil)
    }
}
