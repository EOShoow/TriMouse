import Testing
@testable import TriMouseCore

// 仅在内存中模拟挂接、临时写入、外部更改和设备移除。
@MainActor
private final class MockPointer: PointerBackend {
    var values: [UInt64: PointerValues] = [:]
    var offline = Set<UInt64>()
    var unreadable = Set<UInt64>()
    var calls: [PointerField] = []
    var denied: PointerField?
    var sabotageRead = false
    var ignoreWrite = false

    func devices() throws -> Set<UInt64> { Set(values.keys).subtracting(offline) }
    func retired(_ id: UInt64) -> Bool { values[id] == nil }
    func read(_ id: UInt64) throws -> PointerValues {
        guard let value = values[id], !unreadable.contains(id) else { throw CalibrationError.unreadable }
        return value
    }
    func write(_ value: Int, field: PointerField, to id: UInt64) throws {
        calls.append(field)
        if denied == field { throw CalibrationError.denied }
        if !ignoreWrite { values[id]?[field] = value }
        if sabotageRead { unreadable.insert(id) }
    }
}

@MainActor
struct PointerCalibrationTests {
    let original = PointerValues(resolution: 26_214_400, acceleration: 196_608)
    let imported = PointerValues(resolution: 10_922_667, acceleration: 38_011)
    var settings: CursorSettings {
        var cursor = CursorSettings()
        cursor.enabled = true
        cursor.hardwareCalibration = true
        cursor.sourceResolution = [10, 12]
        cursor.sourceAcceleration = [65, 58]
        return cursor
    }

    @Test func perServiceBaselineAndReplug() throws {
        let backend = MockPointer()
        let controller = PointerCalibration(backend: backend)
        backend.values[1] = imported
        try controller.update(settings)
        #expect(backend.calls.isEmpty)
        backend.values[2] = original
        try controller.update(settings)
        try controller.update(settings)
        #expect(backend.values[2] == imported)
        #expect(backend.calls == [.resolution, .acceleration])
        backend.values[2] = nil
        let another = PointerValues(resolution: 30_000_000, acceleration: 28_000)
        backend.values[3] = another
        try controller.update(settings)
        #expect(backend.values[3] == imported)
        try controller.restore()
        #expect(backend.values == [1: imported, 3: another])
        try controller.restore()
        #expect(backend.calls.count == 6)
    }

    @Test func retainExternalChangesAndReportConflict() throws {
        let backend = MockPointer()
        let controller = PointerCalibration(backend: backend)
        backend.values[1] = original
        try controller.update(settings)
        backend.values[1]?.acceleration = 99
        for _ in 0..<2 {
            #expect(throws: CalibrationError.changed) { try controller.update(settings) }
        }
        #expect(backend.values[1]?.resolution == original.resolution)
        #expect(backend.values[1]?.acceleration == 99)
        try controller.restore()
        #expect(backend.calls == [.resolution, .acceleration, .resolution])
    }

    @Test func preserveExternalChangeOnFirstRestore() throws {
        let backend = MockPointer()
        let controller = PointerCalibration(backend: backend)
        backend.values[1] = original
        try controller.update(settings)
        backend.values[1]?.resolution = 17_000_000
        #expect(throws: CalibrationError.changed) { try controller.restore() }
        #expect(backend.values[1]?.resolution == 17_000_000)
        #expect(backend.values[1]?.acceleration == original.acceleration)
        try controller.restore()
    }

    @Test func doNotBlockExitWhenAlreadyCalibrated() throws {
        let backend = MockPointer()
        let controller = PointerCalibration(backend: backend)
        backend.values[1] = imported
        try controller.update(settings)
        backend.offline.insert(1)
        try controller.restore()
        #expect(backend.calls.isEmpty)
    }

    @Test func invalidInputOrMissingBaselineIsReadOnly() throws {
        let backend = MockPointer()
        let controller = PointerCalibration(backend: backend)
        backend.values[1] = original
        for invalid in [0, -1, .nan, .infinity] as [Double] {
            var invalidSettings = settings
            invalidSettings.sourceResolution = [invalid]
            #expect(throws: CalibrationError.invalid) { try controller.update(invalidSettings) }
        }
        backend.unreadable.insert(1)
        #expect(throws: CalibrationError.unreadable) { try controller.update(settings) }
        #expect(backend.calls.isEmpty)
    }

    @Test func failedWriteRollsBackFirstField() throws {
        let backend = MockPointer()
        let controller = PointerCalibration(backend: backend)
        backend.values[1] = original
        backend.denied = .acceleration
        #expect(throws: CalibrationError.denied) { try controller.update(settings) }
        #expect(backend.values[1] == original)
        backend.ignoreWrite = true
        #expect(throws: CalibrationError.unverified) { try controller.update(settings) }
        #expect(backend.values[1] == original)
    }

    @Test func unreadableVerificationAndOfflineRestoreCanRetry() throws {
        let backend = MockPointer()
        let controller = PointerCalibration(backend: backend)
        backend.values[1] = original
        backend.sabotageRead = true
        #expect(throws: CalibrationError.unreadable) { try controller.update(settings) }
        #expect(backend.calls == [.resolution])
        backend.sabotageRead = false
        backend.offline.insert(1)
        #expect(throws: CalibrationError.offline) { try controller.restore() }
        backend.offline.remove(1)
        backend.unreadable.remove(1)
        var disabled = settings
        disabled.hardwareCalibration = false
        try controller.update(disabled)
        #expect(backend.values[1] == original)
        #expect(backend.calls == [.resolution, .resolution])
    }
}
