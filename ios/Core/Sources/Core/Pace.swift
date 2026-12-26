import Foundation

/// Темп бегуна относительно его собственного обычного бега. Абсолютная скорость на музыку не влияет.
public struct Pace: Sendable {
    public enum Stride: Int, Sendable, CaseIterable { case still, walk, easy, steady, fast }
    public enum Trend: Sendable { case even, rising, falling }
    public private(set) var stride = Stride.walk, trend = Trend.even
    /// Обычная скорость бега этого человека, м/с. Учится на ходу, шаг её не занижает.
    public private(set) var usual: Double
    private var now = 0.0, quick = 0.0, calm = 0.0, ran = 0.0, started = false

    public init(usual: Double = beginnerPace) { self.usual = usual }

    /// `cadence` - шаги в минуту, 0, если данных нет.
    mutating func update(speed: Double, cadence: Double, dt: Double) {
        guard dt > 0, speed.isFinite else { return }
        let running = cadence > 0 ? cadence > 135 && speed > 1 : speed > 1.55
        if running {
            // Первые секунды учимся быстро, потом рывок уже не сдвигает норму.
            ran += dt
            let sample = min(usual * 1.4, max(usual * 0.6, speed))
            usual += (sample - usual) * min(1, dt / min(120, 10 + ran))
        }
        let r = speed / usual
        if !started { started = true; now = r; quick = r; calm = r }
        // Быстрее этого человек не разгоняется: одиночный выброс GPS почти не слышен.
        now += min(0.6 * dt, max(-0.35 * dt, r - now))
        quick += (now - quick) * (1 - exp(-dt / 1.4))
        calm += (now - calm) * (1 - exp(-dt / 6))
        let d = quick - calm
        switch trend {
        case .even: if d > 0.13 { trend = .rising } else if d < -0.13 { trend = .falling }
        case .rising: if d < 0.05 { trend = .even }
        case .falling: if d > -0.05 { trend = .even }
        }
        // Границы с запасом, чтобы партия не дрожала на стыке.
        let edges = [0.25, 0.7, 0.84, 1.18]
        while stride.rawValue < 4, quick > edges[stride.rawValue] + 0.04 { stride = Stride(rawValue: stride.rawValue + 1)! }
        while stride.rawValue > 0, quick < edges[stride.rawValue - 1] - 0.04 { stride = Stride(rawValue: stride.rawValue - 1)! }
    }
}
