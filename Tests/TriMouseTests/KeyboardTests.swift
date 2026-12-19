import Foundation
import Testing
@testable import TriMouseCore

// 不创建真实 IOKit 设备，不安装 event tap，不调用 hidutil。
@MainActor
private final class MockKeyboardBackend: KeyboardBackend {
    enum Failure: Error { case blocked }
    var values: [UInt64: [HIDMapping]] = [:]
    var products: [UInt64: String] = [:]
    var retiredIDs: Set<UInt64> = []
    var writes = 0
    var reads = 0
    var scans = 0
    var failRead = false
    var unsetWhenEmpty = false
    var failScan = false
    var failWrite = false
    var ignoreWrite = false
    var failVerification = false

    func devices() throws -> [UInt64] {
        scans += 1
        if failScan { throw Failure.blocked }
        return Array(values.keys)
    }
    func retired(_ device: UInt64) -> Bool { retiredIDs.contains(device) }
    func product(for device: UInt64) -> String? { products[device] }
    func read(_ device: UInt64) -> KeyboardRead {
        reads += 1
        guard !failRead, let value = values[device] else { return .readFailed }
        return unsetWhenEmpty && value.isEmpty ? .unset : .mappings(value)
    }
    func write(_ mappings: [HIDMapping], to device: UInt64) throws {
        writes += 1
        if failWrite { throw Failure.blocked }
        if !ignoreWrite { values[device] = mappings }
        if failVerification { failRead = true }
    }
}

@MainActor
struct KeyboardTests {
    private let home = HIDMapping(source: 0x70000004A, destination: 0x7000000E6)
    private let old = HIDMapping(source: 0x70000004A, destination: 0x70000004D)
    private let other = HIDMapping(source: 0x7000000E4, destination: 0x7000000E6)
    private let added = HIDMapping(source: 0x700000039, destination: 0x700000029)
    private var settings: KeyboardSettings {
        KeyboardSettings(enabled: true, mappings: [.init(srcUsage: KeyboardKey.home, dstUsage: KeyboardKey.rightOption)])
    }

    @Test func importedMappingsOnlyTouchExactProducts() throws {
        let backend = MockKeyboardBackend()
        let remapper = KeyboardRemapper(backend: backend)
        let keyboardName = "Test Keyboard", receiver = "Test Receiver"
        backend.products = [1: keyboardName, 2: receiver, 3: "Apple Internal Keyboard / Trackpad", 4: "Test Keyboard 2",
                            5: "test keyboard", 6: keyboardName]
        let baseline: [UInt64: [HIDMapping]] = [1: [old], 2: [added], 3: [], 4: [], 5: [], 6: [], 7: []]
        backend.values = baseline
        let scoped = KeyboardSettings(enabled: true, mappings: [
            .init(srcUsage: home.source, dstUsage: home.destination, deviceProduct: keyboardName),
            .init(srcUsage: other.source, dstUsage: other.destination, deviceProduct: receiver)
        ])
        try remapper.update(scoped)
        #expect(backend.values == [1: [home], 2: [added, other], 3: [], 4: [], 5: [], 6: [home], 7: []])
        #expect(backend.reads == 6) // 只读写命中范围的三个服务并回读
        try remapper.restore()
        #expect(backend.values == baseline)
    }

    @Test func firstSourceAndBidirectionalConflictsArePerProduct() throws {
        let backend = MockKeyboardBackend()
        let remapper = KeyboardRemapper(backend: backend)
        backend.products = [1: "A", 2: "B"]
        backend.values = [1: [], 2: [], 3: []]
        let scoped = KeyboardSettings(enabled: true, mappings: [
            .init(srcUsage: home.source, dstUsage: home.destination, bidirectional: true, deviceProduct: "A"),
            .init(srcUsage: old.source, dstUsage: old.destination, deviceProduct: "B"),
            .init(srcUsage: other.source, dstUsage: other.destination, bidirectional: true),
            .init(srcUsage: home.source, dstUsage: home.destination)
        ])
        #expect(scoped.skippedIDs(for: "A") == Set(scoped.mappings[2...3].map(\.id)))
        #expect(scoped.skippedIDs(for: "B") == [scoped.mappings[3].id])
        #expect(scoped.skippedIDs(for: nil).isEmpty)
        try remapper.update(scoped)
        let reverseHome = HIDMapping(source: home.destination, destination: home.source)
        let reverseOther = HIDMapping(source: other.destination, destination: other.source)
        #expect(backend.values[1] == [home, reverseHome])
        #expect(backend.values[2] == [old, other, reverseOther])
        #expect(backend.values[3] == [other, reverseOther, home])
        try remapper.restore()
        #expect(backend.values == [1: [], 2: [], 3: []])
    }

