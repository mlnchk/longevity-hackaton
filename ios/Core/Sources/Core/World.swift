import Foundation
import simd

/// Мир пробежки: дороги поделены на зоны, внутри зоны один жанр, на каждой границе зон арка.
/// Зоны - ячейки Вороного по метрам вдоль дорог. Что намечено, больше не меняется: новая карта только добавляет зоны.
struct World: Sendable {
    struct Zone: Sendable { let center: P2, surprise: Bool; fileprivate(set) var genre: Genre }
    /// Граница двух зон. `direction` смотрит из `a` в `b`. Улица и тротуар рядом делят одну арку, поэтому кусков дороги под ней бывает несколько.
    struct Arch: Sendable {
        let id: Int, a: Int, b: Int, position: P2, direction: Double, width: Double
        fileprivate(set) var spans: [(from: P2, to: P2, t: Double)]
        func beyond(_ z: Int) -> Int { z == a ? b : a }
    }
    struct Piece: Sendable { let points: [P2], zone: Int }

    private(set) var zones: [Zone] = [], arches: [Arch] = [], pieces: [Piece] = []
    /// Обрывки дорог без связи с сетью.
    private(set) var scraps: [[P2]] = []
    /// Зона -> арки на её границе.
    private(set) var border: [[Int]] = []

    private struct Span: Hashable { let a: P2, b: P2 }
    private var tone: [P2: (zone: Int, far: Double)] = [:]
    /// Кусок дороги от меньшей точки к большей: с какого метра какая зона.
    private var cuts: [Span: [(t: Double, zone: Int)]] = [:]
    private static func before(_ a: P2, _ b: P2) -> Bool { (a.x, a.y) < (b.x, b.y) }

    func neighbours(_ z: Int) -> [Int] { Array(Set(border[z].map { arches[$0].beyond(z) })).sorted() }
    func zone(node p: P2) -> Int? { tone[p]?.zone }
    /// Зона под ногами. `nil` на обрывке дороги.
    func zone(_ f: Foot, _ net: PathNetwork) -> Int? {
        let a = net.nodes[f.a], b = net.nodes[f.b], on = Self.before(a, b); guard let c = cuts[on ? Span(a: a, b: b) : Span(a: b, b: a)] else { return nil }
        let t = on ? f.t : f.length - f.t; return c.last { $0.t <= t }?.zone ?? c[0].zone
    }

    // MARK: разметка

    /// Дорога между перекрёстками.
    private struct Link { let nodes: [Int], at: [Double], ways: [Int], open: (Bool, Bool); var length: Double { at.last! } }
    private struct Knot { let t: Double, d: Double, zone: Int }

