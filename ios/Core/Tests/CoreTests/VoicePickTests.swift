import Testing
@testable import Core

@Suite struct VoicePickTests {
    private func voice(_ name: String, _ q: PhoneVoice.Quality = .basic, _ language: String = "en-US", id: String? = nil, female: Bool = true, novelty: Bool = false) -> PhoneVoice {
        .init(id: id ?? "com.apple.voice.compact.\(language).\(name)", name: name, language: language, quality: q, female: female, novelty: novelty)
    }
    @Test func Скачанный_лучший_голос_сменяет_обычный() {
        let plain = voice("Samantha"), better = voice("Nicky", .enhanced), top = voice("Zoe", .premium)
        #expect(PhoneVoice.best([plain]) == plain)
        #expect(PhoneVoice.best([plain, better]) == better)
        #expect(PhoneVoice.best([top, plain, better]) == top)
    }
    @Test func Zoe_первая_среди_равных_а_без_неё_говорит_следующий_лучший_голос() {
        let zoe = voice("Zoe (Premium)", .premium), ava = voice("Ava (Premium)", .premium), plain = voice("Samantha")
        #expect(PhoneVoice.best([ava, zoe, plain]) == zoe); #expect(zoe.isHers)
        #expect(PhoneVoice.best([plain, ava]) == ava); #expect(PhoneVoice.best([plain, voice("Zoe")])?.isHers == false)
        #expect(PhoneVoice.best([voice("Karen", .basic, "en-AU"), voice("Milena", .premium, "ru-RU")])?.name == "Karen")
    }
    @Test func Мужской_и_британский_не_вытесняют_американский_женский_даже_качеством() {
        let hers = voice("Samantha")
        #expect(PhoneVoice.best([voice("Evan", .premium, female: false), voice("Serena", .premium, "en-GB"), hers]) == hers)
    }
    @Test func Робот_и_игровые_голоса_не_говорят_никогда() {
        let robots = [voice("Flo", id: "com.apple.eloquence.en-US.Flo"), voice("Bells", id: "com.apple.speech.synthesis.voice.Bells", novelty: true), voice("Milena", .premium, "ru-RU")]
        #expect(PhoneVoice.best(robots) == nil)
    }
    @Test func Многоточие_становится_паузой_а_слова_остаются() {
        func say(_ t: String) -> [String] { Remark(id: "x", tag: "x", text: t).phrases }
        #expect(say("Oh, hi. I'll be your, um... your reason to go outside.") == ["Oh, hi. I'll be your, um,", "your reason to go outside."])
        #expect(say("Shoes on yet? ...No? Okay.") == ["Shoes on yet?", "No? Okay."])
        #expect(say("Left, funk.") == ["Left, funk."])
    }
}