    @Test(arguments: [true, false])
    func narrowingScopeRestoresExcludedKeyboard(_ offline: Bool) throws {
        let backend = MockKeyboardBackend()
        let remapper = KeyboardRemapper(backend: backend)
        backend.products = [1: "A", 2: "B"]
        backend.values = [1: [old], 2: []]
        try remapper.update(settings)
        var scoped = settings
        scoped.mappings[0].deviceProduct = "B"
        if offline {
            backend.values[1] = nil
            #expect(throws: MappingError.pendingRestore) { try remapper.update(scoped) }
            backend.values[1] = [home]
        }
        try remapper.update(scoped)
        #expect(backend.values == [1: [old], 2: [home]])
        backend.products[2] = nil
        try remapper.update(scoped)
        #expect(backend.values == [1: [old], 2: []])
        let reads = backend.reads
        try remapper.update(scoped)
        #expect(backend.reads == reads)
    }

    @Test func dormantUntilEnabledThenRestoresPerDevice() throws {
        let backend = MockKeyboardBackend()
        let remapper = KeyboardRemapper(backend: backend)
        backend.values = [1: [old, other], 2: [home, other]]
        try remapper.update(.init())
        try remapper.restore()
        #expect(backend.scans == 0)
        try remapper.update(settings)
        #expect(backend.values == [1: [other, home], 2: [home, other]])
        #expect(backend.writes == 1)
        try remapper.update(settings)
        #expect(backend.writes == 1)
        try remapper.restore()
        #expect(backend.values == [1: [old, other], 2: [home, other]])
        #expect(backend.writes == 2)
        let count = backend.scans
        try remapper.restore()
        #expect(backend.scans == count)
    }

    @Test func disableClearAndEditRestoreOriginalBaseline() throws {
        let backend = MockKeyboardBackend()
        let remapper = KeyboardRemapper(backend: backend)
        backend.values = [1: [old]]
        var disabled = settings
        disabled.enabled = false
        var inactive = settings
        inactive.mappings[0].enabled = false
        for off in [disabled, inactive, .init(enabled: true, mappings: [])] {
            try remapper.update(settings)
            #expect(backend.values[1] == [home])
            var edit = settings
            edit.mappings[0].srcUsage = KeyboardKey.rightControl
            try remapper.update(edit)
            #expect(backend.values[1] == [old, other])
            try remapper.update(off)
            #expect(backend.values[1] == [old])
        }
    }

    @Test func externalChangesSurviveStopAndConflictsDoNotFight() throws {
        let backend = MockKeyboardBackend()
        let remapper = KeyboardRemapper(backend: backend)
        backend.values = [1: [other, old]]
        try remapper.update(settings)
        backend.values[1] = [home, added] // 外部移除 other 并添加 added
        try remapper.update(settings)
        try remapper.restore()
        #expect(backend.values[1] == [added, old])
        backend.values[1] = []
        try remapper.update(settings)
        backend.values[1] = [old, added] // 外部改写了同一源键
        let writes = backend.writes
        for _ in 0..<2 {
            #expect(throws: (any Error).self) { try remapper.update(settings) }
        }
        try remapper.restore()
        #expect(backend.writes == writes)
        #expect(backend.values[1] == [old, added])
    }

    @Test func newDeviceAndResetReapplyOnlyWhenNeeded() throws {
        let backend = MockKeyboardBackend()
        let remapper = KeyboardRemapper(backend: backend)
        backend.values = [1: [other]]
        try remapper.update(settings)
        backend.values = [:]
        #expect(throws: (any Error).self) { try remapper.update(settings) }
        backend.values[1] = []
        backend.values[2] = [added]
        try remapper.update(settings)
        #expect(backend.values == [1: [other, home], 2: [added, home]])
        backend.values[1] = nil
        try remapper.update(settings)
        #expect(backend.writes == 3)
        #expect(throws: MappingError.pendingRestore) { try remapper.restore() }
        #expect(backend.values == [2: [added]])
        backend.values[1] = []
        try remapper.restore()
        #expect(backend.values[1] == [other])
    }

