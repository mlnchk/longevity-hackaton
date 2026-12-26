import Foundation

/// Что Саманта говорит на бегу и когда. Без звука и экрана: на вход события пробежки, на выход реплика.
/// Важность: ответ после вопроса, развилка, арка впереди, дистанция, разговорный темп, остальное.
/// Перед самой аркой и сразу после неё молчит совсем: там говорит музыка.
/// Очереди нет: реплика, которой не нашлось места вовремя, выбрасывается.
public struct RunTalk: Sendable {
    public enum Kind: String, Sendable { case fork, arch, drop, solo, hologram, found, distance, ask, answer, start, walk, back, joke, finish }
    /// Ближайшая арка, которая меняет жанр: номер, метры до неё по дороге и бежит ли человек именно к ней. На повороте это не сразу ясно, а тишина рядом с аркой нужна всё равно.
    public struct Ahead: Sendable, Equatable {
        public let id: Int, distance: Double, closing: Bool, surprise: Bool
        public init(id: Int, distance: Double, closing: Bool = true, surprise: Bool = false) { self.id = id; self.distance = distance; self.closing = closing; self.surprise = surprise }
    }
    /// Неоткрытая голограмма впереди: номер, метры до неё и с какой она стороны. `nil` или `.straight` - сторону не назвать.
    public struct Hologram: Sendable, Equatable {
        public let id: Int, distance: Double, side: Side?
        public init(id: Int, distance: Double, side: Side?) { self.id = id; self.distance = distance; self.side = side }
        public init(_ h: HologramAhead) { self.init(id: h.hologram.id, distance: h.distance, side: h.side == .left ? .left : h.side == .right ? .right : nil) }
    }
    /// Одна или две записи подряд: «Left, funk.» «Right, garage.»
    public struct Line: Sendable, Equatable { public let kind: Kind, remarks: [Remark]; public var ids: [String] { remarks.map(\.id) } }
    public enum Act: Sendable, Equatable {
        case say(Line)
        /// Пора спросить про дыхание, а доступа к микрофону ещё нет.
        case requestMicrophone
    }
    public enum Microphone: Sendable { case unknown, allowed, denied }
    /// Как человек говорил: легко, задыхаясь или не разобрать.
    public enum Breath: String, Sendable { case easy, hard, none }

    /// Что происходит на пробежке прямо сейчас.
    public struct Moment: Sendable {
        /// Секунды и метры от старта, скорость в м/с.
        public var time: Double, distance: Double, speed: Double
        public var gait: Drive.Gait, cadence: Double
        /// Не разгоняется и не тормозит.
        public var even: Bool
        /// Жанр, который звучит.
        public var genre: Genre
        /// Идёт соло или меняется жанр.
        public var busy: Bool
        /// Саманта сейчас говорит или слушает.
        public var speaking: Bool
        public var crossing: Crossing?
        /// `nil`: арок поблизости нет.
        public var arch: Ahead?
        /// Метры по дороге до ближайшей из арок, к которым отсюда можно прибежать: на развилке бегун может свернуть не к той, что в `arch`. Напрямик считать нельзя: арка на соседней улице заглушила бы её зря.
        public var nearest: Double?
        /// То же до ближайшей соло-арки. Она жанр не меняет: о ней не предупреждают, но прямо в ней молчат.
        public var solo: Double?
        public var hologram: Hologram?
        public init(time: Double, distance: Double, speed: Double, gait: Drive.Gait = .running, cadence: Double = 160, even: Bool = true, genre: Genre = .funk, busy: Bool = false, speaking: Bool = false, crossing: Crossing? = nil, arch: Ahead? = nil, nearest: Double? = nil, solo: Double? = nil, hologram: Hologram? = nil) {
            self.time = time; self.distance = distance; self.speed = speed; self.gait = gait; self.cadence = cadence; self.even = even; self.genre = genre; self.busy = busy; self.speaking = speaking; self.crossing = crossing; self.arch = arch; self.nearest = nearest; self.solo = solo; self.hologram = hologram
        }
    }

