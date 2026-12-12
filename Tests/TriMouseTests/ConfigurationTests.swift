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
        #expect(config.buttons[4]?.pan == true)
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
    func binary(_ data: Map) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: data, format: .binary, options: 0)
    }
    func fixture() throws -> Data {
        let cursor: Map = ["en": true, "res": [5.0, 12.0], "acc": [300, 58]]
        let base: Map = ["optCsr": cursor, "leftDragLimit": true, "leftDragLimitRange": 6, "longPressPeriod": 0.35]
        let click: Map = ["isHotkey": true, "hotkeyKey": 124, "hotkeyMod": 10748161, "clickTh": true, "clickThEn": true]
        let hold: Map = ["actionSel": 24, "appName": "ChatGPT"]
        let move: [Any] = [0, ["actionSel": 36, "multiShot": true] as Map,
            4, ["actionSel": 37, "multiShot": true] as Map, 1, ["enabled": false, "actionSel": 36] as Map]
        let group: [Any] = [["Click": Map()], [2, click] as [Any], ["LongPress": Map()],
                            [2, hold] as [Any], ["Move": Map()], move]
        let buttons: [Any] = [3, [0, group] as [Any]]
        let scroll: Map = ["vertInvEn": false, "horiInvEn": true, "smoothEn": false, "speed": [4, 21],
                            "acc": [0.08, 0.2], "cmdSclGain": 3.162, "sclThrough": false]
        let global: Map = ["scl": scroll, "sclEn": true, "btn": buttons, "panBtn": 4, "panInvert": true, "panInertia": false]
        let apps: Map = ["": global, "com.apple.ScreenContinuity": ["scl": ["smoothEn": true]],
                         "com.apple.Spotlight": ["sclEn": false], "ignored": ["enabled": false]]
        return try binary(["config": try binary(base), "appitems": try binary(["apps": apps])])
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
        #expect(c.profiles["com.apple.Spotlight"]?.scrollEnabled == false)
    }

    @Test func nestedButtonsAndPan() throws {
        let report = BetterMouseImporter.parse(try fixture())
        let c = try #require(report.config)
        let rule = try #require(c.buttons[3])
        #expect(rule.click.flags == CGEventFlags.maskControl.rawValue)
        #expect(rule.click.keyCode == 124)
        #expect(rule.click.clickThrough)
        #expect(rule.longPress.app == "ChatGPT")
        #expect(rule.longPress.kind == .launchApp)
        #expect(rule.moves["up"]?.sourceID == 36)
        #expect(rule.moves["down"]?.sourceID == 37)
        #expect(rule.moves["down"]?.multiShot == true)
        #expect(rule.moves["left"] == nil)
        #expect(c.buttons[4]?.pan == true)
        #expect(c.buttons[4]?.panInvert == true)
        #expect(c.buttons[4]?.panInertia == false)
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

    // 仅指定本次核对路径时运行，日常测试不依赖用户偏好文件。
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TRIMOUSE_VERIFY_PLIST"] != nil))
    func referencePlistReadOnly() throws {
        let url = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["TRIMOUSE_VERIFY_PLIST"]))
        let before = try Data(contentsOf: url)
        let report = BetterMouseImporter.read(from: url)
        let c = try #require(report.config)
        #expect(c.profiles["com.apple.ScreenContinuity"]?.smooth == true)
        #expect(c.profiles["com.apple.Spotlight"]?.scrollEnabled == false)
        #expect(c.buttons[3]?.click.flags == CGEventFlags.maskControl.rawValue)
        #expect(c.buttons[3]?.click.keyCode == 124)
        #expect(c.buttons[4]?.click.keyCode == 123)
        #expect(c.buttons[3]?.longPress.app == "ChatGPT")
        #expect(c.buttons[3]?.moves.count == 4)
        #expect(c.buttons[4]?.pan == true)
        #expect(c.buttons[4]?.moves.isEmpty == true)
        #expect(c.profiles.values.allSatisfy { $0.buttons == nil })
        #expect(try ConfigStore.decode(JSONEncoder().encode(c)) == c)
        #expect(try Data(contentsOf: url) == before)
    }
}
