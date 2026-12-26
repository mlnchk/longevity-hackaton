import Foundation
import simd

/// Мир пробежки: дороги поделены на зоны, внутри зоны один жанр, на каждой границе зон арка.
/// Зоны - ячейки Вороного по метрам вдоль дорог. Что намечено, больше не меняется: новая карта только добавляет зоны.
struct World: Sendable {
    struct Zone: Sendable { let center: P2, surprise: Bool; fileprivate(set) var genre: Genre }
    /// Граница двух зон. `direction` смотрит из `a` в `b`, `side` - арка в переулке короче 300 м. Улица и тротуар рядом делят одну арку, поэтому кусков дороги под ней бывает несколько.
    struct Arch: Sendable {
        let id: Int, a: Int, b: Int, side: Bool; fileprivate(set) var position: P2; let direction: Double; fileprivate(set) var width: Double
        /// Насколько дальний из кусков отстоит вбок от середины арки.
        fileprivate(set) var reach = 0.0, spans: [(span: Span, t: Double)]
        func beyond(_ z: Int) -> Int { z == a ? b : a }
    }
    /// Арка внутри зоны: жанр тот же, вступает соло.
    struct Solo: Sendable { let zone: Int, position: P2, direction: Double, width: Double, span: Span, t: Double }
    struct Piece: Sendable { let points: [P2], zone: Int }

    private(set) var zones: [Zone] = [], arches: [Arch] = [], pieces: [Piece] = []
    /// Обрывки дорог без связи с сетью.
    private(set) var scraps: [[P2]] = []
    /// Зона -> арки на её границе.
    private(set) var border: [[Int]] = [], solos: [Solo] = []

    private var tone: [P2: (zone: Int, far: Double)] = [:]
    /// Кусок дороги от меньшей точки к большей: с какого метра какая зона.
    private var cuts: [Span: [(t: Double, zone: Int)]] = [:]

    func neighbours(_ z: Int) -> [Int] { Array(Set(border[z].map { arches[$0].beyond(z) })).sorted() }
    func zone(node p: P2) -> Int? { tone[p]?.zone }
    /// Зона под ногами. `nil` на обрывке дороги.
    func zone(_ f: Foot, _ net: PathNetwork) -> Int? {
        let s = net.span(net.nodes[f.a], net.nodes[f.b]); guard let c = cuts[s] else { return nil }
        let t = simd_distance(s.a, f.point); return c.last { $0.t <= t }?.zone ?? c[0].zone
    }

    // MARK: разметка

    /// Дорога между перекрёстками.
    private struct Link { let nodes: [Int], at: [Double], ways: [Int], open: (Bool, Bool); var length: Double { at.last! } }
    private struct Knot { let t: Double, d: Double, zone: Int }

    /// Размечает дороги, которых ещё нет в мире. `size` - метры поперёк зоны.
    mutating func grow(_ net: PathNetwork, from start: P2, size: Double, genres: GenreSet, first: Genre, seed: UInt64) {
        let nodes = net.nodes, near = nodes.indices.map { n in Array(Set(net.edges[n].map(\.to))).sorted() }
        func known(_ a: Int, _ b: Int) -> Bool { cuts[net.span(nodes[a], nodes[b])] != nil }
        // Новая точка на уже размеченном куске узнаёт свою зону.
        for n in nodes.indices where tone[nodes[n]] == nil { for m in near[n] { let s = net.span(nodes[n], nodes[m]); if let c = cuts[s] {
            let t = simd_distance(s.a, nodes[n]); tone[nodes[n]] = (c.last { $0.t <= t }?.zone ?? c[0].zone, min((tone[s.a]?.far ?? 0) + t, (tone[s.b]?.far ?? 0) + s.length - t)); break
        } } }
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
            // У перекрёстка с большой улицей арка стояла бы на проезжей части. Вдоль улицы можно.
            switch net.kinds[s.way] {
            case .path, .major: return true
            case .street, .road, .tertiary: return net.nearest(s.p, in: wide, within: 12).map { abs(cos(angleDiff($0.direction, s.direction))) > 0.8 } ?? true
            default: return false
            }
        }
        let wide = net.ways.filter { $0.kind == .major } + net.majors
        /// Ближайшее к `t` место для арки между `lo` и `hi`.
        func settle(_ l: Link, _ t: Double, _ lo: Double, _ hi: Double) -> Double? {
            for d in stride(from: 0.0, through: max(t - lo, hi - t), by: 3) { for x in [t - d, t + d] where x >= lo && x <= hi && calm(l, x) { return x } }; return nil
        }

