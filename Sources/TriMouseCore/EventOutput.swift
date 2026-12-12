import AppKit
import CoreGraphics
import IOKit.hid

struct ScrollTarget {
    let pid: pid_t?
    let location: CGPoint
    let flags: CGEventFlags
    let owner: String?
}

@MainActor
final class SmoothScrollAnimator {
    private var damping = ScrollDamping()
    private var wheel: WheelMotion?
    private var target: ScrollTarget?
    private var timer: DispatchSourceTimer?

    private func prepare(_ target: ScrollTarget, isWheel: Bool) {
        if (wheel != nil) != isWheel || self.target?.pid != target.pid ||
            self.target?.owner != target.owner || self.target?.flags != target.flags {
            cancel()
        }
        self.target = target
    }

    func feed(_ delta: CGPoint, target: ScrollTarget) {
        prepare(target, isWheel: false)
        damping.feed(delta)
        schedule(after: 0, every: 0.008)
    }

    func feedWheel(_ speed: CGPoint, target: ScrollTarget, settings: ScrollSettings) {
        prepare(target, isWheel: true)
        if wheel == nil { wheel = WheelMotion(settings: settings) }
        wheel?.feed(speed, at: ProcessInfo.processInfo.systemUptime)
        guard timer == nil else { return }
        let display = NSScreen.screens.first {
            guard let id = $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return false }
            return CGDisplayBounds(id).contains(target.location)
        }
        let interval = 1.0 / Double(max(60, display?.maximumFramesPerSecond ?? 60))
        schedule(after: interval, every: interval)
    }

    private func schedule(after delay: TimeInterval, every interval: TimeInterval) {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + delay, repeating: interval, leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.frame() }
        self.timer = timer
        timer.resume()
    }

    private func frame() {
        guard let target else { cancel(); return }
        if let delta = wheel?.frame(at: ProcessInfo.processInfo.systemUptime) {
            EventOutput.pixel(delta, target: target)
            if wheel?.active != true { cancel() }
            return
        }
        EventOutput.pixel(damping.frame(), target: target)
        if !damping.active { cancel() }
    }

    func cancel() {
        timer?.cancel()
        timer = nil
        damping = ScrollDamping()
        wheel = nil
        target = nil
    }
}

@MainActor
enum EventOutput {
    static let marker: Int64 = 0x5452494D4F555345
    static func post(_ event: CGEvent, pid: pid_t? = nil) {
        event.setIntegerValueField(.eventSourceUserData, value: marker)
        if let pid, !Magnification.owns(event.location, pid: pid) { return }
        event.post(tap: .cgSessionEventTap)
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

    private static let player = ShortcutPlayer()
    static func stop() { player.stop() }

    static func perform(_ action: BindingAction, target: ShortcutTarget?, using output: ShortcutPlayer = player) {
        perform(action, play: { output.enqueue($0, $1, target: target) }, missionControl: openMissionControl)
    }

    static func perform(_ action: BindingAction,
                        play: @escaping @MainActor (CGKeyCode, CGEventFlags) -> Void,
                        missionControl: (@escaping @MainActor @Sendable () -> Void) -> Void) {
        if let key = action.desktopKey { play(key, .maskControl); return }
        switch action.kind {
        case .none, .desktopLeft, .desktopRight: break
        case .shortcut: play(action.keyCode, CGEventFlags(rawValue: action.flags))
        case .missionControl:
            let generation = player.generation
            missionControl {
                guard player.generation == generation else { return }
                play(126, .maskControl)
            }
        case .zoomIn: play(24, .maskCommand)
        case .zoomOut: play(27, .maskCommand)
        case .volumeUp: media(0)
        case .volumeDown: media(1)
        case .mute: media(7)
        case .launchApp: toggleApp(action.app)
        }
    }

    // 系统自带的一次性启动器每次都通知 Dock 切换状态。无需在 Swift 中猜测私有函数 ABI。
    private static func openMissionControl(onFailure: @escaping @MainActor @Sendable () -> Void) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/System/Applications/Mission Control.app/Contents/MacOS/Mission Control")
        process.terminationHandler = { task in
            if task.terminationReason != .exit || task.terminationStatus != 0 {
                DispatchQueue.main.async(execute: onFailure)
            }
        }
        do { try process.run() }
        catch { onFailure() }
    }

    static func physicalModifiers(_ flags: CGEventFlags) -> CGEventFlags {
        let devices = NX_DEVICELCTLKEYMASK | NX_DEVICERCTLKEYMASK | NX_DEVICELALTKEYMASK | NX_DEVICERALTKEYMASK
            | NX_DEVICELSHIFTKEYMASK | NX_DEVICERSHIFTKEYMASK | NX_DEVICELCMDKEYMASK | NX_DEVICERCMDKEYMASK
        return flags.intersection([.maskControl, .maskAlternate, .maskShift, .maskCommand, .maskAlphaShift,
                                   CGEventFlags(rawValue: UInt64(devices))])
    }

