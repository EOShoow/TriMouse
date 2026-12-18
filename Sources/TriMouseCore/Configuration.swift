import Foundation
import CoreGraphics

public struct ScrollSettings: Codable, Equatable, Sendable {
    public var enabled = true
    public var verticalReverse = true
    public var horizontalReverse = false
    public var scrollThrough = true
    public var smooth = false
    public var speed = 3.0
    public var acceleration = 0.08
    public var smoothSpeed = 10.0
    public var smoothAcceleration = 0.18
    public var horizontalSpeed = 5.0
    public var shiftHorizontal = true
    public var shiftReverse = false
    public var commandBoost = true
    public var commandGain = 3.16
    public var controlPass = true
    public var duration = 8.0
    public var brake = 6.0
    public var panelLpf = 0.0
    public var lpfDura = 8.0
    public var controlReverse = false
    public var verticalSliders = false
    public var horizontalSliders = false
    public var verticalSliderReverse = false
    public var horizontalSliderReverse = false
    public init() {}
}

public struct CursorSettings: Codable, Equatable, Sendable {
    public var enabled = false
    public var hardwareCalibration = false
    public var leftClickThrough = false
    public var gain = 1.0
    public var acceleration = 0.0
    public var leftDragLimit = true
    public var leftDragDeadzone = 0.0
    public var sourceResolution: [Double]?
    public var sourceAcceleration: [Double]?
    public init() {}
}

public enum Direction: String, Codable, CaseIterable, Sendable {
    case up, down, left, right

    // BetterMouse 的 Click / LongPress 都在中心 2。按十字布局推断其余位置。
    public var betterMouseIndex: Int {
        switch self {
        case .up: 0
        case .left: 1
        case .right: 3
        case .down: 4
        }
    }
}

public enum ActionKind: String, Codable, CaseIterable, Sendable {
    case none, shortcut, launchApp, volumeUp, volumeDown, mute, zoomIn, zoomOut
    case desktopLeft, desktopRight, missionControl
}

public struct BindingAction: Codable, Equatable, Sendable {
    public var kind: ActionKind
    public var keyCode: CGKeyCode
    public var flags: UInt64
    public var app: String
    public var clickThrough: Bool
    public var multiShot: Bool
    public var sourceID: Int?
    public init(_ kind: ActionKind = .none, keyCode: CGKeyCode = 0,
                flags: UInt64 = 0, app: String = "", clickThrough: Bool = false,
                multiShot: Bool = false, sourceID: Int? = nil) {
        self.kind = kind
        self.keyCode = keyCode
        self.flags = flags
        self.app = app
        self.clickThrough = clickThrough
        self.multiShot = multiShot
        self.sourceID = sourceID
    }

    // 导入、手动修改键码和旧 JSON 都走同一条规则。方向键附加位只属于主键。
    static func shortcutFlags(_ flags: CGEventFlags, for key: CGKeyCode) -> CGEventFlags {
        var result = flags.intersection([.maskControl, .maskAlternate, .maskCommand, .maskShift])
        if (123...126).contains(key) { result.formUnion([.maskNumericPad, .maskSecondaryFn]) }
        return result
    }

    public var supportsClickThrough: Bool { desktopKey == nil && kind != .missionControl }

    // 旧版 JSON 与 BetterMouse 保存为快捷键。带其他修饰键的组合仍按普通快捷键处理。
    var desktopKey: CGKeyCode? {
        switch kind {
        case .desktopLeft: return 123
        case .desktopRight: return 124
        case .shortcut where keyCode == 123 || keyCode == 124:
            let normalized = Self.shortcutFlags(CGEventFlags(rawValue: flags), for: keyCode)
            return normalized == Self.shortcutFlags(.maskControl, for: keyCode) ? keyCode : nil
        default: return nil
        }
    }
}

public struct ButtonRule: Codable, Equatable, Sendable {
    public var click = BindingAction()
    public var longPress = BindingAction()
    public var moves: [String: BindingAction] = [:]
    public var pan = false
    public var panInertia = true
    public var panInvertHorizontal = false
    public var panInvertVertical = false
    public init() {}
    public var active: Bool {
        pan || click.kind != .none || longPress.kind != .none || moves.values.contains { $0.kind != .none }
    }

    public mutating func rebindBetterMouseMoves(zoom: Bool) {
        for direction in moves.keys {
            switch moves[direction]?.sourceID {
            case 36: moves[direction]?.kind = zoom ? .zoomIn : .volumeUp
            case 37: moves[direction]?.kind = zoom ? .zoomOut : .volumeDown
            default: continue
            }
        }
    }
}

public struct AppProfile: Codable, Equatable, Sendable {
    public var leftClickThrough: Bool?
    public var scrollEnabled: Bool?
    public var smooth: Bool?
    public var speed: Double?
    public var smoothSpeed: Double?
    public var acceleration: Double?
    public var smoothAcceleration: Double?
    public var horizontalSpeed: Double?
    public var verticalReverse: Bool?
    public var horizontalReverse: Bool?
    public var scrollThrough: Bool?
    public var shiftHorizontal: Bool?
    public var shiftReverse: Bool?
    public var controlPass: Bool?
    public var duration: Double?
    public var brake: Double?
    public var panelLpf: Double?
    public var lpfDura: Double?
    public var controlReverse: Bool?
    public var verticalSliders: Bool?
    public var horizontalSliders: Bool?
    public var verticalSliderReverse: Bool?
    public var horizontalSliderReverse: Bool?
    public var commandBoost: Bool?
    public var commandGain: Double?
    public var buttons: [Int: ButtonRule]?
    public init() {}
}

