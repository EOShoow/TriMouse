import AppKit

public struct ChromeCornerSettings: Codable, Equatable, Sendable {
    public var enabled = false
    public var size = 6.0
    public var exitSize = 24.0
    public var dwell = 0.2
    public var cooldown = 0.6
    public init() {}
}

@MainActor
final class ChromeHotCorner: NSObject {
    struct Environment {
        var displays: @MainActor () -> [CGRect] = {
            // 与 CGEvent.location 同用屏幕左上角为原点，包含菜单栏和 Dock。
            NSScreen.screens.compactMap { screen in
                guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
                    as? CGDirectDisplayID else { return nil }
                return CGDisplayBounds(id)
            }
        }
        var pointer: @MainActor () -> CGPoint? = { CGEvent(source: nil)?.location }
        var frontChrome: @MainActor () -> pid_t? = {
            guard let app = NSWorkspace.shared.frontmostApplication,
                  app.bundleIdentifier == "com.google.Chrome" else { return nil }
            return app.processIdentifier
        }
        var buttonsPressed: @MainActor () -> Bool = { NSEvent.pressedMouseButtons != 0 }
        var now: @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
        var schedule: @MainActor (TimeInterval, DispatchWorkItem) -> Void = { delay, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    private let environment: Environment
    private var displays: [CGRect]?
    private var pending: (screen: CGRect, work: DispatchWorkItem)?
    private var firedScreen: CGRect?
    private var lastTrigger: TimeInterval = -.infinity

    override convenience init() {
        self.init(environment: Environment())
        NotificationCenter.default.addObserver(self, selector: #selector(displaysChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(focusChanged),
            name: NSWorkspace.didDeactivateApplicationNotification, object: nil)
    }

    init(environment: Environment) {
        self.environment = environment
        super.init()
    }

    @objc private func displaysChanged(_ notification: Notification) {
        displays = nil
        reset()
    }

    @objc private func focusChanged(_ notification: Notification) {
        cancelDwell()
    }

    private func cancelDwell() {
        pending?.work.cancel()
        pending = nil
    }

    func reset() {
        cancelDwell()
        firedScreen = nil
        lastTrigger = -.infinity
    }

    private func screen(at point: CGPoint, within size: Double) -> CGRect? {
        if displays == nil { displays = environment.displays() }
        guard let displays else { return nil }
        // 相邻屏幕共用边界时优先归入右屏，最外侧边界也允许命中。
        guard let screen = displays.first(where: { $0.contains(point) }) ??
            displays.first(where: { $0.maxX == point.x && $0.minY <= point.y && point.y < $0.maxY }),
            screen.maxX - point.x <= size, point.y - screen.minY <= size else { return nil }
        return screen
    }

    func move(to point: CGPoint, settings: ChromeCornerSettings, trigger: @escaping @MainActor (pid_t) -> Void) {
        guard settings.enabled else { reset(); return }
        if let firedScreen {
            guard screen(at: point, within: max(settings.size, settings.exitSize)) != firedScreen else { return }
            self.firedScreen = nil
        }
        guard let screen = screen(at: point, within: settings.size) else { cancelDwell(); return }
        if pending?.screen == screen { return }
        cancelDwell()
        guard environment.now() - lastTrigger >= settings.cooldown, !environment.buttonsPressed(),
              let pid = environment.frontChrome() else { return }

        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pending = nil
                guard let pointer = self.environment.pointer(),
                      self.screen(at: pointer, within: settings.size) == screen,
                      !self.environment.buttonsPressed(), self.environment.frontChrome() == pid else { return }
                self.firedScreen = screen
                self.lastTrigger = self.environment.now()
                trigger(pid)
            }
        }
        pending = (screen, work)
        environment.schedule(settings.dwell, work)
    }
}
