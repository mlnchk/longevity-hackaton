"""Модели, которые делят готовый трек на ударные, бас и остальное.

Новая модель - ещё одна функция `(mix, folder) -> {"drums", "bass", "other"}` в `MODELS`.
`mix` - float32 [2, кадры] на 44100 Гц, слои той же формы. Сумму слоёв подгоняет `prepare.py`.

spleeter  Код и модели под MIT (статья JOSS 10.21105/joss.02154), обучена на внутренних данных Deezer.
          Папка: распакованный 4stems.tar.gz из релиза v1.4.0 github.com/deezer/spleeter.
scnet     Код и веса под MIT (автор, github.com/starrytong/SCNet/issues/35), обучена на MUSDB18-HQ:
          вопрос о платных приложениях в том же issue пока без ответа.
          Папка: SCNet.py и separation.py из репозитория, large.th и config.yaml из README.
"""
import importlib.util
import struct
import sys
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F

RATE = 44100
device = "mps" if torch.backends.mps.is_available() else "cpu"


# MARK: Spleeter

def _varint(b, i):
    value = shift = 0
    while True:
        value |= (b[i] & 127) << shift
        shift += 7
        i += 1
        if b[i - 1] < 128:
            return value, i


def _fields(b):
    """Поля protobuf: (номер, значение)."""
    i = 0
    while i < len(b):
        tag, i = _varint(b, i)
        kind = tag & 7
        if kind == 0:
            value, i = _varint(b, i)
        elif kind == 2:
            size, i = _varint(b, i)
            value, i = b[i:i + size], i + size
        else:
            size = 4 if kind == 5 else 8
            value, i = b[i:i + size], i + size
        yield tag >> 3, value


def _tf_checkpoint(folder):
    """Читает чекпойнт TensorFlow без TensorFlow: индекс - таблица LevelDB, веса лежат подряд."""
    index = (folder / "model.index").read_bytes()
    data = np.memmap(folder / "model.data-00000-of-00001", np.uint8, "r")

    def block(offset, size):
        assert index[offset + size] == 0, "сжатый индекс не поддержан"
        b = index[offset:offset + size]
        end = size - 4 - 4 * struct.unpack("<I", b[-4:])[0]
        i, key = 0, b""
        while i < end:
            shared, i = _varint(b, i)
            fresh, i = _varint(b, i)
            length, i = _varint(b, i)
            key = key[:shared] + b[i:i + fresh]
            i += fresh
            yield key, b[i:i + length]
            i += length

    foot = index[-48:]
    i = _varint(foot, _varint(foot, 0)[1])[1]
    offset, i = _varint(foot, i)
    size, i = _varint(foot, i)
    out = {}
    for _, handle in block(offset, size):
        o, k = _varint(handle, 0)
        for name, entry in block(o, _varint(handle, k)[0]):
            f = dict(_fields(entry))
            if not name or f.get(1) != 1:  # только float32
                continue
            shape = [dict(_fields(d)).get(1, 0) for n, d in _fields(f[2]) if n == 2]
            at = f.get(4, 0)
            out[name.decode()] = torch.from_numpy(np.frombuffer(data[at:at + f[5]].tobytes(), "<f4").reshape(shape).copy())
    return out


