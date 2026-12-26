#!/usr/bin/env python3
# /// script
# requires-python = ">=3.12"
# dependencies = ["torch", "numpy", "scipy", "soundfile", "pyyaml"]
# ///
"""Готовит клипы для игры: делит WAV на слои, закрывает дыры, проверяет и пишет AAC и tracks.json.

    prepare.py --source <папка с WAV> --model-dir <папка модели>

Новый клип - одна строка в clips.json и один запуск: пересчитываются только новые и изменённые клипы.

    "garage-3": {"genre": "garageRock", "bpm": 150, "file": "family/garage_rock-3.wav", "title": "Night Bus", "lead": "Sax"}
    "garage-solo-1": {"genre": "garageRock", "bpm": 150, "file": "solos/garage_rock-1.wav", "title": "Red Light", "lead": "Sax", "solo": true}

Счёт 4/4. Где стоит каждый такт, скрипт находит сам: живая игра уходит от ровного счёта. `title` и `lead` видит игрок.
Клип сам режется на четвёрки тактов, без пустых и тихих мест. `sections` задаёт куски руками:
{"name", "first_bar", "bars", "density", "lead"}. `--check` печатает уровни слоёв по тактам: по ним видно, где куски и дыры.
`drums_from` и `bass_from` у куска - с какого такта взять ударные или бас, если своих нет: бит и бас в игре не прерываются.
`key` - тональность, если она не такая, как у жанра в списке `keys`: такому клипу нужна своя подложка, и чужие соло поверх него не играют.
`"split": "attacks"` - для музыки без ударной установки: вместо модели делит на атаки, низ и остальное.
`phrase` - длина куска при такой нарезке, если не четыре такта.
`"solo": true` - соло без группы, в тональности и темпе жанра: не делится, играет на арках вместо мелодии. Режется на фразы по 8 тактов.
Бас одной темы игра ставит под мелодию другой, только если пара прошла `basses`.
Без замен сумма слоёв равна исходному клипу: всё, что не ударные и не бас, уходит в третий слой.

Ещё два слоя скрипт делает сам: `plain` - ровный бит из бочки и малого этого же клипа, `pad` - подложка из мелодии.
Готовый луп из списка `pads` заменяет самодельную подложку, `"pad": null` у клипа это отменяет. `"ride": true` выравнивает громкость по тактам.
"""
import argparse
import hashlib
import json
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np
import soundfile as sf
from scipy.ndimage import gaussian_filter1d, median_filter
from scipy.signal import butter, istft, resample_poly, sosfilt, sosfiltfilt, stft

sys.path.insert(0, str(Path(__file__).parent))

RATE, LAYERS, EXTRA = 48000, ("drums", "bass", "band"), ("plain", "pad")
BITRATE = {"drums": 112000, "bass": 64000, "band": 112000, "plain": 64000, "pad": 64000, "solo": 96000}
PAD = -21.0  # громкость подложки, дБ
PLAIN = -20  # ровный бит, дБ RMS: вровень с живыми барабанами
LOUDNESS, CEILING = -14.0, 2.0  # пики выше нуля мягко прижимает плеер
PHRASE = 4  # тактов в куске, если куски не размечены
SOLO = 8  # тактов в одной фразе соло
LEAD = round(0.025 * RATE)  # за столько до удара плеер делает стык: удары бывают раньше сетки


def db(x):
    return 20 * np.log10(np.maximum(x, 1e-9))


def split(name, clip, mix, args):
    """Слои на 48 кГц. Деление долгое, поэтому результат лежит в кэше и меняется вместе с файлом клипа."""
    if clip.get("split") == "attacks":
        return attacks(mix)
    cache = args.work / f"{name}-{args.model}-{hashlib.sha1(mix.tobytes()).hexdigest()[:12]}.npy"
    if cache.exists():
        drums, bass = np.load(cache)
    else:
        import separators
        found = separators.separate(args.model, resample_poly(mix, 147, 160, axis=1).astype("f4"), args.model_dir)
        drums, bass = (np.pad(resample_poly(found[k], 160, 147, axis=1), ((0, 0), (0, 480)))[:, :mix.shape[1]].astype("f4") for k in ("drums", "bass"))
        np.save(cache, np.stack([drums, bass]))
    return {"drums": drums, "bass": bass, "band": mix - drums - bass}