        // Ближе 60 м от старта арке не место.
        let begin = zones.first?.center ?? net.foot(start, within: 300)?.point ?? start
        func clear(_ l: Link, _ t: Double) -> Bool { simd_distance(spot(l, t).p, begin) >= Self.quiet }
        // Перекрёстки, между которыми арку поставить негде, всегда в одной зоне.
        var parent = Array(nodes.indices); func top(_ n: Int) -> Int { var n = n; while parent[n] != n { n = parent[n] }; return n }
        var held: [Int: Int] = [:]; for l in links { for n in [l.nodes[0], l.nodes.last!] { if let t = tone[nodes[n]] { held[n] = t.zone } } }
        for l in links where !stride(from: 0, through: l.length, by: 3).contains(where: { calm(l, $0) && clear(l, $0) }) {
            let a = top(l.nodes[0]), b = top(l.nodes.last!); guard a != b else { continue }
            if let x = held[a], let y = held[b], x != y { continue }; parent[b] = a; held[a] = held[a] ?? held[b]
        }
        let ends = links.map { (top($0.nodes[0]), top($0.nodes.last!)) }
        var touch: [Int: [Int]] = [:]; for (i, e) in ends.enumerated() { touch[e.0, default: []].append(i); if e.1 != e.0 { touch[e.1, default: []].append(i) } }

        // Улицы: на перекрёстке дорога продолжается туда, где прямее всего. Полосы и тротуар одной улицы держатся вместе.
        struct End { let i: Int, head: Bool }
        func at(_ e: End, _ d: Double) -> P2 { spot(links[e.i], e.head ? d : links[e.i].length - d).p }
        func out(_ e: End) -> P2 { let v = at(e, min(25, links[e.i].length * 0.8)) - at(e, 0); return v / max(0.01, simd_length(v)) }
        let names = Dictionary(net.ways.compactMap { w in w.name.map { (w.id, $0) } }, uniquingKeysWith: { a, _ in a })
        var tips: [Int: [End]] = [:]; for i in links.indices where links[i].ways[0] != PathNetwork.link && ends[i].0 != ends[i].1 { tips[ends[i].0, default: []].append(End(i: i, head: true)); tips[ends[i].1, default: []].append(End(i: i, head: false)) }
        var chain = Array(links.indices); func root(_ i: Int) -> Int { var i = i; while chain[i] != i { chain[i] = chain[chain[i]]; i = chain[i] }; return i }
        func join(_ a: Int, _ b: Int) { let x = root(a), y = root(b); if x != y { chain[max(x, y)] = min(x, y) } }
        func beside(_ e: End, _ f: End) -> Bool {
            let l = min(40, links[e.i].length * 0.8, links[f.i].length * 0.8), wide = simd_distance(at(e, l), at(f, l)); guard e.i != f.i, simd_dot(out(e), out(f)) > 0.94, wide < 30 else { return false }
            return wide - simd_distance(at(e, 0), at(f, 0)) < 6
        }
        var crossings: [(sides: [[End]], pairs: [(Int, Int)], loose: [Int])] = []
        for x in tips.keys.sorted() {
            var g: [[End]] = []; for e in tips[x]! { if let k = g.firstIndex(where: { $0.contains { beside($0, e) } }) { g[k].append(e); join(g[k][0].i, e.i) } else { g.append([e]) } }
            var free = Set(g.indices), pairs: [(Int, Int)] = []
            if g.count == 2 { join(g[0][0].i, g[1][0].i); continue }
            var fits: [(cost: Double, a: Int, b: Int)] = []
            for a in g.indices { for b in g.indices where b > a { let turn = acos(max(-1, min(1, -simd_dot(out(g[a][0]), out(g[b][0]))))); if turn < Self.bend {
                let p = links[g[a][0].i].ways[0], q = links[g[b][0].i].ways[0]; fits.append((turn + (names[p] == names[q] ? 0 : 0.15) + (net.kinds[p] == net.kinds[q] ? 0 : 0.1), a, b))
            } } }
            for f in fits.sorted(by: { ($0.cost, $0.a, $0.b) < ($1.cost, $1.a, $1.b) }) where free.contains(f.a) && free.contains(f.b) { free.remove(f.a); free.remove(f.b); pairs.append((f.a, f.b)); join(g[f.a][0].i, g[f.b][0].i) }
            crossings.append((g, pairs, free.sorted()))
        }
        var box: [Int: (P2, P2)] = [:]; for i in links.indices { for n in [links[i].nodes[0], links[i].nodes.last!] { let p = nodes[n], b = box[root(i)] ?? (p, p); box[root(i)] = (simd_min(b.0, p), simd_max(b.1, p)) } }
        func extent(_ i: Int) -> Double { let b = box[root(i)]!; return simd_distance(b.0, b.1) }
        // Для зоны поворот стоит `turn` метров, а длинная улица короче, чем на самом деле: зоны вытянуты вдоль улиц, их границы стоят за поворотами. Из двух улиц, что пересекаются насквозь, меньшая прерывается с одной стороны.
        var lump = links.map { _ in (0.0, 0.0) }; func bar(_ e: [End]) { for x in e { if x.head { lump[x.i].0 = Self.turn } else { lump[x.i].1 = Self.turn } } }
        for c in crossings {
            let p = c.pairs.sorted { (-extent(c.sides[$0.0][0].i), $0.0) < (-extent(c.sides[$1.0][0].i), $1.0) }
            for x in p.dropFirst() { bar(c.sides[max(x.0, x.1)]) }; for k in c.loose where !p.isEmpty { bar(c.sides[k]) }
        }
        // Центры зон встают по настоящим метрам, а делят дороги между собой уже по этим.
        let bars = lump; lump = links.map { _ in (0, 0) }; var pull = links.map { _ in 1.0 }, cost = links.map(\.length)