    @Test func bidirectionalAndFirstSourceWins() {
        var s = settings
        s.mappings[0].bidirectional = true
        s.mappings.append(.init(srcUsage: home.source, dstUsage: added.source))
        s.mappings.append(.init(srcUsage: added.source, dstUsage: home.destination, bidirectional: true))
        s.mappings.append(.init(srcUsage: other.source, dstUsage: other.source))
        s.mappings.append(.init(enabled: false, srcUsage: other.source, dstUsage: other.destination))
        #expect(s.effectiveRules == [home, .init(source: home.destination, destination: home.source)])
        #expect(s.skippedIDs == Set(s.mappings[1...3].map(\.id)))
    }

    @Test func readFailureNeverOverwritesAndRestoreCanRetry() throws {
        let backend = MockKeyboardBackend()
        let remapper = KeyboardRemapper(backend: backend)
        backend.values[1] = [old]
        backend.failRead = true
        #expect(throws: (any Error).self) { try remapper.update(settings) }
        #expect(backend.writes == 0)
        backend.failRead = false
        backend.ignoreWrite = true
        #expect(throws: (any Error).self) { try remapper.update(settings) }
        backend.ignoreWrite = false
        backend.failVerification = true
        #expect(throws: (any Error).self) { try remapper.update(settings) }
        #expect(backend.values[1] == [home])
        backend.failVerification = false
        backend.failRead = false
        backend.failWrite = true
        #expect(throws: (any Error).self) { try remapper.restore() }
        backend.failWrite = false
        backend.ignoreWrite = true
        #expect(throws: (any Error).self) { try remapper.restore() }
        backend.ignoreWrite = false
        try remapper.restore()
        #expect(backend.values[1] == [old])
    }

    @Test(arguments: [0, 1, 2])
    func externalRevertOrDeletionWins(_ scenario: Int) throws {
        let backend = MockKeyboardBackend()
        let remapper = KeyboardRemapper(backend: backend)
        backend.values[1] = [old, other]
        try remapper.update(settings)
        let external = [[old, other], [other], []][scenario]
        backend.values[1] = external
        let writes = backend.writes
        for _ in 0..<2 {
            #expect(throws: (any Error).self) { try remapper.update(settings) }
            #expect(backend.values[1] == external)
        }
        try remapper.restore()
        #expect(backend.writes == writes)
        #expect(backend.values[1] == external)
    }

    @Test func absentDuringPauseRestoresOnReappearance() throws {
        let backend = MockKeyboardBackend()
        let remapper = KeyboardRemapper(backend: backend)
        backend.values = [1: [old], 2: [other]]
        try remapper.update(settings)
        let active = backend.values.removeValue(forKey: 1)
        #expect(throws: (any Error).self) { try remapper.restore() }
        #expect(backend.values[2] == [other])
        backend.values = [:]
        #expect(throws: (any Error).self) { try remapper.update(.init()) }
        backend.values[1] = active
        try remapper.restore()
        #expect(backend.values[1] == [old])
        let scans = backend.scans
        try remapper.restore()
        #expect(backend.scans == scans)
    }

    @Test func conflictNeverPromotesShadowedRule() throws {
        let backend = MockKeyboardBackend()
        let remapper = KeyboardRemapper(backend: backend)
        let reverse = HIDMapping(source: home.destination, destination: home.source)
        var s = settings
        s.mappings[0].bidirectional = true
        s.mappings.append(.init(srcUsage: home.destination, dstUsage: other.source))
        backend.values = [1: [], 2: []]
        try remapper.update(s)
        backend.values[1] = [old, reverse]
        for _ in 0..<2 {
            #expect(throws: (any Error).self) { try remapper.update(s) }
            #expect(backend.values[1] == [old])
            #expect(backend.values[2] == [home, reverse])
        }
        try remapper.restore()
        #expect(backend.values == [1: [old], 2: []])
    }

    @Test func offlineExpiryOnlyAfterFullInterval() throws {
        let backend = MockKeyboardBackend()
        var instant = ContinuousClock.now
        let remapper = KeyboardRemapper(backend: backend, now: { instant })
        backend.values = [1: [old]]
        try remapper.update(settings)
        backend.values = [:]
        #expect(throws: MappingError.pendingRestore) { try remapper.restore() }
        instant += KeyboardRemapper.offlineLimit - .seconds(1)
        #expect(throws: MappingError.pendingRestore) { try remapper.restore() }
        instant += .seconds(1)
        try remapper.restore()
        let scans = backend.scans
        try remapper.restore()
        #expect(backend.scans == scans)
        #expect(backend.writes == 1)
    }

