import Foundation
import CoreGraphics

public struct ImportReport {
    public let config: TriMouseConfig?
    public let diagnostics: [String]
}

public enum BetterMouseImporter {
    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/com.naotanhaocan.BetterMouse.plist")
    }
    public static func read(from url: URL = defaultURL) -> ImportReport {
        do { return parse(try Data(contentsOf: url)) }
        catch { return ImportReport(config: nil, diagnostics: ["无法读取 BetterMouse 偏好文件：\(error.localizedDescription)"]) }
    }
    public static func parse(_ data: Data) -> ImportReport {
        var parser = Parser()
        return parser.parse(data)
    }
}

private typealias Dict = [String: Any]

private extension Dictionary where Key == String, Value == Any {
    func number(_ key: String) -> Double? {
        guard let n = (self[key] as? NSNumber)?.doubleValue, n.isFinite else { return nil }
        return n
    }
    func flag(_ key: String) -> Bool? { (self[key] as? NSNumber)?.boolValue }
    func values(_ key: String) -> [Double] {
        if let single = number(key) { return [single] }
        guard let numbers = self[key] as? [NSNumber] else { return [] }
        let list = numbers.map(\.doubleValue)
        return list.allSatisfy(\.isFinite) ? list : []
    }
}

private struct Parser {
    var notes: Set<String> = []
    var result = TriMouseConfig()

    func unpack(_ value: Any?) -> Dict? {
        if let data = value as? Data {
            return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? Dict
        }
        return value as? Dict
    }

    mutating func parse(_ data: Data) -> ImportReport {
        guard let root = unpack(data) else {
            return ImportReport(config: nil, diagnostics: ["无法解析偏好文件，预期为 plist 字典。"])
        }
        let base = unpack(root["config"])
        let apps = unpack(root["appitems"])?["apps"] as? Dict
        var recognized = false
        if let base {
            if let threshold = base.number("longPressPeriod") {
                result.longPressPeriod = min(3, max(0.05, threshold))
                recognized = true
            }
            if let enabled = base.flag("leftDragLimit") {
                result.cursor.leftDragLimit = enabled
                result.cursor.leftDragDeadzone = max(0, base.number("leftDragLimitRange") ?? 0)
                if enabled && result.cursor.leftDragDeadzone == 0 {
                    notes.insert("防误拖已勾选但范围为 0，保留 0 点。")
                }
                recognized = true
            }
            if let cursor = base["optCsr"] as? Dict, let en = cursor.flag("en") {
                result.cursor.enabled = en
                let res = cursor.values("res"), acc = cursor.values("acc")
                result.cursor.sourceResolution = res
                result.cursor.sourceAcceleration = acc
                // 保留原始标定，归一到软件增益的中性档，避免直接套用设备分辨率。
                if let r = res.last { result.cursor.gain = min(3, max(0.25, r / 12)) }
                if let a = acc.last { result.cursor.acceleration = min(2, max(0, a / 300)) }
                notes.insert("光标曲线按软件增益近似换算，原始 res 和 acc 已保留。")
                recognized = true
            } else { notes.insert("未识别 optCsr，保留默认光标增益。") }
        } else { notes.insert("config 缺失或损坏，光标和长按使用默认值。") }

        if let global = apps?[""] as? Dict {
            let fields = profile(global, global: true)
            result.profiles[""] = fields
            result = PerAppProfileResolver.resolve(result, underPointer: "", frontmost: nil)
            result.profiles[""] = nil
            recognized = recognized || fields != AppProfile()
        } else { notes.insert("未找到 apps 空键全局规则，沿用默认滚轮和侧键。") }

        for (id, value) in apps ?? [:] where !id.isEmpty {
            guard let item = value as? Dict else { notes.insert("已跳过格式异常的应用规则。"); continue }
            guard item.flag("enabled") != false else { continue }
            let p = profile(item, global: false)
            if p != AppProfile() {
                result.profiles[id] = p
                recognized = true
            }
        }
        if !recognized { notes.insert("没有可识别的设置，未生成配置。") }
        return ImportReport(config: recognized ? result : nil, diagnostics: notes.sorted())
    }