public struct KeyMapping: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var enabled: Bool
    public var srcUsage: UInt64
    public var dstUsage: UInt64
    public var bidirectional: Bool
    public var deviceProduct: String?

    public init(id: UUID = UUID(), enabled: Bool = true, srcUsage: UInt64, dstUsage: UInt64, bidirectional: Bool = false,
                deviceProduct: String? = nil) {
        self.id = id
        self.enabled = enabled
        self.srcUsage = srcUsage
        self.dstUsage = dstUsage
        self.bidirectional = bidirectional
        self.deviceProduct = deviceProduct
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: fields.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(),
                      enabled: fields.decodeIfPresent(Bool.self, forKey: .enabled) ?? true,
                      srcUsage: fields.decode(UInt64.self, forKey: .srcUsage),
                      dstUsage: fields.decode(UInt64.self, forKey: .dstUsage),
                      bidirectional: fields.decodeIfPresent(Bool.self, forKey: .bidirectional) ?? false,
                      deviceProduct: fields.decodeIfPresent(String.self, forKey: .deviceProduct))
    }
}

public struct KeyboardSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var shortcuts: [Int: BindingAction] = [:]
    public var shortcutsEnabled = true
    public var mappings: [KeyMapping]
    public init(enabled: Bool = false, mappings: [KeyMapping] = []) {
        self.enabled = enabled
        self.mappings = mappings
    }
}

public struct TriMouseConfig: Codable, Equatable, Sendable {
    public var version = 1
    public var scroll = ScrollSettings()
    public var cursor = CursorSettings()
    public var keyboard = KeyboardSettings()
    public var middleClick = MiddleClickSettings()
    public var chromeCorner = ChromeCornerSettings()
    public var longPressPeriod = 0.2
    public var gestureDeadzone = 5.0
    public var gestureThreshold = 32.0
    public var panDeadzone = 5.0
    public var buttons: [Int: ButtonRule] = [:]
    public var profiles: [String: AppProfile] = [:]

    public init() {
        var third = ButtonRule(), fourth = ButtonRule()
        third.click = BindingAction(.desktopRight)
        third.longPress = BindingAction(.launchApp, app: "ChatGPT")
        fourth.click = BindingAction(.desktopLeft)
        buttons = [3: third, 4: fourth]
    }
}

public enum PerAppProfileResolver {
    public static func resolve(_ config: TriMouseConfig, underPointer: String?, frontmost: String?) -> TriMouseConfig {
        guard let id = underPointer ?? frontmost, let p = config.profiles[id] else { return config }
        var result = config
        var s = config.scroll
        s.enabled = p.scrollEnabled ?? s.enabled
        s.smooth = p.smooth ?? s.smooth
        s.speed = p.speed ?? s.speed
        s.smoothSpeed = p.smoothSpeed ?? s.smoothSpeed
        s.acceleration = p.acceleration ?? s.acceleration
        s.smoothAcceleration = p.smoothAcceleration ?? s.smoothAcceleration
        s.horizontalSpeed = p.horizontalSpeed ?? s.horizontalSpeed
        s.verticalReverse = p.verticalReverse ?? s.verticalReverse
        s.horizontalReverse = p.horizontalReverse ?? s.horizontalReverse
        s.scrollThrough = p.scrollThrough ?? s.scrollThrough
        s.shiftHorizontal = p.shiftHorizontal ?? s.shiftHorizontal
        s.shiftReverse = p.shiftReverse ?? s.shiftReverse
        s.controlPass = p.controlPass ?? s.controlPass
        s.commandBoost = p.commandBoost ?? s.commandBoost
        s.commandGain = p.commandGain ?? s.commandGain
        s.duration = p.duration ?? s.duration
        s.brake = p.brake ?? s.brake
        s.panelLpf = p.panelLpf ?? s.panelLpf
        s.lpfDura = p.lpfDura ?? s.lpfDura
        s.controlReverse = p.controlReverse ?? s.controlReverse
        s.verticalSliders = p.verticalSliders ?? s.verticalSliders
        s.horizontalSliders = p.horizontalSliders ?? s.horizontalSliders
        s.verticalSliderReverse = p.verticalSliderReverse ?? s.verticalSliderReverse
        s.horizontalSliderReverse = p.horizontalSliderReverse ?? s.horizontalSliderReverse
        result.scroll = s
        result.cursor.leftClickThrough = p.leftClickThrough ?? result.cursor.leftClickThrough
        result.buttons = p.buttons ?? config.buttons
        return result
    }
}

