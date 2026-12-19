import Foundation
import IOKit

/// 监听 IOHIDEventService 新设备挂载（蓝牙键盘唤醒重连、USB 接收器插拔），去抖后尽快触发刷新。
@MainActor
public final class HIDArrivalWatcher {
    private let delay: TimeInterval
    private let onArrival: @MainActor () -> Void
    private var port: IONotificationPortRef?
    private var iterator: io_iterator_t = IO_OBJECT_NULL
    private var pending: DispatchWorkItem?

    public init(delay: TimeInterval = 0.3, onArrival: @escaping @MainActor () -> Void) {
        self.delay = delay
        self.onArrival = onArrival
    }

    public func start() {
        guard port == nil else { return }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        let source = IONotificationPortGetRunLoopSource(port).takeUnretainedValue()
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        let matching = IOServiceMatching("IOHIDEventService")
        let callback: IOServiceMatchingCallback = { refcon, iterator in
            guard let refcon else { return }
            let watcher = Unmanaged<HIDArrivalWatcher>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { watcher.handle(iterator) }
        }
        var iterator: io_iterator_t = IO_OBJECT_NULL
        let kr = IOServiceAddMatchingNotification(
            port,
            kIOMatchedNotification,
            matching,
            callback,
            Unmanaged.passUnretained(self).toOpaque(),
            &iterator
        )
        guard kr == KERN_SUCCESS else {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            IONotificationPortDestroy(port)
            return
        }
        self.port = port
        self.iterator = iterator
        drain(iterator)
    }

    public func stop() {
        pending?.cancel()
        pending = nil
        if iterator != IO_OBJECT_NULL {
            IOObjectRelease(iterator)
            iterator = IO_OBJECT_NULL
        }
        if let port {
            let source = IONotificationPortGetRunLoopSource(port).takeUnretainedValue()
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            IONotificationPortDestroy(port)
            self.port = nil
        }
    }

    private func handle(_ iterator: io_iterator_t) {
        guard drain(iterator) else { return }
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.pending = nil
                self?.onArrival()
            }
        }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    @discardableResult
    private func drain(_ iterator: io_iterator_t) -> Bool {
        var found = false
        while true {
            let entry = IOIteratorNext(iterator)
            guard entry != IO_OBJECT_NULL else { break }
            found = true
            IOObjectRelease(entry)
        }
        return found
    }
}
