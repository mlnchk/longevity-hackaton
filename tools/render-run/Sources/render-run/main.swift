import AVFoundation
import Core

// Прогоняет пробежку через тот же плеер, что стоит в игре, и пишет звук в WAV, а доли и ворота в JSON рядом.
//   swift run -c release render-run <папка с tracks.json> <сценарий.json> <выход.wav>
// Сценарий: {"seed": 1, "genre": "garageRock", "seconds": 180, "moves": [{"at": 0, "speed": 0, "cadence": 0, "shake": 0.02, "uneven": 0}],
//   "arches": [{"at": 30, "genre": "garageRock", "expected": 30}]}
// Между отметками `moves` скорость и каденс меняются плавно. `shake` - размах ускорения в g, `uneven` - насколько гуляет длина шага, 0...1.
// Есть `voice` или `microphone`, список {"from": 5, "to": 9}, - рядом ляжет <выход>-bed.wav: та же музыка, как она звучит под голосом.
// `buttons`: темп подставляется вместо датчиков, как кнопками на экране бега.
// У арки `expected` - когда игра её ждёт: до этого нарастание, а в `at` дроп. Без него дроп без нарастания. `turns` - когда бегун свернул, и дропа нет.
// `solos`, список секунд, - пройдены соло-арки.
// `drifts`, список {"at": 40, "genre": "funk"}, - бегун попал в другую зону мимо арки.
// Скорость и шагомер отстают на три секунды, как на телефоне.
struct Scene: Decodable {
    struct Move: Decodable { let at: Double, speed: Double, cadence: Double, shake: Double, uneven: Double }
    struct Arch: Decodable { let at: Double, genre: Genre, expected: Double?, turns: Double? }
    let seed: UInt64, genre: Genre, seconds: Double, moves: [Move], arches: [Arch], voice: [Span]?, microphone: [Span]?, buttons: Bool?, drifts: [Drift]?, solos: [Double]?
    struct Drift: Decodable { let at: Double, genre: Genre }
    struct Span: Decodable { let from: Double, to: Double }
    func move(at t: Double) -> Move {
        guard let i = moves.lastIndex(where: { $0.at <= t }) else { return moves[0] }
        guard i + 1 < moves.count else { return moves[i] }
        let a = moves[i], b = moves[i + 1], k = (t - a.at) / (b.at - a.at)
        func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * k }
        return Move(at: t, speed: mix(a.speed, b.speed), cadence: a.cadence == 0 || b.cadence == 0 ? a.cadence : mix(a.cadence, b.cadence), shake: mix(a.shake, b.shake), uneven: a.uneven)
    }
}
let args = CommandLine.arguments
guard args.count == 4 else { print("render-run <треки> <сценарий.json> <выход.wav>"); exit(2) }
let scene = try JSONDecoder().decode(Scene.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
guard let player = StemPlayer(folder: URL(fileURLWithPath: args[1]), genre: scene.genre, seed: scene.seed, offline: true) else { print("Треки не читаются"); exit(1) }

let format = AVAudioFormat(standardFormatWithSampleRate: player.rate, channels: 2)!, out = URL(fileURLWithPath: args[3])
let file = try AVAudioFile(forWriting: out, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: player.rate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false])
let block = 1024, buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(block))!
var arches = scene.arches.sorted { $0.at < $1.at }[...], frame = 0, passed = 0, meter = MovementMeter(), random = SeededRandom(scene.seed)
var drifts = (scene.drifts ?? [])[...], solos = (scene.solos ?? [])[...]
var step = 0.0, gap = 0.5, moves: [[String: Any]] = [], noted = -1, asked = -1
while Double(frame) < scene.seconds * player.rate {
    let now = Double(frame) / player.rate, dt = Double(block) / player.rate, m = scene.move(at: now)
    // Шаг - всплеск ускорения. Сбитый шаг приходит то раньше, то позже.
    if m.cadence > 0 { step += dt / gap; if step >= 1 { step -= 1; gap = 60 / m.cadence * (1 + m.uneven * (random.unit() * 2 - 1)) } }
    meter.shake(m.shake * (m.cadence > 0 ? 0.4 + 2.2 * exp(-step * 9) : 1), 0, 0, dt: dt)
    if scene.buttons == true { meter.simulate(cadence: m.cadence) }
    let late = scene.move(at: max(0, now - 3)); meter.update(speed: late.speed, cadence: late.cadence, dt: dt); player.move(meter.movement)
    if let g = arches.first, let e = g.expected, Int(now * 4) != asked { asked = Int(now * 4); player.approach(now < (g.turns ?? .infinity) && e - now < 40 && m.speed > 0.3 ? max(0, e - now) : nil, genre: g.genre) }
    while let t = solos.first, t <= now { solos.removeFirst(); player.solo(id: Int(t * 100)) }
    while let d = drifts.first, d.at <= now { drifts.removeFirst(); player.drift(to: d.genre) }
    if let g = arches.first, g.at <= now {
        arches.removeFirst(); passed += 1; let id = passed * 7919 + 13
        if g.turns == nil { player.arch(id: id, genre: g.genre) } else { player.approach(nil, genre: nil) }
    }
    if Int(now) != noted { noted = Int(now); let x = meter.movement; moves.append(["at": noted, "gait": "\(x.gait)", "energy": x.energy, "cadence": x.cadence, "trend": "\(x.trend)", "steadiness": x.steadiness]) }
    player.render(left: buffer.floatChannelData![0], right: buffer.floatChannelData![1], frames: block); buffer.frameLength = AVAudioFrameCount(block)
    try file.write(from: buffer); frame += block
}
file.close()
let tracks = try StemLibrary(json: Data(contentsOf: URL(fileURLWithPath: args[1]).appending(path: "tracks.json"))).tracks
let beats = player.history.map { b -> [String: Any] in
    ["at": Double(b.frame) / player.rate, "track": tracks[b.beat.track].id, "part": tracks[b.beat.track].parts[b.beat.part].name, "beat": b.beat.beat, "join": b.beat.join, "levels": b.beat.levels, "bpm": b.beat.bpm,
     "spots": b.beat.spots.map { ["track": tracks[$0.track].id, "beat": $0.beat, "fresh": $0.fresh] as [String: Any] }, "lead": b.beat.leadName ?? "", "state": "\(b.beat.state)", "groove": b.beat.groove,
     "bright": b.beat.tone.bright, "tops": b.beat.tone.tops, "drive": b.beat.tone.drive, "rise": b.beat.tone.rise, "roll": b.beat.roll, "drop": b.beat.drop ?? 0]
}
try JSONSerialization.data(withJSONObject: ["arches": scene.arches.map(\.at), "beats": beats, "moves": moves], options: [.sortedKeys]).write(to: out.deletingPathExtension().appendingPathExtension("json"))
if player.trouble.failures > 0 { print("Не прочиталось кусков: \(player.trouble.failures)"); exit(1) }

