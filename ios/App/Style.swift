import Core
import SwiftUI

// Весь внешний вид в одном месте: цвета, шрифты, отступы. Экраны берут их отсюда.

func hex(_ v: Int) -> UIColor { UIColor(red: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1) }
/// Чёрный панелей и текста на цвете жанра, второй текст, редкие кольца на карте.
let night = Color(uiColor: hex(0x08080A)), quiet = Color(uiColor: hex(0xC9CAD1)), rareTint = Color(uiColor: hex(0xA259FF))
/// Акцент онбординга, рывок и спад темпа.
let sun = Color(red: 1, green: 0.78, blue: 0.15), hot = Color(red: 1, green: 0.3, blue: 0.2), cool = Color(red: 0.35, green: 0.7, blue: 1)
/// Земля карты.
enum Land { static let ground = Color(uiColor: hex(0x17181C)), water = Color(uiColor: hex(0x15303F)), street = Color(uiColor: hex(0x3A3D46)) }

/// Как выглядит жанр: цвет, полотно дороги под ним и форма кольца на карте.
struct Look {
    /// Мягкие лепестки, острые шипы, зубцы или круг с косыми штрихами.
    enum Shape { case petals(Int), spikes(Int), teeth(Int), rope }
    let tint: UIColor, bed: UIColor, shape: Shape
    static let funk = Look(tint: hex(0xFF9405), bed: hex(0x8F3300), shape: .petals(7))
    static let hyperpop = Look(tint: hex(0xFF4FA8), bed: hex(0x7A0A45), shape: .petals(9))
    static let industrial = Look(tint: hex(0xFF4A33), bed: hex(0x6E0C02), shape: .spikes(11))
    static let orchestral = Look(tint: hex(0x4C9BFF), bed: hex(0x0B2C9C), shape: .rope)
    static let garage = Look(tint: hex(0xB4E61E), bed: hex(0x3F5A00), shape: .teeth(20))
}
extension Genre {
    var title: String { switch self { case .funk: "Funk"; case .hyperpop: "Hyperpop"; case .industrialRock: "Industrial rock"; case .orchestral: "Orchestral"; case .garageRock: "Garage rock" } }
    var color: Color { Color(uiColor: uiColor) }
    var uiColor: UIColor { look.tint }
    var look: Look { switch self { case .funk: .funk; case .hyperpop: .hyperpop; case .industrialRock: .industrial; case .orchestral: .orchestral; case .garageRock: .garage } }
}

extension Font {
    /// Крупные цифры и названия.
    static func big(_ s: CGFloat, _ w: Font.Weight = .heavy) -> Font { .system(size: s, weight: w) }
    /// Весь остальной текст.
    static func text(_ s: CGFloat, _ w: Font.Weight = .semibold) -> Font { .system(size: s, weight: w) }
}
enum Gap { static let side: CGFloat = 24, tight: CGFloat = 6, small: CGFloat = 10, edge: CGFloat = 12, wide: CGFloat = 16 }
/// Подпись под цифрами говорит, что арка сделает с музыкой.
extension Genre { var short: String { self == .industrialRock ? "Industrial" : self == .garageRock ? "Garage" : title } }
enum Corner { static let slot: CGFloat = 12, button: CGFloat = 18, card: CGFloat = 24, panel: CGFloat = 32 }
/// Кнопка на чёрной панели.
let key = Color(uiColor: hex(0x2A2B31))