        var far: [Int: (d: Double, zone: Int)] = [:], inside: [Int: [(t: Double, zone: Int)]] = [:]
        func spread(_ from: [(n: Int, d: Double, zone: Int)]) {
            var heap = Heap(); func offer(_ n: Int, _ d: Double, _ z: Int) { if held[n] == nil, d < far[n]?.d ?? .infinity { far[n] = (d, z); heap.push(d, n) } }
            for f in from { if held[f.n] == nil { offer(f.n, f.d, f.zone) } else { heap.push(far[f.n]!.d, f.n) } }
            while let (d, n) = heap.pop() { guard let x = far[n], d <= x.d else { continue }; for i in touch[n] ?? [] where inside[i] == nil { offer(ends[i].0 == n ? ends[i].1 : ends[i].0, d + cost[i], x.zone) } }
        }
        for (n, z) in held { far[n] = (tone[nodes[n]]?.far ?? 0, z) }
        spread(held.map { ($0.key, 0, $0.value) }.sorted { $0.0 < $1.0 })
        let old = zones.count
        func centre(_ i: Int, _ t: Double) {
            let z = zones.count; zones.append(Zone(center: spot(links[i], t).p, surprise: false, genre: first)); border.append([]); inside[i, default: []].append((t, z)); inside[i]!.sort { $0.t < $1.t }
            let own = inside[i]!; if own[0].zone == z || own.count == 1 { spread([(ends[i].0, lump[i].0 + own[0].t * pull[i], own[0].zone)]) }; if own.last!.zone == z { spread([(ends[i].1, lump[i].1 + (links[i].length - own.last!.t) * pull[i], own.last!.zone)]) }
        }
        func knots(_ i: Int, _ lumps: Bool = true) -> [Knot] {
            let lump = lumps ? lump[i] : (0, 0)
            return (far[ends[i].0].map { [Knot(t: 0, d: $0.d + lump.0, zone: $0.zone)] } ?? []) + (inside[i] ?? []).map { Knot(t: $0.t, d: 0, zone: $0.zone) } + (far[ends[i].1].map { [Knot(t: links[i].length, d: $0.d + lump.1, zone: $0.zone)] } ?? [])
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
            round.formUnion(ring.map(\.i)); let all = ring.reduce(0) { $0 + links[$1.i].length }, want = genres.list.count > 2 ? 3 : 2
            var s = 0.0, begin = 0.0; for x in ring { if let c = inside[x.i]?.first { begin = s + (x.forward ? c.t : links[x.i].length - c.t) }; s += links[x.i].length }
            // На коротком круге третья зона встала бы вплотную к старту.
            let standing = ring.contains { inside[$0.i] != nil }, n = all / Double(want) < 125 ? 2 : want; lit.insert(part[ends[ring[0].i].0]!)
            for k in (standing ? 1 : 0)..<n {
                var t = (begin + all * Double(k) / Double(n)).truncatingRemainder(dividingBy: all)
                for x in ring { let l = links[x.i].length; if t <= l {
                    let t = x.forward ? t : l - t, k = knots(x.i), d = k.map { $0.d + abs($0.t - t) * pull[x.i] }.min() ?? .infinity; if d >= 100 { centre(x.i, t) }; break
                }; t -= l }
            }
        }
        for p in metres.indices where !lit.contains(p) && metres[p] >= 300 {
            let i = links.indices.filter { part[ends[$0].0] == p }.min { simd_distance(nodes[links[$0].nodes[0]], start) < simd_distance(nodes[links[$1].nodes[0]], start) }!; centre(i, 0)
        }
        // Остальные центры: в `size` метрах от прежних, начиная с ближних к старту.
        while true {
            var best: (d: Double, i: Int, t: Double)?
            for i in links.indices where !round.contains(i) {
                let k = knots(i, false), tip = near[links[i].nodes.last!].count == 1 || near[links[i].nodes[0]].count == 1
                for (x, y) in zip(k, k.dropFirst()) where (x.d + y.d + (y.t - x.t) * pull[i]) / 2 >= size * (tip ? 1.3 : 1) {
                    let t = min(y.t, max(x.t, x.d < size ? x.t + (size - x.d) / pull[i] : y.d < size ? y.t - (size - y.d) / pull[i] : (x.t + y.t) / 2)), d = simd_distance(spot(links[i], t).p, start); guard min(x.d + (t - x.t) * pull[i], y.d + (y.t - t) * pull[i]) >= size * 0.6 else { continue }
                    if d < best?.d ?? .infinity { best = (d, i, t) }
                }
            }
            guard let b = best else { break }; centre(b.i, b.t)
        }

