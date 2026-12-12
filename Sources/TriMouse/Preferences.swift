import SwiftUI
import ServiceManagement
import TriMouseCore

struct Preferences: View {
    static let size = CGSize(width: 800, height: 650)
    @ObservedObject var model: AppModel
    private func tab(_ index: Int, _ label: String, _ symbol: String) -> some View {
        let selected = model.tab == index
        return Button { model.tab = index } label: {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 19, weight: .medium)).frame(height: 22)
                Text(label).font(.callout)
            }
            .frame(width: 104, height: 54)
            .foregroundStyle(selected ? Color.accentColor : Color.primary)
            .background(selected ? Color.accentColor.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 5) {
                tab(0, "滚轮", "computermouse")
                tab(1, "光标", "cursorarrow")
                tab(2, "按键与手势", "hand.tap")
                tab(5, "键盘", "keyboard")
                tab(3, "分应用", "square.grid.2x2")
                tab(4, "设置与权限", "gearshape")
                tab(6, "触控与热角", "hand.draw")
            }
            Group {
                switch model.tab {
                case 0: WheelPane(s: $model.config.scroll)
                case 1: CursorPane(c: $model.config.cursor)
                case 2: ButtonPane(config: $model.config, number: $model.number)
                case 5: KeyboardPane(settings: $model.config.keyboard, running: model.running, error: model.keyboardError)
                case 3: ProfilesPane(config: $model.config, selection: $model.selectedProfile)
                case 6: TouchAndCornerPane(model: model)
                default: SystemPane(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.background, in: RoundedRectangle(cornerRadius: 12))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .formStyle(.grouped)
            HStack {
                Circle().fill(model.running ? Color.green : Color.orange).frame(width: 8, height: 8)
                Text(model.status)
                Spacer()
                if !model.pointerError.isEmpty {
                    Text(model.pointerError).font(.caption).foregroundStyle(.orange).lineLimit(2).help(model.pointerError)
                }
                if !model.keyboardError.isEmpty {
                    Button("键盘改键异常") { model.tab = 5 }.foregroundStyle(.orange).help(model.keyboardError)
                }
                if !model.notice.isEmpty {
                    Text(model.notice).font(.caption).foregroundStyle(.orange).lineLimit(3).help(model.notice)
                }
                Button(model.paused ? "恢复接管" : "暂停接管") { model.togglePause() }
            }.padding(.horizontal, 6)
        }.padding(16).frame(width: Self.size.width, height: Self.size.height)
    }
}

struct ScaleRow: View {
    let label: String
    @Binding var value: Double
    let bounds: ClosedRange<Double>
    let step: Double
    let unit: String
    init(_ label: String, _ value: Binding<Double>, _ bounds: ClosedRange<Double>,
         _ step: Double = 0.1, _ unit: String = "") {
        self.label = label
        _value = value
        self.bounds = bounds
        self.step = step
        self.unit = unit
    }
    var body: some View {
        LabeledContent(label) {
            Slider(value: $value, in: bounds, step: step).frame(maxWidth: 250)
            Text(value.formatted(.number.precision(.fractionLength(0...3))) + unit)
                .monospacedDigit().frame(width: 75, alignment: .trailing)
        }
    }
}

private struct WheelPane: View {
    @Binding var s: ScrollSettings
    var body: some View {
        Form {
            Section {
                Toggle("接管鼠标滚轮", isOn: $s.enabled)
                Toggle("垂直反向", isOn: $s.verticalReverse)
                Toggle("水平反向", isOn: $s.horizontalReverse)
                Toggle("滚动时将指针下的窗口置于前台", isOn: $s.scrollThrough)
            } footer: { Text("连续滚动事件原样通过，触控板沿用系统自然滚动设置。") }
            Section("滚动曲线") {
                Toggle("平滑滚动", isOn: $s.smooth)
                ScaleRow("垂直速度", s.smooth ? $s.smoothSpeed : $s.speed, 0.5...40, 0.5)
                ScaleRow("加速度", s.smooth ? $s.smoothAcceleration : $s.acceleration, 0...2, 0.01)
                ScaleRow("水平速度", $s.horizontalSpeed, 1...50, 1)
                if s.smooth {
                    ScaleRow("持续时间", $s.duration, 2...60, 1, " 帧")
                        .onChange(of: s.duration) { _, value in
                            s.brake = min(value, s.brake)
                            s.lpfDura = value + 2 * s.panelLpf
                        }
                    ScaleRow("减速点", $s.brake, 1...max(2, s.duration), 1, " 帧")
                    ScaleRow("更多平滑", $s.panelLpf, 0...5, 1)
                        .onChange(of: s.panelLpf) { _, value in s.lpfDura = s.duration + 2 * value }
                }
            }
            Section("用滚轮调节滑块") {
                Toggle("垂直滚动", isOn: $s.verticalSliders)
                Toggle("水平滚动", isOn: $s.horizontalSliders)
            }
            Section("修饰键") {
                Toggle("⇧ Shift 转为水平滚动", isOn: $s.shiftHorizontal)
                if s.shiftHorizontal { Toggle("反向 Shift 横滚", isOn: $s.shiftReverse) }
                Toggle("⌘ Command 加速", isOn: $s.commandBoost)
                if s.commandBoost { ScaleRow("速度增益", $s.commandGain, 1...10, 0.01, " 倍") }
                Toggle("⌃ Control 缩放（平滑滚动或平移）", isOn: $s.controlPass)
            }
        }
    }
}

