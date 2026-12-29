"""Turns Demucs v4 (htdemucs, MIT licence, https://github.com/adefossez/demucs) into a Core ML model that
returns the vocals. The Fourier transforms stay outside the model and run in Swift (VocalSplit.swift).

Runs on the build server: python convert_demucs.py OUT_FOLDER --reference song.mp3
"""
import argparse, math, pathlib, sys, types
import numpy as np
import torch
import coremltools as ct
from demucs.htdemucs import HTDemucs

LENGTH = 343980  # 7.8 seconds at 44.1 kHz, the length the model was trained on
FRAMES = math.ceil(LENGTH / 1024)
VOCALS = 3


class VocalCore(torch.nn.Module):
    """HTDemucs.forward without the transforms, keeping only the vocals."""

    def __init__(self, model):
        super().__init__()
        self.m = model

    def forward(self, spectrum, mix):
        m = self.m
        x = spectrum
        mean = x.mean(dim=(1, 2, 3), keepdim=True)
        n = x.shape[1] * x.shape[2] * x.shape[3]
        std = torch.sqrt(((x - mean) ** 2).sum(dim=(1, 2, 3), keepdim=True) / float(n - 1))
        x = (x - mean) / (1e-5 + std)
        xt = mix
        meant = xt.mean(dim=(1, 2), keepdim=True)
        nt = xt.shape[1] * xt.shape[2]
        stdt = torch.sqrt(((xt - meant) ** 2).sum(dim=(1, 2), keepdim=True) / float(nt - 1))
        xt = (xt - meant) / (1e-5 + stdt)

        saved, saved_t, lengths, lengths_t = [], [], [], []
        for i, encode in enumerate(m.encoder):
            lengths.append(int(x.shape[-1]))
            inject = None
            if i < len(m.tencoder):
                lengths_t.append(int(xt.shape[-1]))
                tenc = m.tencoder[i]
                xt = tenc(xt)
                if not tenc.empty:
                    saved_t.append(xt)
                else:
                    inject = xt
            x = encode(x, inject)
            if i == 0 and m.freq_emb is not None:
                emb = m.freq_emb(torch.arange(int(x.shape[-2]))).t()[None, :, :, None]
                x = x + m.freq_emb_scale * emb
            saved.append(x)
        if m.crosstransformer:
            b, c, f, t = [int(v) for v in x.shape]
            if m.bottom_channels:
                x = m.channel_upsampler(x.reshape(b, c, f * t)).reshape(b, m.bottom_channels, f, t)
                xt = m.channel_upsampler_t(xt)
            x, xt = m.crosstransformer(x, xt)
            if m.bottom_channels:
                x = m.channel_downsampler(x.reshape(b, m.bottom_channels, f * t)).reshape(b, c, f, t)
                xt = m.channel_downsampler_t(xt)
        for i, decode in enumerate(m.decoder):
            x, pre = decode(x, saved.pop(-1), lengths.pop(-1))
            offset = m.depth - len(m.tdecoder)
            if i >= offset:
                tdec = m.tdecoder[i - offset]
                length_t = lengths_t.pop(-1)
                if tdec.empty:
                    xt, _ = tdec(pre[:, :, 0], None, length_t)
                else:
                    xt, _ = tdec(xt, saved_t.pop(-1), length_t)
        x = x.reshape(1, len(m.sources), 4, 2048, FRAMES)[:, VOCALS] * std + mean
        xt = xt.reshape(1, len(m.sources), 2, LENGTH)[:, VOCALS] * stdt + meant
        return x, xt