        lump = bars; pull = links.indices.map { extent($0) >= 300 ? Self.along : 1 }; cost = links.indices.map { links[$0].length * pull[$0] + lump[$0].0 + lump[$0].1 }
        for n in Array(far.keys) where held[n] == nil { far[n] = nil }
        spread(held.map { ($0.key, 0, $0.value) }.sorted { $0.0 < $1.0 } + inside.sorted { $0.key < $1.key }.flatMap { i, c in [(ends[i].0, lump[i].0 + c[0].t * pull[i], c[0].zone), (ends[i].1, lump[i].1 + (links[i].length - c.last!.t) * pull[i], c.last!.zone)] })

        // Граница, идущая вдоль улицы, пересекла бы подряд все проезды. Перекрёсток на границе переходит в ту зону, с которой у него больше дорог, если прежняя зона от этого не рвётся: арок между двумя зонами становится меньше.
        var home: [Int: [(i: Int, zone: Int)]] = [:]; for (i, c) in inside { for x in c { home[x.zone, default: []].append((i, x.zone)) } }
        /// Зона на другом конце дороги от перекрёстка `n`.
        func across(_ i: Int, _ n: Int) -> Int? { if let c = inside[i] { return ends[i].0 == n ? c[0].zone : c.last!.zone }; return far[ends[i].0 == n ? ends[i].1 : ends[i].0]?.zone }
        /// Метры от центра зоны до её перекрёстков, если перекрёсток `out` из неё убрать.
        func walk(_ z: Int, without out: Int?) -> [Int: Double] {
            var d: [Int: Double] = [:], heap = Heap(); func offer(_ n: Int, _ x: Double) { if n != out, far[n]?.zone == z, x < d[n] ?? .infinity { d[n] = x; heap.push(x, n) } }
            for h in home[z] ?? [] { let c = inside[h.i]!; if c[0].zone == z { offer(ends[h.i].0, lump[h.i].0 + c[0].t * pull[h.i]) }; if c.last!.zone == z { offer(ends[h.i].1, lump[h.i].1 + (links[h.i].length - c.last!.t) * pull[h.i]) } }
            while let (x, n) = heap.pop() { guard x <= d[n]! else { continue }; for i in touch[n]! where inside[i] == nil { offer(ends[i].0 == n ? ends[i].1 : ends[i].0, x + cost[i]) } }
            return d
        }
        var members: [Int: Int] = [:]; for (_, f) in far { members[f.zone, default: 0] += 1 }
        for _ in 0..<6 {
            var moved = false
            for n in far.keys.sorted() where held[n] == nil && !round.contains(where: { ends[$0].0 == n || ends[$0].1 == n }) {
                let z = far[n]!.zone; guard z >= old else { continue }; var count: [Int: Int] = [:]; for i in touch[n]! where ends[i].0 != ends[i].1 { if let y = across(i, n) { count[y, default: 0] += 1 } }
                guard let best = count.filter({ $0.key != z && $0.key >= old }).max(by: { ($0.value, -$0.key) < ($1.value, -$1.key) }), best.value > count[z] ?? 0 else { continue }
                let reach = touch[n]!.compactMap { i -> Double? in guard ends[i].0 != ends[i].1, across(i, n) == best.key else { return nil }; if let c = inside[i] { return ends[i].0 == n ? lump[i].0 + c[0].t * pull[i] : lump[i].1 + (links[i].length - c.last!.t) * pull[i] }; return far[ends[i].0 == n ? ends[i].1 : ends[i].0]!.d + cost[i] }.min()!
                guard reach < size, walk(z, without: n).count == members[z]! - 1 else { continue }
                far[n] = (reach, best.key); members[z]! -= 1; members[best.key, default: 0] += 1; moved = true
            }
            if !moved { break }
        }
        for z in old..<zones.count { for (n, d) in walk(z, without: nil) where held[n] == nil { far[n] = (d, z) } }

