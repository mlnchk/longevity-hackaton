import Foundation

/// Разговорный тест: может ли бегун говорить целыми фразами. Слушает не слова, а куски речи и паузы между ними.
/// Это оценка дыхания по речи, а не пульс. Музыка из динамика, ветер и шаги похожи на речь по громкости,
/// поэтому голос сравнивается с тем, что было слышно до вопроса. Не отделился уверенно - ответа нет.
public struct TalkTest: Sendable {
    public struct Result: Sendable, Equatable {
        public let breath: RunTalk.Breath
        /// Секунды речи, самый длинный кусок, число кусков, доля пауз от первого слова до последнего и насколько голос громче фона, дБ.
        public let speech: Double, longest: Double, phrases: Int, pauses: Double, above: Double
    }
    /// Пауза короче - это согласная или стык слов, а не вдох.
    static let breathPause = 0.34
    /// Меньше речи - «да» или кашель: судить не о чем.
    static let enough = 1.6
    private let rate: Double, hop: Int, size: Int
    /// Сколько отсчётов микрофона складываются в один.
    private let step: Int
    private var tail: [Float] = [], before: [Frame] = [], answer: [Frame] = [], listening = false
    private var low = (0.0, 0.0), skip = 0, sum: Float = 0
    /// Дальше живут только громкость и признак голоса, сам звук сразу забывается.
    private struct Frame { let level: Double, voiced: Bool }

    public init(rate: Double) { step = max(1, Int(rate / 8000)); self.rate = rate / Double(step); hop = Int(self.rate * 0.02); size = Int(self.rate * 0.04) }

    /// Звук до вопроса: по нему видно, как громко вокруг.
    public mutating func background(_ s: UnsafeBufferPointer<Float>) { take(s) }
    /// Вопрос прозвучал: дальше ответ.
    public mutating func ask() { listening = true; tail = [] }
    public mutating func hear(_ s: UnsafeBufferPointer<Float>) { take(s) }

    private mutating func take(_ s: UnsafeBufferPointer<Float>) {
        // До 8 кГц: голосу хватает. Среднее соседних отсчётов срезает верх.
        for x in s where x.isFinite {
            sum += x; skip += 1
            if skip == step { tail.append(clean(sum / Float(step))); skip = 0; sum = 0 }
        }
        var i = 0
        while i + size <= tail.count { let f = frame(tail[i..<i + size]); if listening { answer.append(f) } else { before.append(f) }; i += hop }
        tail.removeFirst(min(i, tail.count))
    }
    /// Ниже 150 Гц ветер, удары стоп и бас.
    private mutating func clean(_ x: Float) -> Float {
        let k = 1 - exp(-2 * .pi * 150 / rate); low.0 += (Double(x) - low.0) * k; let a = Double(x) - low.0
        low.1 += (a - low.1) * k; return Float(a - low.1)
    }
    /// Громкость и есть ли тон голоса: повторяется ли звук с периодом голосовых связок, 85-350 Гц.
    private func frame(_ s: ArraySlice<Float>) -> Frame {
        s.withUnsafeBufferPointer { p in
            var e: Float = 1e-12; for x in p { e += x * x }
            let level = 10 * log10(Double(e) / Double(p.count)); guard level > -75 else { return Frame(level: level, voiced: false) }
            var top: Float = 0
            for lag in Int(rate / 350)...Int(rate / 85) {
                var c: Float = 0, a: Float = 1e-12, b: Float = 1e-12
                for i in 0..<p.count - lag { c += p[i] * p[i + lag]; a += p[i] * p[i]; b += p[i + lag] * p[i + lag] }
                top = max(top, c / (a * b).squareRoot())
            }
            return Frame(level: level, voiced: top > 0.55)
        }
    }

    /// `louder` - на сколько децибел громче стала музыка из динамика, пока человек отвечал: на столько же громче должен быть и голос.
    public func result(louder: Double = 0) -> Result {
        let none = Result(breath: .none, speech: 0, longest: 0, phrases: 0, pauses: 0, above: 0), dt = Double(hop) / rate
        guard before.count > 25, answer.count > 50 else { return none }
        // Фон: громче, чем бывает почти всегда. Удар стопы и нота музыки туда входят.
        let noise = before.map(\.level).sorted(), floor = noise[noise.count * 9 / 10] + max(0, louder), line = floor + 6
        // Кусок речи: кадры громче фона с тоном голоса. Согласные внутри без тона короткие, а вдох длинный и тоже без тона, поэтому он пауза.
        var parts: [(from: Int, to: Int)] = []
        for i in answer.indices where answer[i].voiced && answer[i].level > line {
            if let l = parts.last, Double(i - l.to) * dt < Self.breathPause { parts[parts.count - 1].to = i } else { parts.append((i, i)) }
        }
        parts = parts.filter { Double($0.to - $0.from + 1) * dt > 0.12 }
        guard let first = parts.first, let last = parts.last else { return none }
        let long = parts.map { Double($0.to - $0.from + 1) * dt }, speech = long.reduce(0, +), longest = long.max()!
        let whole = Double(last.to - first.from + 1) * dt, pauses = 1 - speech / whole
        let voice = parts.flatMap { answer[$0.from...$0.to].filter(\.voiced).map(\.level) }.sorted(), above = voice[voice.count / 2] - floor
        // Ровный гул без слогов - не человек: у речи громкость скачет.
        let swing = voice[voice.count * 9 / 10] - voice[voice.count / 10]
        func say(_ b: RunTalk.Breath) -> Result { Result(breath: b, speech: speech, longest: longest, phrases: parts.count, pauses: pauses, above: above) }
        guard speech >= (parts.count > 3 ? 1.2 : Self.enough), above > 9, swing > 5 else { return say(.none) }
        if longest >= 2.2, pauses < 0.4 { return say(.easy) }
        if parts.count >= 3, longest < 1.5, pauses > 0.35 { return say(.hard) }
        return say(.none)
    }
}