    /// Размечает дороги, которых ещё нет в мире. `size` - метры поперёк зоны.
    mutating func grow(_ net: PathNetwork, from start: P2, size: Double, genres: GenreSet, first: Genre, seed: UInt64) {
        let nodes = net.nodes, near = nodes.indices.map { n in Array(Set(net.edges[n].map(\.to))).sorted() }
        func known(_ a: Int, _ b: Int) -> Bool { let p = nodes[a], q = nodes[b]; return cuts[Self.before(p, q) ? Span(a: p, b: q) : Span(a: q, b: p)] != nil }
        var kindOf: [Int: Int] = [:]; func pair(_ a: Int, _ b: Int) -> Int { min(a, b) << 32 | max(a, b) }
        for n in nodes.indices { for e in net.edges[n] { kindOf[pair(n, e.to)] = kindOf[pair(n, e.to)] ?? e.way } }

        // Дороги между перекрёстками. Там, где старая разметка кончилась, тоже стык.
        var stop = nodes.indices.map { n in near[n].count != 2 || Set(near[n].map { known(n, $0) }).count > 1 }, links: [Link] = [], used = Set<Int>()
        func walk(_ n: Int, _ m: Int) {
            guard !known(n, m), used.insert(pair(n, m)).inserted else { return }
            var line = [n, m], at = [0, simd_distance(nodes[n], nodes[m])]
            while !stop[line.last!], let k = near[line.last!].first(where: { $0 != line[line.count - 2] }), used.insert(pair(line.last!, k)).inserted { at.append(at.last! + simd_distance(nodes[line.last!], nodes[k])); line.append(k) }
            links.append(Link(nodes: line, at: at, ways: zip(line, line.dropFirst()).map { kindOf[pair($0, $1)]! }, open: (near[n].count > 2, near[line.last!].count > 2)))
        }
        for n in nodes.indices where stop[n] { for m in near[n] { walk(n, m) } }
        // Отдельные круги без перекрёстков: стадион, дорожка вокруг пруда.
        for n in nodes.indices where !stop[n] { for m in near[n] where !known(n, m) && !used.contains(pair(n, m)) { stop[n] = true; walk(n, m) } }
        guard !links.isEmpty else { return }

        func spot(_ l: Link, _ t: Double) -> (p: P2, direction: Double, way: Int, k: Int) {
            let k = max(1, l.at.firstIndex { $0 >= t } ?? l.at.count - 1), a = nodes[l.nodes[k - 1]], b = nodes[l.nodes[k]], s = l.at[k] - l.at[k - 1]
            return (a + (b - a) * (s > 0 ? (t - l.at[k - 1]) / s : 0), atan2(b.y - a.y, b.x - a.x), l.ways[k - 1], k)
        }
        /// На переходе, лестнице, перекрёстке, крутом повороте и у шоссе арке не место.
        func calm(_ l: Link, _ t: Double) -> Bool {
            let room = min(9, l.length * 0.35); guard t >= (l.open.0 ? max(6, room) : 2), t <= l.length - (l.open.1 ? max(6, room) : 2) else { return false }
            let s = spot(l, t), v = spot(l, min(l.length, t + 7)).p - spot(l, max(0, t - 7)).p
            guard simd_dot(v, P2(cos(s.direction), sin(s.direction))) > 0.9 * simd_length(v) else { return false }
            switch net.kinds[s.way] { case .path: return true; case .street, .road, .tertiary: return net.nearest(s.p, in: net.majors, within: 12) == nil; default: return false }
        }
        /// Ближайшее к `t` место для арки между `lo` и `hi`.
        func settle(_ l: Link, _ t: Double, _ lo: Double, _ hi: Double) -> Double? {
            for d in stride(from: 0.0, through: max(t - lo, hi - t), by: 3) { for x in [t - d, t + d] where x >= lo && x <= hi && calm(l, x) { return x } }; return nil
        }

        // Перекрёстки, между которыми арку поставить негде, всегда в одной зоне.
        var parent = Array(nodes.indices); func top(_ n: Int) -> Int { var n = n; while parent[n] != n { n = parent[n] }; return n }
        var held: [Int: Int] = [:]; for l in links { for n in [l.nodes[0], l.nodes.last!] { if let t = tone[nodes[n]] { held[n] = t.zone } } }
        for l in links where settle(l, l.length / 2, 0, l.length) == nil {
            let a = top(l.nodes[0]), b = top(l.nodes.last!); guard a != b else { continue }
            if let x = held[a], let y = held[b], x != y { continue }; parent[b] = a; held[a] = held[a] ?? held[b]
        }
        let ends = links.map { (top($0.nodes[0]), top($0.nodes.last!)) }
        var touch: [Int: [Int]] = [:]; for (i, e) in ends.enumerated() { touch[e.0, default: []].append(i); if e.1 != e.0 { touch[e.1, default: []].append(i) } }

        var far: [Int: (d: Double, zone: Int)] = [:], inside: [Int: [(t: Double, zone: Int)]] = [:]
        func spread(_ from: [(n: Int, d: Double, zone: Int)]) {
            var heap = Heap(); func offer(_ n: Int, _ d: Double, _ z: Int) { if held[n] == nil, d < far[n]?.d ?? .infinity { far[n] = (d, z); heap.push(d, n) } }
            for f in from { if held[f.n] == nil { offer(f.n, f.d, f.zone) } else { heap.push(far[f.n]!.d, f.n) } }
            while let (d, n) = heap.pop() { guard let x = far[n], d <= x.d else { continue }; for i in touch[n] ?? [] where inside[i] == nil { offer(ends[i].0 == n ? ends[i].1 : ends[i].0, d + links[i].length, x.zone) } }
        }
        for (n, z) in held { far[n] = (tone[nodes[n]]?.far ?? 0, z) }
        spread(held.map { ($0.key, 0, $0.value) }.sorted { $0.0 < $1.0 })
        let old = zones.count
        func centre(_ i: Int, _ t: Double) {
            let z = zones.count; zones.append(Zone(center: spot(links[i], t).p, surprise: false, genre: first)); border.append([]); inside[i, default: []].append((t, z)); inside[i]!.sort { $0.t < $1.t }
            let own = inside[i]!; if own[0].zone == z || own.count == 1 { spread([(ends[i].0, own[0].t, own[0].zone)]) }; if own.last!.zone == z { spread([(ends[i].1, links[i].length - own.last!.t, own.last!.zone)]) }
        }
        func knots(_ i: Int) -> [Knot] {
            (far[ends[i].0].map { [Knot(t: 0, d: $0.d, zone: $0.zone)] } ?? []) + (inside[i] ?? []).map { Knot(t: $0.t, d: 0, zone: $0.zone) } + (far[ends[i].1].map { [Knot(t: links[i].length, d: $0.d, zone: $0.zone)] } ?? [])
        }
        func place(_ p: P2) -> (i: Int, t: Double)? {
            var best: (d: Double, i: Int, t: Double)?
            for (i, l) in links.enumerated() { for k in 1..<l.nodes.count {
                let a = nodes[l.nodes[k - 1]], ab = nodes[l.nodes[k]] - a, s = simd_length(ab); guard s > 0 else { continue }
                let t = min(s, max(0, simd_dot(p - a, ab) / s)), d = simd_distance(p, a + ab * (t / s)); if d < best?.d ?? .infinity { best = (d, i, l.at[k - 1] + t) }
            } }
            return best.map { ($0.i, $0.t) }
        }

        // Связные части сети. Короткий обрывок остаётся без цвета, если бегун не на нём.
        var part: [Int: Int] = [:], metres: [Double] = []
        for n in touch.keys.sorted() where part[n] == nil {
            var open = [n], sum = 0.0; part[n] = metres.count
            while let x = open.popLast() { for i in touch[x]! { sum += links[i].length / (ends[i].0 == ends[i].1 ? 1 : 2); for y in [ends[i].0, ends[i].1] where part[y] == nil { part[y] = metres.count; open.append(y) } } }
            metres.append(sum)
        }
        var lit = Set(held.keys.compactMap { part[$0] })
        if zones.isEmpty, let s = place(start) { centre(s.i, s.t); lit.insert(part[ends[s.i].0]!) }
        // Круги: на стадионе три зоны, иначе вся пробежка прошла бы в одном жанре.
        var round = Set<Int>()
        for ring in Self.rings(ends, links.map(\.length)) where !ring.contains(where: { round.contains($0.i) }) && (metres[part[ends[ring[0].i].0]!] >= 300) {
            round.formUnion(ring.map(\.i)); let all = ring.reduce(0) { $0 + links[$1.i].length }, n = genres.list.count > 2 ? 3 : 2
            var s = 0.0, begin = 0.0; for x in ring { if let c = inside[x.i]?.first { begin = s + (x.forward ? c.t : links[x.i].length - c.t) }; s += links[x.i].length }
            let standing = ring.contains { inside[$0.i] != nil }; lit.insert(part[ends[ring[0].i].0]!)
            for k in (standing ? 1 : 0)..<n {
                var t = (begin + all * Double(k) / Double(n)).truncatingRemainder(dividingBy: all)
                for x in ring { let l = links[x.i].length; if t <= l { centre(x.i, x.forward ? t : l - t); break }; t -= l }
            }
        }
        for p in metres.indices where !lit.contains(p) && metres[p] >= 300 {
            let i = links.indices.filter { part[ends[$0].0] == p }.min { simd_distance(nodes[links[$0].nodes[0]], start) < simd_distance(nodes[links[$1].nodes[0]], start) }!; centre(i, 0)
        }
        // Остальные центры: в `size` метрах от прежних, начиная с ближних к старту.
        while true {
            var best: (d: Double, i: Int, t: Double)?
            for i in links.indices where !round.contains(i) {
                let k = knots(i), tip = near[links[i].nodes.last!].count == 1 || near[links[i].nodes[0]].count == 1
                for (x, y) in zip(k, k.dropFirst()) where (x.d + y.d + y.t - x.t) / 2 >= size * (tip ? 1.3 : 1) {
                    let t = x.d < size ? x.t + size - x.d : y.d < size ? y.t - (size - y.d) : (x.t + y.t) / 2, d = simd_distance(spot(links[i], t).p, start)
                    if d < best?.d ?? .infinity { best = (d, i, t) }
                }
            }
            guard let b = best else { break }; centre(b.i, b.t)
        }

        // Границы зон и арки на них.
        struct Edge { let i: Int, lo: Double, hi: Double, a: Int, b: Int; var t: Double }
        var edges: [Edge] = []
        for i in links.indices { let k = knots(i); for (x, y) in zip(k, k.dropFirst()) where x.zone != y.zone {
            let t = min(y.t, max(x.t, (x.t + y.t + y.d - x.d) / 2)); edges.append(Edge(i: i, lo: x.t, hi: y.t, a: x.zone, b: y.zone, t: settle(links[i], t, x.t, y.t) ?? t))
        } }
        func rank(_ e: Edge) -> Int { switch net.kinds[spot(links[e.i], e.t).way] { case .path: 0; case .street: 1; case .road, .tertiary: 2; default: 3 } }
        for k in edges.indices.sorted(by: { (rank(edges[$0]), $0) < (rank(edges[$1]), $1) }) {
            var e = edges[k]; let l = links[e.i], s = spot(l, e.t), u = P2(cos(s.direction), sin(s.direction))
            // Тротуар рядом с улицей: арка общая, граница на обоих в одном месте.
            if let g = arches.indices.first(where: { g in
                let q = arches[g], v = P2(cos(q.direction), sin(q.direction)); guard Set([q.a, q.b]) == [e.a, e.b], simd_distance(q.position, s.p) < 45, abs(simd_dot(u, v)) > 0.8, (simd_dot(u, v) > 0) == (q.a == e.a) else { return false }
                return abs(simd_dot(s.p - q.position, P2(-v.y, v.x))) < q.width / 2 + 9
            }) {
                let q = arches[g], v = P2(cos(q.direction), sin(q.direction)); func off(_ t: Double) -> Double { abs(simd_dot(spot(l, t).p - q.position, v)) }
                if let t = stride(from: e.lo, through: e.hi, by: 1).filter({ calm(l, $0) }).min(by: { off($0) < off($1) }), off(t) < 6 {
                    e.t = t; edges[k] = e; let s = spot(l, t); arches[g].spans.append((nodes[l.nodes[s.k - 1]], nodes[l.nodes[s.k]], t - l.at[s.k - 1])); continue
                }
            }
            let kind = net.kinds[s.way], id = arches.count
            arches.append(Arch(id: id, a: e.a, b: e.b, position: s.p, direction: s.direction, width: kind == .path ? 7 : kind == .tertiary ? 11 : 9, spans: [(nodes[l.nodes[s.k - 1]], nodes[l.nodes[s.k]], e.t - l.at[s.k - 1])]))
            border[e.a].append(id); border[e.b].append(id)
        }

        // Каждый кусок дороги запоминает свою зону.
        var marks: [Int: [Edge]] = [:]; for e in edges { marks[e.i, default: []].append(e) }
        for (i, l) in links.enumerated() {
            let k = knots(i); guard let z0 = k.first?.zone else { continue }
            let own = (marks[i] ?? []).sorted { $0.t < $1.t }; func zone(_ t: Double) -> Int { own.last { $0.t <= t }?.b ?? z0 }
            for j in 1..<l.nodes.count {
                let a = nodes[l.nodes[j - 1]], b = nodes[l.nodes[j]], t0 = l.at[j - 1], t1 = l.at[j], len = t1 - t0; let within = own.filter { $0.t > t0 && $0.t <= t1 }
                if Self.before(a, b) { cuts[Span(a: a, b: b)] = [(0, zone(t0))] + within.map { ($0.t - t0, $0.b) } }
                else { let rev = within.reversed().map { (t: len - ($0.t - t0), zone: $0.a) }; cuts[Span(a: b, b: a)] = [(0, zone(t1))] + rev }
            }
            for (j, n) in l.nodes.enumerated() where tone[nodes[n]] == nil { tone[nodes[n]] = (zone(l.at[j]), k.map { $0.d + abs($0.t - l.at[j]) }.min()!) }
        }
        draw(net); paint(from: old, genres, first: first, seed: seed)
    }