private struct CursorPane: View {
    @Binding var c: CursorSettings
    var body: some View {
        Form {
            Section {
                Toggle("指针控制", isOn: $c.enabled)
                if let speed = c.sourceResolution?.last, let acceleration = c.sourceAcceleration?.last {
                    Toggle("沿用 BetterMouse 外接鼠标参数", isOn: $c.hardwareCalibration).disabled(!c.enabled)
                    if c.hardwareCalibration {
                        LabeledContent("速度", value: speed.formatted())
                        LabeledContent("加速度", value: acceleration.formatted() + "%")
                    }
                }
                if !c.hardwareCalibration {
                    ScaleRow("灵敏度", $c.gain, 0.25...3, 0.05, " 倍").disabled(!c.enabled)
                    ScaleRow("加速度", $c.acceleration, 0...2, 0.01).disabled(!c.enabled)
                }
            } footer: {
                Text(c.hardwareCalibration ? "按外接鼠标分别校准，不叠加软件增益。暂停或正常退出时恢复接管前的参数。" : "加速度为 0 时使用固定增益。暂停或退出后沿用系统设置。")
            }
            Section {
                Toggle("左键点击穿透（直接点击非活动窗口中的按钮）", isOn: $c.leftClickThrough)
                Toggle("左键防误拖", isOn: $c.leftDragLimit)
                ScaleRow("死区", $c.leftDragDeadzone, 0...30, 1, " 点").disabled(!c.leftDragLimit)
            } footer: { Text("从按下位置移动超过死区后才开始拖动。设为 0 可关闭。") }
        }
    }
}

private struct TouchAndCornerPane: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $model.config.middleClick.enabled) {
                    HStack {
                        Text("内置触控板中键")
                        Text(model.middleStatus).font(.callout).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Text("触发手指数")
                    Picker("触发手指数", selection: $model.config.middleClick.fingers) {
                        Text("三指").tag(3)
                        Text("四指").tag(4)
                        Text("五指").tag(5)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 200)
                    Spacer()
                    Toggle("轻点也触发中键", isOn: $model.config.middleClick.tapToClick).toggleStyle(.checkbox)
                }.disabled(!model.config.middleClick.enabled)
                MiddleClickExclusions(bundles: $model.config.middleClick.ignoredAppBundles)
            }
            Section {
                Toggle(isOn: $model.config.chromeCorner.enabled) {
                    HStack {
                        Text("屏幕右上角")
                        Text(model.cornerStatus).font(.callout).foregroundStyle(.secondary)
                    }
                }
                Group {
                    ScaleRow("触发区域边长", $model.config.chromeCorner.size, 2...16, 1, " 点")
                    ScaleRow("退出区域边长", $model.config.chromeCorner.exitSize, 16...64, 1, " 点")
                    ScaleRow("停留时间", $model.config.chromeCorner.dwell, 0.1...1, 0.1, " 秒")
                    ScaleRow("冷却时间", $model.config.chromeCorner.cooldown, 0.1...2, 0.1, " 秒")
                }.disabled(!model.config.chromeCorner.enabled)
            } footer: {
                Text("Chrome 前台时发送 ⌘⇧O。指针离开退出区域并经过冷却时间后，才能再次触发。")
            }
        }
    }
}

private struct MiddleClickExclusions: View {
    @Binding var bundles: [String]

    var body: some View {
        HStack {
            Text("中键排除应用")
            Spacer()
            Menu("添加运行中的应用") {
                ForEach(NSWorkspace.shared.runningApplications.filter {
                    $0.activationPolicy == .regular && $0.bundleIdentifier != nil
                }.sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }, id: \.processIdentifier) { app in
                    if let id = app.bundleIdentifier {
                        Button(app.localizedName ?? id) {
                            if !bundles.contains(id) { bundles.append(id) }
                        }.disabled(bundles.contains(id))
                    }
                }
            }.fixedSize()
        }
        ForEach(bundles, id: \.self) { id in
            HStack {
                let name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.deletingPathExtension().lastPathComponent
                Text(name ?? id).lineLimit(1).help(id)
                Spacer()
                Button("移除") { bundles.removeAll { $0 == id } }
                    .accessibilityLabel("移除 \(name ?? id) 的排除规则")
            }
        }
    }
}

