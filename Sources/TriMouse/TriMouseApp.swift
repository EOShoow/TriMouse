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

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item = status
        status.button?.image = NSImage(systemSymbolName: "computermouse", accessibilityDescription: "TriMouse")
        let menu = NSMenu()
        menu.delegate = self
        status.menu = menu
        model.start()
        menuNeedsUpdate(menu)
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.refresh() }
        }
        if !model.running {
            DispatchQueue.main.async { [weak self] in
                self?.openSettings()
            }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        model.refresh()
        menu.removeAllItems()
        func entry(_ title: String, _ selector: Selector?, _ key: String = "") {
            let row = NSMenuItem(title: title, action: selector, keyEquivalent: key)
            row.target = self
            menu.addItem(row)
        }
        entry("TriMouse · " + model.status, nil)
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
            let rect = NSRect(x: 0, y: 0, width: 740, height: 650)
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
    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        model.stop()
    }
}