def spleeter(mix, folder):
    w = _tf_checkpoint(folder)

    def var(layer, n, part):
        t = w[f"{layer}{f'_{n}' if n else ''}/{part}"]
        return (t.permute(3, 2, 0, 1) if t.ndim == 4 else t).to(device)

    def unet(x, k):
        def conv(x, i):
            return F.conv2d(F.pad(x, (1, 2, 1, 2)), var("conv2d", 7 * k + i, "kernel"), var("conv2d", 7 * k + i, "bias"), stride=2)

        def up(x, i):
            n = 6 * k + i
            y = F.conv_transpose2d(x, var("conv2d_transpose", n, "kernel"), var("conv2d_transpose", n, "bias"), stride=2)
            return norm(F.elu(y[:, :, 1:-2, 1:-2]), 6 + i)

        def norm(x, i):
            n = 12 * k + i
            return F.batch_norm(x, *(var("batch_normalization", n, p) for p in ("moving_mean", "moving_variance", "gamma", "beta")), eps=1e-3)

        skips = []
        for i in range(6):
            y = conv(x, i)
            skips.append(y)
            x = F.elu(norm(y, i))
        y = up(skips[5], 0)
        for i in range(1, 6):
            y = up(torch.cat([skips[5 - i], y], 1), i)
        return torch.sigmoid(F.conv2d(F.pad(y, (3, 3, 3, 3)), var("conv2d", 7 * k + 6, "kernel"), var("conv2d", 7 * k + 6, "bias"), dilation=2))

    size, hop, frames, bins = 4096, 1024, 512, 1024
    window = torch.hann_window(size)
    n = mix.shape[1]
    spec = torch.stft(torch.from_numpy(mix), size, hop, window=window, pad_mode="constant", return_complex=True)
    total = spec.shape[2]
    # Куски по 12 с внахлёст, чтобы маска не прыгала на стыке.
    step = frames // 2
    fade = torch.hann_window(frames, periodic=True) + 1e-3
    weight = torch.zeros(total + frames)
    acc = torch.zeros(4, 2, bins, total + frames)
    padded = F.pad(spec[:, :bins].abs(), (0, frames))
    for at in range(-step, total, step):
        a = max(0, at)
        x = padded[:, :, a:at + frames]
        x = F.pad(x, (a - at, 0))
        part = x.permute(0, 2, 1)[None].to(device)  # [1, 2, время, частота]
        with torch.no_grad():
            out = torch.stack([(unet(part, k) * part)[0].cpu() for k in range(4)]) ** 2
        mask = ((out + 1e-10 / 4) / (out.sum(0) + 1e-10)).permute(0, 1, 3, 2) * fade
        acc[..., a:at + frames] += mask[..., a - at:]
        weight[a:at + frames] += fade[a - at:]
    masks = (acc / weight.clamp_min(1e-6))[..., :total]
    # Модель видит звук до 11 кГц, выше держим средний раздел верхней полосы.
    top = masks[:, :, -128:].mean(2, keepdim=True).expand(-1, -1, spec.shape[1] - bins, -1)
    masks = torch.cat([masks, top], 2)
    stems = [torch.istft(spec * m, size, hop, window=window, length=n) for m in masks]
    vocals, drums, bass, other = (s.numpy() for s in stems)
    return {"drums": drums, "bass": bass, "other": other + vocals}


# MARK: SCNet

def scnet(mix, folder):
    import yaml
    spec = importlib.util.spec_from_file_location("scnet", folder / "__init__.py", submodule_search_locations=[str(folder)])
    sys.modules["scnet"] = importlib.util.module_from_spec(spec)
    from scnet.SCNet import SCNet
    net = SCNet(**yaml.safe_load((folder / "config.yaml").read_text())["model"])
    state = torch.load(folder / "large.th", map_location="cpu", weights_only=True)
    state = state.get("best_state", state.get("state", state))
    net.load_state_dict({k.removeprefix("module."): v for k, v in state.items()})
    net = net.to(device).eval()
    x = torch.from_numpy(mix)
    mean, std = x.mean(0).mean(), x.mean(0).std()
    x = (x - mean) / std
    size, step, n = RATE * 11, RATE * 11 // 2, x.shape[1]
    x = F.pad(x, (step, size))
    fade = torch.hann_window(size, periodic=True) + 1e-3
    acc, weight = torch.zeros(4, 2, x.shape[1] + size), torch.zeros(x.shape[1] + size)
    for at in range(0, n + step, step):
        part = F.pad(x[:, at:at + size], (0, max(0, size - (x.shape[1] - at))))
        with torch.no_grad():
            y = net(part[None].to(device))[0].cpu()
        acc[..., at:at + size] += y * fade
        weight[at:at + size] += fade
    out = ((acc / weight.clamp_min(1e-6)) * std)[..., step:step + n].numpy()
    drums, bass, other, vocals = out
    return {"drums": drums, "bass": bass, "other": other + vocals}


MODELS = {"spleeter": spleeter, "scnet": scnet}


def separate(model, mix, folder):
    return MODELS[model](mix, Path(folder).expanduser())
