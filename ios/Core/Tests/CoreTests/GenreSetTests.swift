import Foundation
import simd
import Testing
@testable import Core

/// Всё, что бегун видит: дороги, арки, развилки и редкие арки.
func shown(_ r: Run) -> Set<Genre> { Set(r.lanes.map(\.genre) + r.gates.values.map(\.genre) + r.forks.flatMap { $0.exits.map(\.genre) } + r.rares.map(\.gate.genre)) }
func set(_ g: Genre...) -> GenreSet { GenreSet(g)! }
/// Доля пар соседних улиц с разными жанрами, по развилкам.
func mixed(_ r: Run) -> Double { Double(r.forks.filter { Set($0.exits.map(\.genre)).count > 1 }.count) / Double(r.forks.count) }
/// Бежит туда и обратно, пока не появится редкая арка.
func untilRare(_ n: PathNetwork, _ genres: GenreSet) -> Run {
    var me = Runner(n, through: routes["Ang Kaew"]!), r = Run(network: n, seed: 1, start: me.position, genres: genres)
    while r.rares.isEmpty { me.advance(beginnerPace * step); _ = r.move(to: me.position, dt: step) }
    return r
}

@Test func lastGenreCannotBeTurnedOff() {
    var s = set(.funk, .garageRock)
    let funk = s.toggle(.funk), last = s.toggle(.garageRock); #expect(funk); #expect(!last); #expect(s == set(.garageRock)); #expect(GenreSet([]) == nil)
}
@Test func runStartsWithTheGenreTurnedOnLast() throws {
    var s = set(.funk); _ = s.toggle(.orchestral); _ = s.toggle(.hyperpop); #expect(s.first == .hyperpop)
    let r = Run(network: try block(), seed: 1, start: .zero, genres: s); #expect(r.genre == .hyperpop); #expect(r.underfoot == .hyperpop)
    _ = s.toggle(.hyperpop); #expect(s.first == .orchestral, "выключили - снова предыдущий")
    s.lead(.garageRock); #expect(s == set(.garageRock, .orchestral, .funk), "приседы добавляют жанр первым")
}
@Test(arguments: [set(.industrialRock), set(.funk, .industrialRock), set(.garageRock, .orchestral, .funk, .hyperpop), GenreSet(Genre.allCases)!])
func onlyChosenGenresAreOnTheMapAndAllOfThem(genres: GenreSet) throws {
    for n in [try block(), try park()] {
        let r = Run(network: n, seed: 1, start: .zero, genres: genres)
        print("набор \(genres.list.count): развилок с разными жанрами \(Int(mixed(r) * 100))%", Dictionary(grouping: r.gates.values, by: \.genre).mapValues(\.count))
        #expect(shown(r) == Set(genres.list)); #expect(Set(r.gates.values.map(\.genre)) == Set(genres.list)); #expect(r.gates.count > 50)
        #expect(genres.list.count == 1 || mixed(r) > (genres.list.count == 2 ? 0.7 : 0.85))
    }
}
@Test func togglingOnTheRunRepaintsOnlyWhatItHasTo() throws {
    var s = GenreSet(around: .funk), r = untilRare(try park(), s)
    for g in [Genre.industrialRock, .hyperpop, .garageRock, .orchestral, .hyperpop, .funk, .garageRock, .industrialRock, .funk] {
        let old = r, on = !s.contains(g); _ = s.toggle(g); r.pick(s, under: on ? g : nil)
        #expect(shown(r) == Set(s.list)); #expect(on ? r.underfoot == g && r.genre == g : r.genre == old.genre)
        // Выключили жанр: у остальных улиц цвет прежний. Включили: улицы меняются только на новый жанр.
        let moved = zip(old.lanes, r.lanes).filter { $0.genre != $1.genre }; print(on ? "включили" : "выключили", g, "перекрашено \(moved.count) из \(r.lanes.count), разные на развилке \(Int(mixed(r) * 100))%")
        #expect(moved.allSatisfy { on ? $1.genre == g : $0.genre == g }); #expect(!moved.isEmpty)
        // Арки стоят где стояли, у каждой новый номер, если сменился жанр: иначе камера оставит старую.
        #expect(Set(r.gates.values.map(\.position)) == Set(old.gates.values.map(\.position))); #expect(r.gates.allSatisfy { $0.key == $0.value.id })
        for (a, b) in zip(old.rares, r.rares) { #expect(a.number == b.number); #expect((a.id == b.id) == (a.gate.genre == b.gate.genre)) }
    }
}
@Test func roadsLoadedLaterKeepToTheChosenGenres() throws {
    let whole = try block(), part = try PathNetwork(json: clip(150), origin: oldCity); var r = Run(network: part, seed: 1, start: .zero, genres: GenreSet(around: .funk))
    r.pick(set(.garageRock, .industrialRock), under: .garageRock); r.adopt(whole)
    #expect(shown(r) == [.garageRock, .industrialRock]); #expect(r.underfoot == .garageRock)
}
@Test func withoutRoadsArchesAheadAlsoFollowTheChoice() {
    var r = Run(network: .empty(origin: origin), seed: 1, start: .zero, genres: set(.funk)), x = 0.0
    func go(_ metres: Double) { let end = x + metres; while x < end { x += beginnerPace * step; _ = r.move(to: P2(x, 0), dt: step) } }
    go(100); #expect(shown(r) == [.funk])
    r.pick(set(.orchestral, .funk), under: .orchestral); #expect(shown(r) == [.orchestral], "включённый жанр звучит и впереди")
    r.pick(set(.funk)); #expect(shown(r) == [.funk]); #expect(r.underfoot == .funk)
    let was = r.passed.count; go(300); #expect(r.passed.count > was + 3); #expect(Set(r.passed.map(\.gate.genre)).isSubset(of: [.funk, .orchestral]))
}
