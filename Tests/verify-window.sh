#!/bin/bash
# 可选的 AppKit 实机验证。只在前台自建空白视图内发捏合和中键，快捷键仅发往测试进程，不安装系统监听。
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/local-env.sh
bin="$(swift build --show-bin-path)"
if [[ -f "$bin/TriMouseCore.o" ]]; then
  core=(-I "$bin" "$bin/TriMouseCore.o")
else
  core=(-I "$bin/Modules" "$bin"/TriMouseCore.build/*.swift.o)
fi
swiftc -swift-version 6 -parse-as-library "${core[@]}" -o "$TMPDIR/test-window" - <<'SWIFT'
import AppKit
@testable import TriMouseCore

@MainActor
final class Receiver: NSView {
    var middle: [NSEvent.EventType] = []
    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 { middle.append(event.type) }
    }
    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { middle.append(event.type) }
    }
    var phases: [NSEvent.Phase] = []
    var amounts: [Double] = []
    override func magnify(with event: NSEvent) {
        phases.append(event.phase)
        amounts.append(Double(event.magnification))
    }
}

@main struct WindowTest {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let original = NSWorkspace.shared.frontmostApplication
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 350, height: 150),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "TriMouse · 捏合和中键验证"
        window.center()
        let view = Receiver(frame: NSRect(x: 0, y: 0, width: 350, height: 150))
        view.addSubview(NSTextField(labelWithString: "测试完成后窗口会自动关闭"))
        window.contentView = view
        app.finishLaunching()
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        func wait(_ interval: Double) {
            let end = Date(timeIntervalSinceNow: interval)
            while Date() < end {
                if let e = app.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) { app.sendEvent(e) }
            }
        }
        wait(0.3)
        let point = CGPoint(x: window.frame.midX, y: CGDisplayBounds(CGMainDisplayID()).height - window.frame.midY)
        guard window.isKeyWindow, app.isActive, Magnification.owns(point, pid: getpid()) else {
            print("未获得测试窗口焦点，跳过")
            exit(2)
        }
        // 将构造的鼠标事件只交给内存引擎。仅由缩放输出路径向本测试视图发手势。
        let tap = MouseEventTap()
        var rule = ButtonRule()
        rule.moves["right"] = BindingAction(.zoomIn, multiShot: true)
        tap.config.buttons = [3: rule]
        tap.config.gestureThreshold = 40
        var sent = true
        tap.output.activate = { _ in false }
        tap.output.perform = { _, _ in sent = false }
        tap.output.pinch = { amount, phase, location, target in
            guard target == getpid(), app.isActive, window.isKeyWindow else { return false }
            return Magnification.post(amount, phase: phase, at: location, to: target)
        }
        for (type, offset) in [(CGEventType.otherMouseDown, 0), (.otherMouseDragged, 45),
                              (.otherMouseDragged, 90), (.otherMouseUp, 90)] {
            guard let event = CGEvent(source: nil) else { exit(2) }
            event.type = type
            event.flags = []
            event.setIntegerValueField(.mouseEventButtonNumber, value: 3)
            event.location = CGPoint(x: point.x + CGFloat(offset), y: point.y)
            sent = tap.consume(type, event) && sent
            wait(0.018)
        }
        wait(0.15)
        // 在内存中模拟三指轻点。只有自建测试窗口仍在前台时才能投递。
        tap.config.middleClick.enabled = true
        tap.middle.pointer = { point }
        tap.middle.post = { e in
            guard app.isActive, window.isKeyWindow, Magnification.owns(e.location, pid: getpid()) else {
                sent = false
                return
            }
            EventOutput.post(e, pid: getpid())
        }
        let points = [0.3, 0.5, 0.7].map { CGPoint(x: $0, y: 0.5) }
        tap.middle.frame(.init(device: 1, time: 1, points: points), settings: tap.config.middleClick)
        tap.middle.frame(.init(device: 1, time: 1.08, points: []), settings: tap.config.middleClick)
        wait(0.18)
        print("NSView middle", view.middle.map(\.rawValue))
        // 隔离热角测试。模拟 Chrome 位于前台，组合键只投给本测试进程。
        let corner = CGPoint(x: 999, y: 1)
        let player = ShortcutPlayer()
        player.held = { [] }
        player.send = { event, _ in event.postToPid(getpid()) }
        tap.config.chromeCorner.enabled = true
        tap.hotCorner = ChromeHotCorner(environment: .init(
            displays: { [CGRect(x: 0, y: 0, width: 1000, height: 800)] },
            pointer: { corner }, frontChrome: { getpid() }, buttonsPressed: { false }))
        tap.output.frontPID = { app.isActive && window.isKeyWindow ? getpid() : nil }
        tap.output.perform = { action, target in
            guard target?.targetPID == getpid() else { sent = false; return }
            EventOutput.perform(action, target: target, using: player)
        }
        var keys: [NSEvent.EventType] = []
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
            guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) == EventOutput.marker else {
                return event
            }
            if event.keyCode == 31 && event.modifierFlags.isSuperset(of: [.command, .shift]) {
                keys.append(event.type)
            }
            return nil
        }
        guard let moved = CGEvent(source: nil) else { exit(2) }
        moved.type = .mouseMoved
        moved.location = corner
        _ = tap.consume(.mouseMoved, moved)
        wait(0.45)
        if let monitor { NSEvent.removeMonitor(monitor) }
        player.stop()
        print("test PID ⌘⇧O", keys.map(\.rawValue))
        if app.isActive { _ = original?.activate() }
        window.orderOut(nil)
        print("NSView", view.phases.map(\.rawValue), view.amounts)
        guard sent, keys == [.keyDown, .keyUp], view.middle == [.otherMouseDown, .otherMouseUp],
              view.phases.first == .began, view.phases.contains(.changed), view.phases.last == .ended,
              abs(view.amounts.reduce(0, +) - 0.10) < 1e-6 else { exit(1) }
    }
}
SWIFT
"$TMPDIR/test-window"
