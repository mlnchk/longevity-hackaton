import Foundation
import simd
import Testing
@testable import Core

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
func worldIsMadeOfTheChosenGenresAndSurprises(genres: GenreSet) throws {
    let n = try block(), w = Run(network: n, seed: 1, start: .zero, genres: genres).world; #expect(Set(w.zones.filter { !$0.surprise }.map(\.genre)) == Set(genres.list)); #expect(w.zones.contains { $0.surprise }); #expect(!w.zones[0].surprise)
    // Три жанра и больше: за аркой почти всегда другой.
    let same = w.arches.filter { w.zones[$0.a].genre == w.zones[$0.b].genre }.count; print("жанров \(genres.list.count): стыков одного жанра \(same) из \(w.arches.count)"); #expect(genres.list.count < 3 || same * 20 < w.arches.count)
}