        // Границы зон и арки на них.
        struct Edge { let i: Int, lo: Double, hi: Double, a: Int, b: Int; var t: Double }
        var edges: [Edge] = []
        for i in links.indices { let k = knots(i); for (x, y) in zip(k, k.dropFirst()) where x.zone != y.zone {
            var t = min(y.t, max(x.t, (x.t + y.t + (y.d - x.d) / pull[i]) / 2))
            // За поворотом с улицы арка стоит сразу, иначе подальше от перекрёстков.
            let head = x.t == 0 && lump[i].0 > 0, tail = y.t == links[i].length && lump[i].1 > 0, l = links[i].length
            if head, !tail || t < l / 2 { t = min(Self.corner, l / 2) } else if tail { t = max(l - Self.corner, l / 2) } else if y.t - x.t > 130 { t = min(y.t - 50, max(x.t + 50, t)) }
            var place = settle(links[i], t, x.t, y.t)
            if let p = place, !clear(links[i], p) { place = stride(from: x.t, through: y.t, by: 3).filter { clear(links[i], $0) && calm(links[i], $0) }.min { abs($0 - p) < abs($1 - p) } ?? p }
            edges.append(Edge(i: i, lo: x.t, hi: y.t, a: x.zone, b: y.zone, t: place ?? t))
        } }
        /// Место на куске OpenStreetMap: он останется прежним, даже если сеть догрузится.
        func mark(_ l: Link, _ t: Double) -> (span: Span, t: Double) { let s = spot(l, t), x = net.span(nodes[l.nodes[s.k - 1]], nodes[l.nodes[s.k]]); return (x, simd_distance(x.a, s.p)) }
        let built = arches.count
        func rank(_ e: Edge) -> Int { switch net.kinds[spot(links[e.i], e.t).way] { case .path: 0; case .street: 1; case .road, .tertiary: 2; default: 3 } }
        for k in edges.indices.sorted(by: { (rank(edges[$0]), $0) < (rank(edges[$1]), $1) }) {
            var e = edges[k]; let l = links[e.i], s = spot(l, e.t); if s.way == PathNetwork.link { continue }; let major = net.kinds[s.way] == .major, u = P2(cos(s.direction), sin(s.direction))
            // Тротуар рядом с улицей: арка общая, граница на обоих в одном месте.
            if let g = arches.indices.first(where: { g in
                let q = arches[g], v = P2(cos(q.direction), sin(q.direction)); guard Set([q.a, q.b]) == [e.a, e.b], simd_distance(q.position, s.p) < 50, abs(simd_dot(u, v)) > 0.8, (simd_dot(u, v) > 0) == (q.a == e.a) else { return false }
                return abs(simd_dot(s.p - q.position, P2(-v.y, v.x))) < (major || q.width > 12 ? 30 : q.width / 2 + 9)
            }) {
                let q = arches[g], v = P2(cos(q.direction), sin(q.direction)); func off(_ t: Double) -> Double { abs(simd_dot(spot(l, t).p - q.position, v)) }
                if let t = stride(from: e.lo, through: e.hi, by: 1).filter({ calm(l, $0) }).min(by: { off($0) < off($1) }), off(t) < 6 {
                    e.t = t; edges[k] = e; arches[g].spans.append(mark(l, t)); continue
                }
            }
            let kind = net.kinds[s.way], id = arches.count
            arches.append(Arch(id: id, a: e.a, b: e.b, side: extent(e.i) < 300, position: s.p, direction: s.direction, width: Self.width(kind), spans: [mark(l, e.t)]))
            border[e.a].append(id); border[e.b].append(id)
        }

