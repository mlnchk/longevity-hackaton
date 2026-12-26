import SwiftUI

/// Темп кнопкой вместо датчиков, для проверки на месте: музыка и цвет панели отвечают сразу.
/// Нажатие на выбранную возвращает датчики.
struct PaceRow: View {
    static let paces: [(name: String, cadence: Double)] = [("Stand", 0), ("Walk", 105), ("Jog", 150), ("Run", 178)]
    /// Выбранный темп, `nil` - работают датчики.
    let picked: Double?
    let tap: (Double) -> Void
    var body: some View {
        HStack(spacing: 0) { ForEach(Self.paces, id: \.name) { p in
            let on = p.cadence == picked
            Button { tap(p.cadence) } label: {
                Text(p.name).font(.text(17, .heavy)).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(on ? night : .white)
                    .frame(maxWidth: .infinity, minHeight: 48).background { if on { Capsule().fill(.white).padding(4) } }.contentShape(.rect)
            }.buttonStyle(.plain).accessibilityLabel(p.name).accessibilityValue("\(Int(p.cadence)) steps per minute").accessibilityAddTraits(on ? .isSelected : [])
        } }.background(night, in: .capsule)
    }
}