private struct SystemPane: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Form {
            Section("系统权限") {
                privacy("辅助功能", model.accessibility, "Privacy_Accessibility")
                privacy("输入监控", model.monitoring, "Privacy_ListenEvent")
                Toggle("登录时启动 TriMouse", isOn: Binding(get: { model.login }, set: model.setLogin))
                if model.loginApproval {
                    Button("在系统设置中允许登录项") { SMAppService.openSystemSettingsLoginItems() }
                }
            }
            Section {
                LabeledContent("触控板中键", value: model.middleStatus)
                LabeledContent("Chrome 右上角", value: model.cornerStatus)
                if model.parallelApps.contains("BetterMouse") {
                    Label("BetterMouse 正在运行，相同的按键或滚轮规则可能会叠加。", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            } header: {
                Text("并行运行")
            } footer: {
                Text("检测到 MiddleClick 时自动暂停触控板中键，检测到 Hammerspoon 时自动暂停 Chrome 热角，避免重复触发。")
            }
            Section("配置") {
                HStack {
                    Button("从 BetterMouse 导入…") { model.importBetterMouse() }
                    Button("导入 JSON…") { model.importJSON() }
                    Button("导出 JSON…") { model.exportJSON() }
                    Spacer()
                    Button("恢复默认…") { model.reset() }
                }
                Text(model.store.url.path).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }

    private func privacy(_ name: String, _ granted: Bool, _ anchor: String) -> some View {
        HStack {
            Text(name)
            Spacer()
            Text(granted ? "已允许" : "未授权").foregroundStyle(.secondary)
            Button("打开系统设置") { model.privacy(anchor) }
        }
    }
}

private struct ProfilesPane: View {
    @Binding var config: TriMouseConfig
    @Binding var selection: String?
    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(config.profiles.keys.sorted(), id: \.self, selection: $selection) { id in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(id.components(separatedBy: ".").last ?? id).fontWeight(.medium)
                        Text(id).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(id)
                    }.padding(.vertical, 4).tag(id)
                }
                Divider()
                HStack {
                    Menu("添加运行中的应用") {
                        ForEach(NSWorkspace.shared.runningApplications.filter {
                            $0.activationPolicy == .regular && $0.bundleIdentifier != nil
                        }.sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }, id: \.processIdentifier) { app in
                            if let id = app.bundleIdentifier {
                                Button(app.localizedName ?? id) {
                                    if config.profiles[id] == nil { config.profiles[id] = AppProfile() }
                                    selection = id
                                }
                            }
                        }
                    }
                    Button {
                        if let id = selection { selection = nil; config.profiles[id] = nil }
                    } label: { Image(systemName: "minus") }.disabled(selection == nil).help("移除规则")
                }.padding(10)
            }.frame(width: 235)
            Divider()
            if let id = selection, config.profiles[id] != nil {
                ProfileEditor(id: id, profile: Binding(get: { config.profiles[id] ?? AppProfile() }, set: { config.profiles[id] = $0 }), global: config.scroll)
                    .id(id)
            } else {
                ContentUnavailableView("选择应用", systemImage: "app.dashed",
                    description: Text("从左下角添加运行中的应用，或选择已有规则。"))
            }
        }
    }
}

private struct ProfileEditor: View {
    let id: String
    @Binding var profile: AppProfile
    let global: ScrollSettings

    var body: some View {
        let smooth = profile.smooth ?? global.smooth
        let speed = smooth ? $profile.smoothSpeed : $profile.speed
        let fallback = smooth ? global.smoothSpeed : global.speed
        Form {
            Section(id) {
                overridePicker("滚轮接管", $profile.scrollEnabled)
                overridePicker("平滑滚动", $profile.smooth)
                overridePicker("滚动前置窗口", $profile.scrollThrough)
                overridePicker("左键点击穿透", $profile.leftClickThrough)
            }
            Section(smooth ? "平滑滚动" : "普通滚动") {
                if smooth {
                    LabeledContent("持续时间 / 减速点", value: (profile.duration ?? global.duration).formatted() + " 帧 / 第 " + (profile.brake ?? global.brake).formatted() + " 帧")
                    LabeledContent("更多平滑", value: (profile.panelLpf ?? global.panelLpf).formatted())
                }
                Toggle("单独设置垂直速度", isOn: Binding(
                    get: { speed.wrappedValue != nil }, set: { speed.wrappedValue = $0 ? fallback : nil }))
                if speed.wrappedValue != nil {
                    ScaleRow("速度", Binding(get: { speed.wrappedValue ?? fallback },
                                          set: { speed.wrappedValue = $0 }), 0.5...40, 0.5)
                }
            }
            Button("全部恢复为跟随全局") { profile = AppProfile() }
        }
    }

    private func overridePicker(_ label: String, _ value: Binding<Bool?>) -> some View {
        Picker(label, selection: value) {
            Text("跟随全局").tag(nil as Bool?)
            Text("开启").tag(true as Bool?)
            Text("关闭").tag(false as Bool?)
        }
    }
}
