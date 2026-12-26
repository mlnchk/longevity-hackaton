#!/usr/bin/env python3
"""Приём заказанной музыки одной командой: архивы с `manifest.json` -> строки в clips.json -> слои в приложении.

    python -I tools/stems/intake.py ~/Downloads/funk.zip ~/Downloads/garage-rock.zip

Можно дать папку с архивами. Запускать сколько угодно раз: новые архивы добавляются, старые клипы заново не считаются.
Берёт только клипы со статусом ok. Черновик после прослушивания: `--draft funk-4`. Не понравился клип: `--drop funk-4`.
Имена задают место клипа: `funk-3.wav` - тема, `funk-solo-1.wav` - соло, `funk-pad.wav` - подложка жанра.
"""
import argparse
import json
import re
import subprocess
import sys
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
# Начало имени файла: жанр в игре, темп, темы без ударной установки.
GENRES = {"funk": ("funk", 160, {}), "hyperpop": ("hyperpop", 150, {}), "industrial": ("industrialRock", 160, {}),
          "orchestral": ("orchestral", 156, {"split": "attacks", "ride": True}), "garage": ("garageRock", 150, {})}
NAME = re.compile(rf"({'|'.join(GENRES)})-(pad|solo-\d+|\d+)")
BIGGEST, APP = 100_000_000, 100_000_000


def unpack(path, folder, drafts):
    """Достаёт из архива только WAV с известными именами. Возвращает [(имя, строка манифеста)] и список невзятых."""
    taken, left = [], []
    with zipfile.ZipFile(path) as z:
        inside = {Path(i.filename).name: i for i in z.infolist() if not i.is_dir() and "__MACOSX" not in i.filename}
        if "manifest.json" not in inside:
            raise SystemExit(f"{path.name}: нет manifest.json")
        rows = json.loads(z.read(inside["manifest.json"]))
        if isinstance(rows, dict):
            rows = next((v for v in rows.values() if isinstance(v, list)), [])
        for row in rows:
            file = Path(str(row.get("file", ""))).name
            name, status = file.removesuffix(".wav"), str(row.get("status", "")).strip().lower()
            if not NAME.fullmatch(name):
                left.append(f"{file or 'без имени'}: незнакомое имя")
            elif status != "ok" and not (status == "draft" and name in drafts):
                left.append(f"{name}: {status or 'без статуса'}" + (f", взять: --draft {name}" if status == "draft" else ""))
            elif file not in inside:
                left.append(f"{name}: в манифесте есть, в архиве нет")
            elif inside[file].file_size > BIGGEST:
                left.append(f"{name}: {inside[file].file_size // 1_000_000} МБ, слишком большой")
            else:
                folder.mkdir(parents=True, exist_ok=True)
                (folder / file).write_bytes(z.read(inside[file]))
                taken.append((name, row))
    return taken, left


def add(book, name, row, file):
    start, kind = NAME.fullmatch(name).groups()
    genre, bpm, extra = GENRES[start]
    if kind == "pad":
        book["pads"][genre] = file
        return
    clip = {"genre": genre, "bpm": bpm, "file": file, "title": str(row.get("title") or name), "lead": str(row.get("lead") or "Lead")}
    book["clips"][name] = clip | ({"solo": True} if kind.startswith("solo") else {"phrase": 8} | extra)


def write(path, book):
    def row(clip):
        line = json.dumps({k: v for k, v in clip.items() if k != "sections"}, ensure_ascii=False)
        if "sections" not in clip:
            return line
        return line[:-1] + ', "sections": [\n' + ",\n".join("    " + json.dumps(s, ensure_ascii=False) for s in clip["sections"]) + "\n  ]}"
    rows = ",\n".join(f"  {json.dumps(k)}: {row(v)}" for k, v in book["clips"].items())
    heads = "".join(f"{json.dumps(k)}: {json.dumps(v, ensure_ascii=False)},\n" for k, v in book.items() if k != "clips")
    path.write_text("{\n" + heads + '"clips": {\n' + rows + "\n}}\n")


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("zips", type=Path, nargs="*", help="архивы или папки с ними")
    p.add_argument("--draft", action="append", default=[], help="взять и этот черновик")
    p.add_argument("--drop", action="append", default=[], help="убрать клип из игры")
    p.add_argument("--clips", type=Path, default=HERE / "clips.json")
    p.add_argument("--source", type=Path, default=Path.home() / "tmp-trek-openai")
    p.add_argument("--out", type=Path, default=HERE / "../../ios/App/Resources/tracks")
    p.add_argument("--work", type=Path, default=Path.home() / ".cache/trek-stems/work")
    args = p.parse_args()
    before = args.clips.read_text()
    book, left, new = json.loads(before), [], []
    for path in [z for f in args.zips for z in (sorted(f.glob("*.zip")) if f.is_dir() else [f])]:
        if path.is_dir() or not zipfile.is_zipfile(path):
            left.append(f"{path.name}: не архив")
            continue
        taken, no = unpack(path, args.source / "intake" / path.stem, args.draft)
        left += no
        for name, row in taken:
            add(book, name, row, f"intake/{path.stem}/{name}.wav")
            new.append(name)
    for name in args.drop:
        book["clips"].pop(name, None)
    write(args.clips, book)
    try:
        code = subprocess.run([sys.executable, "-u", "-W", "ignore", HERE / "prepare.py", args.clips, "--source", args.source, "--out", args.out, "--work", args.work]).returncode
    except KeyboardInterrupt:
        args.clips.write_text(before)
        raise
    library = args.out / "tracks.json"
    ready = {t["id"]: t for t in json.loads(library.read_text())["tracks"]} if library.exists() else {}
    # Клип, который не прошёл подготовку, в списке не остаётся.
    broken = [n for n in book["clips"] if n not in ready]
    if broken and ready:
        for n in broken:
            del book["clips"][n]
        write(args.clips, book)
    size = sum(f.stat().st_size for f in args.out.glob("*.m4a"))
    print("\nПринято:")
    for n in new:
        t = ready.get(n)
        if n.endswith("-pad"):
            print(f"  {n}: подложка жанра")
        elif t:
            bars, own = sum(x["bars"] for x in t["parts"]), 16 if "-solo-" in n else 32
            tune = json.loads((args.work / f"{n}.json").read_text())["track"]["in_key"]
            odd = ["целых тактов мало"] * (bars < own * 0.75) + [f"спорит с тональностью {t['key']}"] * (tune < 0.8)
            odd += [f"{x['name']} без {w}" for x in t["parts"] if "-solo-" not in n for k, w in (("drums", "бита"), ("bass", "баса")) if k not in x["layers"]]
            print(f"  {n}: {bars} тактов из {own}, {t['lead']}, в тональности {tune:.0%}" + (f"  <- послушать: {', '.join(odd)}" if odd else ""))
    for title, rows in (("Не взято", left), ("Не прошли подготовку", broken)):
        if rows:
            print(title + ":\n  " + "\n  ".join(rows))
    print("По жанрам, минут тем и число соло:")
    for genre, *_ in GENRES.values():
        own = [t for t in ready.values() if t["genre"] == genre]
        play = sum(x["bars"] * 240 / t["bpm"] for t in own for x in t["parts"] if "solo" not in x["layers"]) / 60
        print(f"  {genre}: {play:.1f} мин, соло {sum('solo' in t['parts'][0]['layers'] for t in own)}")
    print(f"Звук в приложении: {size / 1e6:.0f} МБ" + (f"  <- больше {APP // 1_000_000}" if size > APP else ""))
    raise SystemExit(code)


if __name__ == "__main__":
    main()