public struct ConfigStore {
    public static var standardURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/TriMouse/config.json")
    }
    public let url: URL
    public init(url: URL = standardURL) { self.url = url }

    public enum StoreError: LocalizedError {
        case invalid, version
        public var errorDescription: String? {
            self == .invalid ? "配置格式错误，请检查 JSON 对象和字段类型。" : "配置版本不受支持，请使用版本 1。"
        }
    }

    public func load() throws -> TriMouseConfig {
        guard FileManager.default.fileExists(atPath: url.path) else { return TriMouseConfig() }
        return try read(from: url)
    }

    public func read(from source: URL) throws -> TriMouseConfig {
        try Self.decode(Data(contentsOf: source))
    }

    // 静态结构逐字段补齐。动态映射允许显式清空，不能把已删除的按键重新加回来。
    public static func decode(_ data: Data) throws -> TriMouseConfig {
        typealias Object = [String: Any]
        func object<T: Encodable>(_ value: T) throws -> Object {
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? Object ?? [:]
        }
        guard var input = try JSONSerialization.jsonObject(with: data) as? Object else { throw StoreError.invalid }
        let defaults = try object(TriMouseConfig())
        let blank = try object(ButtonRule())
        let action = try object(BindingAction())
        func fillButtons(_ value: Any?) throws -> Object {
            guard var map = value as? Object else { throw StoreError.invalid }
            for (key, item) in map {
                guard var rule = item as? Object else { throw StoreError.invalid }
                // 旧版只有一个反向开关，同时控制两轴。保留已单独设置的方向。
                if let legacy = rule.removeValue(forKey: "panInvert") {
                    for axis in ["panInvertHorizontal", "panInvertVertical"] where rule[axis] == nil {
                        rule[axis] = legacy
                    }
                }
                let base = (defaults["buttons"] as? Object)?[key] as? Object ?? blank
                for field in ["click", "longPress"] {
                    if let fields = rule[field] as? Object {
                        rule[field] = action.merging(fields) { _, new in new }
                    }
                }
                if let moves = rule["moves"] as? Object {
                    rule["moves"] = try moves.mapValues { item -> Object in
                        guard let fields = item as? Object else { throw StoreError.invalid }
                        return action.merging(fields) { _, new in new }
                    }
                }
                map[key] = base.merging(rule) { _, new in new }
            }
            return map
        }
        for key in ["scroll", "cursor", "keyboard", "middleClick", "chromeCorner"] {
            if let fields = input[key] as? Object, let base = defaults[key] as? Object {
                input[key] = base.merging(fields) { _, new in new }
            }
        }
        if let buttons = input["buttons"] { input["buttons"] = try fillButtons(buttons) }
        if let profiles = input["profiles"] as? Object {
            input["profiles"] = try profiles.mapValues { item -> Object in
                guard var profile = item as? Object else { throw StoreError.invalid }
                if let buttons = profile["buttons"] { profile["buttons"] = try fillButtons(buttons) }
                return profile
            }
        }
        let merged = defaults.merging(input) { _, new in new }
        let config = try JSONDecoder().decode(TriMouseConfig.self, from: JSONSerialization.data(withJSONObject: merged))
        guard config.version == 1 else { throw StoreError.version }
        let corner = config.chromeCorner
        guard (3...5).contains(config.middleClick.fingers), (2...16).contains(corner.size),
              (16...64).contains(corner.exitSize), (0.1...1).contains(corner.dwell),
              (0.1...2).contains(corner.cooldown) else { throw StoreError.invalid }
        let ids = config.keyboard.mappings.map(\.id)
        guard Set(ids).count == ids.count else { throw StoreError.invalid }
        return config
    }

    public func save(_ config: TriMouseConfig, to destination: URL? = nil) throws {
        let file = destination ?? url
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(config)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }

    @discardableResult public func reset() throws -> TriMouseConfig {
        let config = TriMouseConfig()
        try save(config)
        return config
    }
}

public enum KeyboardKey {
    public static let home: UInt64 = 0x70000004A
    public static let rightControl: UInt64 = 0x7000000E4
    public static let rightOption: UInt64 = 0x7000000E6
    private static let keys: [(UInt64, String)] = [
        (home, "Home"), (0x70000004D, "End"), (0x70000004B, "Page Up"), (0x70000004E, "Page Down"),
        (0x70000004C, "Forward Delete"), (0x70000002A, "Backspace"), (0x700000039, "Caps Lock"),
        (0x7000000E0, "左 Control"), (rightControl, "右 Control"),
        (0x7000000E1, "左 Shift"), (0x7000000E5, "右 Shift"),
        (0x7000000E2, "左 Option (Alt)"), (rightOption, "右 Option (Alt)"),
        (0x7000000E3, "左 Command"), (0x7000000E7, "右 Command"),
        (0x700000029, "Escape"), (0x700000028, "Return"), (0x700000058, "数字键盘 Enter"),
        (0x70000002B, "Tab"), (0x70000002C, "空格")
    ]
    public static let usages = keys.map(\.0)
    public static func hex(_ usage: UInt64) -> String { "0x" + String(usage, radix: 16, uppercase: true) }
    public static func label(_ usage: UInt64) -> String {
        keys.first { $0.0 == usage }?.1 ?? hex(usage)
    }
}
