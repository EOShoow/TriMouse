import AppKit
import Testing
@testable import TriMouseCore

// 所有按键均为内存对象，仅核对回调收到的值，不投递快捷键。
struct KeyBindingsTests {
    private var configured: KeyboardSettings {
        var settings = KeyboardSettings(enabled: false)
        settings.shortcuts = [
            116: .init(.shortcut, keyCode: 9, flags: CGEventFlags.maskCommand.rawValue),
            119: .init(.shortcut, keyCode: 8, flags: CGEventFlags.maskCommand.rawValue),
            110: .init(.shortcut, keyCode: 12, flags: CGEventFlags([.maskCommand, .maskControl]).rawValue)
        ]
        return settings
    }

    private func key(_ code: Int, down: Bool = true, flags: CGEventFlags = [], repeating: Bool = false,
                     pid: Int64 = 0) -> CGEvent {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down)!
        e.flags = flags
        e.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
        e.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
        return e
    }

    @Test(arguments: [116, 119, 110])
    func oneActionPerPressIgnoringDeviceFlags(_ code: Int) throws {
        var bindings = KeyBindings()
        let settings = configured
        let action = try #require(settings.shortcuts[code])
        var played = [BindingAction]()
        let send = { (event: CGEvent) in
            bindings.consume(event.type, event, settings: settings) { played.append($0) }
        }
        #expect(send(key(code, flags: [.maskSecondaryFn, .maskNonCoalesced, .maskNumericPad, .maskAlphaShift])))
        #expect(send(key(code, repeating: true)))
        #expect(send(key(code, flags: .maskShift, repeating: true)))
        #expect(send(key(code, down: false, flags: .maskCommand)))
        #expect(!send(key(code, down: false)))
        #expect(played == [action])
        #expect(send(key(code)))
        #expect(send(key(code, down: false)))
        #expect(played == [action, action])
    }

    @Test func modifiedUnboundAndSyntheticInputPassesThrough() {
        var bindings = KeyBindings()
        var settings = configured
        settings.shortcuts[115] = BindingAction()
        let send = { (event: CGEvent) in
            bindings.consume(event.type, event, settings: settings) { _ in Issue.record("不应执行操作") }
        }
        let modifiers: [CGEventFlags] = [.maskControl, .maskAlternate, .maskCommand, .maskShift,
                                         .init(rawValue: UInt64(NX_DEVICERCTLKEYMASK)),
                                         .init(rawValue: UInt64(NX_DEVICELCMDKEYMASK))]
        for flag in modifiers {
            #expect(!send(key(116, flags: flag)))
            #expect(!send(key(116, repeating: true)))
            #expect(!send(key(116, down: false)))
        }
        #expect(!send(key(115)))
        #expect(!send(key(123)))
        #expect(!send(key(110, pid: 777)))
        #expect(!send(key(110, down: false)))
        let change = key(110)
        change.type = .flagsChanged
        #expect(!send(change))
    }

    @Test func changingSettingsWhileHeldStillPairsReleases() {
        var bindings = KeyBindings()
        var settings = configured
        var played = [BindingAction]()
        let send = { (event: CGEvent) in
            bindings.consume(event.type, event, settings: settings) { played.append($0) }
        }
        #expect(send(key(116)))
        #expect(send(key(119)))
        #expect(!send(key(119, down: false, pid: 777)))
        settings.enabled = true
        settings.shortcutsEnabled = false
        #expect(!send(key(110)))
        #expect(send(key(119, repeating: true)))
        #expect(send(key(119, down: false)))
        settings.shortcuts = [:]
        #expect(send(key(116, down: false)))
        #expect(!send(key(116)))
        #expect(played.map(\.keyCode) == [9, 8])
    }
}
