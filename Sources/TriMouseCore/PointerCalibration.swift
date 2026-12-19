import Foundation
import IOKit.hid

enum PointerField: String, CaseIterable {
    case resolution = "HIDPointerResolution"
    case acceleration = "HIDMouseAcceleration"
}

struct PointerValues: Equatable {
    var resolution: Int
    var acceleration: Int

    subscript(_ field: PointerField) -> Int {
        get { field == .resolution ? resolution : acceleration }
        set {
            if field == .resolution { resolution = newValue }
            else { acceleration = newValue }
        }
    }

    // BetterMouse 的速度、加速百分数换算成鼠标服务使用的 16.16 定点数。
    static func imported(_ settings: CursorSettings) -> Self? {
        guard let speed = settings.sourceResolution?.last, speed > 0,
              let percent = settings.sourceAcceleration?.last, percent >= 0,
              let resolution = Int32(exactly: (2000 * 65536 / speed).rounded()), resolution > 0,
              let acceleration = Int32(exactly: (percent * 65536 / 100).rounded()) else { return nil }
        return .init(resolution: Int(resolution), acceleration: Int(acceleration))
    }
}

enum CalibrationError: LocalizedError {
    case invalid, unreadable, denied, unverified, changed, offline

    var errorDescription: String? {
        switch self {
        case .invalid: "导入的指针速度或加速度无效，未应用校准。"
        case .unreadable: "无法确认外接鼠标当前指针参数，已跳过该设备。"
        case .denied: "系统拒绝了外接鼠标的临时校准。"
        case .unverified: "鼠标参数回读不一致，请检查其他鼠标工具。"
        case .changed: "检测到外部修改，已保留其参数并停止校准该鼠标。暂停再恢复可重新接管。"
        case .offline: "鼠标服务暂时无法访问，尚未确认还原。"
        }
    }
}

@MainActor
protocol PointerBackend: AnyObject {
    func devices() throws -> Set<UInt64>
    func retired(_ id: UInt64) -> Bool
    func read(_ id: UInt64) throws -> PointerValues
    func write(_ value: Int, field: PointerField, to id: UInt64) throws
}

@MainActor
private final class IOKitPointerBackend: PointerBackend {
    private var client: IOHIDEventSystemClient?
    private var services: [UInt64: IOHIDServiceClient] = [:]

    private func eligible(_ service: IOHIDServiceClient) -> Bool {
        func property(_ key: String) -> AnyObject? { IOHIDServiceClientCopyProperty(service, key as CFString) }
        // 内置触控板也可能声明为 Mouse。只接受独立的外接鼠标服务。
        guard property("PrimaryUsagePage") as? Int == 1, property("PrimaryUsage") as? Int == 2,
              property("HIDPointerAccelerationType") as? String == PointerField.acceleration.rawValue,
              let transport = property("Transport") as? String,
              ["USB", "Bluetooth", "Bluetooth Low Energy"].contains(transport),
              (property("Built-In") as? NSNumber)?.boolValue != true,
              let name = property("Product") as? String,
              !["trackpad", "touchpad", "触控板"].contains(where: name.localizedCaseInsensitiveContains),
              IOHIDServiceClientConformsTo(service, 1, 2) != 0,
              IOHIDServiceClientConformsTo(service, 1, 6) == 0,
              IOHIDServiceClientConformsTo(service, 13, 5) == 0 else { return false }
        return true
    }

    func devices() throws -> Set<UInt64> {
        // SimpleClient 不会接收热插拔更新，每次枚举重建短生命周期客户端以避免漏掉重连后的外接鼠标。
        let fresh = IOHIDEventSystemClientCreateSimpleClient(nil)
        guard let all = IOHIDEventSystemClientCopyServices(fresh) as? [IOHIDServiceClient] else {
            throw CalibrationError.unreadable
        }
        var found: [UInt64: IOHIDServiceClient] = [:]
        for service in all where IOHIDServiceClientConformsTo(service, 1, 2) != 0 && eligible(service) {
            if let id = IOHIDServiceClientGetRegistryID(service) as? NSNumber {
                found[id.uint64Value] = service
            }
        }
        client = fresh
        services = found
        return Set(services.keys)
    }

