import Foundation
import IOKit.hid

struct HIDMapping: Hashable, Sendable {
    let source: UInt64
    let destination: UInt64

    // NSNumber 也能封装 CFBoolean，不能把 true 当作键码 1。
    static func integer(_ value: Any?) -> UInt64? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return UInt64(exactly: n)
    }
}

extension KeyboardKey {
    // USB HID Usage Tables 1.5，Keyboard/Keypad 页，排除错误码和保留区。
    static func valid(_ usage: UInt64) -> Bool {
        switch usage {
        case 0x700000004...0x7000000A4, 0x7000000B0...0x7000000DD, 0x7000000E0...0x7000000E7: true
        default: false
        }
    }
}

extension KeyMapping {
    var rules: [HIDMapping] {
        guard enabled, srcUsage != dstUsage, srcUsage != 0, dstUsage != 0 else { return [] }
        var result = [HIDMapping(source: srcUsage, destination: dstUsage)]
        if bidirectional { result.append(HIDMapping(source: dstUsage, destination: srcUsage)) }
        return result
    }
}

extension KeyboardSettings {
    // 每台键盘只在匹配的行中按顺序选取规则。读不到产品名时仅允许全局行。
    private func resolved(for product: String?) -> (groups: [[HIDMapping]], skipped: Set<UUID>) {
        var sources = Set<UInt64>()
        var groups = [[HIDMapping]]()
        var skipped = Set<UUID>()
        for row in mappings where row.enabled {
            if let scope = row.deviceProduct, scope.isEmpty || scope != product { continue }
            let rules = row.rules
            guard !rules.isEmpty, rules.allSatisfy({ !sources.contains($0.source) }) else {
                skipped.insert(row.id)
                continue
            }
            sources.formUnion(rules.map(\.source))
            groups.append(rules)
        }
        return (groups, skipped)
    }

    public func skippedIDs(for product: String?) -> Set<UUID> { resolved(for: product).skipped }
    public var skippedIDs: Set<UUID> { skippedIDs(for: nil) }
    func effectiveGroups(for product: String?) -> [[HIDMapping]] {
        enabled ? resolved(for: product).groups : []
    }
    var effectiveRules: [HIDMapping] { effectiveGroups(for: nil).flatMap { $0 } }
}

enum KeyboardRead: Equatable {
    case unset, mappings([HIDMapping]), readFailed

    // CopyProperty 没有单独的错误码。首次 NULL 后检查服务仍可读，再读一次才认定未设置。
    static func capture(copy: () -> Any?, accessible: () -> Bool) -> Self {
        var value = copy()
        if value == nil {
            guard accessible() else { return .readFailed }
            value = copy()
            if value == nil { return .unset }
        }
        guard let rows = value as? [[String: NSNumber]] else { return .readFailed }
        var mappings: [HIDMapping] = []
        for row in rows {
            // 基线可能包含键盘页以外的外部映射，须原样保留。
            guard row.count == 2,
                  let source = HIDMapping.integer(row[kIOHIDKeyboardModifierMappingSrcKey]),
                  let destination = HIDMapping.integer(row[kIOHIDKeyboardModifierMappingDstKey]) else {
                return .readFailed
            }
            mappings.append(HIDMapping(source: source, destination: destination))
        }
        return .mappings(mappings)
    }

    func confirmed() throws -> [HIDMapping] {
        switch self {
        case .unset: return []
        case .mappings(let values): return values
        case .readFailed: throw MappingError.readFailed
        }
    }
}

@MainActor
protocol KeyboardBackend {
    func devices() throws -> [UInt64]
    func retired(_ device: UInt64) -> Bool
    func product(for device: UInt64) -> String?
    func read(_ device: UInt64) -> KeyboardRead
    func write(_ mappings: [HIDMapping], to device: UInt64) throws
}

extension KeyboardBackend {
    func retired(_ device: UInt64) -> Bool { false }
    func product(for device: UInt64) -> String? { nil }
}

enum MappingError: LocalizedError {
    case unavailable, readFailed, denied, mismatch, conflict, pendingRestore
    var errorDescription: String? {
        switch self {
        case .unavailable: "未找到可用键盘服务。"
        case .readFailed: "无法确认键盘映射，已停止写入该设备，稍后重试。"
        case .denied: "系统拒绝修改 HID 映射，请检查输入监控权限。"
        case .conflict: "其他工具已修改或删除同一源键的规则，已保留外部设置。关闭后重新启用可再次接管。"
        case .mismatch: "HID 映射回读不一致，请检查权限及其他改键工具。"
        case .pendingRestore: "键盘暂时离线，原映射尚未还原。请重新连接，TriMouse 会自动重试。"
        }
    }
}

