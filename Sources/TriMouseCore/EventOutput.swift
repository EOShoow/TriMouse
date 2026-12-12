import AppKit
import CoreGraphics

struct ScrollTarget {
    let pid: pid_t?
    let location: CGPoint
    let flags: CGEventFlags
    let owner: String?
}

@MainActor
final class SmoothScrollAnimator {
    private var damping = ScrollDamping()
    private var target: ScrollTarget?
    private var timer: DispatchSourceTimer?

    func feed(_ delta: CGPoint, target: ScrollTarget) {
        if self.target?.pid != target.pid || self.target?.owner != target.owner || self.target?.flags != target.flags {
            cancel()
        }
        self.target = target
        damping.feed(delta)
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(8), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.frame() }
        self.timer = timer
        timer.resume()
    }

    private func frame() {
        guard let target else { cancel(); return }
        EventOutput.pixel(damping.frame(), target: target)
        if !damping.active { cancel() }
    }

    func cancel() {
        timer?.cancel()
        timer = nil
        damping = ScrollDamping()
        target = nil
    }
}

@MainActor
enum EventOutput {
    static let marker: Int64 = 0x5452494D4F555345
    static func post(_ event: CGEvent, pid: pid_t? = nil) {
        event.setIntegerValueField(.eventSourceUserData, value: marker)
        if let pid { event.postToPid(pid) }
        else { event.post(tap: .cgSessionEventTap) }
    }
    static func pixel(_ delta: CGPoint, target: ScrollTarget) {
        func pixels(_ value: CGFloat) -> Int32 { Int32(min(10000, max(-10000, value)).rounded()) }
        let x = pixels(delta.x), y = pixels(delta.y)
        guard x != 0 || y != 0, let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
            wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0) else { return }
        event.flags = target.flags
        event.location = target.location
        post(event, pid: target.pid)
    }

    static func perform(_ action: BindingAction) {
        switch action.kind {
        case .none: break
        case .shortcut: shortcut(action.keyCode, CGEventFlags(rawValue: action.flags))
        case .desktopLeft: shortcut(123, .maskControl)
        case .desktopRight: shortcut(124, .maskControl)
        case .missionControl: shortcut(126, .maskControl)
        case .zoomIn: shortcut(24, .maskCommand)
        case .zoomOut: shortcut(27, .maskCommand)
        case .volumeUp: media(0)
        case .volumeDown: media(1)
        case .mute: media(7)
        case .launchApp: toggleApp(action.app)
        }
    }

    static func shortcut(_ key: CGKeyCode, _ flags: CGEventFlags,
                         send: (CGEvent, CGEventTapLocation) -> Void = { $0.post(tap: $1) }) {
        let mainFlags = BindingAction.shortcutFlags(flags, for: key)
        let modifiers: [(CGKeyCode, CGEventFlags)] = [
            (59, .maskControl), (58, .maskAlternate), (56, .maskShift), (55, .maskCommand)
        ]
        let required = modifiers.filter { mainFlags.contains($0.1) }
        let source = CGEventSource(stateID: .privateState)
        var events = [CGEvent]()
        func append(_ code: CGKeyCode, down: Bool, flags: CGEventFlags) -> Bool {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return false }
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: marker)
            events.append(event)
            return true
        }
        // 先构造完整序列，防止中途创建失败留下按住的修饰键。
        var held: CGEventFlags = []
        for (code, flag) in required {
            held.insert(flag)
            guard append(code, down: true, flags: held) else { return }
        }
        guard append(key, down: true, flags: mainFlags), append(key, down: false, flags: mainFlags) else { return }
        for (code, flag) in required.reversed() {
            held.remove(flag)
            guard append(code, down: false, flags: held) else { return }
        }
        for event in events { send(event, .cghidEventTap) }
    }

    private static func media(_ key: Int) {
        for state in [0xA00, 0xB00] {
            if let event = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                subtype: 8, data1: (key << 16) | state, data2: -1)?.cgEvent {
                post(event)
            }
        }
    }

    enum AppToggle { case hide, activate, reopen }

    static func appToggle(active: Bool, hidden: Bool, visibleWindow: Bool) -> AppToggle {
        if hidden || !visibleWindow { return .reopen }
        return active ? .hide : .activate
    }

    private static func toggleApp(_ name: String) {
        let workspace = NSWorkspace.shared
        guard !name.isEmpty else { return }
        if let app = workspace.runningApplications.first(where: {
            $0.bundleIdentifier == name || $0.localizedName == name || $0.bundleURL?.path == name
                || $0.bundleURL?.lastPathComponent == name || $0.bundleURL?.deletingPathExtension().lastPathComponent == name
        }) {
            let visible = WindowLookup.visibleWindows().contains { $0.1 == app.processIdentifier }
            let intent = appToggle(active: app.isActive, hidden: app.isHidden, visibleWindow: visible)
            if intent == .hide { app.hide(); return }
            if app.isHidden { app.unhide() }
            let activated = app.activate()
            if intent == .reopen || !activated {
                if !visible { restoreMinimizedWindow(of: app.processIdentifier) }
                if let url = app.bundleURL { open(url) }
            }
            return
        }
        let url: URL?
        if name.hasPrefix("/") { url = URL(fileURLWithPath: name) }
        else {
            let file = name.hasSuffix(".app") ? name : name + ".app"
            let candidates = ["/Applications", FileManager.default.homeDirectoryForCurrentUser.path + "/Applications",
                              "/System/Applications", "/System/Applications/Utilities"]
            url = workspace.urlForApplication(withBundleIdentifier: name)
                ?? candidates.map { URL(fileURLWithPath: $0).appendingPathComponent(file) }
                    .first { FileManager.default.fileExists(atPath: $0.path) }
        }
        guard let url, url.pathExtension == "app" else { NSSound.beep(); return }
        open(url)
    }

    private static func open(_ url: URL) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    private static func restoreMinimizedWindow(of pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return }
        for window in windows {
            var minimized: CFTypeRef?
            let key = kAXMinimizedAttribute as CFString
            guard AXUIElementCopyAttributeValue(window, key, &minimized) == .success,
                  minimized as? Bool == true else { continue }
            if AXUIElementSetAttributeValue(window, key, kCFBooleanFalse) == .success {
                AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                return
            }
        }
    }
}