    /// Секунды между репликами, между развилками, между шутками и между вопросами.
    /// Дистанцию, развилки и арки пауза между репликами не считает: они привязаны к месту.
    static let gap = 120.0, forkGap = 75.0, jokeGap = 480.0, askGap = 480.0
    /// Сколько вопросов за пробежку, сколько ровного бега до первого и сколько из него подряд перед самим вопросом.
    /// Новички чередуют бег и шаг, поэтому бег складывается, пока отдых не затянулся дольше `rest`.
    static let asks = 2, steady = 120.0, stint = 40.0, rest = 180.0
    /// Первый вопрос ждёт после другой реплики меньше, чем шутка: на короткой пробежке второго случая не будет.
    static let askBreather = 20.0
    /// Дистанцию говорим не позже чем через столько секунд после отметки.
    static let fresh = 35.0
    /// Одно соло короче. Если музыка занята дольше, соло идут подряд и ждать нечего.
    static let chain = 30.0

    /// Секунды тишины перед аркой и после неё: восемь тактов дропа при 160 ударах в минуту.
    static let hush = 12.0, drop = 12.0
    /// То же у соло-арки. Слово после соло ждёт, пока оно доиграет, но не дольше `soloWord` секунд.
    static let soloHush = 4.0, soloAfter = 8.0, soloWord = 40.0
    /// Про арки не чаще, чем раз в столько секунд: даже если арки стоят часто.
    static let archGap = 45.0
    /// Между двумя любыми репликами, кроме развилки и ответа. Иначе «километр» и «двести метров» слипаются.
    static let breather = 12.0
    /// Развилка ждать не может, но сразу вслед за другой репликой звучит как навигатор.
    static let forkBreather = 8.0
    /// Больше стольких реплик за минуту не говорит, сверх этого пройдёт только дистанция.
    static let perMinute = 3
    /// За сколько метров говорит про голограмму и сколько секунд до неё должно остаться: фраза и миг, чтобы поднять телефон.
    static let holoFrom = 45.0, holoTo = 30.0, holoRoom = 6.0
    /// Реакция на открытую голограмму позже стольких секунд уже не к месту.
    static let foundFresh = 6.0
    /// Вопрос с ответом длится около 18 секунд, и потом ещё тишина перед аркой.
    static let askRoom = 30.0

    /// Выключенный голос выключает и вопросы. Пропущенное потом не догоняет.
    public var voice = true
    public var microphone = Microphone.unknown

    private let all: [Remark]
    private var left: [Remark], random: SeededRandom
    private var last = Moment(time: 0, distance: 0, speed: 0, gait: .standing)
    /// Когда закончилась последняя реплика, последняя кроме развилок и дистанции и последняя развилка.
    private var spokeAt = -1000.0, otherAt = -1000.0, forkAt = -1000.0, jokeAt = 0.0, speaking: Kind?
    private var archAt = -1000.0, archSaid: (id: Int, far: Bool, near: Bool)?, farNext = true, archLines: [String: Int] = [:]
    private var recent: [Double] = []
    private var arches = 0, dropAt = -1000.0, praise = false, unwrapped = false
    private var holograms: Set<Int> = [], taught = false, holoLines: [String: Int] = [:], holoLast: [String: String] = [:], founds = 0, foundAt = -1000.0
    private var near = Steady(), nearSolo = Steady()
    private var solos = 0, soloAt = -1000.0, cheer = false
    private var passedFork: Int?, busySince: Double?
    private var mark = 0, split: (at: Double, moving: Double) = (0, 0), moving = 0.0, due: (ids: [String], at: Double)?
    private var running = 0.0, stint = 0.0, off = 0.0, requestAt = -1000.0, resting = 0.0, back: Double?, walkDone = false
    private var asked: [(at: Double, cadence: Double)] = [], waiting = false, breath: (answer: Breath, at: Double)?
    private var beat = 0.0, faster = 0.0, started = false, over = false

    public init(_ lines: [Remark], seed: UInt64) { all = lines; left = lines; random = SeededRandom(seed) }