// Apple TN2450。不同服务可能已有不同的 UserKeyMapping，不能全局覆盖。
@MainActor
private final class IOKitKeyboardBackend: KeyboardBackend {
    private var client: IOHIDEventSystemClient?
    private var services: [UInt64: IOHIDServiceClient] = [:]
    private let key = kIOHIDUserKeyUsageMapKey as CFString

    func devices() throws -> [UInt64] {
        // SimpleClient 不会接收热插拔更新，每次枚举重建短生命周期客户端以避免漏掉重连后的蓝牙/USB 键盘。
        let fresh = IOHIDEventSystemClientCreateSimpleClient(nil)
        guard let all = IOHIDEventSystemClientCopyServices(fresh) as? [IOHIDServiceClient] else {
            throw MappingError.unavailable
        }
        var keyboards: [UInt64: IOHIDServiceClient] = [:]
        for service in all where IOHIDServiceClientConformsTo(service, UInt32(kHIDPage_GenericDesktop),
                                                              UInt32(kHIDUsage_GD_Keyboard)) != 0 {
            guard let id = IOHIDServiceClientGetRegistryID(service) as? NSNumber else { continue }
            keyboards[id.uint64Value] = service
        }
        client = fresh
        services = keyboards
        return Array(services.keys)
    }

    func retired(_ device: UInt64) -> Bool {
        var iterator: io_iterator_t = IO_OBJECT_NULL
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IORegistryEntryIDMatching(device), &iterator) == KERN_SUCCESS
        else { return false }
        defer { IOObjectRelease(iterator) }
        let entry = IOIteratorNext(iterator)
        guard entry != IO_OBJECT_NULL else { return IOIteratorIsValid(iterator) != 0 }
        IOObjectRelease(entry)
        return false
    }

    func product(for device: UInt64) -> String? {
        guard let service = services[device] else { return nil }
        return IOHIDServiceClientCopyProperty(service, kIOHIDProductKey as CFString) as? String
    }

    func read(_ device: UInt64) -> KeyboardRead {
        guard let service = services[device] else { return .readFailed }
        return KeyboardRead.capture(copy: { IOHIDServiceClientCopyProperty(service, key) }, accessible: {
            let probe = IOHIDEventSystemClientCreateSimpleClient(nil)
            guard let online = IOHIDEventSystemClientCopyServices(probe) as? [IOHIDServiceClient],
                  online.contains(where: { (IOHIDServiceClientGetRegistryID($0) as? NSNumber)?.uint64Value == device })
            else { return false }
            return IOHIDServiceClientCopyProperty(service, kIOHIDPrimaryUsagePageKey as CFString) is NSNumber
        })
    }

    func write(_ mappings: [HIDMapping], to device: UInt64) throws {
        guard let service = services[device] else { throw MappingError.unavailable }
        let rows = mappings.map {
            [kIOHIDKeyboardModifierMappingSrcKey: NSNumber(value: $0.source),
             kIOHIDKeyboardModifierMappingDstKey: NSNumber(value: $0.destination)]
        }
        guard IOHIDServiceClientSetProperty(service, key, rows as CFArray) else { throw MappingError.denied }
    }
}

@MainActor
public final class KeyboardRemapper {
    private let backend: any KeyboardBackend
    private let now: () -> ContinuousClock.Instant
    private var sessions: [UInt64: Session] = [:]
    static let offlineLimit: Duration = .seconds(24 * 60 * 60)

    public convenience init() { self.init(backend: IOKitKeyboardBackend()) }
    init(backend: any KeyboardBackend, now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.backend = backend
        self.now = now
    }

    private struct Applied {
        let mappings: [HIDMapping]
        let managed: Set<UInt64>
    }

    private struct Session {
        var product: String?
        var baseline: [HIDMapping]
        var confirmedApplied: Applied
        var pendingApplied: Applied?
        var conflicts: Set<UInt64> = []
        var missingSince: ContinuousClock.Instant?
        var reconnected = false
        var reconnectedEmpty = false
        var pendingRestore = false

        init(baseline: [HIDMapping]) {
            self.baseline = baseline
            confirmedApplied = Applied(mappings: baseline, managed: [])
        }

        var needsRestore: Bool {
            pendingApplied != nil || confirmedApplied.mappings != baseline
        }