    /// Круги длиной с дорожку стадиона, на которых не больше трёх перекрёстков.
    private static func rings(_ ends: [(Int, Int)], _ length: [Double]) -> [[(i: Int, forward: Bool)]] {
        let fits = 330.0...700; var at: [Int: [Int]] = [:], out: [[(i: Int, forward: Bool)]] = []
        for (i, e) in ends.enumerated() { if e.0 == e.1 { if fits.contains(length[i]) { out.append([(i, true)]) } } else { at[e.0, default: []].append(i); at[e.1, default: []].append(i) } }
        func other(_ i: Int, _ n: Int) -> Int { ends[i].0 == n ? ends[i].1 : ends[i].0 }
        for (i, e) in ends.enumerated() where e.0 != e.1 { for j in at[e.1]! where j > i {
            let c = other(j, e.1); if c == e.0 { if fits.contains(length[i] + length[j]) { out.append([(i, true), (j, ends[j].0 == e.1)]) }; continue }
            for k in at[c]! where k > i && k != j && other(k, c) == e.0 && fits.contains(length[i] + length[j] + length[k]) { out.append([(i, true), (j, ends[j].0 == e.1), (k, ends[k].0 == c)]) }
        } }
        return out
    }

    /// Дороги для карты: новые куски, порезанные границами зон.
    private mutating func draw(_ net: PathNetwork) {
        scraps = []; var done = Set(drawn)
        for w in net.ways {
            var line: [P2] = [], zone: Int?
            func flush() { if line.count > 1 { if let z = zone { pieces.append(Piece(points: line, zone: z)) } else { scraps.append(line) } }; line = [] }
            for (a, b) in zip(w.points, w.points.dropFirst()) where a != b {
                let on = Self.before(a, b), s = on ? Span(a: a, b: b) : Span(a: b, b: a)
                guard done.insert(s).inserted else { flush(); continue }
                guard let c = cuts[s] else { if zone != nil { flush() }; zone = nil; if line.isEmpty { line = [a] }; line.append(b); continue }
                let len = simd_distance(a, b), parts = c.indices.map { k in (from: c[k].t, to: k + 1 < c.count ? c[k + 1].t : len, zone: c[k].zone) }
                for x in on ? parts : parts.reversed().map({ (len - $0.to, len - $0.from, $0.zone) }) {
                    if zone != x.zone || line.isEmpty { flush(); zone = x.zone; line = [a + (b - a) * (x.from / len)] }
                    line.append(a + (b - a) * (x.to / len))
                }
            }
            flush()
        }
        drawn = Array(done.filter { cuts[$0] != nil })
    }
    private var drawn: [Span] = []