    /// Зовётся несколько раз в секунду, и пока она говорит, тоже.
    public mutating func next(_ m: Moment) -> Act? {
        guard !over else { return nil }
        let dt = min(2, max(0, m.time - last.time)); follow(m, dt); last = m
        guard voice else { due = nil; waiting = false; breath = nil; speaking = nil; return nil }
        if m.speaking { return nil }
        if let k = speaking { speaking = nil; spokeAt = m.time; if k == .fork { forkAt = m.time } else if k == .arch { archAt = m.time } else if k != .distance, k != .drop, k != .solo, k != .hologram, k != .found { otherAt = m.time } }
        // Место музыки: нарастание перед аркой и дроп после неё.
        if hushed(m) { return nil }

        if let b = breath { breath = nil; waiting = false; if m.time - b.at < 6, fits(m), let r = pick("talk-\(b.answer.rawValue)") { return say(.answer, [r]) } }
        // Ждём ответа на вопрос: перебивать его нечем.
        if waiting { if m.time - spokeAt > 25 { waiting = false }; return nil }
        if let f = fork(m) { return f }
        // Скоро говорить про развилку: длинного не начинаем.
        let soon = m.crossing.map { $0.id != passedFork && $0.distance < 75 && m.time - forkAt > Self.forkGap - 12 && !worth($0, m.genre).isEmpty } ?? false
        // Голограмма рядом ждать не может. Если до развилки ещё далеко, успеет сказать и про неё, и про развилку.
        guard !soon else { return (m.crossing?.distance ?? 0) > m.speed * (5 + Self.forkBreather + 4) ? hologram(m) : nil }
        // Созревший вопрос важнее необязательных реплик: место для него находится редко.
        let ripe = microphone == .allowed && ripe(m)
        if ripe, !busy(m), let a = ask(m) { return a }
        if let a = arch(m) { return a }
        if let h = hologram(m) { return h }
        guard !busy(m) else { return nil }
        if praise, m.time - spokeAt > 3 { praise = false; if due == nil, !ripe, !crowded(m), m.time - dropAt < Self.drop + 6, fits(m), let r = (unwrapped ? pick("reveal") : nil) ?? pick("drop") { return say(.drop, [r]) } }
        if cheer, m.time - soloAt > Self.soloWord { cheer = false }
        if cheer, due == nil, !ripe, !crowded(m), m.time - spokeAt > Self.breather, fits(m), !archSoon(m), let r = pick("solo") { cheer = false; return say(.solo, [r]) }
        // Реплика про арку вот-вот подойдёт: остальное подождёт. Километр ждёт недолго, иначе устареет.
        if !started { return small(m) }
        if archSoon(m), due.map({ m.time - $0.at < 10 }) ?? true { return nil }
        if let d = due, m.time - spokeAt > Self.breather, fits(m) {
            // Перед аркой тесно: километр скажет, темп пропустит.
            due = nil; let all = d.ids.prefix(fits(m, d.ids.count) ? 2 : 1).compactMap(find); if m.time - d.at < Self.fresh, !all.isEmpty { return say(.distance, all) } }
        if let a = ask(m) { return a }
        return small(m)
    }
    /// Пробежал арку: музыка сменилась, несколько секунд слышно только её. Хвалит примерно каждую третью, начиная с первой, а после сюрприза говорит всегда.
    public mutating func passed(surprise: Bool = false) { near = Steady(); dropAt = last.time; praise = surprise || arches % 3 == 0; unwrapped = surprise; arches += 1 }
    /// Пробежал соло-арку. Слово после неё говорит не чаще, чем после каждой четвёртой.
    public mutating func passedSolo() { nearSolo = Steady(); soloAt = last.time; cheer = solos % 4 == 0; solos += 1 }
    /// Открыл голограмму, навёл на неё камеру. Отзывается не чаще, чем на каждую вторую.
    public mutating func found() { if founds % 2 == 0 { foundAt = last.time }; founds += 1 }
    /// Что услышал микрофон после вопроса.
    public mutating func heard(_ b: Breath) { if waiting { breath = (b, last.time) } }
    /// Вопрос не прозвучал или микрофон не включился: ответа не будет.
    public mutating func unheard() { waiting = false; breath = nil }
    /// Пробежка закончена. После пары минут есть с чем поздравить.
    public mutating func finish() -> Line? {
        guard !over else { return nil }; over = true
        guard voice, last.time > 120, last.distance > 200, let r = pick("finish") else { return nil }
        return Line(kind: .finish, remarks: [r])
    }

