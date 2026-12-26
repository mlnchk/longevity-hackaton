import AVFoundation
import Core

// Прогоняет пробежку через тот же плеер, что стоит в игре, и пишет звук в WAV, а доли и ворота в JSON рядом.
//   swift run -c release render-run <папка с tracks.json> <сценарий.json> <режим 1...3> <выход.wav>
// Сценарий: {"seed": 1, "genre": "garageRock", "seconds": 180, "moves": [{"at": 0, "speed": 0, "cadence": 0, "shake": 0.02, "uneven": 0}],
//   "gates": [{"at": 30, "genre": "garageRock", "rare": false, "fork": false}]}
// Между отметками `moves` скорость и каденс меняются плавно. `shake` - размах ускорения в g, `uneven` - насколько гуляет длина шага, 0...1.
struct Scene: Decodable {
    struct Move: Decodable { let at: Double, speed: Double, cadence: Double, shake: Double, uneven: Double }
    struct Gate: Decodable { let at: Double, genre: Genre, rare: Bool?, fork: Bool? }
    let seed: UInt64, genre: Genre, seconds: Double, moves: [Move], gates: [Gate]
    func move(at t: Double) -> Move {
        guard let i = moves.lastIndex(where: { $0.at <= t }) else { return moves[0] }
        guard i + 1 < moves.count else { return moves[i] }
        let a = moves[i], b = moves[i + 1], k = (t - a.at) / (b.at - a.at)
        func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * k }
        return Move(at: t, speed: mix(a.speed, b.speed), cadence: a.cadence == 0 || b.cadence == 0 ? a.cadence : mix(a.cadence, b.cadence), shake: mix(a.shake, b.shake), uneven: a.uneven)
    }
}
let args = CommandLine.arguments
guard args.count == 5, let mode = Int(args[3]).flatMap(MusicMode.init) else { print("render-run <треки> <сценарий.json> <режим 1...3> <выход.wav>"); exit(2) }
let scene = try JSONDecoder().decode(Scene.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
guard let player = StemPlayer(folder: URL(fileURLWithPath: args[1]), genre: scene.genre, mode: mode, seed: scene.seed, offline: true) else { print("Треки не читаются"); exit(1) }

let format = AVAudioFormat(standardFormatWithSampleRate: player.rate, channels: 2)!, out = URL(fileURLWithPath: args[4])
let file = try AVAudioFile(forWriting: out, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: player.rate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false])
let block = 1024, buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(block))!
var gates = scene.gates.sorted { $0.at < $1.at }[...], frame = 0, passed = 0, meter = MovementMeter(), random = SeededRandom(scene.seed)
var step = 0.0, gap = 0.5, moves: [[String: Any]] = [], noted = -1
while Double(frame) < scene.seconds * player.rate {
    let now = Double(frame) / player.rate, dt = Double(block) / player.rate, m = scene.move(at: now)
    // Шаг - всплеск ускорения. Сбитый шаг приходит то раньше, то позже.
    if m.cadence > 0 { step += dt / gap; if step >= 1 { step -= 1; gap = 60 / m.cadence * (1 + m.uneven * (random.unit() * 2 - 1)) } }
    meter.shake(m.shake * (m.cadence > 0 ? 0.4 + 2.2 * exp(-step * 9) : 1), 0, 0, dt: dt)
    meter.update(speed: m.speed, cadence: m.cadence, dt: dt); player.move(meter.movement)
    if let g = gates.first, g.at <= now {
        gates.removeFirst(); passed += 1
        if g.fork == true { player.fork(genre: g.genre) }
        player.gate(id: passed * 7919 + 13, genre: g.genre, rare: g.rare ?? false)
    }
    if Int(now) != noted { noted = Int(now); let x = meter.movement; moves.append(["at": noted, "gait": "\(x.gait)", "energy": x.energy, "trend": "\(x.trend)", "steadiness": x.steadiness]) }
    player.render(left: buffer.floatChannelData![0], right: buffer.floatChannelData![1], frames: block); buffer.frameLength = AVAudioFrameCount(block)
    try file.write(from: buffer); frame += block
}
file.close()
let tracks = try StemLibrary(json: Data(contentsOf: URL(fileURLWithPath: args[1]).appending(path: "tracks.json"))).tracks
let beats = player.history.map { b -> [String: Any] in
    ["at": Double(b.frame) / player.rate, "track": tracks[b.beat.track].id, "part": tracks[b.beat.track].parts[b.beat.part].name, "beat": b.beat.beat, "join": "\(b.beat.join)", "levels": b.beat.levels, "bpm": b.beat.bpm, "bright": b.beat.tone.bright, "drive": b.beat.tone.drive, "rise": b.beat.tone.rise]
}
try JSONSerialization.data(withJSONObject: ["gates": scene.gates.map(\.at), "beats": beats, "moves": moves], options: [.sortedKeys]).write(to: out.deletingPathExtension().appendingPathExtension("json"))
if player.trouble.failures > 0 { print("Не прочиталось кусков: \(player.trouble.failures)"); exit(1) }