    // MARK: жанры

    /// Раздаёт жанры новым зонам: соседи разные, вокруг каждой зоны ни один жанр не занимает больше половины арок.
    private mutating func paint(from old: Int, _ genres: GenreSet, first: Genre, seed: UInt64) {
        let list = genres.list, shift = Int(seed % 97), new = Array(old..<zones.count); guard !new.isEmpty else { return }
        let n = list.count; var free = new.filter { $0 > 0 }
        // Соседи каждой зоны и сколько с каждым общих арок. Цвет - номер в наборе, у сюрприза и чужого жанра своего нет.
        let near = zones.indices.map { z in Dictionary(grouping: border[z], by: { arches[$0].beyond(z) }).filter { $0.key != z }.map { (z: $0.key, w: Double($0.value.count)) }.sorted { $0.z < $1.z } }
        var tint = zones.map { z in z.surprise ? -1 : list.firstIndex(of: z.genre) ?? -1 }, r = SeededRandom(seed &+ UInt64(old))
        var sum = [0.0, 0, 0, 0, 0]
        func cost(_ z: Int) -> Double {
            for k in sum.indices { sum[k] = 0 }; var all = 0.0, same = 0.0
            for (y, w) in near[z] { all += w; let t = tint[y]; if t < 0 { continue }; sum[t] += w; if t == tint[z] { same += min(w, 3) } }
            guard all > 1 else { return 6 * same }
            // Больше половины с округлением вверх - уже перекос, и чем он сильнее, тем хуже.
            var top = 0.0, kinds = 0; for k in 0..<n { top = max(top, sum[k]); if sum[k] > 0 { kinds += 1 } }
            let over = max(0, top - (all / 2).rounded(.up)); return 6 * same + 5 * over + (over > 0 ? 3 : 0) + max(0, top - all / 2) + 0.6 * Double(max(0, min(n - 1, near[z].count) - kinds))
        }
        func around(_ z: Int) -> Double { near[z].reduce(cost(z)) { $0 + cost($1.z) } }
        // Отжиг: сначала берём и худшие цвета, к концу только лучшие.
        func anneal(_ turns: Int, _ hot: Double) {
            guard n > 1 else { return }
            for turn in 0..<turns {
                let heat = turn > turns - 20 ? 0 : hot * pow(0.03, Double(turn) / Double(turns))
                for z in free {
                    let was = tint[z], c = around(z); tint[z] = (was + 1 + min(n - 2, Int(r.unit() * Double(n - 1)))) % n
                    let d = around(z) - c; if d > 0, heat == 0 || r.unit() >= exp(-d / heat) { tint[z] = was }
                }
            }
        }
        for z in free { tint[z] = min(n - 1, Int(r.unit() * Double(n))) }
        anneal(120, 4)
        // Сюрпризы: примерно каждая шестая зона, у любой зоны не больше одного такого соседа. Сначала там, где соседям не хватило разных жанров.
        let clash = zones.indices.map { z in near[z].filter { tint[$0.z] == tint[z] }.count }; var count = zones[..<old].filter(\.surprise).count
        for z in free.sorted(by: { (-clash[$0], $0) < (-clash[$1], $1) }) where count * 6 + 3 < zones.count && !near[z].isEmpty {
            guard !near[z].contains(where: { x in zones[x.z].surprise || near[x.z].contains { $0.z != z && zones[$0.z].surprise } }) else { continue }
            zones[z] = Zone(center: zones[z].center, surprise: true, genre: first); tint[z] = -1; count += 1
        }
        free.removeAll { zones[$0].surprise }; anneal(200, 3)
        for z in free { zones[z].genre = list[max(0, tint[z])] }
        let rare = Genre.allCases.filter { !list.contains($0) }
        for z in new where zones[z].surprise {
            let near = neighbours(z).filter { !zones[$0].surprise }.map { zones[$0].genre }; zones[z].genre = rare.isEmpty ? list.min { a, b in (near.filter { $0 == a }.count, (a.rawValue + shift) % 5) < (near.filter { $0 == b }.count, (b.rawValue + shift) % 5) }! : rare[(z + shift) % rare.count]
        }
    }
}

/// Очередь от меньшего к большему.
struct Heap {
    private var a: [(d: Double, n: Int)] = []
    mutating func push(_ d: Double, _ n: Int) { a.append((d, n)); var i = a.count - 1; while i > 0, a[(i - 1) / 2].d > a[i].d { a.swapAt(i, (i - 1) / 2); i = (i - 1) / 2 } }
    mutating func pop() -> (d: Double, n: Int)? {
        guard let top = a.first else { return nil }; let last = a.removeLast(); guard !a.isEmpty else { return top }; a[0] = last; var i = 0
        while true { var m = i; for c in [2 * i + 1, 2 * i + 2] where c < a.count && a[c].d < a[m].d { m = c }; if m == i { return top }; a.swapAt(i, m); i = m }
    }
}
