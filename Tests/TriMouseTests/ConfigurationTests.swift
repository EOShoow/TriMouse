import Foundation
import Testing
import CoreGraphics
@testable import TriMouseCore

private func testURL() -> URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent(".build/fixture-\(UUID().uuidString)/config.json")
}

struct ConfigTests {
    @Test func missingAndSparse() throws {
        #expect(try ConfigStore(url: testURL()).load() == TriMouseConfig())
        let config = try ConfigStore.decode(Data(#"{"scroll":{"smooth":true},"cursor":{"gain":1.4}}"#.utf8))
        #expect(config.scroll.smooth)
        #expect(config.scroll.verticalReverse)
        #expect(config.cursor.gain == 1.4)
        #expect(config.buttons[4]?.pan == false)
        #expect(config.gestureDeadzone == 5)
        let old = try ConfigStore.decode(Data(#"{"buttons":{"4":{"pan":true}}}"#.utf8))
        #expect(old.buttons[4]?.pan == true)
    }

    @Test func versionOneKeyboardDefaultsAndPartialMapping() throws {
        let legacy = try ConfigStore.decode(Data(#"{"version":1,"buttons":{"3":{"click":{"kind":"shortcut","keyCode":124,"flags":262144}}}}"#.utf8))
        #expect(legacy.keyboard == KeyboardSettings())
        #expect(legacy.buttons[3]?.click.desktopKey == 124)
        #expect(legacy.buttons[3]?.longPress.app == "ChatGPT")
        let fresh = TriMouseConfig()
        #expect(fresh.buttons[3]?.click.kind == .desktopRight)
        #expect(fresh.buttons[4]?.click.kind == .desktopLeft)
        #expect(fresh.buttons[4]?.longPress == BindingAction())
        #expect(fresh.buttons[2] == nil)
        let partial = try ConfigStore.decode(Data(#"{"keyboard":{"mappings":[{"srcUsage":30064771146,"dstUsage":30064771302}]}}"#.utf8))
        let row = try #require(partial.keyboard.mappings.first)
        #expect(partial.version == 1 && !partial.keyboard.enabled)
        #expect(row.srcUsage == KeyboardKey.home && row.dstUsage == KeyboardKey.rightOption)
        #expect(row.enabled && !row.bidirectional)
        #expect(try ConfigStore.decode(JSONEncoder().encode(partial)) == partial)
        #expect(KeyboardKey.hex(KeyboardKey.home) == "0x70000004A")
        #expect(KeyboardKey.hex(KeyboardKey.rightOption) == "0x7000000E6")
    }

    @Test func explicitEmptyAndPartialActions() throws {
        let empty = try ConfigStore.decode(Data(#"{"buttons":{}}"#.utf8))
        #expect(empty.buttons.isEmpty)
        let sparse = try ConfigStore.decode(Data(#"{"buttons":{"3":{"click":{"kind":"mute"}}}}"#.utf8))
        #expect(sparse.buttons[3]?.click.kind == .mute)
        #expect(sparse.buttons[3]?.longPress.app == "ChatGPT")
    }

    @Test func saveExportImportAndReset() throws {
        let store = ConfigStore(url: testURL())
        defer { try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent()) }
        var c = TriMouseConfig()
        c.profiles["example", default: AppProfile()].smooth = true
        c.buttons[3]?.moves["up"] = BindingAction(.zoomIn, multiShot: true)
        try store.save(c)
        #expect(try store.load() == c)
        let exported = store.url.deletingLastPathComponent().appendingPathComponent("backup.json")
        try store.save(c, to: exported)
        try store.reset()
        #expect(try store.load() == TriMouseConfig())
        #expect(try store.read(from: exported) == c)
    }
    @Test func invalidVersionAndTypes() {
        #expect(throws: ConfigStore.StoreError.self) { try ConfigStore.decode(Data(#"{"version":42}"#.utf8)) }
        #expect(throws: (any Error).self) { try ConfigStore.decode(Data(#"{"scroll":{"speed":"fast"}}"#.utf8)) }
    }
}

struct ImportTests {
    typealias Map = [String: Any]
    let arrowFlags: CGEventFlags = [.maskControl, .maskNumericPad, .maskSecondaryFn]
    func binary(_ data: Map) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: data, format: .binary, options: 0)
    }
    func fixture(panBtn: Int = 4, panMod: Int = 0, fourthMove: Bool? = false) throws -> Data {
        let cursor: Map = ["en": true, "res": [5.0, 12.0], "acc": [300, 58]]
        let base: Map = ["optCsr": cursor, "leftDragLimit": true, "leftDragLimitRange": 6, "longPressPeriod": 0.35]
        let click: Map = ["isHotkey": true, "hotkeyKey": 124, "hotkeyMod": 10748161, "clickTh": true, "clickThEn": true]
        let hold: Map = ["actionSel": 24, "appName": "ChatGPT"]
        let move: [Any] = [0, ["actionSel": 36, "multiShot": true] as Map,
            4, ["actionSel": 37, "multiShot": true] as Map, 1, ["enabled": false, "actionSel": 36] as Map]
        let group: [Any] = [["Click": Map()], [2, click] as [Any], ["LongPress": Map()],
                            [2, hold] as [Any], ["Move": Map()], move]
        var left = click
        left["hotkeyKey"] = 123
        var fourth: [Any] = [["Click": Map()], [2, left] as [Any]]
        if let fourthMove {
            fourth += [["Move": Map()], [0, ["enabled": fourthMove, "actionSel": 36] as Map] as [Any]]
        }
        let buttons: [Any] = [3, [0, group] as [Any], 4, [0, fourth] as [Any]]
        let scroll: Map = ["vertInvEn": false, "horiInvEn": true, "smoothEn": false, "speed": [4, 21],
                            "acc": [0.08, 0.2], "cmdSclGain": 3.162, "sclThrough": false]
        let global: Map = ["scl": scroll, "sclEn": true, "btn": buttons, "panBtn": panBtn,
                           "panMod": panMod, "panInvert": true, "panInertia": false]
        let apps: Map = ["": global, "com.apple.ScreenContinuity": ["scl": ["smoothEn": true]],
                         "com.apple.Spotlight": ["sclEn": false], "ignored": ["enabled": false]]
        return try binary(["config": try binary(base), "appitems": try binary(["apps": apps])])
    }

    @Test func keyboardImportRejectsBooleansAndInvalidUsages() throws {
        let a = KeyboardKey.home, b = KeyboardKey.rightOption
        let invalid: [Any] = [true, false, -1, 1, 0x600000004, 0x700000003, 0x7000000A5,
                              0x7000000DE, 0x7000000E8, 0x70001004A, 30064771146.5, "0x70000004A"]
        for value in invalid {
            let payload: Map = ["subGlobalEn": true, "subItemsSrc": [value, a, a] as [Any],
                                "subItemsDst": [b, value, b] as [Any]]
            let report = BetterMouseImporter.parse(try binary(["keyboards": payload]))
            let keyboard = try #require(report.config?.keyboard)
            #expect(keyboard.mappings.map(\.srcUsage) == [a])
            #expect(keyboard.mappings.map(\.dstUsage) == [b])
            #expect(report.diagnostics.contains { $0.contains("无效的键盘 Usage") })
        }
    }

    @Test func keyboardOnlyPlistDeduplicatesAndSkipsInvalidPairs() throws {
        let a = KeyboardKey.home, b = KeyboardKey.rightOption, c = KeyboardKey.rightControl
        let rows: [Map] = [
            ["subItemsSrc": [a, b], "subItemsDst": [b, b], "subBidir": [true, false]],
            ["subItemsSrc": [a, b, c, a], "subItemsDst": [b, a, b], "subBidir": [true]],
            ["subItemsSrc": [-1, 0], "subItemsDst": [b, b]]
        ]
        let payload: Map = ["subGlobalEn": true, "keyboards": rows]
        let data = try binary(["keyboards": try binary(payload)])
        let report = BetterMouseImporter.parse(data)
        let keyboard = try #require(report.config?.keyboard)
        #expect(keyboard.enabled)
        #expect(keyboard.mappings.map(\.srcUsage) == [a, c])
        #expect(keyboard.mappings.map(\.dstUsage) == [b, b])
        #expect(keyboard.mappings.map(\.bidirectional) == [true, false])
        #expect(report.diagnostics.contains { $0.contains("1 条自映射") && $0.contains("2 条重复") })
        #expect(report.diagnostics.contains { $0.contains("Home ↔ 右 Option") })
        #expect(report.diagnostics.contains { $0.contains("未配对") })
        let direct: Map = ["subGlobalEn": false, "subItemsSrc": [a], "subItemsDst": [b]]
        let off = try #require(BetterMouseImporter.parse(binary(["keyboards": direct])).config?.keyboard)
        #expect(!off.enabled && off.mappings.count == 1)
    }

    @Test func nestedBinaryGlobalAndProfiles() throws {
        let report = BetterMouseImporter.parse(try fixture())
        let c = try #require(report.config)
        #expect(c.cursor.enabled)
        #expect(c.cursor.sourceAcceleration == [300, 58])
        #expect(c.longPressPeriod == 0.35)
        #expect(c.cursor.leftDragDeadzone == 6)
        #expect(!c.scroll.verticalReverse)
        #expect(c.scroll.horizontalReverse)
        #expect(!c.scroll.scrollThrough)
        #expect(c.scroll.commandGain == 3.162)
        #expect(c.scroll.speed == 4)
        #expect(c.scroll.smoothSpeed == 21)
        #expect(c.scroll.smoothAcceleration == 0.2)
        #expect(c.profiles.count == 2)
        #expect(c.profiles["com.apple.ScreenContinuity"]?.smooth == true)
        #expect(c.profiles["com.apple.Spotlight"] == AppProfile())
        #expect(PerAppProfileResolver.resolve(c, underPointer: "com.apple.Spotlight", frontmost: nil).scroll == c.scroll)
    }

    @Test func nestedButtonsAndPan() throws {
        let report = BetterMouseImporter.parse(try fixture())
        let c = try #require(report.config)
        let rule = try #require(c.buttons[3])
        #expect(rule.click.flags == arrowFlags.rawValue)
        #expect(rule.click.keyCode == 124)
        #expect(rule.click.clickThrough)
        #expect(rule.longPress.app.isEmpty)
        #expect(rule.longPress.kind == .missionControl)
        #expect(rule.moves["up"]?.sourceID == 36)
        #expect(rule.moves["down"]?.sourceID == 37)
        #expect(rule.moves["down"]?.multiShot == true)
        #expect(rule.moves["left"] == nil)
        #expect(c.buttons[4]?.pan == true)
        #expect(c.buttons[4]?.panInvertHorizontal == true)
        #expect(c.buttons[4]?.panInvertVertical == true)
        #expect(c.buttons[4]?.panInertia == false)
        #expect(c.buttons[4]?.click.flags == arrowFlags.rawValue)
        #expect(c.buttons[4]?.click.keyCode == 123)
        #expect(report.diagnostics.contains { $0.contains("panBtn=4") && $0.contains("推断") })
        #expect(report.diagnostics.contains { $0.contains("36/37") && $0.contains("放大") })
        #expect(report.diagnostics.contains { $0.contains("0 ↑、1 ←、3 →、4 ↓") })
    }

    @Test func panNeedsCorroborationAndNeverOverridesMoves() throws {
        for data in try [fixture(panBtn: 0), fixture(panBtn: 8), fixture(panMod: 1),
                         fixture(fourthMove: nil), fixture(fourthMove: true)] {
            let c = try #require(BetterMouseImporter.parse(data).config)
            #expect(c.buttons[4]?.pan == false)
            #expect(c.buttons[4]?.click.keyCode == 123)
            #expect(c.buttons[8] == nil)
        }
        let active = BetterMouseImporter.parse(try fixture(fourthMove: true))
        #expect(active.config?.buttons[4]?.moves["up"]?.kind == .zoomIn)
        #expect(active.diagnostics.contains { $0.contains("panBtn=4") && $0.contains("保留原绑定") })
    }

    @Test func rebindOnlyImportedZoomPair() throws {
        var rule = try #require(BetterMouseImporter.parse(try fixture()).config?.buttons[3])
        rule.moves["left"] = BindingAction(.mute)
        let original = rule
        rule.rebindBetterMouseMoves(zoom: false)
        #expect(rule.moves["up"]?.kind == .volumeUp)
        #expect(rule.moves["down"]?.kind == .volumeDown)
        rule.rebindBetterMouseMoves(zoom: true)
        #expect(rule.moves["up"]?.kind == .zoomIn)
        #expect(rule.moves["down"]?.kind == .zoomOut)
        #expect(rule.moves["up"]?.sourceID == 36)
        #expect(rule.moves["down"]?.multiShot == true)
        #expect(rule.moves["left"]?.kind == .mute)
        #expect(rule == original)
    }

    @Test func malformedMissingAndPartial() throws {
        let missing = BetterMouseImporter.read(from: testURL())
        #expect(missing.config == nil)
        #expect(!missing.diagnostics.isEmpty)
        #expect(BetterMouseImporter.parse(Data([1, 2])).config == nil)
        #expect(try BetterMouseImporter.parse(binary(["config": Data()])).config == nil)
        let partial = try binary(["config": ["longPressPeriod": 0.45],
                                  "appitems": ["apps": ["": ["btn": [3]]]]])
        let report = BetterMouseImporter.parse(partial)
        #expect(report.config?.longPressPeriod == 0.45)
        #expect(!report.diagnostics.isEmpty)
    }

    @Test func fixtureRemainsByteIdentical() throws {
        let url = testURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let data = try fixture()
        try data.write(to: url)
        #expect(BetterMouseImporter.read(from: url).config != nil)
        #expect(try Data(contentsOf: url) == data)
    }

    // 仅指定参考配置路径时运行，日常测试不依赖用户偏好文件。
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TRIMOUSE_VERIFY_PLIST"] != nil))
    func referencePlistReadOnly() throws {
        let url = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["TRIMOUSE_VERIFY_PLIST"]))
        let before = try Data(contentsOf: url)
        let report = BetterMouseImporter.read(from: url)
        let c = try #require(report.config)
        #expect(c.profiles["com.apple.ScreenContinuity"]?.smooth == true)
        #expect(c.profiles["com.apple.Spotlight"] == AppProfile())
        #expect(PerAppProfileResolver.resolve(c, underPointer: "com.apple.Spotlight", frontmost: nil).scroll == c.scroll)
        #expect(c.keyboard.enabled)
        #expect(c.keyboard.mappings.count == (c.cursor.leftClickThrough ? 2 : 1))
        #expect(c.cursor.hardwareCalibration)
        #expect(c.cursor.sourceResolution?.last == 12)
        #expect(c.cursor.sourceAcceleration?.last == 58)
        #expect(c.gestureThreshold == 40)
        #expect(c.profiles.count == 5)
        let mirror = PerAppProfileResolver.resolve(c, underPointer: "com.apple.ScreenContinuity", frontmost: nil)
        #expect(mirror.scroll.duration == 8 && mirror.scroll.brake == 6)
        #expect(mirror.scroll.panelLpf == 0 && mirror.scroll.lpfDura == 8)
        #expect(c.scroll.verticalSliders && c.scroll.horizontalSliders)
        if c.cursor.leftClickThrough {
            let root = try #require(PropertyListSerialization.propertyList(from: before, format: nil) as? Map)
            let data = try #require(root["keyboards"] as? Data)
            let table = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? Map)
            let keyboards = try #require(table["keyboards"] as? [Map])
            let homeDevice = try #require(keyboards.first {
                ($0["subItemsSrc"] as? [UInt64])?.contains(KeyboardKey.home) == true
            })
            let product = try #require((homeDevice["name"] as? Map)?["product"] as? String)
            #expect(c.keyboard.mappings.last?.deviceProduct == product)
            #expect(c.keyboard.mappings.last?.srcUsage == KeyboardKey.home)
            #expect(c.keyboard.shortcuts[116]?.keyCode == 9)
            #expect(c.keyboard.shortcuts[119]?.keyCode == 8)
            #expect(c.keyboard.shortcuts[110]?.sourceID == 42)
        }
        let mapping = try #require(c.keyboard.mappings.first)
        #expect(mapping.srcUsage == 0x7000000E4 && mapping.dstUsage == 0x7000000E6)
        #expect(mapping.enabled && !mapping.bidirectional)
        #expect(report.diagnostics.contains { $0.contains("1 条自映射") && $0.contains("1 条重复") })
        #expect(c.longPressPeriod == 0.2)
        for n in [3, 4] {
            #expect(c.buttons[n]?.click.flags == arrowFlags.rawValue)
            #expect(c.buttons[n]?.click.clickThrough == true)
        }
        #expect(c.buttons[3]?.click.keyCode == 124)
        #expect(c.buttons[4]?.click.keyCode == 123)
        #expect(c.buttons[3]?.longPress.kind == .missionControl)
        #expect(c.buttons[3]?.moves.count == 4)
        for (dir, id) in [("up", 36), ("right", 36), ("left", 37), ("down", 37)] {
            let action = try #require(c.buttons[3]?.moves[dir])
            #expect(action.sourceID == id)
            #expect(action.kind == (id == 36 ? .zoomIn : .zoomOut))
            #expect(action.multiShot && !action.clickThrough)
        }
        #expect(c.buttons[4]?.pan == true)
        #expect(c.buttons[4]?.moves.isEmpty == true)
        #expect(c.profiles.values.allSatisfy { $0.buttons == nil })
        var engine = ButtonGestureEngine()
        let left = try #require(c.buttons[4]?.click)
        let first = engine.down(4, at: .zero, time: 0, config: c)
        #expect(first)
        #expect(engine.up(4, at: .init(x: 3, y: 4), time: 0.1) == [.perform(left)])
        let second = engine.down(4, at: .zero, time: 1, config: c)
        #expect(second)
        #expect(engine.drag(4, to: CGPoint(x: 6, y: 0), time: 1.1) == [.pan(CGPoint(x: -6, y: 0))])
        #expect(engine.up(4, time: 1.3).isEmpty)
        #expect(try ConfigStore.decode(JSONEncoder().encode(c)) == c)
        #expect(try Data(contentsOf: url) == before)
    }
}

@Test func legacyPanAxesRoundTrip() throws {
    let data = Data(#"{"buttons":{"4":{"panInvert":true},"3":{"panInvert":false}}}"#.utf8)
    var config = try ConfigStore.decode(data)
    #expect(config.buttons[4]?.panInvertHorizontal == true)
    #expect(config.buttons[4]?.panInvertVertical == true)
    #expect(config.buttons[3]?.panInvertHorizontal == false)
    #expect(config.buttons[3]?.panInvertVertical == false)
    config.buttons[4]?.panInvertVertical = false
    let restored = try ConfigStore.decode(JSONEncoder().encode(config))
    #expect(restored == config)
}
