import AppKit

struct KeyBindings {
    // 只保存已接管且尚未松开的源键码，不读取文字或保存其余键盘事件。
    private var pressed = Set<Int>()

    // 翻页键本身可带 Fn、数字区等标志。只排除四类修饰键及其左右设备位。
    private static let modifiers: CGEventFlags = {
        let devices = NX_DEVICELCTLKEYMASK | NX_DEVICERCTLKEYMASK | NX_DEVICELALTKEYMASK | NX_DEVICERALTKEYMASK
            | NX_DEVICELSHIFTKEYMASK | NX_DEVICERSHIFTKEYMASK | NX_DEVICELCMDKEYMASK | NX_DEVICERCMDKEYMASK
        return [.maskCommand, .maskAlternate, .maskControl, .maskShift, CGEventFlags(rawValue: UInt64(devices))]
    }()

    mutating func consume(_ type: CGEventType, _ event: CGEvent, settings: KeyboardSettings,
                          perform: (BindingAction) -> Void) -> Bool {
        guard type == .keyDown || type == .keyUp,
              !pressed.isEmpty || (settings.shortcutsEnabled && !settings.shortcuts.isEmpty),
              event.getIntegerValueField(.eventSourceUnixProcessID) == 0 else { return false }
        let key = Int(event.getIntegerValueField(.keyboardEventKeycode))
        // 即使中途按了修饰键、关闭功能或重新导入，也要配对处理已接管的按键。
        if type == .keyUp { return pressed.remove(key) != nil }
        if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return pressed.contains(key) }

        // 锁屏或设备断开可能丢失松开事件。新的首次按下独立判断。
        pressed.remove(key)
        guard settings.shortcutsEnabled, let action = settings.shortcuts[key], action.kind == .shortcut,
              event.flags.intersection(Self.modifiers).isEmpty else { return false }
        pressed.insert(key)
        perform(action)
        return true
    }
}
