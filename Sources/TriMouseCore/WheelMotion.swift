import Foundation

/// 按 60 Hz 基准帧描述每格滚轮的位移。插值累计位移，避免高刷屏多走或定时器延迟少走。
struct WheelMotion {
    private let travel: [Double]
    private struct Pulse {
        let start: TimeInterval
        var speed: CGPoint
        var sent = 0.0
    }
    private var pulses = [Pulse]()
    private var remainder = CGPoint.zero
    var active: Bool { !pulses.isEmpty }

    init(settings s: ScrollSettings) {
        let duration = Int(s.duration.limited(1...120).rounded())
        let brake = Int(s.brake.limited(1...Double(duration)).rounded())
        // 源配置给出了开始减速的帧号及滤波长度。用线性减速和有限窗口均值近似曲线。
        let tail = s.panelLpf > 0 ? max(0, Int(s.lpfDura.limited(1...240).rounded()) - duration) : 0
        let width = 1 + min(tail, Int(s.panelLpf.limited(0...120).rounded()) * 2)
        var distances = [0.0]
        for frame in 1...duration {
            let weight = frame < brake ? 1 : Double(duration - frame + 1) / Double(duration - brake + 2)
            distances.append(distances[frame - 1] + weight)
        }
        if width == 1 {
            travel = distances
        } else {
            var filtered = [0.0]
            for frame in 1...(duration + width - 1) {
                let window = distances[min(frame, duration)] - distances[max(0, frame - width)]
                filtered.append(filtered[frame - 1] + window / Double(width))
            }
            travel = filtered
        }
    }

    mutating func feed(_ speed: CGPoint, at time: TimeInterval) {
        guard speed != .zero else { return }
        // 各轴单独刹车，反转时丢弃反向轴剩余的行程和亚像素余量。
        for i in pulses.indices {
            if pulses[i].speed.x * speed.x < 0 { pulses[i].speed.x = 0; remainder.x = 0 }
            if pulses[i].speed.y * speed.y < 0 { pulses[i].speed.y = 0; remainder.y = 0 }
        }
        pulses.removeAll { $0.speed == .zero }
        pulses.append(Pulse(start: time, speed: speed))
    }

    mutating func frame(at time: TimeInterval) -> CGPoint {
        let end = travel.count - 1
        var sum = remainder
        for i in pulses.indices {
            let age = ((time - pulses[i].start) * 60).limited(0...Double(end))
            let lower = min(Int(age), end - 1)
            let position = travel[lower] + (travel[lower + 1] - travel[lower]) * (age - Double(lower))
            let step = position - pulses[i].sent
            sum.x += pulses[i].speed.x * step
            sum.y += pulses[i].speed.y * step
            pulses[i].sent = position
        }
        pulses.removeAll { $0.sent >= travel[end] - 1e-9 }
        let result = CGPoint(x: sum.x.rounded(), y: sum.y.rounded())
        remainder = active ? CGPoint(x: sum.x - result.x, y: sum.y - result.y) : .zero
        return result
    }
}
