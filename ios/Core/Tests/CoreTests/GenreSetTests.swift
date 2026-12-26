import Foundation
import simd
import Testing
@testable import Core

/// Всё, что бегун видит: дороги, арки и развилки.
func shown(_ r: Run) -> Set<Genre> { Set(r.lanes.compactMap(\.genre) + r.gates.values.map(\.genre) + r.forks.flatMap { $0.exits.map(\.genre) }) }
func set(_ g: Genre...) -> GenreSet { GenreSet(g)! }

@Test func lastGenreCannotBeTurnedOff() {
    var s = set(.funk, .garageRock)
    let funk = s.toggle(.funk), last = s.toggle(.garageRock); #expect(funk); #expect(!last); #expect(s == set(.garageRock)); #expect(GenreSet([]) == nil)
}
@Test func runStartsWithTheGenreTurnedOnLast() throws {
    var s = set(.funk); _ = s.toggle(.orchestral); _ = s.toggle(.hyperpop); #expect(s.first == .hyperpop)
    let r = Run(network: try block(), seed: 1, start: .zero, genres: s); #expect(r.genre == .hyperpop)
    _ = s.toggle(.hyperpop); #expect(s.first == .orchestral, "выключили - снова предыдущий")
    s.lead(.garageRock); #expect(s == set(.garageRock, .orchestral, .funk), "приседы добавляют жанр первым")
}
@Test(arguments: [set(.industrialRock), set(.funk, .industrialRock), set(.garageRock, .orchestral, .funk, .hyperpop), GenreSet(Genre.allCases)!])
func onlyChosenGenresAreOnTheMapAndAllOfThem(genres: GenreSet) throws {
    let r = Run(network: try block(), seed: 1, start: .zero, genres: genres), forks = r.forks.filter { simd_length($0.position) < 120 }, mixed = forks.filter { Set($0.exits.map(\.genre)).count > 1 }.count
    print("набор \(genres.list.count): арок \(r.gates.count), развилок с разными жанрами \(mixed) из \(forks.count)")
    #expect(shown(r) == Set(genres.list)); #expect(Set(r.gates.values.map(\.genre)) == Set(genres.list)); #expect(genres.list.count == 1 || Double(mixed) > Double(forks.count) * 0.6)
}
@Test func togglingOnTheRunChangesOnlyTheArchesItHasTo() throws {
    var s = GenreSet(around: .funk), r = Run(network: try block(), seed: 1, start: .zero, genres: s)
    for g in [Genre.industrialRock, .hyperpop, .garageRock, .orchestral, .hyperpop, .funk, .garageRock, .industrialRock, .funk] {
        let old = r, on = !s.contains(g); _ = s.toggle(g); r.pick(s, under: on ? g : nil); #expect(shown(r).isSubset(of: s.list)); #expect(r.genre == (on ? g : old.genre))
        func genres(_ x: Run) -> [[Double]: Genre] { Dictionary(uniqueKeysWithValues: x.gates.values.map { ([$0.position.x, $0.position.y], $0.genre) }) }
        let a = genres(old), b = genres(r); #expect(Set(a.keys) == Set(b.keys), "арки стоят где стояли"); #expect(r.gates.allSatisfy { $0.key == $0.value.id })
        #expect(a.allSatisfy { p, was in b[p] == was || (on ? b[p] == g : was == g) }, "жанр сменили только лишние"); #expect(!on || b.values.contains(g))
    }
}
@Test func withoutRoadsTheArchAheadAlsoFollowsTheChoice() {
    var r = Run(network: .empty(origin: origin), seed: 1, start: .zero, genres: set(.funk)); for k in 0...40 { _ = r.move(to: P2(Double(k), 0), dt: 0.5) }
    #expect(r.gates.values.map(\.genre) == [.funk]); r.pick(set(.orchestral)); #expect(r.gates.values.map(\.genre) == [.orchestral]); #expect(r.gates.allSatisfy { $0.key == $0.value.id })
}