    // 对称序列只存合成位。已由实体键按住的修饰键不合成，实际投递时逐事件叠加实时状态。
    static func shortcut(_ key: CGKeyCode, _ flags: CGEventFlags, held: CGEventFlags = []) -> [CGEvent] {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return [] }
        let modifiers: [(CGKeyCode, CGEventFlags, Int32)] = [
            (59, .maskControl, NX_DEVICELCTLKEYMASK), (58, .maskAlternate, NX_DEVICELALTKEYMASK),
            (56, .maskShift, NX_DEVICELSHIFTKEYMASK), (55, .maskCommand, NX_DEVICELCMDKEYMASK)
        ]
        let main = BindingAction.shortcutFlags(flags, for: key)
        let required = modifiers.filter { main.contains($0.1) && !held.contains($0.1) && key != $0.0 }
        var state: CGEventFlags = .maskNonCoalesced
        var events: [CGEvent] = []
        func append(_ code: CGKeyCode, down: Bool, flags: CGEventFlags, modifier: Bool = false) -> Bool {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return false }
            if modifier { event.type = .flagsChanged }
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: marker)
            events.append(event)
            return true
        }
        for (code, flag, device) in required {
            state.formUnion([flag, CGEventFlags(rawValue: UInt64(device))])
            guard append(code, down: true, flags: state, modifier: true) else { return [] }
        }
        let mainFlags = state.union(main.intersection([.maskNumericPad, .maskSecondaryFn]))
        guard append(key, down: true, flags: mainFlags), append(key, down: false, flags: mainFlags) else { return [] }
        for (code, flag, device) in required.reversed() {
            state.subtract([flag, CGEventFlags(rawValue: UInt64(device))])
            guard append(code, down: false, flags: state, modifier: true) else { return [] }
        }
        return events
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

// 窗口级快捷键保留最初锁定的前台进程以及实时查询入口。系统动作不绑定进程。
@MainActor
struct ShortcutTarget {
    let targetPID: pid_t
    let frontPID: @MainActor () -> pid_t?
    var focused: Bool { frontPID() == targetPID }
}

@MainActor
final class ShortcutPlayer {
    private struct Entry {
        let key: CGKeyCode
        let flags: CGEventFlags
        let target: ShortcutTarget?
    }
    static let queueLimit = 8
    private var queue: [Entry] = []
    private var current: [CGEvent] = []
    private var target: ShortcutTarget?
    private var requiredPhysical: CGEventFlags = []
    private var index = 0
    private var releasing = false
    var held: () -> CGEventFlags = { CGEventSource.flagsState(.hidSystemState) }
    private(set) var generation = 0
    var send: (CGEvent, CGEventTapLocation) -> Void = { $0.post(tap: $1) }

    @discardableResult
    func enqueue(_ key: CGKeyCode, _ flags: CGEventFlags, target: ShortcutTarget? = nil) -> Bool {
        guard !releasing, queue.count < Self.queueLimit else { return false }
        queue.append(Entry(key: key, flags: flags, target: target))
        if current.isEmpty { advance() }
        return true
    }

    private func post(_ event: CGEvent, physical: CGEventFlags) {
        event.flags.formUnion(physical)
        event.timestamp = DispatchTime.now().uptimeNanoseconds
        send(event, .cghidEventTap)
    }

    private func advance() {
        let ticket = generation
        while index == current.count {
            current.removeAll()
            index = 0
            target = nil
            guard !queue.isEmpty else { return }
            let entry = queue.removeFirst()
            guard entry.target?.focused != false else { continue }
            let physical = EventOutput.physicalModifiers(held())
            guard ticket == generation else { return }
            target = entry.target
            requiredPhysical = physical.intersection(entry.flags).intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
            current = EventOutput.shortcut(entry.key, entry.flags, held: physical)
        }

        let physical = EventOutput.physicalModifiers(held())
        // 每个按下边沿都复核，包含主键按下前的最后一次。已发出的 down 始终要配对释放。
        if index < current.count / 2 && (target?.focused == false || !physical.isSuperset(of: requiredPhysical)) {
            releaseOutstanding()
            if ticket == generation { advance() }
            return
        }
        guard ticket == generation else { return }
        let event = current[index]
        index += 1
        post(event, physical: physical)
        // send 可能同步调用 stop，甚至重新入队，旧任务不得继续推进。
        guard generation == ticket else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(6)) { [weak self] in
            guard let self, self.generation == ticket else { return }
            self.advance()
        }
    }

    private func releaseOutstanding() {
        guard !releasing else { return }
        releasing = true
        defer { releasing = false }
        let releases = current.suffix(min(index, current.count - index))
        current.removeAll()
        target = nil
        index = 0
        for event in releases { post(event, physical: EventOutput.physicalModifiers(held())) }
    }

    func stop() {
        generation &+= 1
        queue.removeAll()
        releaseOutstanding()
    }
}
