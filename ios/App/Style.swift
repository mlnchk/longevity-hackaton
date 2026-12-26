import Core
import SwiftUI

// Весь внешний вид в одном месте: цвета, шрифты, отступы. Экраны берут их отсюда.

/// Акцент, предупреждение, спад темпа, фон панелей и редкие ворота.
let sun = Color(red: 1, green: 0.78, blue: 0.15), hot = Color(red: 1, green: 0.3, blue: 0.2), cool = Color(red: 0.35, green: 0.7, blue: 1), night = Color(red: 0.07, green: 0.08, blue: 0.11)
let rareTint = Color(red: 0.56, green: 0.2, blue: 0.95)
/// Цвет ступени: от холодного к горячему.
func heat(_ l: Int) -> Color { let t = Double(l) / 10; return Color(hue: t < 0.5 ? 0.55 - t * 0.84 : 0.13 - (t - 0.5) * 0.24, saturation: 0.35 + 0.5 * t, brightness: 0.95) }

extension Genre {
    var title: String { switch self { case .funk: "funk"; case .hyperpop: "hyperpop"; case .industrialRock: "industrial rock"; case .orchestral: "orchestral"; case .garageRock: "garage rock" } }
    var color: Color { Color(uiColor: uiColor) }
    var uiColor: UIColor {
        switch self {
        case .funk: UIColor(red: 1, green: 0.58, blue: 0.02, alpha: 1)
        case .hyperpop: UIColor(red: 1, green: 0.31, blue: 0.66, alpha: 1)
        case .industrialRock: UIColor(red: 1, green: 0.29, blue: 0.2, alpha: 1)
        case .orchestral: UIColor(red: 0.3, green: 0.61, blue: 1, alpha: 1)
        case .garageRock: UIColor(red: 0.71, green: 0.9, blue: 0.12, alpha: 1)
        }
    }
}

extension Font {
    /// Крупные цифры и названия.
    static func wide(_ s: CGFloat, _ w: Font.Weight = .bold) -> Font { .system(size: s, weight: w).width(.expanded) }
    /// Весь остальной текст.
    static func text(_ s: CGFloat, _ w: Font.Weight = .semibold) -> Font { .system(size: s, weight: w) }
}
enum Gap { static let tight: CGFloat = 6, small: CGFloat = 10, edge: CGFloat = 12, wide: CGFloat = 16 }
enum Corner { static let slot: CGFloat = 12, button: CGFloat = 18, card: CGFloat = 24, panel: CGFloat = 28 }
/// Бледные детали на тёмной панели: заливка кнопки, контур, пустое деление.
enum Faint { static let fill = Color.white.opacity(0.16), line = Color.white.opacity(0.3), empty = Color.white.opacity(0.22), text = Color.white.opacity(0.75) }
