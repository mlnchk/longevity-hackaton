import Foundation

/// График темпа: столбик на отрезок, ширина - сколько он длился, высота - средний темп. Здесь только размеры, рисует экран.
public struct PaceBars: Sendable {
    public struct Bar: Sendable, Equatable { public let x: Double, width: Double, height: Double }
    public let bars: [Bar]
    /// Уже не бывает: столбик виден и под пальцем. Ниже тоже: столько у стоянки.
    public static let thin = 8.0, low = 10.0
    /// Под пальцем узкий столбик такой ширины.
    static let finger = 24.0
    let sections: [RunLog.Section]

    public init(_ sections: [RunLog.Section], width: Double, height: Double) {
        self.sections = sections; let n = Double(sections.count); guard n > 0, width > 0 else { bars = []; return }
        // Отрезков много - щели и самые узкие столбики сжимаются, но всё помещается.
        let gap = min(4, width / n * 0.25), room = width - gap * (n - 1), least = min(Self.thin, room / n)
        // Узким отдаём наименьшую ширину, остальное делим по времени.
        var short = Set<Int>(), scale = 0.0
        while true {
            let long = sections.indices.filter { !short.contains($0) }, time = long.reduce(0) { $0 + sections[$1].duration }
            scale = time > 0 ? (room - least * Double(short.count)) / time : 0
            let more = long.filter { sections[$0].duration * scale < least }; if more.isEmpty { break }; short.formUnion(more)
        }
        // Полная высота у самого быстрого. Разница темпов растянута: медленнее трети от лучшего - уже стоянка.
        let top = RunLog.fastest(sections).map { sections[$0].speed } ?? sections.map(\.speed).max() ?? 0
        var x = 0.0, out: [Bar] = []
        for (i, s) in sections.enumerated() {
            let w = short.contains(i) ? least : s.duration * scale, k = top > 0 ? min(1, max(0, (s.speed / top - 0.33) / 0.67)) : 0
            out.append(Bar(x: x, width: w, height: Self.low + (height - Self.low) * k)); x += w + gap
        }
        bars = out
    }
    /// Где на графике эта секунда записи.
    public func x(at t: Double) -> Double {
        guard let i = index(at: t) else { return 0 }
        let s = sections[i], b = bars[i]; return b.x + b.width * (s.duration > 0 ? min(1, max(0, (t - s.start) / s.duration)) : 0)
    }
    /// Какая секунда записи под этой точкой. Обратно к `x(at:)`.
    public func time(at x: Double) -> Double {
        guard let i = bars.lastIndex(where: { $0.x <= x }) ?? bars.indices.first else { return 0 }
        return sections[i].start + sections[i].duration * min(1, max(0, (x - bars[i].x) / bars[i].width))
    }
    public func index(at t: Double) -> Int? { sections.lastIndex { $0.start <= t } ?? sections.indices.first }
    /// Столбик под пальцем: узкому достаётся место соседей.
    public func bar(at x: Double) -> Int? {
        func miss(_ b: Bar) -> Double { max(0, abs(x - b.x - b.width / 2) - max(b.width, Self.finger) / 2) }
        return bars.indices.min { (miss(bars[$0]), bars[$0].width, abs(x - bars[$0].x - bars[$0].width / 2)) < (miss(bars[$1]), bars[$1].width, abs(x - bars[$1].x - bars[$1].width / 2)) }
    }
}
