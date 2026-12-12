import SwiftUI
import TriMouseCore

struct KeyboardPane: View {
    @Binding var settings: KeyboardSettings
    let running: Bool
    let error: String

    var body: some View {
        Form {
            if !settings.shortcuts.isEmpty {
                Section {
                    Toggle("启用全局快捷键", isOn: $settings.shortcutsEnabled)
                    ForEach(settings.shortcuts.keys.sorted(), id: \.self) { key in
                        if let action = settings.shortcuts[key] {
                            LabeledContent(sourceName(key), value: shortcutName(action))
                                .disabled(!settings.shortcutsEnabled)
                        }
                    }
                } footer: {
                    Text("适用于所有键盘和应用。单独按下时触发一次，配合 ⌘、⌥、⌃ 或 ⇧ 时保留原功能。")
                }
            }
            Section {
                Toggle("启用实体键盘改键", isOn: $settings.enabled)
                if !error.isEmpty {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else if settings.enabled && !running {
                    Text("恢复事件接管后应用改键。").foregroundStyle(.secondary)
                }
            } footer: {
                Text("按下方标明的键盘名称匹配。暂停、关闭或正常退出时恢复原映射。每 3 秒检查一次，唤醒或连接键盘后自动复查。")
            }
            Section("快捷预设") {
                HStack {
                    preset(KeyboardKey.home)
                    preset(KeyboardKey.rightControl)
                }
            }
            Section {
                if settings.mappings.isEmpty {
                    Text("尚未添加映射。可先选上方预设，或添加一条自定义映射。").foregroundStyle(.secondary)
                }
                ForEach($settings.mappings) { $row in
                    VStack(alignment: .leading, spacing: 5) {
                        Label(row.deviceProduct ?? "所有键盘", systemImage: "keyboard")
                            .font(.callout).foregroundStyle(.secondary)
                        HStack(spacing: 12) {
                            Toggle("启用", isOn: $row.enabled).toggleStyle(.checkbox)
                            keyPicker("源键", $row.srcUsage)
                            Image(systemName: row.bidirectional ? "arrow.left.arrow.right" : "arrow.right")
                                .frame(width: 22).foregroundStyle(.secondary)
                            keyPicker("目标键", $row.dstUsage)
                            Toggle("双向", isOn: $row.bidirectional).toggleStyle(.checkbox)
                            Spacer()
                            Button(role: .destructive) {
                                let id = row.id
                                settings.mappings.removeAll { $0.id == id }
                            } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).help("删除映射").accessibilityLabel("删除映射")
                        }
                        if row.srcUsage == row.dstUsage {
                            Text("源键和目标键相同，此条无效。").foregroundStyle(.orange)
                        } else if let warning = conflictText(for: row) {
                            Text(warning).foregroundStyle(.orange)
                        }
                    }.padding(.vertical, 3)
                }
                Button("添加自定义映射", systemImage: "plus") {
                    settings.mappings.append(KeyMapping(enabled: false, srcUsage: KeyboardKey.home,
                                                         dstUsage: KeyboardKey.rightOption))
                }
            } header: { Text("映射列表") } footer: {
                Text("快捷预设和自定义映射适用于所有键盘。自定义映射默认未勾选。双向会交换两个键。每台键盘的同一源键以首条有效规则为准。")
            }
        }
    }

    private func sourceName(_ code: Int) -> String {
        switch code {
        case 110: "上下文菜单键"
        case 116: "Page Up"
        case 119: "Page Down"
        default: "键码 \(code)"
        }
    }

    private func shortcutName(_ action: BindingAction) -> String {
        guard action.kind == .shortcut else { return "未绑定" }
        let flags = CGEventFlags(rawValue: action.flags)
        let modifiers: [(CGEventFlags, String)] = [
            (.maskControl, "⌃"), (.maskAlternate, "⌥"), (.maskShift, "⇧"), (.maskCommand, "⌘")
        ]
        let prefix = modifiers.compactMap { flags.contains($0.0) ? $0.1 : nil }.joined()
        switch (prefix, action.keyCode) {
        case ("⌘", 9): return "粘贴  ⌘V"
        case ("⌘", 8): return "复制  ⌘C"
        case ("⌃⌘", 12): return "锁定屏幕  ⌃⌘Q"
        default: return "\(prefix)键码 \(action.keyCode)"
        }
    }

    private func conflictText(for row: KeyMapping) -> String? {
        if let product = row.deviceProduct {
            if product.isEmpty { return "缺少键盘名称，此条未应用。" }
            return settings.skippedIDs(for: product).contains(row.id) ? "源键与上方规则重复，此条未应用。" : nil
        }
        let products = Set(settings.mappings.compactMap(\.deviceProduct)).sorted()
        let skipped = products.filter { settings.skippedIDs(for: $0).contains(row.id) }
        if settings.skippedIDs.contains(row.id) {
            let accepted = products.filter { !skipped.contains($0) }
            return accepted.isEmpty ? "源键与上方规则重复，此条未应用。" : "源键重复，仅适用于 \(accepted.joined(separator: "、"))。"
        }
        return skipped.isEmpty ? nil : "源键重复，在 \(skipped.joined(separator: "、")) 上不生效。"
    }

    private func preset(_ source: UInt64) -> some View {
        Button("添加 \(KeyboardKey.label(source)) → 右 Option (Alt)") {
            settings.mappings.append(KeyMapping(srcUsage: source, dstUsage: KeyboardKey.rightOption))
        }.disabled(settings.mappings.contains {
            $0.deviceProduct == nil && $0.srcUsage == source && $0.dstUsage == KeyboardKey.rightOption
        })
    }

    private func keyPicker(_ title: String, _ usage: Binding<UInt64>) -> some View {
        VStack(spacing: 3) {
            Picker(title, selection: usage) {
                if !KeyboardKey.usages.contains(usage.wrappedValue) {
                    Text(KeyboardKey.hex(usage.wrappedValue)).tag(usage.wrappedValue)
                }
                ForEach(KeyboardKey.usages, id: \.self) { key in Text(KeyboardKey.label(key)).tag(key) }
            }.labelsHidden().pickerStyle(.menu).frame(width: 183)
            Text(KeyboardKey.hex(usage.wrappedValue)).font(.caption.monospaced()).foregroundStyle(.secondary)
        }
    }
}