    /// То же, но сразу, не дожидаясь случая: для проверки на месте. Развилку берёт настоящую, а пока её нет - придуманную.
    public mutating func now(_ k: Kind) -> Act? {
        guard voice, !over else { return nil }
        waiting = false; breath = nil
        switch k {
        case .fork:
            var exits = last.crossing.map { worth($0, last.genre) } ?? []
            if exits.isEmpty { exits = zip([.left, .right], Genre.allCases.filter { $0 != last.genre }).map { .init($0, $1) } }
            passedFork = last.crossing?.id; return say(.fork, exits.compactMap(announce))
        case .distance:
            let k = min(20, max(1, Int(last.distance / 500))), pace = k % 2 == 0 ? ["pace-6-00"] : []
            return say(.distance, (["km-\(k / 2)" + (k % 2 == 0 ? "" : "-5")] + pace).compactMap(find))
        case .ask:
            guard microphone == .allowed else { return microphone == .unknown ? .requestMicrophone : nil }
            // Проверяют много раз подряд, а вопросов и ответов в запасе немного.
            left += all.filter { r in r.tag.hasPrefix("talk") && !left.contains(r) }
            guard let r = pick("talk-ask") else { return nil }
            waiting = true; return say(.ask, [r])
        default: return nil
        }
    }

    // MARK: что происходит

    private mutating func follow(_ m: Moment, _ dt: Double) {
        near.see(min(m.arch?.distance ?? .infinity, m.nearest ?? .infinity), step: m.speed * dt, at: m.time); nearSolo.see(m.solo ?? .infinity, step: m.speed * dt, at: m.time)
        busySince = m.busy ? busySince ?? m.time : nil
        if m.gait != .standing { moving += dt }
        beat += (m.cadence - beat) * (1 - exp(-dt / 20))
        if m.gait == .running {
            // Короткая заминка ровный бег не обнуляет.
            off = 0; if m.even { running += dt; stint += dt }
            if let b = back, m.time - b > 20 { back = nil }
            if resting > 60 { back = m.time }
            resting = 0; walkDone = false
        } else {
            off += dt; resting += dt; back = nil; if off > 5 { stint = 0; faster = 0 }; if off > Self.rest { running = 0 }
        }
        if let a = asked.last, m.gait == .running, beat > a.cadence * 1.06 { faster += dt } else { faster = 0 }
        let k = Int(m.distance / 500)
        if k > mark {
            var ids = ["km-\(k / 2)" + (k % 2 == 0 ? "" : "-5")]
            if k % 2 == 0 {
                // Темп последнего километра без остановок. Только если прошлый километр тоже видели.
                let s = moving - split.moving; if split.at == Double(k - 2), (240...720).contains(s) { let r = Int((s / 30).rounded()) * 30; ids.append(String(format: "pace-%d-%02d", r / 60, r % 60)) }
                split = (Double(k), moving)
            }
            mark = k; due = (ids, m.time)
        }
    }

    // MARK: арки

    /// Метры до арки, которые не верят скачку. На углу курс секунду-другую ещё старый, и арка в 28 м за поворотом кажется дальней.
    private struct Steady {
        static let jump = 15.0, hold = 4.0
        private(set) var metres = Double.infinity
        private var since: Double?
        mutating func see(_ x: Double, step: Double, at time: Double) {
            let left = max(0, metres - step)
            if x > left + Self.jump, time - (since ?? time) < Self.hold { since = since ?? time; metres = left } else { since = nil; metres = x }
        }
    }
    private func eta(_ m: Moment) -> Double { near.metres / max(0.5, m.speed) }
    private func soloEta(_ m: Moment) -> Double { nearSolo.metres / max(0.5, m.speed) }
    private func hushed(_ m: Moment) -> Bool { m.time - dropAt < Self.drop || eta(m) < Self.hush || m.time - soloAt < Self.soloAfter || soloEta(m) < Self.soloHush }
    /// Столько фраз успеет закончиться до тишины перед аркой. Самая длинная идёт около четырёх секунд.
    private func fits(_ m: Moment, _ phrases: Int = 1) -> Bool { eta(m) > Self.hush + 4 * Double(phrases) && soloEta(m) > Self.soloHush + 4 * Double(phrases) }
    private func done(_ a: Ahead) -> (far: Bool, near: Bool) { archSaid?.id == a.id ? (archSaid!.far, archSaid!.near) : (false, false) }
    /// На бегу за 200 и за 100 метров подряд - уже навигатор, поэтому у одной арки говорит за 200, у следующей за 100.
    private mutating func arch(_ m: Moment) -> Act? {
        guard let a = m.arch, a.closing, m.speed > 0.7, m.time - spokeAt > Self.breather, fits(m), !crowded(m) else { return nil }
        let was = done(a), far = (115...205).contains(a.distance) && !was.far && arches > 0, near = (85...105).contains(a.distance) && !was.near
        guard far || near, m.time - archAt > Self.archGap, far ? farNext || m.gait != .running : !was.far || m.gait != .running else { return nil }
        let tag = (a.surprise ? "surprise" : "arch") + (far ? "-200" : "-100")
        // Их всего по две, поэтому не тратятся, а чередуются.
        guard var r = left.filter({ $0.id.hasPrefix(tag) }).min(by: { archLines[$0.id, default: 0] < archLines[$1.id, default: 0] }) else { return nil }
        archLines[r.id, default: 0] += 1
        // Отметку 200 м заняла другая реплика или арка сразу стояла ближе: говорит, сколько осталось на самом деле.
        if far, a.distance < 185 { let n = Int((a.distance / 10).rounded()) * 10; r = Remark(id: "arch-\(n)", tag: "arch", text: a.surprise ? "Surprise arch, \(n) meters." : r.id.hasSuffix("1") ? "Next arch, \(n) meters." : "\(n) meters to the next one.") }
        archSaid = (a.id, was.far || far, was.near || near); farNext = !far; return say(.arch, [r])
    }
    /// До реплики про арку меньше пятнадцати секунд.
    private func archSoon(_ m: Moment) -> Bool {
        guard let a = m.arch, a.closing, m.speed > 0.7 else { return false }
        let was = done(a), run = m.speed * 15
        return m.time - archAt > Self.archGap - 15 && ((205...205 + run).contains(a.distance) && !was.far && arches > 0 && (farNext || m.gait != .running) || (105...105 + run).contains(a.distance) && !was.near && (!was.far || m.gait != .running))
    }