    @Test func resumeWhileOfflineRestoresBeforeNextConfiguration() throws {
        let backend = MockKeyboardBackend()
        let remapper = KeyboardRemapper(backend: backend)
        backend.values[1] = [old]
        try remapper.update(settings)
        backend.failScan = true
        #expect(throws: (any Error).self) { try remapper.restore() }
        backend.failScan = false
        backend.values = [:]
        #expect(throws: MappingError.pendingRestore) { try remapper.update(settings) }
        backend.values[1] = [home]
        var next = settings
        next.mappings[0].srcUsage = other.source
        try remapper.update(next)
        #expect(backend.writes == 3)
        #expect(backend.values[1] == [old, other])
        try remapper.restore()
        #expect(backend.values[1] == [old])
    }

    @Test func propertyReadSeparatesMissingMalformedAndRetry() {
        let good: [String: NSNumber] = ["HIDKeyboardModifierMappingSrc": NSNumber(value: home.source),
                                       "HIDKeyboardModifierMappingDst": NSNumber(value: home.destination)]
        #expect(KeyboardRead.capture(copy: { nil }, accessible: { true }) == .unset)
        #expect(KeyboardRead.capture(copy: { nil }, accessible: { false }) == .readFailed)
        #expect(KeyboardRead.capture(copy: { [good] }, accessible: { true }) == .mappings([home]))
        #expect(KeyboardRead.capture(copy: { [Any]() }, accessible: { true }) == .mappings([]))
        var tries = 0
        let recovered = KeyboardRead.capture(copy: {
            tries += 1
            return tries == 1 ? nil : [good]
        }, accessible: { true })
        #expect(recovered == .mappings([home]))
        let bad: [Any] = [NSNull(), "bad", [good, [:]], [["HIDKeyboardModifierMappingSrc": true,
                                                           "HIDKeyboardModifierMappingDst": home.destination] as [String: Any]]]
        for item in bad {
            #expect(KeyboardRead.capture(copy: { item }, accessible: { true }) == .readFailed)
        }
    }

    @Test(arguments: [true, false])
    func emptyBaselineRequiresSuccessfulRestoreReadback(_ unset: Bool) throws {
        let backend = MockKeyboardBackend()
        backend.values[1] = []
        backend.unsetWhenEmpty = unset
        let remapper = KeyboardRemapper(backend: backend)
        backend.failRead = true
        #expect(throws: MappingError.readFailed) { try remapper.update(settings) }
        #expect(backend.writes == 0)
        backend.failRead = false
        try remapper.update(settings)
        #expect(backend.values[1] == [home])
        backend.failVerification = true
        #expect(throws: MappingError.readFailed) { try remapper.restore() }
        #expect(backend.values[1] == [])
        #expect(throws: MappingError.readFailed) { try remapper.restore() }
        backend.failRead = false
        backend.failVerification = false
        try remapper.restore()
        #expect(backend.writes == 2)
        let scans = backend.scans
        try remapper.restore()
        #expect(backend.scans == scans)
    }

    @Test(arguments: [true, false])
    func unverifiedEditRestoresOriginalBaseline(_ ignored: Bool) throws {
        let backend = MockKeyboardBackend()
        let remapper = KeyboardRemapper(backend: backend)
        backend.values[1] = [old]
        try remapper.update(settings)
        var edit = settings
        edit.mappings[0].dstUsage = 0x700000029 // Escape
        backend.ignoreWrite = ignored
        backend.failVerification = true
        #expect(throws: MappingError.readFailed) { try remapper.update(edit) }
        #expect(backend.values[1] == (ignored ? [home] : edit.effectiveRules))
        backend.failVerification = false
        backend.ignoreWrite = false
        backend.failRead = false
        try remapper.restore()
        #expect(backend.values[1] == [old])
        #expect(backend.writes == 3)
        try remapper.restore()
        #expect(backend.writes == 3)
    }

