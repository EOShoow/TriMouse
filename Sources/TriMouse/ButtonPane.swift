import SwiftUI
import TriMouseCore

struct ButtonPane: View {
    @Binding var config: TriMouseConfig
    @Binding var number: Int

    var body: some View {
        VStack(spacing: 0) {
            Picker("按键", selection: $number) {
                ForEach(Array(Set([3, 4] + config.buttons.keys)).sorted(), id: \.self) { n in
                    Text("侧键 \(n)").tag(n)
                }
            }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 360).padding(12)
            let rule = Binding(get: { config.buttons[number] ?? ButtonRule() }, set: { config.buttons[number] = $0 })
            Form {
                Section("单击") {
                    ActionEditor(action: rule.click, label: "松开时")
                    if rule.click.wrappedValue.kind != .none {
                        Toggle("同时传递原始点击", isOn: rule.click.clickThrough)
                    } else {
                        Text("未绑定单击操作时保留原始点击。").foregroundStyle(.secondary)
                    }
                }
                Section("长按") {
                    ActionEditor(action: rule.longPress, label: "按住时")
                    ScaleRow("长按阈值（共用）", $config.longPressPeriod, 0.05...2, 0.05, " 秒")
                }
                Section {
                    Toggle("按住拖动时平移画布", isOn: rule.pan)
                    if rule.pan.wrappedValue {
                        ScaleRow("平移死区（共用）", $config.panDeadzone, 1...40, 1, " 点")
                        Toggle("松开后惯性滑动", isOn: rule.panInertia)
                        Toggle("反向平移", isOn: rule.panInvert)
                    } else {
                        ScaleRow("触发距离（共用）", $config.gestureThreshold, 5...120, 1, " 点")
                        ForEach(Direction.allCases, id: \.self) { direction in
                            ActionEditor(action: Binding(
                                get: { rule.wrappedValue.moves[direction.rawValue] ?? BindingAction() },
                                set: { rule.wrappedValue.moves[direction.rawValue] = $0 }),
                                         label: direction.title, gesture: true)
                        }
                    }
                } header: { Text("移动手势") } footer: {
                    Text(rule.pan.wrappedValue ? "平移优先于方向手势，死区内松开仍触发单击。" : "连续触发会在每次移过指定距离时执行。")
                }
            }.id(number)
        }
    }
}

private struct ActionEditor: View {
    @Binding var action: BindingAction
    let label: String
    var gesture = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(label)
                if let id = action.sourceID { Text("原编号 \(id)").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                if gesture { Toggle("连续", isOn: $action.multiShot).toggleStyle(.checkbox) }
                Picker("操作", selection: $action.kind) {
                    ForEach(ActionKind.allCases, id: \.self) { kind in Text(kind.title).tag(kind) }
                }.labelsHidden().frame(width: 170)
            }
            if action.kind == .shortcut {
                HStack {
                    Text("虚拟键码")
                    TextField("键码", value: $action.keyCode, format: .number.grouping(.never)).labelsHidden().textFieldStyle(.roundedBorder).frame(width: 70)
                    Spacer()
                    modifier("⌃ Control", .maskControl)
                    modifier("⌥ Option", .maskAlternate)
                    modifier("⇧ Shift", .maskShift)
                    modifier("⌘ Command", .maskCommand)
                }
            }
            if action.kind == .launchApp {
                HStack {
                    TextField("应用名、Bundle ID 或 .app 路径", text: $action.app).textFieldStyle(.roundedBorder)
                    Button("选择应用…") {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.applicationBundle]
                        panel.directoryURL = URL(fileURLWithPath: "/Applications")
                        if panel.runModal() == .OK, let url = panel.url { action.app = url.path }
                    }
                }
            }
        }
    }
    private func modifier(_ name: String, _ mask: CGEventFlags) -> some View {
        Toggle(name, isOn: Binding(get: { action.flags & mask.rawValue != 0 }, set: { value in
            if value { action.flags |= mask.rawValue } else { action.flags &= ~mask.rawValue }
        })).toggleStyle(.checkbox)
    }
}

private extension Direction {
    var title: String {
        switch self {
        case .up: "↑ 向上"
        case .down: "↓ 向下"
        case .left: "← 向左"
        case .right: "→ 向右"
        }
    }
}

private extension ActionKind {
    var title: String {
        switch self {
        case .none: "无操作"
        case .shortcut: "自定义快捷键"
        case .launchApp: "启动或切出应用"
        case .volumeUp: "提高音量"
        case .volumeDown: "降低音量"
        case .mute: "静音"
        case .zoomIn: "放大"
        case .zoomOut: "缩小"
        case .desktopLeft: "切换到左侧桌面"
        case .desktopRight: "切换到右侧桌面"
        case .missionControl: "调度中心"
        }
    }
}