    // MARK: голограммы

    /// Одна фраза на голограмму. Первая за пробежку говорит, что делать: навести телефон.
    private mutating func hologram(_ m: Moment) -> Act? {
        guard !crowded(m), !archSoon(m), fits(m) else { return nil }
        if m.time - foundAt < Self.foundFresh, m.time - spokeAt > 1.5, let r = fresh("holo-open", ["holo-open"]) { foundAt = -1000; return say(.found, [r]) }
        guard let h = m.hologram, !holograms.contains(h.id), (Self.holoTo...Self.holoFrom).contains(h.distance), m.speed > 0.7, h.distance / m.speed > Self.holoRoom, m.time - spokeAt > Self.forkBreather else { return nil }
        let side: Side? = h.side == .straight ? nil : h.side
        guard let r = fresh("holo", ["holo-any"] + (side.map { ["holo-\($0.rawValue)"] } ?? []), only: taught ? nil : "-how-") else { return nil }
        holograms.insert(h.id); taught = true; return say(.hologram, [r])
    }
    /// Случайная из тех, что звучали реже всех, и не та, что в прошлый раз. Фразы здесь не кончаются. «Слева» и «справа» - одна и та же фраза.
    private mutating func fresh(_ kind: String, _ tags: [String], only: String? = nil) -> Remark? {
        func key(_ r: Remark) -> String { r.id.replacing("-left", with: "").replacing("-right", with: "") }
        let all = left.filter { r in tags.contains(r.tag) && (only.map { r.id.contains($0) } ?? true) && key(r) != holoLast[kind] }
        guard let least = all.map({ holoLines[key($0), default: 0] }).min() else { return nil }
        let fit = all.filter { holoLines[key($0), default: 0] == least }, r = fit[min(fit.count - 1, Int(random.unit() * Double(fit.count)))]
        holoLines[key(r), default: 0] += 1; holoLast[kind] = key(r); return r
    }

    // MARK: развилки