    @Test(arguments: [false, true])
    func reconnectedRestoreFailureRespectsOnlineClear(_ failVerification: Bool) throws {
        let backend = MockKeyboardBackend()
        let remapper = KeyboardRemapper(backend: backend)
        backend.values[1] = [old]
        try remapper.update(settings)
        let active = backend.values.removeValue(forKey: 1)
        #expect(throws: MappingError.pendingRestore) { try remapper.restore() }
        backend.values[1] = active
        backend.failWrite = !failVerification
        backend.failVerification = failVerification
        if failVerification {
            #expect(throws: MappingError.readFailed) { try remapper.restore() }
        } else {
            #expect(throws: MockKeyboardBackend.Failure.blocked) { try remapper.restore() }
        }
        let writes = backend.writes
        backend.failRead = false
        backend.failWrite = false
        backend.failVerification = false
        backend.values[1] = [] // 服务一直在线，外部工具清空全部规则
        try remapper.restore()
        #expect(backend.values[1] == [])
        #expect(backend.writes == writes)
    }

    @Test(arguments: [false, true])
    func reconnectedEmptyRetriesFailedRestore(_ failVerification: Bool) throws {
        let backend = MockKeyboardBackend()
        let remapper = KeyboardRemapper(backend: backend)
        backend.values[1] = [old]
        try remapper.update(settings)
        #expect(backend.values[1] == [home])
        backend.values[1] = nil
        #expect(throws: MappingError.pendingRestore) { try remapper.restore() }
        backend.values[1] = [] // 同一设备重连时硬件已经重置映射
        if failVerification {
            backend.ignoreWrite = true // 写入返回成功但未生效，且无法回读
            backend.failVerification = true
            #expect(throws: MappingError.readFailed) { try remapper.restore() }
        } else {
            backend.failWrite = true
            #expect(throws: MockKeyboardBackend.Failure.blocked) { try remapper.restore() }
        }
        #expect(backend.values[1] == [])
        let writes = backend.writes
        backend.failWrite = false
        backend.ignoreWrite = false
        backend.failVerification = false
        backend.failRead = false
        try remapper.restore()
        #expect(backend.values[1] == [old])
        #expect(backend.writes == writes + 1)
        let scans = backend.scans
        try remapper.restore()
        #expect(backend.scans == scans)
        #expect(backend.writes == writes + 1)
    }

    @Test func unchangedDeviceNeedsNoOfflineRestore() throws {
        let backend = MockKeyboardBackend()
        let remapper = KeyboardRemapper(backend: backend)
        backend.values[1] = [home, other]
        try remapper.update(settings)
        #expect(backend.writes == 0)
        backend.values = [:]
        try remapper.restore()
        let scans = backend.scans
        try remapper.restore()
        #expect(backend.scans == scans)
        #expect(backend.writes == 0)
    }

    @Test func wakeResetReappliesWithoutConflict() throws {
        let backend = MockKeyboardBackend()
        let remapper = KeyboardRemapper(backend: backend)
        backend.values[1] = []
        try remapper.update(settings)
        #expect(backend.values[1] == [home])
        // 系统休眠唤醒后同一 RegistryID 的临时映射被清空
        backend.values[1] = []
        remapper.noteWake()
        try remapper.update(settings)
        #expect(backend.values[1] == [home])
        #expect(backend.writes == 2)
        try remapper.restore()
        #expect(backend.values[1] == [])
    }

    @Test func wakeStillDetectsExternalRuleReplacement() throws {
        let backend = MockKeyboardBackend()
        let remapper = KeyboardRemapper(backend: backend)
        backend.values[1] = []
        try remapper.update(settings)
        #expect(backend.values[1] == [home])
        // 唤醒后如果存在非空外部改键，仍按冲突保留外部设置
        backend.values[1] = [old]
        remapper.noteWake()
        #expect(throws: MappingError.conflict) { try remapper.update(settings) }
        #expect(backend.values[1] == [old])
    }

    @Test func retiredKeyboardDoesNotBlockRestoreAndNewIDApplies() throws {
        let backend = MockKeyboardBackend()
        let remapper = KeyboardRemapper(backend: backend)
        backend.products = [1: "POP Icon Keys"]
        backend.values = [1: []]
        try remapper.update(settings)
        #expect(backend.values[1] == [home])
        // 蓝牙键盘休眠断开后旧 IOService 销毁，重连后获得新 RegistryID
        backend.values.removeValue(forKey: 1)
        backend.retiredIDs.insert(1)
        backend.products[2] = "POP Icon Keys"
        backend.values[2] = []
        try remapper.update(settings)
        #expect(backend.values[2] == [home])
        try remapper.restore()
        #expect(backend.values[2] == [])
    }
}
