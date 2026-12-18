import SwiftUI
import TriMouseCore

struct ButtonPane: View {
    @Binding var config: TriMouseConfig
    @Binding var number: Int

    var body: some View {
        VStack(spacing: 0) {
            Picker("按键", selection: $number) {
                ForEach(Array(Set([2, 3, 4] + config.buttons.keys)).sorted(), id: \.self) { n in
                    Text(n == 2 ? "中键 2" : "侧键 \(n)").tag(n)
                }
            }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 440).padding(12)
            let rule = Binding(get: { config.buttons[number] ?? ButtonRule() }, set: { config.buttons[number] = $0 })
            Form {
                Section("单击") {
                    ActionEditor(action: rule.click, label: "松开时")
                    if rule.click.wrappedValue.kind == .none {
                        Text(rule.wrappedValue.active ? "此键已接管，单击不执行操作。" : "此键未绑定，保留原始点击。")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("长按") {
                    ActionEditor(action: rule.longPress, label: "按住时")
                    ScaleRow("长按阈值（共用）", $config.longPressPeriod, 0.05...3, 0.05, " 秒")
                }
                Section {
                    Toggle("按住拖动时平移画布", isOn: rule.pan)
                    if rule.pan.wrappedValue {
                        ScaleRow("平移死区（共用）", $config.panDeadzone, 1...40, 1, " 点")
                        Toggle("松开后惯性滑动", isOn: rule.panInertia)
                        HStack(spacing: 18) {
                            Text("平移方向")
                            Spacer()
                            Toggle("水平反向", isOn: rule.panInvertHorizontal)
                            Toggle("垂直反向", isOn: rule.panInvertVertical)
                        }.toggleStyle(.checkbox)
                    } else {
                        ScaleRow("手势死区（共用）", $config.gestureDeadzone, 1...40, 1, " 点")
                            .onChange(of: config.gestureDeadzone) { _, value in
                                if config.gestureThreshold <= value { config.gestureThreshold = value + 1 }
                            }
                        ScaleRow("方向触发距离（共用）", $config.gestureThreshold, 5...120, 1, " 点")
                            .onChange(of: config.gestureThreshold) { _, value in
                                if config.gestureDeadzone >= value { config.gestureDeadzone = value - 1 }
                            }
                        if rule.wrappedValue.moves.values.contains(where: { $0.sourceID == 36 || $0.sourceID == 37 }) {
                            HStack {
                                Text("连续缩放使用触控板捏合手势").foregroundStyle(.secondary)
                                Spacer()
                                Button("36/37 改为音量 +/−") { rule.wrappedValue.rebindBetterMouseMoves(zoom: false) }
                                Button("36/37 改为放大/缩小") { rule.wrappedValue.rebindBetterMouseMoves(zoom: true) }
                            }
                        }
                        ForEach(Direction.allCases, id: \.self) { direction in
                            ActionEditor(action: Binding(
                                get: { rule.wrappedValue.moves[direction.rawValue] ?? BindingAction() },
                                set: { rule.wrappedValue.moves[direction.rawValue] = $0 }),
                                         label: direction.title, direction: direction)
                        }
                    }
                } header: { Text("移动手势") } footer: {
                    Text(rule.pan.wrappedValue ? "在死区内按住可触发长按。长按前越过死区只平移，停用方向手势。"
                         : "绑定长按或手势后，越过死区会取消单击与长按。达到触发距离才执行方向动作，勾选连续可重复触发。")
                }
            }.id(number)
        }
    }
}

private struct ActionEditor: View {
    @Binding var action: BindingAction
    let label: String
    var direction: Direction?
    private let throughTitle = "点击穿透（先激活指针下窗口）"
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(label)
                if let direction, let id = action.sourceID {
                    Text("Move \(direction.betterMouseIndex) · 原动作 \(id)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if direction != nil {
                    if action.kind != .none && action.supportsClickThrough {
                        Toggle("点击穿透", isOn: $action.clickThrough).toggleStyle(.checkbox).help(throughTitle)
                    }
                    Toggle("连续", isOn: $action.multiShot).toggleStyle(.checkbox)
                }
                Picker("操作", selection: $action.kind) {
                    ForEach(ActionKind.allCases, id: \.self) { kind in Text(kind.title).tag(kind) }
                }.labelsHidden().frame(width: 190)
            }
            if action.kind == .shortcut {
                HStack {
                    Text("虚拟键码")
                    TextField("键码", value: $action.keyCode, format: .number.grouping(.never)).labelsHidden().textFieldStyle(.roundedBorder).frame(width: 70)
                    if (123...126).contains(action.keyCode) {
                        Text(["←", "→", "↓", "↑"][Int(action.keyCode) - 123]).foregroundStyle(.secondary)
                    }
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
            if direction == nil && action.kind != .none && action.supportsClickThrough {
                Toggle(throughTitle, isOn: $action.clickThrough).toggleStyle(.checkbox)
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
        case .missionControl: "调度中心（四指上滑）"
        }
    }
}