    mutating func profile(_ item: Dict, global: Bool) -> AppProfile {
        var p = AppProfile()
        p.scrollEnabled = item.flag("sclEn")
        if let s = item["scl"] as? Dict {
            p.verticalReverse = s.flag("vertInvEn")
            p.horizontalReverse = s.flag("horiInvEn")
            p.smooth = s.flag("smoothEn")
            p.scrollThrough = s.flag("sclThrough")
            let speed = s.values("speed"), acc = s.values("acc")
            p.speed = speed.first
            p.smoothSpeed = speed.last
            p.acceleration = acc.first
            p.smoothAcceleration = acc.last
            p.horizontalSpeed = s.number("horiSpeed")
            p.commandGain = s.number("cmdSclGain")
            p.shiftHorizontal = s.number("shiftSclMod").map { $0 != 0 }
            p.shiftReverse = s.flag("shiftSclInv")
            p.commandBoost = s.number("cmdSclMod").map { $0 != 0 }
            p.controlPass = s.number("ctrlSclMod").map { $0 != 0 }
            if speed.count > 1 || acc.count > 1 {
                notes.insert("滚轮 speed 和 acc 两档按普通、平滑顺序解释。")
            }
            if speed.isEmpty || acc.isEmpty { notes.insert("部分滚轮曲线缺失或格式异常，缺项使用继承值。") }
        } else if global { notes.insert("全局 scl 缺失或格式异常。") }

        var rules = result.buttons
        var disabledMoves = Set<Int>()
        if let buttons = item["btn"] as? [Any] {
            var parsed: [Int: ButtonRule] = [:]
            for (key, payload) in pairs(buttons) {
                guard let n = key as? Int, (2...31).contains(n), let blocks = payload as? [Any] else {
                    notes.insert("跳过无法识别的按键条目。"); continue
                }
                var rule = ButtonRule()
                for (mod, list) in pairs(blocks) {
                    guard mod as? Int == 0, let actions = list as? [Any] else {
                        notes.insert("跳过带修饰键或格式异常的按键组。"); continue
                    }
                    for (tag, entries) in pairs(actions) {
                        guard let kind = (tag as? Dict)?.keys.first, let entries = entries as? [Any] else {
                            notes.insert("跳过无法识别的按键动作组。"); continue
                        }
                        for (index, data) in pairs(entries) {
                            guard let info = data as? Dict else { notes.insert("跳过损坏的按键动作。"); continue }
                            if info.flag("enabled") == false {
                                if kind == "Move" { disabledMoves.insert(n) }
                                continue
                            }
                            let binding = action(info)
                            switch kind {
                            case "Click": rule.click = binding
                            case "LongPress": rule.longPress = binding
                            case "Move":
                                if let i = index as? Int, let dir = Direction.allCases.first(where: { $0.betterMouseIndex == i }) {
                                    rule.moves[dir.rawValue] = binding
                                    notes.insert("Move 方向按十字布局推断：0 ↑、1 ←、3 →、4 ↓，2 为中心。")
                                } else { notes.insert("跳过未知手势方向。") }
                            default: notes.insert("跳过未知按键类型。")
                            }
                        }
                    }
                }
                parsed[n] = rule
            }
            if !parsed.isEmpty || buttons.isEmpty { rules = parsed }
        } else if item["btn"] != nil || global { notes.insert("btn 缺失或格式异常，保留原有侧键。") }
        if let n = item["panBtn"] as? Int {
            // Help pan：指定平移键会禁用该键的拖动手势。单凭整数无法确认键号。
            let inherited = rules[n]?.pan == true
            for number in rules.keys { rules[number]?.pan = false }
            if (2...31).contains(n) {
                if (item.number("panMod") ?? 0) != 0 {
                    notes.insert("panBtn=\(n) 需要修饰键，未启用无修饰键平移。")
                } else if rules[n]?.moves.isEmpty == true && (disabledMoves.contains(n) || inherited) {
                    rules[n]?.pan = true
                    notes.insert("panBtn=\(n) 与该键停用的 Move 一致，推断侧键 \(n) 开启平移。超过 \(Int(result.panDeadzone)) 点才平移，可在按键页关闭。")
                } else {
                    notes.insert("panBtn=\(n) 缺少同键 Move 停用证据或存在启用的手势，保留原绑定。需要平移可在按键页开启。")
                }
            }
        }
        for number in rules.keys where rules[number]?.pan == true {
            if let inertia = item.flag("panInertia") { rules[number]?.panInertia = inertia }
            if let invert = item.flag("panInvert") { rules[number]?.panInvert = invert }
        }
        // 避免重复的应用快照遮蔽后续全局按键编辑。
        if rules != result.buttons { p.buttons = rules }
        return p
    }

    mutating func pairs(_ array: [Any]) -> [(Any, Any)] {
        if !array.count.isMultiple(of: 2) { notes.insert("已忽略未配对的末尾字段。") }
        return stride(from: 0, to: array.count - 1, by: 2).map { (array[$0], array[$0 + 1]) }
    }

    mutating func action(_ info: Dict) -> BindingAction {
        let id = info["actionSel"] as? Int
        var a = BindingAction()
        if info.flag("isHotkey") == true, let code = info["hotkeyKey"] as? Int,
           let key = CGKeyCode(exactly: code) {
            let flags = (info["hotkeyMod"] as? NSNumber)?.uint64Value ?? 0
            let normalized = BindingAction.shortcutFlags(CGEventFlags(rawValue: flags), for: key)
            a = BindingAction(.shortcut, keyCode: key, flags: normalized.rawValue)
        } else if id == 24, let name = info["appName"] as? String, !name.isEmpty {
            a = BindingAction(.launchApp, app: name)
        } else if id == 36 || id == 37 {
            a = BindingAction(id == 36 ? .volumeUp : .volumeDown, sourceID: id)
            notes.insert("动作 36/37 暂按音量增加/降低，编号无明文对照。按键页可一键改为放大/缩小。")
        } else { notes.insert("未识别的动作已停用。") }
        a.clickThrough = info.flag("clickTh") == true && info.flag("clickThEn") != false
        a.multiShot = info.flag("multiShot") ?? false
        return a
    }
}
