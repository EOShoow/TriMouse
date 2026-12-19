import SwiftUI
import AppKit
import TriMouseCore

@main
enum TriMouseMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let model = AppModel()
    private var item: NSStatusItem?
    private var window: NSWindow?
    private var timer: Timer?
    private var hidWatcher: HIDArrivalWatcher?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item = status
        status.button?.image = NSImage(systemSymbolName: "computermouse", accessibilityDescription: "TriMouse")
        let menu = NSMenu()
        menu.delegate = self
        status.menu = menu
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspace.addObserver(self, selector: #selector(companionChanged), name: name, object: nil)
        }
        workspace.addObserver(self, selector: #selector(woke), name: NSWorkspace.didWakeNotification, object: nil)
        model.start()
        menuNeedsUpdate(menu)
        let watcher = HIDArrivalWatcher { [weak self] in
            self?.model.refresh()
        }
        watcher.start()
        hidWatcher = watcher
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.refresh() }
        }
        if !model.running {
            DispatchQueue.main.async { [weak self] in
                self?.openSettings()
            }
        }
    }

    @objc private func companionChanged(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let id = app.bundleIdentifier?.lowercased(),
              [".middleclick", ".hammerspoon", ".bettermouse"].contains(where: { id.hasSuffix($0) }) else { return }
        model.refresh()
    }
    @objc private func woke(_ notification: Notification) { model.wake() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        model.refresh()
        menu.removeAllItems()
        func entry(_ title: String, _ selector: Selector?, _ key: String = "") {
            let row = NSMenuItem(title: title, action: selector, keyEquivalent: key)
            row.target = self
            menu.addItem(row)
        }
        entry("TriMouse · " + model.status, nil)
        if model.config.middleClick.enabled { entry("触控板中键 · " + model.middleStatus, nil) }
        if model.config.chromeCorner.enabled { entry("Chrome 热角 · " + model.cornerStatus, nil) }
        if !model.keyboardError.isEmpty { entry("键盘改键异常 · " + model.keyboardError, nil) }
        if !model.pointerError.isEmpty { entry("鼠标校准异常 · " + model.pointerError, nil) }
        entry(model.paused ? "恢复接管" : "暂停接管", #selector(pause))
        menu.addItem(.separator())
        entry("设置…", #selector(openSettings), ",")
        entry("从 BetterMouse 导入…", #selector(importConfig))
        menu.addItem(.separator())
        entry("退出 TriMouse", #selector(quit), "q")
    }
    @objc private func pause() { model.togglePause() }
    @objc private func importConfig() { model.importBetterMouse() }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func openSettings() {
        if window == nil {
            model.tab = model.running ? 0 : 4
            let rect = NSRect(origin: .zero, size: Preferences.size)
            let w = NSWindow(
                contentRect: rect,
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            let hosting = NSHostingView(rootView: Preferences(model: model))
            hosting.frame = rect
            hosting.autoresizingMask = [.width, .height]
            w.contentView = hosting
            w.setContentSize(rect.size)
            w.title = "TriMouse 设置"
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.stop() { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "尚未确认输入设备设置已还原"
        alert.informativeText = [model.keyboardError, model.pointerError, "继续等待会保持暂停并自动重试。现在退出可能留下临时设置。"].filter { !$0.isEmpty }.joined(separator: "\n")
        alert.addButton(withTitle: "保持暂停并重试")
        alert.addButton(withTitle: "仍然退出")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        hidWatcher?.stop()
        timer?.invalidate()
        model.stop()
    }
}