    func retired(_ id: UInt64) -> Bool {
        var iterator: io_iterator_t = IO_OBJECT_NULL
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IORegistryEntryIDMatching(id), &iterator) == KERN_SUCCESS
        else { return false }
        defer { IOObjectRelease(iterator) }
        let entry = IOIteratorNext(iterator)
        guard entry != IO_OBJECT_NULL else { return IOIteratorIsValid(iterator) != 0 }
        IOObjectRelease(entry)
        return false
    }

    func read(_ id: UInt64) throws -> PointerValues {
        guard let service = services[id], eligible(service) else { throw CalibrationError.unreadable }
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(id))
        guard entry != IO_OBJECT_NULL else { throw CalibrationError.unreadable }
        defer { IOObjectRelease(entry) }
        // 服务顶层是物理分辨率，CopyProperty 还可能返回 nil。只认当前会话实际生效的两项值。
        let properties = IORegistryEntryCreateCFProperty(entry, "HIDEventServiceProperties" as CFString,
                                                          nil, 0)?.takeRetainedValue() as? [String: Any]
        func integer(_ key: PointerField) -> Int? {
            guard let raw = properties?[key.rawValue] as? NSNumber,
                  CFGetTypeID(raw) != CFBooleanGetTypeID(), let value = Int32(exactly: raw.doubleValue) else { return nil }
            return Int(value)
        }
        guard let resolution = integer(.resolution), resolution > 0, let acceleration = integer(.acceleration)
        else { throw CalibrationError.unreadable }
        return .init(resolution: resolution, acceleration: acceleration)
    }

    func write(_ value: Int, field: PointerField, to id: UInt64) throws {
        guard let service = services[id], eligible(service),
              IOHIDServiceClientSetProperty(service, field.rawValue as CFString, NSNumber(value: value))
        else { throw CalibrationError.denied }
    }
}

/// 随 AppModel 的周期复查处理新服务。只写服务级临时参数，不改全局跟踪速度或固件。
@MainActor
public final class PointerCalibration {
    private let backend: any PointerBackend
    private var sessions: [UInt64: Session] = [:]

    public convenience init() { self.init(backend: IOKitPointerBackend()) }
    init(backend: any PointerBackend) { self.backend = backend }

    private struct Session {
        var original: PointerValues
        var expected: PointerValues
        var pending: PointerValues?
        var conflict = false
        var restoring = false

        mutating func reconcile(_ live: PointerValues) {
            // 回读曾中断时允许上次写入前、后的任一值。第三种值属于外部修改。
            for field in PointerField.allCases where live[field] != expected[field] && live[field] != pending?[field] {
                original[field] = live[field]
                conflict = true
            }
            pending = nil
            expected = live
        }
    }

    public func update(_ settings: CursorSettings) throws {
        guard settings.enabled, settings.hardwareCalibration else { return try restore() }
        guard let target = PointerValues.imported(settings) else {
            try restore()
            throw CalibrationError.invalid
        }
        try refresh(target)
    }

    public func restore() throws {
        // 一直符合目标、从未写入的服务无需阻塞暂停或正常退出。
        sessions = sessions.filter { _, session in
            session.pending != nil || session.original != session.expected
        }
        guard !sessions.isEmpty else { return }
        for id in sessions.keys { sessions[id]?.restoring = true }
        try refresh(nil)
    }

    private func refresh(_ target: PointerValues?) throws {
        let online = try backend.devices()
        var failure: Error?
        for id in sessions.keys where !online.contains(id) {
            // 已销毁的 IOService 不保留临时参数。仅枚举缺席时保留记录以便重试。
            if backend.retired(id) { sessions[id] = nil }
            else if sessions[id]?.restoring == true { failure = CalibrationError.offline }
        }
        for id in online where target != nil || sessions[id] != nil {
            do { try synchronize(id, target: target) }
            catch { failure = failure ?? error }
        }
        if let failure { throw failure }
    }

    private func synchronize(_ id: UInt64, target: PointerValues?) throws {
        let live = try backend.read(id)
        var session = sessions[id] ?? Session(original: live, expected: live)
        session.reconcile(live)
        var clear = false
        defer { sessions[id] = clear ? nil : session }
        if session.restoring || session.conflict {
            try apply(nil, id: id, session: &session)
            clear = target == nil
            if session.conflict { throw CalibrationError.changed }
            guard target != nil else { return }
            clear = false
            session.restoring = false
        }
        guard let target else { return }
        do {
            try apply(target, id: id, session: &session)
        } catch {
            // 第二项失败时撤销已生效的第一项。无法读取时保留待还原记录。
            session.restoring = !session.conflict
            session.reconcile(try backend.read(id))
            try apply(nil, id: id, session: &session)
            session.restoring = false
            if session.conflict { throw CalibrationError.changed }
            throw error
        }
    }

    private func apply(_ target: PointerValues?, id: UInt64, session: inout Session) throws {
        for field in PointerField.allCases {
            if session.expected[field] == (target ?? session.original)[field] { continue }
            session.reconcile(try backend.read(id))
            if target != nil && session.conflict { throw CalibrationError.changed }
            let value = (target ?? session.original)[field]
            if session.expected[field] == value { continue }
            var next = session.expected
            next[field] = value
            session.pending = next
            try backend.write(value, field: field, to: id)
            session.reconcile(try backend.read(id))
            if session.expected[field] != value { throw CalibrationError.unverified }
        }
        if target != nil && session.conflict { throw CalibrationError.changed }
    }
}