        // Большая улица без отдельной дорожки: арка во всю ширину, с тротуара до тротуара. Стоит над дорожкой - засчитывается и с дальних полос.
        for g in arches.indices.dropFirst(built) {
            let a = arches[g], v = P2(-sin(a.direction), cos(a.direction)), off = a.spans.map { simd_dot($0.span.a + ($0.span.b - $0.span.a) * ($0.t / max(0.01, $0.span.length)) - a.position, v) }
            if a.width > 12 { let lo = off.min()!, hi = off.max()!; arches[g].position += v * ((lo + hi) / 2); arches[g].width = min(36, hi - lo + a.width); arches[g].reach = (hi - lo) / 2 } else { arches[g].reach = off.map(abs).max()! }
        }

        // Каждый кусок дороги запоминает свою зону.
        var fresh: [Span: [(t: Double, zone: Int)]] = [:]
        var marks: [Int: [Edge]] = [:]; for e in edges { marks[e.i, default: []].append(e) }
        for (i, l) in links.enumerated() {
            let k = knots(i); guard let z0 = k.first?.zone else { continue }
            let own = (marks[i] ?? []).sorted { $0.t < $1.t }; func zone(_ t: Double) -> Int { own.last { $0.t <= t }?.b ?? z0 }
            for j in 1..<l.nodes.count {
                let a = nodes[l.nodes[j - 1]], b = nodes[l.nodes[j]], t0 = l.at[j - 1], t1 = l.at[j], len = t1 - t0; let within = own.filter { $0.t > t0 && $0.t <= t1 }
                let x = net.span(a, b), from = simd_distance(x.a, a), back = simd_distance(x.a, b)
                if from < back { fresh[x, default: []] += [(from, zone(t0))] + within.map { (from + $0.t - t0, $0.b) } }
                else { fresh[x, default: []] += [(back, zone(t1))] + within.map { (back + len - ($0.t - t0), $0.a) } }
            }
            for (j, n) in l.nodes.enumerated() where tone[nodes[n]] == nil { tone[nodes[n]] = (zone(l.at[j]), k.map { $0.d + abs($0.t - l.at[j]) * pull[i] }.min()!) }
        }
        for (x, c) in fresh { var out: [(t: Double, zone: Int)] = []; for p in c.sorted(by: { $0.t < $1.t }) where out.last?.zone != p.zone { out.append(p) }; out[0].t = 0; cuts[x] = out }

