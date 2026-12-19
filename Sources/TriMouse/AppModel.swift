import AppKit
import SwiftUI
import ServiceManagement
import TriMouseCore
import UniformTypeIdentifiers

@MainActor
final class AppModel: ObservableObject {
    @Published var config = TriMouseConfig() {
        didSet {
            guard initialized else { return }
            tap.config = config
            trackpadRunning = tap.trackpadRunning
            if oldValue.keyboard != config.keyboard { syncKeyboard() }
            if oldValue.cursor != config.cursor { syncPointer() }
            do {
                try store.save(config)
                notice = ""
            } catch { notice = "保存失败，当前更改仅本次有效。\(error.localizedDescription)" }
        }
    }
    @Published var tab = 0
    @Published var number = 3
    @Published var selectedProfile: String?
    @Published var paused = false
    @Published var accessibility = false
    @Published var monitoring = false
    @Published var running = false
    @Published private(set) var trackpadRunning = false
    @Published var parallelApps: [String] = []
    @Published var login = false
    @Published var loginApproval = false
    @Published var notice = ""
    @Published private(set) var keyboardError = ""
    @Published private(set) var pointerError = ""
    private let pointer = PointerCalibration()
    private let remapper: KeyboardRemapper
    private var initialized = false
    private let tap = MouseEventTap()
    let store = ConfigStore()

    init(remapper: KeyboardRemapper = KeyboardRemapper()) {
        self.remapper = remapper
    }

    var status: String {
        if paused { return "已暂停" }
        if !accessibility { return "缺少辅助功能权限" }
        return running ? "运行中" : "事件接管未启用"
    }

    func start() {
        do {
            config = try store.load()
            if !FileManager.default.fileExists(atPath: store.url.path) { try store.save(config) }
        } catch {
            notice = "配置读取失败，已暂停。请先备份原文件，再导入或重置。\(error.localizedDescription)"
            paused = true
            refresh()
            return
        }
        initialized = true
        tap.config = config
        refresh()
    }

    var middleStatus: String {
        if !config.middleClick.enabled { return "已关闭" }
        if !running { return status }
        if parallelApps.contains("MiddleClick") { return "MiddleClick 运行中，已自动暂停此项" }
        return trackpadRunning ? "内置触控板已接入" : "未能连接内置触控板"
    }

    var cornerStatus: String {
        if !config.chromeCorner.enabled { return "已关闭" }
        if !running { return status }
        return parallelApps.contains("Hammerspoon") ? "Hammerspoon 运行中，已自动暂停此项" : "已启用 · 仅 Chrome 前台"
    }

    func refresh() {
        accessibility = AXIsProcessTrusted()
        monitoring = CGPreflightListenEventAccess()
        if paused || !accessibility || !initialized { tap.stop() }
        let ids = Set(NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
            .compactMap { $0.bundleIdentifier?.lowercased() })
        let apps = ["BetterMouse", "MiddleClick", "Hammerspoon"].filter { name in
            ids.contains { $0.hasSuffix("." + name.lowercased()) }
        }
        if parallelApps != apps { parallelApps = apps }
        tap.setCompanions(middleClick: apps.contains("MiddleClick"), hammerspoon: apps.contains("Hammerspoon"))
        if initialized && !paused && accessibility && !tap.running { _ = tap.start() }
        trackpadRunning = tap.trackpadRunning
        running = tap.running
        syncKeyboard()
        syncPointer()
        let state = SMAppService.mainApp.status
        loginApproval = state == .requiresApproval
        login = state == .enabled || loginApproval
    }

    func wake() {
        tap.stop()
        remapper.noteWake()
        refresh()
    }

    func togglePause() {
        guard initialized else { return }
        paused.toggle()
        refresh()
    }
    private func syncPointer() {
        do {
            if initialized && !paused && running { try pointer.update(config.cursor) }
            else { try pointer.restore() }
            if !pointerError.isEmpty { pointerError = "" }
        } catch { pointerError = error.localizedDescription }
    }

    private func syncKeyboard() {
        do {
            if initialized && !paused && running { try remapper.update(config.keyboard) }
            else { try remapper.restore() }
            if !keyboardError.isEmpty { keyboardError = "" }
        } catch { keyboardError = error.localizedDescription }
    }

    // 退出确认期间定时刷新仍可能执行，先暂停，确保不会重新接管。
    @discardableResult
    func stop() -> Bool {
        paused = true
        tap.stop()
        running = false
        syncKeyboard()
        syncPointer()
        return keyboardError.isEmpty && pointerError.isEmpty
    }

    func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch { notice = "登录项更改失败。\(error.localizedDescription)" }
        refresh()
    }

    func privacy(_ section: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + section) {
            NSWorkspace.shared.open(url)
        }
    }

    private func confirm(_ title: String, _ text: String, _ label: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: label)
        alert.addButton(withTitle: "取消")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func replace(_ value: TriMouseConfig) {
        initialized = true
        config = value
        refresh()
    }

    func importBetterMouse() {
        let report = BetterMouseImporter.read()
        let details = report.diagnostics.joined(separator: "\n")
        guard var imported = report.config else {
            let alert = NSAlert()
            alert.messageText = "未导入 BetterMouse 配置"
            alert.informativeText = details
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            return
        }
        if confirm("导入 BetterMouse 配置？",
            "将替换 TriMouse 的全局设置、键盘改键和 \(imported.profiles.count) 条应用规则。BetterMouse 文件保持原样。\n\n" + details, "导入") {
            imported.middleClick = config.middleClick
            imported.chromeCorner = config.chromeCorner
            replace(imported)
        }
    }

    func importJSON() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let value = try store.read(from: url)
            if confirm("导入 JSON？", "当前所有设置将被替换。", "导入") { replace(value) }
        } catch { notice = "导入失败。\(error.localizedDescription)" }
    }

    func exportJSON() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "TriMouse.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try store.save(config, to: url) }
        catch { notice = "导出失败。\(error.localizedDescription)" }
    }

    func reset() {
        if confirm("恢复默认配置？", "已添加的应用规则和自定义操作将被清除。", "恢复默认") {
            replace(TriMouseConfig())
        }
    }
}
