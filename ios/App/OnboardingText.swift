import Foundation

/// Все надписи онбординга. Реплики Саманты лежат отдельно, в `Resources/samantha/lines.json`.
enum Say {
    struct Line: Equatable { var title: String, body: String }

    // 1. Шаг на месте
    static let pace = Line(title: "Какой у тебя сегодня темп?", body: "Встань с телефоном в руке и пошагай на месте 10 секунд. Соседи снизу переживут.")
    static let paceWhy = "Телефон спросит про движение: по нему музыка попадает в шаг."
    static let paceGo = "Топать"
    static let pacing = Line(title: "Шагай, бит догонит", body: "Не встать? Настучи ритм пальцем по кольцу.")
    static let paceStuck = "Шагов не слышно. Топай бодрее или стучи по кольцу."
    static let paceUnit = "шагов в минуту"
    static func paced(_ cadence: Int) -> Line {
        switch cadence {
        case ..<100: Line(title: "Прогулочный темп", body: "Успеешь разглядеть всех котов.")
        case ..<130: Line(title: "Бодрый темп", body: "Так идут за последним круассаном.")
        default: Line(title: "Ого, вот это темп", body: "Точно на месте?")
        }
    }

    // 2. Приседания
    static let taste = Line(title: "Что включаем?", body: "Присядь, и заиграет первый жанр. Присядь ещё, и он сменится.")
    static let tasteStuck = "Не время для приседаний? Просто ткни в жанр."
    static func tasting(_ t: Taste) -> Line { Line(title: t.title, body: "Нравится? Замри на две секунды. Нет? Присядь ещё.") }
    static let tasteGo = "Беру"
    static func tasted(_ t: Taste) -> Line {
        let body = switch t {
        case .funk: "Походка уже изменилась."
        case .hyperpop: "Сахара не жалеем."
        case .rock: "Светофоры начинают нервничать."
        case .orchestral: "Теперь и поход за хлебом эпичный."
        case .garage: "Гитара слегка расстроена, а мы нет."
        }
        return Line(title: t.title, body: body)
    }

    // 3. Поворот
    static let around = Line(title: "А что вокруг?", body: "Держи телефон перед собой и медленно повернись вокруг себя.")
    static let aroundWhy = "Телефон спросит камеру и место: Саманта осмотрит комнату, а игра найдёт дороги рядом. Кадры разбираются на телефоне и никуда не уходят."
    static let aroundGo = "Осмотреться"
    static let turning = Line(title: "Повернись вокруг себя", body: "Дороги проявляются там, куда ты смотришь.")
    static let turningBlind = Line(title: "Повернись вокруг себя", body: "GPS ещё думает. Крутись, компасу он не нужен.")
    static let turningDenied = Line(title: "Повернись вокруг себя", body: "Без геопозиции дорог не видно, но компас настроится.")
    static let turnStuck = "Тесно? Проведи пальцем по кольцу."
    static let turned = Line(title: "Осмотрелись", body: "Дороги рядом есть. Диван больше не аргумент.")
    static let turnedBlind = Line(title: "Компас готов", body: "Дороги подтянутся, когда GPS тебя найдёт.")
    static let turnedDenied = Line(title: "Компас готов", body: "Ворота и без карты появятся впереди.")

    // 4. На улицу
    static func out(_ distance: Int, _ side: String, knowsPace: Bool) -> Line {
        // Неразрывные пробелы: метры не отрываются от числа.
        Line(title: "Первые ворота: \(distance)\u{A0}м,\u{A0}\(side.replacing(" ", with: "\u{A0}"))", body: knowsPace ? "Обувайся. Музыка уже знает твой шаг." : "Обувайся. Музыка поймает твой шаг по дороге.")
    }
    static let outBlind = Line(title: "Ворота ждут на улице", body: "Выходи и шагай в любую сторону: первые появятся прямо перед тобой.")
    static let outLoading = Line(title: "Ворота ждут на улице", body: "Дороги ещё грузятся. Пока обуваешься, как раз успеют.")
    static let outDenied = Line(title: "Ворота ждут на улице", body: "Без геопозиции игра считает по шагам. Иди вперёд, ворота появятся.")
    static let outGo = "Я на улице"
    static let outNow = "Побежали"
    static let outMap = "Сначала карта"

    static let next = "Дальше"
    static let skip = "Пропустить"
    static let skipAll = "Пропустить всё"
    static let again = "Пройти знакомство ещё раз"
    static func step(_ n: Int) -> String { "Шаг \(n) из 4" }

    static func side(_ bearing: Double) -> String {
        let d = bearing * 180 / .pi
        return abs(d) < 35 ? "прямо" : abs(d) > 145 ? "за спиной" : d > 0 ? "слева" : "справа"
    }
}