def attacks(mix):
    """Оркестр без установки: удары смычка и литавр держат пульс, низ - виолончели и контрабасы.
    Атака на спектрограмме - вертикальная черта, тянущаяся нота - горизонтальная."""
    _, _, z = stft(mix, RATE, nperseg=2048, noverlap=1536)
    m = np.abs(z)
    held, hit = median_filter(m, (1, 1, 31)), median_filter(m, (1, 31, 1))
    mask = hit ** 2 / (hit ** 2 + held ** 2 + 1e-12)
    drums = istft(z * mask, RATE, nperseg=2048, noverlap=1536)[1][:, :mix.shape[1]].astype("f4")
    rest = mix - drums
    bass = sosfiltfilt(butter(4, 200, "low", fs=RATE, output="sos"), rest).astype("f4")
    # Атаки одни держат пульс до первых ворот, поэтому громче, чем в оригинале.
    return {"drums": drums * 2.5, "bass": bass, "band": rest - bass}


def loudness(mix):
    """Громкость (LUFS) и истинный пик по EBU R128."""
    with tempfile.NamedTemporaryFile(suffix=".wav") as f:
        sf.write(f.name, mix.T, RATE, subtype="FLOAT")
        text = subprocess.run(["ffmpeg", "-hide_banner", "-nostats", "-i", f.name, "-af", "ebur128=peak=true", "-f", "null", "-"], capture_output=True, text=True).stderr
    tail = text[text.rindex("Summary:"):]

    def read(key):
        return float(tail[tail.index(key) + len(key):].split()[0])
    return read("I:"), read("Peak:")


def rms(x, hop):
    n = x.shape[1] // hop
    return np.sqrt((x[:, :n * hop] ** 2).mean(0).reshape(n, hop).mean(1))


def bar_map(drums, bpm):
    """Кадр первой доли каждого такта и конца последнего. Для каждого такта ищется сдвиг сетки, на который ложатся удары;
    соседние такты не могут разойтись резко, поэтому тишина и сбивки карту не уводят."""
    x, step, env = drums.mean(0), 15000 / bpm, 0
    for f, k in ((140, "low"), (2000, "high")):
        e = rms(sosfilt(butter(4, f, k, fs=RATE, output="sos"), x)[None], 48)
        level = db(e + e.max() * 0.02)
        rise = np.maximum(0, np.concatenate([level[4:] - level[:-4], np.zeros(4)]))
        env = env + gaussian_filter1d(np.minimum(np.roll(rise, 2), 15), 4)
    weight, count = np.tile([1, 0.15, 0.45, 0.15], 4), int(len(x) / 48 / (step * 16) + 0.05)
    shifts = np.arange(-110, 111)
    score = np.zeros((count, len(shifts)))
    for bar in range(count):
        at = np.round((bar * 16 + np.arange(16))[:, None] * step + shifts).astype(int)
        inside = (at >= 0) & (at < len(env))
        score[bar] = (np.where(inside, env[np.clip(at, 0, len(env) - 1)], 0) * weight[:, None]).sum(0)
    score /= np.maximum(score.max(1, keepdims=True), env.max() * 2)
    stiff = ((shifts[:, None] - shifts) / 18) ** 2 * 0.25
    best, back = score[0] - (shifts / 60) ** 2 * 0.3, []
    for bar in range(1, count):
        paths = best - stiff
        back.append(paths.argmax(1))
        best = paths.max(1) + score[bar]
    path = [int(best.argmax())]
    for b in back[::-1]:
        path.append(int(b[path[-1]]))
    off = gaussian_filter1d(shifts[path[::-1]].astype(float), 0.8, mode="nearest")
    off = np.append(off, off[-1])
    return np.round((np.arange(count + 1) * step * 16 + off) * 48).astype(int), off