        mutating func reconcile(_ live: [HIDMapping]) {
            // 只有重连首读即为空才视为设备重置，写入未确认时持续保留这一判断。
            reconnectedEmpty = live.isEmpty && (reconnected || reconnectedEmpty)
            reconnected = false
            let pending = pendingApplied
            pendingApplied = nil
            // 写入返回成功不代表生效。优先识别仍为旧值或已变为待确认值的两条路径。
            if live == confirmedApplied.mappings { return }
            if let pending, live == pending.mappings {
                confirmedApplied = pending
                return
            }
            guard !reconnectedEmpty else { return }

            // 读回前其他工具也可能编辑了无关源键。按源键比对两份记录，不能把自有项并入基线。
            let before = Dictionary(grouping: confirmedApplied.mappings, by: \.source)
            let proposed = Dictionary(grouping: pending?.mappings ?? [], by: \.source)
            let current = Dictionary(grouping: live, by: \.source)
            let managed = confirmedApplied.managed.union(pending?.managed ?? [])
            for source in managed where current[source] != before[source] {
                if pending == nil || current[source] != proposed[source] { conflicts.insert(source) }
            }
            let owned = Set(confirmedApplied.mappings).union(pending?.mappings ?? [])
                .subtracting(baseline).intersection(live)
            let external = live.filter { !owned.contains($0) }
            let shadowed = baseline.filter { old in
                owned.contains { $0.source == old.source } && !external.contains { $0.source == old.source }
            }
            baseline = external + shadowed
            confirmedApplied = Applied(mappings: live, managed: managed.subtracting(conflicts))
        }
    }

    // 离线计时仅由成功枚举推进。恢复失败保留记录，后续刷新即使已重新启用也先完成还原。
    public func update(_ settings: KeyboardSettings) throws {
        let active = settings.enabled && settings.mappings.contains { !$0.rules.isEmpty && $0.deviceProduct != "" }
        if !active {
            // 原规则已满足配置时仅观察外部变更，从未改动的设备无需等待重连。
            sessions = sessions.filter { $0.value.needsRestore }
            guard !sessions.isEmpty else { return }
            for id in sessions.keys { sessions[id]?.pendingRestore = true }
        }
        let online = Set(try backend.devices())
        let time = now()
        var failure: Error?
        for id in sessions.keys where !online.contains(id) {
            guard var session = sessions[id] else { continue }
            // 已销毁的 IOService 不再保留临时映射，避免蓝牙/USB 重连换 ID 后阻塞退出或暂停。
            if backend.retired(id) {
                sessions[id] = nil
                continue
            }
            if settings.effectiveGroups(for: session.product).isEmpty {
                guard session.needsRestore else { sessions[id] = nil; continue }
                session.pendingRestore = true
            }
            let start = session.missingSince ?? time
            if time - start >= Self.offlineLimit {
                sessions[id] = nil
                continue
            }
            session.missingSince = start
            sessions[id] = session
            if session.pendingRestore { failure = MappingError.pendingRestore }
        }
        for id in online {
            let product = backend.product(for: id)
            let groups = settings.effectiveGroups(for: product)
            guard !groups.isEmpty || sessions[id] != nil else { continue }
            if sessions[id]?.missingSince != nil {
                sessions[id]?.missingSince = nil
                sessions[id]?.reconnected = true
            }
            do {
                if groups.isEmpty { sessions[id]?.pendingRestore = true }
                if sessions[id]?.pendingRestore == true { try sync(id, product: product, groups: []) }
                if !groups.isEmpty { try sync(id, product: product, groups: groups) }
            } catch { failure = failure ?? error }
        }
        if let failure { throw failure }
        if online.isEmpty && active { throw MappingError.unavailable }
    }

    private func sync(_ id: UInt64, product: String?, groups: [[HIDMapping]]) throws {
        let live = try backend.read(id).confirmed()
        var session = sessions[id] ?? Session(baseline: live)
        session.product = product
        session.reconcile(live)
        // 首次成功读取即消耗重连标记，后续写入或回读失败也不能恢复该标记。
        sessions[id] = session
        let accepted = groups.filter { group in group.allSatisfy { !session.conflicts.contains($0.source) } }
        let active = accepted.flatMap { $0 }
        let changes = active.filter { !session.baseline.contains($0) }
        let sources = Set(changes.map(\.source))
        let target = session.baseline.filter { !sources.contains($0.source) } + changes
        let plan = Applied(mappings: target, managed: Set(active.map(\.source)))
        var observed = live
        if target != live {
            try backend.write(target, to: id)
            session.pendingApplied = plan
            sessions[id] = session
            observed = try backend.read(id).confirmed()
            guard observed == target else {
                session.reconcile(observed)
                sessions[id] = session
                throw MappingError.mismatch
            }
        }
        if groups.isEmpty {
            guard observed == session.baseline else { throw MappingError.mismatch }
            sessions[id] = nil
            return
        }
        session.confirmedApplied = plan
        session.pendingApplied = nil
        session.reconnectedEmpty = false
        sessions[id] = session
        if accepted.count != groups.count { throw MappingError.conflict }
    }

    // 系统休眠唤醒后，同 RegistryID 的键盘服务也可能被系统清空临时映射，不应误判为外部冲突。
    public func noteWake() {
        for id in sessions.keys {
            sessions[id]?.reconnected = true
        }
    }

    public func restore() throws { try update(KeyboardSettings()) }
}