if scene.voice != nil || scene.microphone != nil {
    let engine = AVAudioEngine(), tape = AVAudioPlayerNode(), bed = VoiceBed(), music = try AVAudioFile(forReading: out), step = 480
    engine.attach(tape); engine.attach(bed.node); engine.connect(tape, to: bed.node, format: format); engine.connect(bed.node, to: engine.mainMixerNode, format: format)
    try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: AVAudioFrameCount(step)); try engine.start(); tape.scheduleFile(music, at: nil); tape.play()
    let under = try AVAudioFile(forWriting: out.deletingLastPathComponent().appending(path: out.deletingPathExtension().lastPathComponent + "-bed.wav"), settings: file.fileFormat.settings)
    let piece = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: AVAudioFrameCount(step))!
    for i in 0..<Int(music.length) / step {
        let now = Double(i * step) / player.rate
        for (spans, why) in [(scene.voice, VoiceRoom.Reason.voice), (scene.microphone, .microphone)] { bed.duckNow((spans ?? []).contains { $0.from <= now && now < $0.to }, for: why) }
        bed.step(Double(step) / player.rate)
        guard try engine.renderOffline(AVAudioFrameCount(step), to: piece) == .success else { print("Звук под голосом не посчитался"); exit(1) }
        try under.write(from: piece)
    }
    under.close()
}
