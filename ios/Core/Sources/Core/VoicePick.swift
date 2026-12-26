import Foundation

/// Голос, установленный на телефоне. Им Саманта говорит реплики без записи.
public struct PhoneVoice: Sendable, Equatable {
    public enum Quality: Int, Sendable { case basic = 1, enhanced, premium }
    public let id: String, name: String, language: String, quality: Quality, female: Bool, novelty: Bool
    public init(id: String, name: String, language: String, quality: Quality, female: Bool, novelty: Bool) { self.id = id; self.name = name; self.language = language; self.quality = quality; self.female = female; self.novelty = novelty }

    /// Её голос - Zoe (Premium), так решил Дан. Другие нужны телефонам, где её не скачали.
    public var isHers: Bool { name.hasPrefix("Zoe") && quality == .premium }
    /// Лучший голос для Саманты: американский женский, самый качественный, при равном качестве Zoe. Игровые и Eloquence звучат роботом, их не берём никогда.
    /// Нет такого - другой женский английский, потом любой английский.
    public static func best(_ all: [PhoneVoice]) -> PhoneVoice? {
        func rank(_ v: PhoneVoice) -> [Int] {
            [v.female ? 1 : 0, v.language == "en-US" ? 1 : 0, v.quality.rawValue, v.id.contains("super-compact") ? 0 : 1, ["Samantha", "Ava", "Zoe"].firstIndex { v.name.hasPrefix($0) }.map { $0 + 1 } ?? 0]
        }
        return all.filter { $0.language.hasPrefix("en") && !$0.novelty && !$0.id.contains("eloquence") && !$0.id.contains("speech.synthesis.voice") }
            .max { a, b in let x = rank(a), y = rank(b); return x == y ? a.id > b.id : x.lexicographicallyPrecedes(y) }
    }
}

extension Remark {
    /// Куски текста для голоса телефона, между ними пауза. Многоточие он читает как запятую, а здесь в нём вся интонация.
    /// Сам текст реплики не меняется.
    public var phrases: [String] {
        text.replacingOccurrences(of: "…", with: "...").components(separatedBy: "...").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map { p in
            // Запятая в конце держит голос: фраза не кончилась.
            p.last!.isLetter ? p + "," : p
        }
    }
}
