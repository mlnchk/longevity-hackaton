import Core
import Foundation

/// Все надписи онбординга. Реплики Саманты лежат отдельно, в `Resources/samantha/lines.json`.
enum Say {
    struct Line: Equatable { var title: String, body: String }

    // 1. Шаг на месте
    static let pace = Line(title: "How fast are you today?", body: "Stand up, phone in hand, and march in place for 10 seconds. The neighbors will cope.")
    static let paceWhy = "Your phone will ask about motion. That's how the music finds your step."
    static let paceGo = "Start marching"
    static let pacing = Line(title: "Keep going, the beat will catch up", body: "Can't get up? Tap your rhythm on the ring.")
    static let paceStuck = "Can't hear any steps. Stomp harder, or tap the ring."
    static let paceUnit = "steps a minute"
    static func paced(_ cadence: Int) -> Line {
        switch cadence {
        case ..<100: Line(title: "Easy does it", body: "Plenty of time to meet every cat.")
        case ..<130: Line(title: "Nice pace", body: "That's a late-for-brunch walk.")
        default: Line(title: "Whoa, that's fast", body: "Are you sure you're in one spot?")
        }
    }

    // 2. Приседания
    static let taste = Line(title: "What are we playing?", body: "Squat to start a song. Squat again to switch it.")
    static let tasteStuck = "Not in a squatting mood? Just tap a genre."
    static func tasting(_ t: Genre) -> Line { Line(title: t.title, body: "Like it? Hold still for two seconds. Nope? Squat again.") }
    static let tasteGo = "This one"
    static func tasted(_ t: Genre) -> Line {
        let body = switch t {
        case .funk: "You're walking differently already."
        case .hyperpop: "Extra sugar. Got it."
        case .industrialRock: "The traffic lights are getting nervous."
        case .orchestral: "Even buying milk is epic now."
        case .garageRock: "The guitar's a bit out of tune. Perfect."
        }
        return Line(title: t.title, body: body + " You can change it before any run.")
    }

    // 3. Проба голоса
    static let talk = Line(title: "Can you run and talk?", body: "On a run, Samantha sometimes asks you a question. Full sentences? Easy pace. Only a few words? Too fast.")
    static let talkAsk = "Your phone will ask for the microphone to hear your answer. The sound is never saved or sent."
    static let talkWhy = "The microphone is on only around the question. The sound is never saved or sent."
    static let talkGo = "Try it now"
    static let talkRoom = Line(title: "One second", body: "Checking how noisy it is around you.")
    static let talkAsking = Line(title: "She's asking", body: "Get ready to answer out loud.")
    static func talkListening(_ question: String) -> Line { Line(title: "Your turn, talk", body: question) }
    static let talkEasy = Line(title: "Easy, you can chat", body: "You spoke in full sentences. On a run, that means the pace is comfortable.")
    static let talkHard = Line(title: "Just a few words", body: "You kept stopping for air. On a run, that's your cue to slow down.")
    static let talkNone = Line(title: "Didn't catch that", body: "Too quiet, too noisy, or too short. Try a full sentence, a bit louder.")
    static let talkDenied = Line(title: "No microphone, no problem", body: "Samantha won't ask you questions, everything else works. You can turn the microphone on in Settings.")
    static let talkClosed = Line(title: "The microphone didn't open", body: "A call or another app may be using it. You can go on without it.")
    static let talkAgain = "Try again"

    // 4. Поворот
    static let around = Line(title: "What's around you?", body: "Hold the phone up and slowly turn all the way around.")
    static let aroundWhy = "Your phone will ask for the camera and your location. Samantha looks at the room, the game finds roads nearby. Pictures stay on your phone and aren't saved."
    static let aroundGo = "Look around"
    static let turning = Line(title: "Turn all the way around", body: "Roads show up where you look.")
    static let turningBlind = Line(title: "Turn all the way around", body: "GPS is still thinking. Keep turning, the compass doesn't need it.")
    static let turningDenied = Line(title: "Turn all the way around", body: "No location, so no roads here. The compass still gets set.")
    static let turnStuck = "Tight space? Drag the ring with your finger."
    static let turned = Line(title: "That's your neighborhood", body: "There are roads right outside. Any of them will do.")
    static let turnedBlind = Line(title: "Compass is set", body: "Roads will show up once GPS finds you.")
    static let turnedDenied = Line(title: "Compass is set", body: "An arch will show up ahead of you, even without a map.")

    // 5. На улицу
    static func out(_ distance: Int, _ side: String, knowsPace: Bool) -> Line {
        // Неразрывные пробелы: метры не отрываются от числа.
        Line(title: "First arch: \(distance)\u{A0}m, \(side.replacing(" ", with: "\u{A0}"))", body: knowsPace ? "Shoes on. Your steps build the song, the arch is where it drops." : "Shoes on. The music will find your step on the way, and the arch is where it drops.")
    }
    static let outBlind = Line(title: "Your first arch is outside", body: "Go any way you like. Your steps build the song, and the arch up ahead is where it drops.")
    static let outLoading = Line(title: "Your first arch is outside", body: "Roads are still loading. They'll be here before your shoes are on.")
    static let outDenied = Line(title: "Your first arch is outside", body: "Without location the game goes by your steps. Head forward and it'll show up.")
    static let outGo = "I'm outside"
    static let outNow = "Let's run"
    static let outMap = "Show me the map first"

    static let next = "Next", go = "Continue"
    static let skip = "Skip"
    static let skipAll = "Skip all"
    static let again = "Do the intro again"
    static func step(_ n: Int) -> String { "Step \(n) of 5" }

    static func side(_ bearing: Double) -> String {
        let d = bearing * 180 / .pi
        return abs(d) < 35 ? "straight ahead" : abs(d) > 145 ? "behind you" : d > 0 ? "on your left" : "on your right"
    }
}
