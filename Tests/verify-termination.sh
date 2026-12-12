#!/bin/bash
# AppModel 在可执行 target 内。使用 swift test 已生成的调试模块，单独验证退出流程。
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/local-env.sh
bin="$(swift build --show-bin-path)"
if [[ -f "$bin/TriMouseCore.o" ]]; then
  core=(-I "$bin" "$bin/TriMouseCore.o")
else
  core=(-I "$bin/Modules" "$bin"/TriMouseCore.build/*.swift.o)
fi

# 不启动应用、安装事件监听或读取用户配置。只调用注入模拟后端的 AppModel.stop()。
cat Sources/TriMouse/AppModel.swift - <<'SWIFT' | swiftc -swift-version 6 -parse-as-library "${core[@]}" -o "$TMPDIR/test-trimouse-stop" -
@testable import TriMouseCore

@MainActor final class TestKeyboard: KeyboardBackend {
    var values = [HIDMapping(source: KeyboardKey.home, destination: 0x70000004D)]
    var online = true, rejectVerification = false, readError = false
    var scans = 0, writes = 0
    func devices() throws -> [UInt64] {
        scans += 1
        return online ? [1] : []
    }
    func read(_ device: UInt64) -> KeyboardRead { readError ? .readFailed : .mappings(values) }
    func write(_ mappings: [HIDMapping], to device: UInt64) throws {
        writes += 1
        values = mappings
        if rejectVerification { readError = true }
    }
}

@main struct StopCheck {
    @MainActor static func main() throws {
        for mode in ["synchronous restore", "offline retry", "readback failure retry"] {
            let backend = TestKeyboard()
            let baseline = backend.values
            let remapper = KeyboardRemapper(backend: backend)
            let model = AppModel(remapper: remapper)
            let rule = KeyMapping(srcUsage: KeyboardKey.home, dstUsage: KeyboardKey.rightOption)
            try remapper.update(.init(enabled: true, mappings: [rule]))
            precondition(backend.values != baseline)
            backend.online = mode != "offline retry"
            backend.rejectVerification = mode == "readback failure retry"
            let ready = model.stop()
            precondition(model.paused && !model.running)
            precondition(ready == (mode == "synchronous restore"))
            precondition(model.keyboardError.isEmpty == ready)
            if ready { precondition(backend.values == baseline) }

            backend.online = true
            backend.readError = false
            backend.rejectVerification = false
            precondition(model.stop() && model.keyboardError.isEmpty)
            precondition(backend.values == baseline && backend.writes == 2)
            let scans = backend.scans
            precondition(model.stop() && scans == backend.scans)
            print("PASS", mode)
        }
    }
}
SWIFT
"$TMPDIR/test-trimouse-stop"