def plain_attention(self, query, key, value, key_padding_mask=None, need_weights=True, attn_mask=None, **_):
    """nn.MultiheadAttention written out, since Core ML has no version of PyTorch's fused one."""
    b, tq, c = [int(v) for v in query.shape]
    tk, h = int(key.shape[1]), self.num_heads
    q, k, v = [torch.nn.functional.linear(x, w, s) for x, w, s in zip(
        (query, key, value), self.in_proj_weight.chunk(3), self.in_proj_bias.chunk(3))]
    q = q.reshape(b, tq, h, c // h).transpose(1, 2)
    k = k.reshape(b, tk, h, c // h).transpose(1, 2)
    v = v.reshape(b, tk, h, c // h).transpose(1, 2)
    a = torch.softmax(q @ k.transpose(-1, -2) / math.sqrt(c // h), dim=-1)
    return self.out_proj((a @ v).transpose(1, 2).reshape(b, tq, c)), None


def fix_converter():
    """coremltools 9 calls int() on one-element arrays, which NumPy 2 refuses."""
    from coremltools.converters.mil import Builder as mb
    from coremltools.converters.mil.frontend.torch import ops
    original = ops._cast

    def cast(context, node, dtype, dtype_name):
        x = context[node.inputs[0]]
        if getattr(x, "val", None) is not None and np.size(x.val) == 1:
            context.add(mb.const(val=dtype(np.asarray(x.val).reshape(-1)[0]), name=node.name), node.name)
        else:
            original(context, node, dtype, dtype_name)
    ops._cast = cast


def load(random_weights):
    if random_weights:
        from fractions import Fraction
        model = HTDemucs(sources=["drums", "bass", "other", "vocals"], bottom_channels=512, segment=Fraction(39, 5),
                         dconv_comp=8, t_layers=5, t_heads=8, t_group_norm=False)
    else:
        from demucs.pretrained import get_model
        model = get_model("htdemucs")
        if hasattr(model, "models"):
            model = model.models[0]
    assert list(model.sources)[VOCALS] == "vocals" and int(model.segment * model.samplerate) == LENGTH
    return model.cpu().float().eval()


def main():
    ask = argparse.ArgumentParser()
    ask.add_argument("out")
    ask.add_argument("--reference")
    ask.add_argument("--random", action="store_true")
    args = ask.parse_args()
    out = pathlib.Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    torch.manual_seed(1)
    model = load(args.random)

    noise = torch.randn(1, 2, LENGTH) * 0.1
    with torch.no_grad():
        want = model(noise)[:, VOCALS]
        z = model._magnitude(model._spec(noise))
    if args.reference:  # The original PyTorch answer for a real song, which the Swift version must match.
        from demucs.apply import apply_model
        import subprocess
        raw = subprocess.run(["ffmpeg", "-v", "error", "-i", args.reference, "-t", "20", "-ac", "2", "-ar", "44100", "-f", "f32le", "-"], capture_output=True, check=True).stdout
        song = torch.from_numpy(np.frombuffer(raw, np.float32).reshape(-1, 2).T.copy())
        with torch.no_grad():
            vocals = apply_model(model, song[None], shifts=0, overlap=0.25)[0, VOCALS]
        song.numpy().tofile(out / "song.f32")
        vocals.numpy().tofile(out / "vocals.f32")
        print("reference", tuple(song.shape), "vocal level", float(vocals.std()), "song level", float(song.std()))

    for part in model.modules():
        if isinstance(part, torch.nn.MultiheadAttention):
            part.forward = types.MethodType(plain_attention, part)
    core = VocalCore(model).eval()
    with torch.no_grad():
        spec, wave = core(z, noise)
        spec = spec.reshape(1, 2, 2, 2048, FRAMES)
        got = model._ispec(torch.complex(spec[:, :, 0], spec[:, :, 1]), LENGTH) + wave
        error = float((got - want).abs().max() / want.abs().max())
        print("split model against original, worst error", error)
        assert error < 1e-3
        traced = torch.jit.trace(core, (z, noise), check_trace=False)

    fix_converter()
    package = ct.convert(traced, convert_to="mlprogram", minimum_deployment_target=ct.target.iOS18,
                         compute_precision=ct.precision.FLOAT32,  # 16-bit maths loses too much detail here
                         inputs=[ct.TensorType("spectrum", shape=z.shape, dtype=np.float32), ct.TensorType("mix", shape=noise.shape, dtype=np.float32)],
                         outputs=[ct.TensorType("vocal_spectrum", dtype=np.float32), ct.TensorType("vocal_wave", dtype=np.float32)])
    package.author = "Alexandre Defossez and others (Demucs v4, MIT licence). Converted for GMusic."
    package.short_description = "Separates the vocals from 7.8 seconds of stereo music."
    # Eight bits per weight, with a scale for every channel: a quarter of the size.
    import coremltools.optimize.coreml as cto
    small = cto.linear_quantize_weights(package, cto.OptimizationConfig(cto.OpLinearQuantizerConfig(mode="linear_symmetric", dtype="int8", granularity="per_channel")))
    small.save(str(out / "VocalSplit.mlpackage"))
    if args.reference:
        package.save(str(out / "VocalSplitFull.mlpackage"))


if __name__ == "__main__":
    sys.exit(main())
