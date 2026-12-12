#!/bin/bash
# 可选的 AppKit 实机验证。只在前台自建空白视图内发捏合，不安装系统监听，不发送按键。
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
        window.title = "TriMouse · 窗口捏合验证"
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
        if app.isActive { _ = original?.activate() }
        window.orderOut(nil)
        print("NSView", view.phases.map(\.rawValue), view.amounts)
        guard sent, view.phases.first == .began, view.phases.contains(.changed), view.phases.last == .ended,
              abs(view.amounts.reduce(0, +) - 0.10) < 1e-6 else { exit(1) }
    }
}
SWIFT
"$TMPDIR/test-window"
