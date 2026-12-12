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

    private static func shortcut(_ key: CGKeyCode, _ flags: CGEventFlags) {
        for down in [true, false] {
            if let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) {
                event.flags = flags
                post(event)
            }
        }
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

    private static func toggleApp(_ name: String) {
        let workspace = NSWorkspace.shared
        guard !name.isEmpty else { return }
        if let app = workspace.runningApplications.first(where: {
            $0.bundleIdentifier == name || $0.localizedName == name || $0.bundleURL?.path == name
        }) {
            if app.isActive { app.hide() } else { app.activate() }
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
        workspace.openApplication(at: url, configuration: .init())
    }
}