class Bars:
    """Такты клипа. Кусок начинается за `LEAD` до удара, как и стыки в плеере."""

    def __init__(self, stems, edges):
        self.stems, self.edges, self.count = stems, edges, len(edges) - 1

    def at(self, bar):
        return max(0, self.edges[bar - 1] - LEAD)

    def beats(self, layer, bar):
        """Громкость самого громкого места каждой доли, дБ."""
        x = self.stems[layer][:, self.at(bar):self.at(bar + 1)]
        return db(rms(x, x.shape[1] // 16)[:16].reshape(4, 4).max(1))

    def low(self, first, bars):
        mix = sum(self.stems[k][:, self.at(first):self.at(first + bars)] for k in LAYERS).mean(0)
        return float(db(sosfilt(butter(4, [40, 200], "band", fs=RATE, output="sos"), mix).std()))

    def copy(self, layer, source, to, bars):
        """Кладёт слой из других тактов на место пустых, стыки сглажены."""
        for k in range(bars):
            a, n = self.at(to + k), self.at(to + k + 1) - self.at(to + k)
            b = self.edges[source + k - 1] - self.edges[to + k - 1] + a
            if b < 0:
                raise SystemExit(f"Такт {source + k} начинается раньше файла, возьми слой {layer} из другого")
            x, fade = self.stems[layer], np.minimum(1, np.minimum(np.arange(n), np.arange(n)[::-1]) / 240)
            x[:, a:a + n] = x[:, a:a + n] * (1 - fade) + x[:, b:b + n].copy() * fade

    def beat_ok(self, bar, usual):
        """Удары слышны хотя бы на трёх долях из четырёх: пауза на одну долю - ещё рисунок, а не дыра."""
        return (self.beats("drums", bar) > usual - 24).sum() >= 3


def ride(bars):
    """Ведёт громкость по тактам, как рука на пульте: у оркестра тихие такты на 10 дБ тише громких, на улице их не слышно."""
    mix = sum(bars.stems[k] for k in LAYERS)
    level = [float(db(np.sqrt((mix[:, bars.at(b):bars.at(b + 1)] ** 2).mean()))) for b in range(1, bars.count + 1)]
    gain = np.clip((LOUDNESS - 1 - np.array(level)) * 0.7, -5, 8)
    middle = [(bars.at(b) + bars.at(b + 1)) / 2 for b in range(1, bars.count + 1)]
    curve = 10 ** (np.interp(np.arange(mix.shape[1]), middle, gain) / 20)
    for k in LAYERS:
        bars.stems[k] = (bars.stems[k] * curve).astype("f4")


def plain(bars):
    """Ровный бит: бочка на первую и третью доли, малый на вторую и четвёртую, звуки взяты из самого клипа."""
    drums, size = bars.stems["drums"], round(0.2 * RATE)
    x = drums.mean(0)
    band = {k: sosfilt(butter(4, f, t, fs=RATE, output="sos"), x) for k, f, t in (("low", 130, "low"), ("high", 1500, "high"))}
    e = {k: rms(v[None], 480) for k, v in band.items()}  # по 10 мс
    total = e["low"] + e["high"]
    hits = [i for i in range(3, len(total) - 22) if total[i:i + 2].max() > total.max() * 0.35 and total[i:i + 2].max() > 2.5 * total[i - 3:i - 1].max() and total[i] >= total[i - 1]]
    if not hits:
        return np.zeros_like(drums)

    def sound(main, other):
        # Самый чистый удар: много своего, мало чужого, и следующий удар не наезжает на хвост.
        def rate(i):
            tail = total[i + 10:i + 20].max() / total[i:i + 4].max()
            return e[main][i:i + 4].max() / (e[other][i:i + 4].max() * (1 if main == "low" else 0.7) + total.max() * 0.05) - tail
        at = max(hits, key=rate) * 480 - 240
        n = np.arange(size)
        return drums[:, at:at + size] * np.minimum(1, n / 96) * np.clip((size - n) / (size * 0.6), 0, 1) ** 2

    kick, snare = sound("low", "high"), sound("high", "low")
    kick, snare = (s / np.abs(s).max() * np.percentile(np.abs(x), 99.7) for s in (kick, snare))
    out = np.zeros((2, drums.shape[1] + size), "f4")
    for bar in range(bars.count):
        a, b = bars.edges[bar], bars.edges[bar + 1]
        for beat, s in enumerate((kick, snare, kick, snare)):
            at = round(a + (b - a) * beat / 4) - 240
            if at >= 0:
                out[:, at:at + size] += s
    out = out[:, :drums.shape[1]]
    return out * min(10 ** (PLAIN / 20) / np.sqrt((out ** 2).mean()), 0.8 / np.abs(out).max())


def smooth(x, sigma):
    """Гауссово сглаживание по кругу через FFT: окно в секунду обычной свёрткой считалось бы минутами."""
    f = np.fft.rfftfreq(len(x))
    return np.maximum(np.fft.irfft(np.fft.rfft(x) * np.exp(-2 * (np.pi * f * sigma) ** 2), len(x)), 0)


def pad(bars, ready):
    """Подложка без пульса: низ и середина мелодии, размазанные длинным залом. Громкость ровная, края клипа сшиты по кругу."""
    n, first, last = bars.stems["band"].shape[1], bars.at(1), bars.at(bars.count + 1)
    if ready is not None:
        # Волны аккордов внутри лупа доходят до 17 дБ, а на стоянке пэд звучит один.
        for _ in range(2):
            level = np.sqrt(smooth((ready ** 2).mean(0), RATE * 0.4))
            ready = ready / np.maximum(level, level.max() * 0.05)
        x = np.tile(ready, (1, n // ready.shape[1] + 1))[:, :n]
        return (x / np.sqrt((ready ** 2).mean()) * 10 ** (PAD / 20)).astype("f4")
    source = bars.stems["band"][:, first:last]
    source = sosfiltfilt(butter(2, [90, 1100], "band", fs=RATE, output="sos"), source)
    source = source / np.maximum(smooth(np.abs(source).mean(0), RATE // 2), 10 ** (-50 / 20))
    length = source.shape[1]
    t = np.arange(min(length, RATE * 6)) / RATE
    room = np.random.default_rng(1).standard_normal((2, len(t))) * np.exp(-t * 1.3) * np.minimum(1, t / 0.4)
    room = sosfilt(butter(1, 1500, "low", fs=RATE, output="sos"), room)
    loop = np.fft.irfft(np.fft.rfft(source, axis=1) * np.fft.rfft(room, length, axis=1), length, axis=1)
    x = np.zeros((2, n), "f4")
    x[:, first:last] = loop
    x[:, last:] = loop[:, :n - last]
    x = x / np.maximum(np.sqrt(smooth((x ** 2).mean(0), RATE)), 1e-6)
    return (x * 10 ** (PAD / 20)).astype("f4")


def sections(clip, bars, usual):
    """Куски из разметки, а без неё - фразы по четыре такта от начала клипа, где есть бит и нет провала громкости."""
    if clip.get("sections"):
        return clip["sections"]
    mix, out = sum(bars.stems[k] for k in LAYERS), []
    level = {b: float(db(np.sqrt((mix[:, bars.at(b):bars.at(b + 1)] ** 2).mean()))) for b in range(1, bars.count + 1)}
    usual_level = float(np.median(list(level.values())))
    good = [b for b in level if bars.beat_ok(b, usual) and level[b] > usual_level - 6]
    size = clip.get("phrase", PHRASE)
    for first in range(1, bars.count + 1, size):
        n = 0
        while n < size and first + n in good:
            n += 1
        if n >= 2:
            out.append({"name": f"{clip.get('title', 'Theme')} {len(out) + 1}", "first_bar": first, "bars": n})
    return out


def pattern(bars, first, count):
    """Рисунок барабанов: сила низа и верха на каждой шестнадцатой."""
    x, rows = bars.stems["drums"].mean(0), []
    for f, k in ((150, "low"), (1500, "high")):
        y = sosfilt(butter(4, f, k, fs=RATE, output="sos"), x)
        row = []
        for b in range(first, first + count):
            a, z = bars.at(b), bars.at(b + 1)
            row.append(rms(y[None, a:z], (z - a) // 16)[:16])
        rows.append(np.array(row) / (np.max(row) + 1e-9))
    return np.concatenate(rows, 1)


def alike(a, b):
    """Один ли это бит: сравниваются такты двух кусков, каждый с самым похожим."""
    c = [[np.corrcoef(x, y)[0, 1] for y in b] for x in a]
    return min(np.max(c, 1).mean(), np.max(c, 0).mean()) > 0.9


def shine(bars, first, count):
    """Громкость и яркость слоя: насколько он тянет на солиста. В баллы 0...1 это переводится по всему жанру."""
    out = {}
    for k in LAYERS:
        x = bars.stems[k][:, bars.at(first):bars.at(first + count)].mean(0)
        mid = sosfilt(butter(2, [300, 6000], "band", fs=RATE, output="sos"), x)
        e = rms(mid[None], RATE // 50)
        busy = float((np.maximum(0, np.diff(db(e + e.max() * 0.03))) > 3).sum()) / count
        out[k] = round(float(db(x.std())) + 0.5 * float(db(mid.std())) + 0.25 * min(busy, 16), 2)
    return out


def cut(name, clip, bars):
    """Закрывает дыры и описывает куски для игры."""
    usual = float(np.median([bars.beats("drums", b).max() for b in range(1, bars.count + 1)]))
    # Второй проход: у клипа с длинным вступлением без бита медиана занижена.
    usual = float(np.median([m for b in range(1, bars.count + 1) if (m := bars.beats("drums", b).max()) > usual - 6]))
    found = sections(clip, bars, usual)
    for layer in ("drums", "bass"):
        for s in found:
            if s.get(f"{layer}_from"):
                bars.copy(layer, s[f"{layer}_from"], s["first_bar"], s["bars"])
    loud = {k: max(float(bars.beats(k, b).max()) for b in range(1, bars.count + 1)) for k in LAYERS}
    out, grooves = [], []
    for s in found:
        span = range(s["first_bar"], s["first_bar"] + s["bars"])
        silent = [b for b in span if not bars.beat_ok(b, usual)]
        if silent:
            raise SystemExit(f"{name}, {s['name']}: в тактах {silent} пропадает бит, нужен drums_from")
        a, b = bars.at(span[0]), bars.at(span[-1] + 1)
        level = float(db(np.sqrt((sum(bars.stems[k][:, a:b] for k in LAYERS) ** 2).mean())))
        layers = [k for k in LAYERS if np.median([bars.beats(k, b).max() for b in span]) > loud[k] - 16]
        beat = pattern(bars, span[0], len(span))
        same = next((i for i, g in enumerate(grooves) if alike(g, beat)), len(grooves))
        if same == len(grooves):
            grooves.append(beat)
        part = {"name": s["name"], "first": span[0] - 1, "bars": len(span), "energy": round(s.get("density", 3.5) + (level + 14) / 6, 2),
                "layers": layers, "groove": f"{name}-{chr(97 + same)}", "shine": shine(bars, span[0], len(span)),
                "tones": {k: [tones(bars.stems[k][:, bars.at(b):bars.at(b + 1)], *r) for b in span] for k, r in (("bass", (38, 400)), ("band", (150, 2500)))}}
        out.append(part | ({"lead": s["lead"]} if s.get("lead") else {}))
    return out


def encode(x, path, bitrate):
    """AAC от Apple: в файле записана задержка кодека, поэтому длина после чтения та же до кадра."""
    with tempfile.NamedTemporaryFile(suffix=".wav") as f:
        sf.write(f.name, x.T, RATE, subtype="FLOAT")
        subprocess.run(["afconvert", "-f", "m4af", "-d", f"aac@{RATE}", "-b", str(bitrate), "-q", "127", "-s", "2", f.name, str(path)], check=True)
    with tempfile.NamedTemporaryFile(suffix=".wav") as f:
        subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEF32", str(path), f.name], check=True)
        back = sf.read(f.name, dtype="float32")[0].T
    if back.shape != x.shape:
        raise SystemExit(f"{path.name}: длина после AAC {back.shape[1]}, а должна быть {x.shape[1]}")
    # Сдвиг слоя даже на кадр ломает сумму: без сдвига ошибка должна быть меньше, чем с соседними.
    n = min(x.shape[1], RATE * 40)
    miss = [float(((back[:, 8 + d:n - 8 + d] - x[:, 8:n - 8]) ** 2).mean()) for d in (-1, 0, 1)]
    if np.argmin(miss) != 1:
        raise SystemExit(f"{path.name}: слой сдвинут на {np.argmin(miss) - 1} кадр")


def prepare(name, clip, args):
    x, rate = sf.read(args.source / clip["file"], dtype="float32", always_2d=True)
    if rate != RATE:
        x, rate = resample_poly(x, RATE // np.gcd(RATE, rate), rate // np.gcd(RATE, rate), axis=0).astype("f4"), RATE
    mix = np.repeat(x, 2, 1).T if x.shape[1] == 1 else x.T
    if clip.get("solo"):
        return solo(name, clip, mix, args)
    stems = split(name, clip, mix, args)
    edges, off = bar_map(stems["drums"], clip["bpm"])
    lufs, peak = loudness(mix)
    gain = min(LOUDNESS - lufs, CEILING - peak)
    bars = Bars({k: v * 10 ** (gain / 20) for k, v in stems.items()}, edges)
    print(f"{name}: {lufs:.1f} LUFS, пик {peak:.1f}, усиление {gain:+.1f} дБ; тактов {bars.count}, от ровной сетки {off.min():+.0f}...{off.max():+.0f} мс")
    if args.check:
        for b in range(1, bars.count + 1):
            print(f"  {b:3} " + "  ".join(f"{k} {bars.beats(k, b).round().astype(int)}" for k in LAYERS) + f"  низ {bars.low(b, 1):.0f}")
    if clip.get("ride"):
        ride(bars)
    out = cut(name, clip, bars)
    for p in out:
        print(f"  {p['name']}: такты {p['first'] + 1}-{p['first'] + p['bars']}, энергия {p['energy']}, слои {' '.join(p['layers'])}, бит {p['groove']}")
    if not out:
        raise SystemExit(f"{name}: не осталось ни одного целого куска")
    ready = clip.get("pad", args.pads.get(clip["genre"]))
    ready = sf.read(args.source / ready, dtype="float32", always_2d=True)[0].T if ready else None
    if not args.check:
        bars.stems["plain"] = plain(bars)
        bars.stems["pad"] = pad(bars, ready)
        for k in LAYERS + EXTRA:
            encode(bars.stems[k], args.out / f"{name}-{k}.m4a", BITRATE[k])
    key = clip.get("key", args.keys.get(clip["genre"], ""))
    return {"id": name, "genre": clip["genre"], "bpm": clip["bpm"], "lead": clip.get("lead", "Guitar"), "key": key, "in_key": in_key([b for p in out for b in p["tones"]["band"]], key),
            "loop": min(bars.count, round(ready.shape[1] / RATE * clip["bpm"] / 240)) if ready is not None else bars.count,
            "bars": [round(int(e) / RATE, 5) for e in edges], "parts": out}


def tones(x, lo, hi):
    """Доли энергии по двенадцати нотам."""
    n = 1 << 18
    f, p, c = np.fft.rfftfreq(n, 1 / RATE), np.abs(np.fft.rfft(x.mean(0) * np.hanning(x.shape[1]), n)) ** 2, np.zeros(12)
    k = (f > lo) & (f < hi)
    np.add.at(c, np.round(12 * np.log2(f[k] / 440) + 69).astype(int) % 12, p[k])
    return (c / (c.sum() + 1e-20)).round(3).tolist()


def in_key(tones, key):
    """Доля энергии мелодии на нотах тональности. В миноре шестая ступень бывает высокой и низкой."""
    if not key:
        return 1.0
    root, kind = key.split()
    steps = (0, 2, 4, 5, 7, 9, 11) if kind == "major" else (0, 2, 3, 5, 7, 8, 9, 10)
    root = "C C# D D# E F F# G G# A A# B".split().index(root)
    return round(float(np.mean(tones, 0)[[(root + s) % 12 for s in steps]].sum()), 2)


# Насколько нота мелодии согласна с басом, по расстоянию в полутонах вверх от баса.
AGREE = np.array([1, -1, 0.1, 0.6, 0.7, 0.4, -0.5, 0.9, 0.3, 0.5, 0.4, -0.4])
AGREE = np.array([[AGREE[(j - i) % 12] for j in range(12)] for i in range(12)])


def basses(tracks):
    """Какой чужой бас подходит к мелодии: согласен с ней по тактам не хуже её собственного. Свои пары дают около 0.45,
    сдвинутые на случайный тон 0.22, поэтому ниже 0.35 не берём и у слабых своих пар."""
    def agree(low, top):
        return float(np.mean([np.array(low[i % len(low)]) @ AGREE @ np.array(m) for i, m in enumerate(top)]))
    for t in tracks:
        for p in t["parts"]:
            if not p.get("tones"):
                continue
            if "solo" in p["tones"]:
                # У соло своего баса нет: порог общий. Пустой список - ни под одну тему не годится.
                p["basses"] = [f"{u['id']}:{i}" for u in tracks if (u["genre"], u["key"]) == (t["genre"], t["key"])
                               for i, q in enumerate(u["parts"]) if "bass" in q["layers"] and agree(q["tones"]["bass"], p["tones"]["solo"]) >= 0.35]
                continue
            own = agree(p["tones"]["bass"], p["tones"]["band"])
            fit = [f"{u['id']}:{i}" for u in tracks if u is not t and "solo" not in u["parts"][0]["layers"] and (u["genre"], u["bpm"], u["key"]) == (t["genre"], t["bpm"], t["key"])
                   for i, q in enumerate(u["parts"]) if q.get("tones") and "bass" in q["layers"] and agree(q["tones"]["bass"], p["tones"]["band"]) >= max(0.35, own - 0.01)]
            if fit and "band" in p["layers"]:
                p["basses"] = fit
    for t in tracks:
        t.pop("in_key", None)
        for p in t["parts"]:
            p.pop("tones", None)


def phase(mix, start, bar):
    """На сколько секунд атаки соло в среднем отстают от сетки шестнадцатых и насколько дружно, 0...1."""
    e = rms(mix, RATE // 200)
    up = np.maximum(0, np.diff(e, prepend=e[0]))
    up[up < up.max() * 0.05] = 0
    z = (up * np.exp(2j * np.pi * ((np.arange(len(up)) + 0.5) / 200 - start) / (bar / 16))).sum() / (up.sum() + 1e-9)
    return float(np.angle(z) / 2 / np.pi * bar / 16), float(abs(z))


def solo(name, clip, mix, args):
    """Соло кладётся как есть: такты по ровной сетке, `start` - секунда первой доли."""
    lufs, peak = loudness(mix)
    mix = mix * 10 ** (min(LOUDNESS - 2 - lufs, -0.5 - peak) / 20)
    bar, start = 240 / clip["bpm"], clip.get("start", 0.0)
    level = [float(db(np.sqrt((mix[:, int((start + b * bar) * RATE):int((start + (b + 1) * bar) * RATE)] ** 2).mean()))) for b in range(int((mix.shape[1] / RATE - start) / bar + 0.05))]
    count = max((b + 1 for b, v in enumerate(level) if v > max(level) - 20), default=0)
    print(f"{name}: соло, {lufs:.1f} LUFS, тактов {count}, громкость {np.round(level).astype(int)}")
    if count < 2:
        raise SystemExit(f"{name}: соло короче двух тактов")
    late, sure = phase(mix, start, bar)
    print(f"  от сетки {late * 1000:+.0f} мс, ровность {sure:.2f}")
    if sure > 0.3 and "start" not in clip:
        start = max(0.0, start + late)
    # Последней фразе не хватает тихого хвоста: дополняем тишиной до целой.
    if 0 < -count % SOLO <= 2:
        count += -count % SOLO
    mix = np.pad(mix, ((0, 0), (0, max(0, int((start + count * bar) * RATE) + 1 - mix.shape[1]))))
    if not args.check:
        encode(mix, args.out / f"{name}-solo.m4a", BITRATE["solo"])
    key = clip.get("key", args.keys.get(clip["genre"], ""))
    own = in_key([tones(mix[:, int(start * RATE):int((start + count * bar) * RATE)][:, i:i + RATE], 100, 2500) for i in range(0, int((count - 1) * bar * RATE), RATE)], key)
    edge = [int((start + b * bar) * RATE) for b in range(count + 1)]
    notes = [tones(mix[:, a:z], 100, 2500) for a, z in zip(edge, edge[1:])]
    return {"id": name, "genre": clip["genre"], "bpm": clip["bpm"], "lead": clip.get("lead", "Solo"), "key": key, "in_key": own, "loop": count, "bars": [round(start + b * bar, 5) for b in range(count + 1)],
            "parts": [{"name": clip.get("title", "Solo"), "first": b, "bars": min(SOLO, count - b), "energy": 4, "layers": ["solo"], "groove": "", "shine": {},
                       "tones": {"solo": [n for n in notes[b:b + SOLO] if sum(n) > 0.5]}} for b in range(0, count, SOLO) if count - b > 1]}


def stamp(clip, args):
    """Отпечаток всего, от чего зависит результат: строка клипа, файл, подложка и сам скрипт."""
    h = hashlib.sha1(json.dumps([clip, args.keys.get(clip["genre"])], sort_keys=True).encode() + args.model.encode() + Path(__file__).read_bytes())
    for f in (clip["file"], None if clip.get("solo") else clip.get("pad", args.pads.get(clip["genre"]))):
        if f:
            h.update((args.source / f).read_bytes())
    return h.hexdigest()[:16]


def level(tracks):
    """Яркость слоёв становится баллом 0...1 внутри жанра."""
    for g in {t["genre"] for t in tracks}:
        parts = [p for t in tracks if t["genre"] == g for p in t["parts"] if p["shine"]]
        for k in LAYERS:
            v = [p["shine"][k] for p in parts]
            for p in parts:
                p["shine"] = p["shine"] | {k: round((p["shine"][k] - min(v)) / (max(v) - min(v) + 1e-9), 2)}


def main():
    here = Path(__file__).parent
    p = argparse.ArgumentParser()
    p.add_argument("clips", type=Path, nargs="?", default=here / "clips.json")
    p.add_argument("--source", type=Path, default=Path.home() / "tmp-trek-openai")
    p.add_argument("--out", type=Path, default=here / "../../ios/App/Resources/tracks")
    p.add_argument("--work", type=Path, default=Path.home() / ".cache/trek-stems/work")
    p.add_argument("--model", default="scnet")
    p.add_argument("--model-dir", type=Path, default=Path.home() / ".cache/trek-stems/scnet")
    p.add_argument("--only", action="append", help="готовить только этот клип")
    p.add_argument("--check", action="store_true", help="только проверить, файлы не писать")
    args = p.parse_args()
    args.work.mkdir(parents=True, exist_ok=True)
    args.out.mkdir(parents=True, exist_ok=True)
    book = json.loads(args.clips.read_text())
    clips, args.pads, args.keys, bad = book["clips"], book["pads"], book["keys"], []
    for name, clip in clips.items():
        if args.only and name not in args.only:
            continue
        note = args.work / f"{name}.json"
        mark, was = stamp(clip, args), json.loads(note.read_text()) if note.exists() else {}
        files = [args.out / f"{name}-{k}.m4a" for k in (("solo",) if clip.get("solo") else LAYERS + EXTRA)]
        if not args.check and was.get("mark") == mark and all(f.exists() for f in files):
            continue
        try:
            track = prepare(name, clip, args)
        except SystemExit as e:
            # Один плохой клип не мешает остальным.
            bad.append(str(e))
            continue
        if not args.check:
            note.write_text(json.dumps({"mark": mark, "track": track}, ensure_ascii=False))
    if not args.check:
        tracks = [json.loads(f.read_text())["track"] for k in sorted(clips) if (f := args.work / f"{k}.json").exists() and k not in [b.split(":")[0].split(",")[0] for b in bad]]
        level(tracks)
        basses(tracks)
        keep = {f"{t['id']}-{k}.m4a" for t in tracks for k in (("solo",) if t["parts"][0]["layers"] == ["solo"] else LAYERS + EXTRA)}
        for f in args.out.glob("*.m4a"):
            if f.name not in keep:
                f.unlink()
        (args.out / "tracks.json").write_text(json.dumps({"rate": RATE, "tracks": tracks}, ensure_ascii=False, indent=1) + "\n")
        print(f"всего {sum(f.stat().st_size for f in args.out.glob('*.m4a')) / 1e6:.1f} МБ, клипов {len(tracks)}")
    if bad:
        raise SystemExit("Не вошли:\n  " + "\n  ".join(bad))


if __name__ == "__main__":
    main()
