import Foundation

public struct TouchFrame: Sendable {
    public let device: UInt64
    public let time: TimeInterval
    public let points: [CGPoint]

    public init(device: UInt64, time: TimeInterval, points: [CGPoint]) {
        self.device = device
        self.time = time
        self.points = points
    }

    // MultitouchSupport 的 64 位 MTTouch 布局。缓冲区只在回调期间有效。
    static func contacts(_ buffer: UnsafeRawPointer?, count: Int) -> [CGPoint]? {
        if count == 0 { return [] }
        guard let buffer, (1...32).contains(count) else { return nil }
        var points: [CGPoint] = []
        points.reserveCapacity(count)
        for index in 0..<count {
            let record = buffer.advanced(by: 96 * index)
            let phase = record.loadUnaligned(fromByteOffset: 20, as: Int32.self)
            guard (0...7).contains(phase) else { return nil }
            // 3 和 4 分别是刚落指和持续接触。悬停、离开不计入，最后抬指仍需发送空帧。
            guard phase == 3 || phase == 4 else { continue }
            let x = record.loadUnaligned(fromByteOffset: 32, as: Float.self)
            let y = record.loadUnaligned(fromByteOffset: 36, as: Float.self)
            guard x.isFinite, y.isFinite else { return nil }
            points.append(CGPoint(x: CGFloat(x), y: CGFloat(y)))
        }
        return points
    }
}

@MainActor
public final class TrackpadSource {
    private static let api = MultitouchAPI()
    private static weak var active: TrackpadSource?
    private static var sequence: UInt = 0
    private var subscription: Subscription?
    private var handler: (@MainActor (TouchFrame) -> Void)?

    public init() {}

    public var running: Bool {
        guard let subscription else { return false }
        return subscription.api.isRunning(subscription.device)
    }

    @discardableResult
    public func start(_ handler: @escaping @MainActor (TouchFrame) -> Void) -> Bool {
        guard Self.active == nil || Self.active === self else { return false }
        if running {
            self.handler = handler
            return true
        }
        stop()
        guard let api = Self.api, let list = api.createList()?.takeRetainedValue() else { return false }
        for index in 0..<CFArrayGetCount(list) {
            guard let device = CFArrayGetValueAtIndex(list, index),
                  api.builtIn(device), !api.isRunning(device) else { continue }
            Self.sequence += 1
            guard let subscription = Subscription(api, list: list, device: device, token: Self.sequence)
            else { continue }
            self.subscription = subscription
            self.handler = handler
            Self.active = self
            return true
        }
        return false
    }

    public func stop() {
        if Self.active === self { Self.active = nil }
        handler = nil
        subscription = nil
    }

    // 回调可能晚于 stop 到达。refcon 仅携带递增令牌，绝不解引用已释放的 Swift 对象。
    fileprivate static func deliver(_ frame: TouchFrame, token: UInt) {
        guard let active, active.subscription?.token == token else { return }
        active.handler?(frame)
    }
}

private typealias Device = UnsafeRawPointer
private typealias Callback = @convention(c) (
    Device?, UnsafeRawPointer?, Int, Double, Int, UnsafeMutableRawPointer?
) -> Void

private func receiveContacts(_ device: Device?, _ buffer: UnsafeRawPointer?, _ count: Int,
                             _ timestamp: Double, _ frame: Int, _ context: UnsafeMutableRawPointer?) {
    let time = ProcessInfo.processInfo.systemUptime
    guard let device, let context, let points = TouchFrame.contacts(buffer, count: count) else { return }
    let token = UInt(bitPattern: context)
    let value = TouchFrame(device: UInt64(UInt(bitPattern: device)), time: time, points: points)
    DispatchQueue.main.async { TrackpadSource.deliver(value, token: token) }
}

private final class Subscription {
    let api: MultitouchAPI
    // device 是列表中的借用引用，必须保留列表到解绑结束。
    let list: CFArray
    let device: Device
    let token: UInt

    init?(_ api: MultitouchAPI, list: CFArray, device: Device, token: UInt) {
        guard api.register(device, receiveContacts, UnsafeMutableRawPointer(bitPattern: token)) else {
            return nil
        }
        self.api = api
        self.list = list
        self.device = device
        self.token = token
        guard api.start(device, 0) == 0, api.isRunning(device) else { return nil }
    }

    deinit {
        _ = api.unregister(device, receiveContacts)
        if api.isRunning(device) { _ = api.stop(device) }
    }
}

// 私有框架只在使用内置触控板时加载。符号不全时停用该功能，其他输入路径不受影响。
private struct MultitouchAPI {
    typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
    typealias Query = @convention(c) (Device) -> Bool
    typealias Start = @convention(c) (Device, Int32) -> Int32
    typealias Stop = @convention(c) (Device) -> Int32
    typealias Register = @convention(c) (Device, Callback, UnsafeMutableRawPointer?) -> Bool
    typealias Unregister = @convention(c) (Device, Callback) -> Bool

    let createList: CreateList
    let builtIn: Query
    let isRunning: Query
    let start: Start
    let stop: Stop
    let register: Register
    let unregister: Unregister

    init?() {
        let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let handle = dlopen(path, RTLD_LOCAL | RTLD_NOW) else { return nil }
        func load<T>(_ name: String) -> T? {
            guard let symbol = dlsym(handle, name) else { return nil }
            return unsafeBitCast(symbol, to: T.self)
        }
        guard let createList: CreateList = load("MTDeviceCreateList"),
              let builtIn: Query = load("MTDeviceIsBuiltIn"),
              let isRunning: Query = load("MTDeviceIsRunning"),
              let start: Start = load("MTDeviceStart"),
              let stop: Stop = load("MTDeviceStop"),
              let register: Register = load("MTRegisterContactFrameCallbackWithRefcon"),
              let unregister: Unregister = load("MTUnregisterContactFrameCallback")
        else {
            dlclose(handle)
            return nil
        }
        self.createList = createList
        self.builtIn = builtIn
        self.isRunning = isRunning
        self.start = start
        self.stop = stop
        self.register = register
        self.unregister = unregister
    }
}