    /// О чём стоит сказать: только то, что меняет музыку. Во все стороны один жанр - выбирать не из чего.
    private func worth(_ c: Crossing, _ playing: Genre) -> [Crossing.Exit] {
        if c.exits.count > 1, !c.exits.contains(where: \.surprise), Set(c.exits.map(\.genre)).count == 1 { return [] }
        let g = c.arriving ?? playing, all = c.exits.filter { $0.surprise || $0.genre != g }
        // Больше двух сторон не запомнить. Сюрприз среди них главный.
        guard all.count > 2, let s = all.first(where: \.surprise) else { return Array(all.prefix(2)) }
        return [all.first { !$0.surprise }!, s]
    }
    private func announce(_ e: Crossing.Exit) -> Remark? { find("fork-\(e.side.rawValue)-\(e.surprise ? "surprise" : e.genre.word)") }
    private mutating func fork(_ m: Moment) -> Act? {
        guard let c = m.crossing, c.id != passedFork else { return nil }
        // До развилки ещё арка: сначала она.
        if let a = m.arch, a.closing, a.distance < c.distance { return nil }
        // Восемь секунд до поворота. Ближе пяти уже поздно: реплика догнала бы его за поворотом.
        guard c.distance <= min(45, max(30, m.speed * 8)) else { return nil }
        guard c.distance >= max(12, m.speed * 5) else { passedFork = c.id; return nil }
        let all = worth(c, m.genre).compactMap(announce)
        guard m.time - forkAt > Self.forkGap, m.speed > 0.7, m.time - spokeAt > Self.forkBreather, !crowded(m), fits(m, all.count), !all.isEmpty else { return nil }
        passedFork = c.id; return say(.fork, all)
    }

    // MARK: разговорный темп

    /// Набегал на вопрос. Место для него ещё нужно найти.
    private func ripe(_ m: Moment) -> Bool {
        guard microphone != .denied, asked.count < Self.asks, m.gait == .running, m.even, stint > Self.stint, running > Self.steady else { return false }
        return asked.last.map { m.time - $0.at > Self.askGap || faster > 90 } ?? true
    }
    private mutating func ask(_ m: Moment) -> Act? {
        guard ripe(m), eta(m) > Self.askRoom, soloEta(m) > Self.askRoom - Self.hush + Self.soloHush, m.time - spokeAt > Self.askBreather, asked.isEmpty || m.time - otherAt > Self.gap else { return nil }
        if let c = m.crossing, c.distance < 25 { return nil }
        // С телефоном в кармане запрос не покажешь. Остальное из-за него молчать не должно.
        guard microphone == .allowed else { guard m.time - requestAt > 10 else { return nil }; requestAt = m.time; return .requestMicrophone }
        guard let r = pick("talk-ask") else { return nil }
        asked.append((m.time, beat)); faster = 0; waiting = true; return say(.ask, [r])
    }
    /// Музыка занята соло или сменой жанра. Если занята давно, соло идут подряд и ждать нечего.
    private func busy(_ m: Moment) -> Bool { m.busy && !(busySince.map { m.time - $0 > Self.chain } ?? false) }

    // MARK: остальное

    private mutating func small(_ m: Moment) -> Act? {
        if !started { if m.time > 20 { started = true } else if m.time > 4, m.time - spokeAt > Self.forkBreather { started = true; if let r = pick("start") { return say(.start, [r]) } }; return nil }
        // Через полторы минуты ходьбы говорить про неё уже поздно.
        if resting > 60, m.gait == .walking, !walkDone {
            if resting > 90 { walkDone = true } else if quiet(m), let r = pick("walk") { walkDone = true; return say(.walk, [r]) }
        }
        guard quiet(m), fits(m), m.gait == .running else { return nil }
        if let b = back, m.time - b > 6 { back = nil; if let r = pick("back") { return say(.back, [r]) } }
        if m.time - jokeAt > Self.jokeGap, let r = pick("joke") { jokeAt = m.time; return say(.joke, [r]) }
        return nil
    }
    private func quiet(_ m: Moment) -> Bool { m.time - otherAt > Self.gap && m.time - spokeAt > 20 }

    // MARK: реплики

    private func crowded(_ m: Moment) -> Bool { recent.filter { m.time - $0 < 60 }.count >= Self.perMinute }
    private mutating func say(_ k: Kind, _ r: [Remark]) -> Act { recent = recent.suffix(5) + [last.time]; speaking = k; return .say(Line(kind: k, remarks: r)) }
    private func find(_ id: String) -> Remark? { left.first { $0.id == id } }
    /// Случайная из ещё не сказанных. Кончились - молчит.
    private mutating func pick(_ tag: String) -> Remark? {
        let fit = left.indices.filter { left[$0].tag == tag }; guard !fit.isEmpty else { return nil }
        return left.remove(at: fit[min(fit.count - 1, Int(random.unit() * Double(fit.count)))])
    }
}
extension Genre {
    /// Имя жанра в номерах реплик.
    var word: String { switch self { case .funk: "funk"; case .hyperpop: "hyperpop"; case .industrialRock: "industrial"; case .orchestral: "orchestral"; case .garageRock: "garage" } }
}
