/// Жанры, которые бегун хочет слышать: на карте только они. Первый включён последним, с него начинается пробежка.
/// Пустым набор не бывает.
public struct GenreSet: Equatable, Sendable {
    public private(set) var list: [Genre]
    public var first: Genre { list[0] }

    /// Пока человек сам не выбирал: его жанр и ещё два. Funk и industrial rock почти одного цвета, вместе их не предлагаем.
    public init(around g: Genre) {
        let rest: [Genre] = switch g {
        case .funk: [.hyperpop, .orchestral]
        case .hyperpop: [.orchestral, .garageRock]
        case .industrialRock: [.orchestral, .garageRock]
        case .orchestral: [.funk, .hyperpop]
        case .garageRock: [.hyperpop, .orchestral]
        }
        list = [g] + rest
    }
    /// Сохранённый набор. Из пустого списка набор не получается.
    public init?(_ saved: [Genre]) {
        list = []; for g in saved where !list.contains(g) { list.append(g) }
        if list.isEmpty { return nil }
    }
    public func contains(_ g: Genre) -> Bool { list.contains(g) }
    /// Включает или выключает. Последний оставшийся не выключается, тогда ответ `false`.
    public mutating func toggle(_ g: Genre) -> Bool {
        guard contains(g) else { list.insert(g, at: 0); return true }
        guard list.count > 1 else { return false }
        list.removeAll { $0 == g }; return true
    }
    /// Жанр входит в набор и становится первым.
    public mutating func lead(_ g: Genre) { list.removeAll { $0 == g }; list.insert(g, at: 0) }
}
