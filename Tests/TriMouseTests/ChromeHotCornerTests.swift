import AppKit
import Testing
@testable import TriMouseCore

@MainActor
struct ChromeHotCornerTests {
    @MainActor
    private final class Fixture {
        var settings = ChromeCornerSettings()
        var now = 0.0
        var point = CGPoint.zero
        var chrome: pid_t? = 42
        var pressed = false
        var displayQueries = 0
        var focusQueries = 0
        var work: [DispatchWorkItem] = []
        var delays: [Double] = []
        var actions: [pid_t] = []

        lazy var corner = ChromeHotCorner(environment: .init(
            displays: { [unowned self] in
                displayQueries += 1
                return [CGRect(x: 0, y: 0, width: 100, height: 100),
                        CGRect(x: -100, y: -20, width: 100, height: 100)]
            },
            pointer: { [unowned self] in point },
            frontChrome: { [unowned self] in focusQueries += 1; return chrome },
            buttonsPressed: { [unowned self] in pressed },
            now: { [unowned self] in now },
            schedule: { [unowned self] in delays.append($0); work.append($1) }
        ))

        init() { settings.enabled = true }

        func move(_ x: Double = 99, _ y: Double = 1) {
            point = CGPoint(x: x, y: y)
            corner.move(to: point, settings: settings) { [unowned self] in actions.append($0) }
        }
    }

    @Test func dwellAndRearm() {
        let f = Fixture()
        f.move(94, 6)
        f.move()
        #expect(f.delays == [0.2])
        #expect(f.actions.isEmpty)
        f.work.first?.perform()
        #expect(f.actions == [42])

        f.now = 1
        f.move(76, 24)
        f.move()
        #expect(f.work.count == 1)
        f.move(75, 24)
        f.move()
        f.work.last?.perform()
        #expect(f.actions == [42, 42])

        f.move(99, 25)
        f.now = 1.59
        f.move()
        #expect(f.work.count == 2)
        f.now = 1.6
        f.move()
        #expect(f.work.count == 3)
    }

    @Test func dwellCannotCrossDisplaysOrSurviveExit() {
        let f = Fixture()
        f.move()
        f.move(93, 0)
        f.move()
        f.move(-2, -18)
        #expect(f.work.count == 3)
        #expect(f.work.map(\.isCancelled) == [true, true, false])
        f.work.last?.perform()
        #expect(f.actions == [42])
        f.now = 1
        f.move(100, 0)
        f.point = CGPoint(x: -2, y: -18)
        f.work.last?.perform()
        #expect(f.actions == [42])
    }

    @Test func requiresChromeAndNoButtonsAtBothEnds() {
        let f = Fixture()
        f.chrome = nil
        f.move()
        f.chrome = 42
        f.pressed = true
        f.move()
        #expect(f.work.isEmpty)

        f.pressed = false
        f.move()
        f.chrome = 43
        f.work.last?.perform()
        f.move()
        f.pressed = true
        f.work.last?.perform()
        f.pressed = false
        f.move()
        f.chrome = nil
        f.work.last?.perform()
        #expect(f.work.count == 3)
        #expect(f.actions.isEmpty)
    }

    @Test func resetAndDisableCancelDwell() {
        let f = Fixture()
        f.move()
        f.corner.reset()
        f.move()
        f.settings.enabled = false
        f.move()
        #expect(f.work.count == 2)
        #expect(f.work.map(\.isCancelled) == [true, true])
        f.work.forEach { $0.perform() }
        #expect(f.actions.isEmpty)
    }

    @Test func outsideCornerAvoidsRepeatedLookups() {
        let f = Fixture()
        #expect(!ChromeCornerSettings().enabled)
        for _ in 0..<100 {
            f.move(50, 50)
            f.move(99, 7)
            f.move(101, 1)
        }
        #expect(f.displayQueries == 1)
        #expect(f.focusQueries == 0)
        #expect(f.work.isEmpty)
    }
}