        // Арки-соло: внутри зоны, не ближе 150 м от других арок, на самых ходовых дорогах и там, где можно кружить.
        var strips: [Int: [Strip]] = [:]
        for i in links.indices { let k = knots(i); guard let z0 = k.first?.zone, kindOf[pair(links[i].nodes[0], links[i].nodes[1])] != PathNetwork.link else { continue }
            var from = 0.0, z = z0, shut = false; for e in (marks[i] ?? []).sorted(by: { $0.t < $1.t }) + [] { strips[z, default: []].append(Strip(i: i, lo: from, hi: e.t, a: shut ? nil : ends[i].0, b: nil, corner: lump[i].0 > 0)); from = e.t; z = e.b; shut = true }
            strips[z, default: []].append(Strip(i: i, lo: from, hi: links[i].length, a: shut ? nil : ends[i].0, b: ends[i].1, corner: lump[i].1 > 0))
        }
        for z in old..<zones.count {
            for (i, t) in Self.solos(strips[z] ?? [], { i, t in calm(links[i], t) ? spot(links[i], t).p : nil }, avoid: border[z].map { arches[$0].position }, start: z == 0 ? begin : nil) {
                let s = spot(links[i], t), m = mark(links[i], t); solos.append(Solo(zone: z, position: s.p, direction: s.direction, width: Self.width(net.kinds[s.way]), span: m.span, t: m.t))
            }
        }
        draw(net); paint(from: old, genres, first: first, seed: seed)
    }

    /// Ближе к старту арок нет.
    static let quiet = 60.0
    /// Поворот круче - уже другая улица. За поворотом арка стоит в `corner` метрах.
    static let bend = 35 * Double.pi / 180, corner = 28.0
    /// Сколько метров стоит поворот и метр длинной улицы, когда зоны делят дороги.
    static let turn = 200.0
    static let along = 0.6
    private static func width(_ k: Way.Kind?) -> Double { switch k { case .path: 7; case .tertiary: 11; case .major: 18; default: 9 } }

    /// Кусок дороги внутри одной зоны. Конец без узла - граница зоны, там арка.
    private struct Strip { let i: Int, lo: Double, hi: Double, a: Int?, b: Int?, corner: Bool; var length: Double { hi - lo } }
    /// Места арок-соло в одной зоне: дорога и метры на ней.
    private static func solos(_ strips: [Strip], _ spot: (Int, Double) -> P2?, avoid: [P2], start: P2?) -> [(Int, Double)] {
        var at: [Int: [Int]] = [:]; for (k, s) in strips.enumerated() { if let a = s.a { at[a, default: []].append(k) }; if let b = s.b { at[b, default: []].append(k) } }
        /// Метры от мест `from` до узлов зоны и куски, по которым к ним пришли.
        func spread(_ from: [(node: Int, d: Double)]) -> (d: [Int: Double], via: [Int: Int]) {
            var d: [Int: Double] = [:], via: [Int: Int] = [:], heap = Heap(); for f in from where f.d < d[f.node] ?? .infinity { d[f.node] = f.d; heap.push(f.d, f.node) }
            while let (x, n) = heap.pop() { guard x <= d[n]! else { continue }; for k in at[n] ?? [] { guard let a = strips[k].a, let b = strips[k].b else { continue }; let m = a == n ? b : a, y = x + strips[k].length; if y < d[m] ?? .infinity { d[m] = y; via[m] = k; heap.push(y, m) } } }
            return (d, via)
        }
        // Сколько путей от арки до арки проходит по каждому куску.
        let doors = strips.indices.filter { strips[$0].a == nil || strips[$0].b == nil }; var use = [Double](repeating: 0, count: strips.count), pairs = 0.0
        for k in doors.prefix(16) { guard let n = strips[k].a ?? strips[k].b else { continue }; let s = spread([(n, strips[k].length)])
            for j in doors.prefix(16) where j != k { guard var m = strips[j].a ?? strips[j].b, s.d[m] != nil else { continue }; pairs += 1; use[k] += 0.5; use[j] += 0.5; var left = 200; while m != n, let v = s.via[m], left > 0 { use[v] += 1; m = strips[v].a == m ? strips[v].b! : strips[v].a!; left -= 1 } }
        }
        // Тупики отпадают по одному, остаются круги.
        var round = strips.map { $0.a != nil && $0.b != nil }, degree: [Int: Int] = [:]; for (k, s) in strips.enumerated() where round[k] { degree[s.a!, default: 0] += 1; degree[s.b!, default: 0] += 1 }
        while let k = strips.indices.first(where: { round[$0] && strips[$0].a != strips[$0].b && (degree[strips[$0].a!]! < 2 || degree[strips[$0].b!]! < 2) }) { round[k] = false; degree[strips[k].a!]! -= 1; degree[strips[k].b!]! -= 1 }

        var out: [(k: Int, t: Double, p: P2)] = []
        // Не ближе `short` метров к другим аркам. Арка за углом бегуну на прямой не мешает. В больших зонах до пяти арок, чтобы круг внутри зоны не оставался пустым.
        // В мелкой сетке улиц такого места может не быть совсем, тогда до двух арок не ближе 75 м.
        var short = 150.0
        while out.count < 5 {
            var from: [(node: Int, d: Double)] = []; for k in doors { if let n = strips[k].a ?? strips[k].b { from.append((n, strips[k].length + (strips[k].corner ? short : 0))) } }
            for o in out { if let a = strips[o.k].a { from.append((a, o.t - strips[o.k].lo)) }; if let b = strips[o.k].b { from.append((b, strips[o.k].hi - o.t)) } }
            let d = spread(from).d; var best: (score: Double, k: Int, t: Double, p: P2)?
            for (k, s) in strips.enumerated() where s.length > 12 {
                for t in stride(from: s.lo + 6, through: s.hi - 6, by: 12) {
                    let own = out.filter { $0.k == k }.map { abs($0.t - t) }.min() ?? .infinity, gap = min(own, (s.a.map { d[$0] ?? 400 } ?? 0) + t - s.lo, (s.b.map { d[$0] ?? 400 } ?? 0) + s.hi - t)
                    guard gap >= short, out.count < 4 || round[k], let p = spot(s.i, t), start.map({ simd_distance($0, p) >= quiet }) ?? true, !avoid.contains(where: { simd_distance($0, p) < 45 }), !out.contains(where: { simd_distance($0.p, p) < quiet }) else { continue }
                    let score = (pairs > 0 ? use[k] / pairs * 2 : 0) + (round[k] ? 0.5 : 0) + 0.4 * min(1, gap / 160); if score > best?.score ?? 0 { best = (score, k, t, p) }
                }
            }
            guard let b = best else { if out.count < 2, short > 75 { short -= 25; continue }; break }; out.append((b.k, b.t, b.p))
        }
        return out.map { (strips[$0.k].i, $0.t) }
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
        scraps = []; let done = drawn; var seen = Set<Span>()
        for w in net.ways {
            var line: [P2] = [], zone: Int?
            func flush() { if line.count > 1 { if let z = zone { pieces.append(Piece(points: line, zone: z)) } else { scraps.append(line) } }; line = [] }
            for (a, b) in zip(w.points, w.points.dropFirst()) where a != b {
                let s = net.span(a, b); guard !done.contains(s), seen.insert(Span(a, b)).inserted else { flush(); continue }
                guard let c = cuts[s] else { if zone != nil { flush() }; zone = nil; if line.isEmpty { line = [a] }; line.append(b); continue }
                drawn.insert(s); let from = simd_distance(s.a, a), to = simd_distance(s.a, b), on = from < to, lo = min(from, to), hi = max(from, to)
                let parts = c.indices.compactMap { k -> (from: Double, to: Double, zone: Int)? in let x = max(lo, c[k].t), y = k + 1 < c.count ? min(hi, c[k + 1].t) : hi; return y > x ? (x, y, c[k].zone) : nil }
                for x in on ? parts : parts.reversed().map({ ($0.to, $0.from, $0.zone) }) {
                    func at(_ t: Double) -> P2 { a + (b - a) * ((t - from) / (to - from)) }
                    if zone != x.zone || line.isEmpty { flush(); zone = x.zone; line = [at(x.from)] }; line.append(at(x.to))
                }
            }
            flush()
        }
    }
    private var drawn = Set<Span>()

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
