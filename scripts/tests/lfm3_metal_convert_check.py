#!/usr/bin/env python3
"""IOSLocalLLM/Services/LiquidMetal/lfm_convert.mm against the publisher's lfm.py, byte for byte, on small random GGUFs.

  python3 -I scripts/tests/lfm3_metal_convert_check.py LFM3_METAL_CHECKOUT GGUF_PY LLAMA_XCFRAMEWORK

LFM3_METAL_CHECKOUT: Liquid4All/lfm3-metal at the commit named in lfm.h (its lfm.py is not vendored);
GGUF_PY: llama.cpp's gguf-py; LLAMA_XCFRAMEWORK: the app's runtime. Needs numpy and about 450 MB of free disk.
"""
import os
import subprocess
import sys
import tempfile
import types

sys.dont_write_bytecode = True
checkout, gguf_py, xcframework = map(os.path.abspath, sys.argv[1:4])
sys.path[:0] = [checkout, gguf_py]
sys.modules.setdefault("yaml", types.ModuleType("yaml"))  # gguf imports it for model cards only
import numpy as np
import gguf
import lfm
from gguf.quants import quantize

HERE = os.path.dirname(os.path.abspath(__file__))
ENGINE = os.path.join(HERE, "..", "..", "IOSLocalLLM", "Services", "LiquidMetal")
Q4, Q6, Q8, F16, F32 = (gguf.GGMLQuantizationType[n] for n in ("Q4_0", "Q6_K", "Q8_0", "F16", "F32"))
H, V, FF, TYPES = 2048, 4096, 64, "ccfcscfcscfcscfcscfcscfc"
rng = np.random.default_rng(7)
MAIN = """
#include "lfm.h"
#include <cstdio>
#include <cstdlib>
static int stop(void* n) { return n && --*(int*)n < 0; }
int main(int c, char** v) {
  char err[256] = "";
  int left = c > 6 ? atoi(v[6]) : 0;
  const int r = lfm_convert(v[1], v[2], v[3], v[4], v[5], stop, c > 6 ? &left : nullptr, err, sizeof err);
  if (r) fprintf(stderr, "%s\\n", err);
  return r ? 1 : 0;
}
"""


def add(w, name, shape, kind):
    x = (rng.standard_normal(shape) * 0.05).astype(np.float32)
    if kind == Q4:
        x.reshape(-1, 32)[::97] = 0  # all-zero groups: scale 0
        w.add_tensor(name, quantize(x, Q4), raw_dtype=Q4)
    elif kind == Q8:
        w.add_tensor(name, quantize(x, Q8), raw_dtype=Q8)
    elif kind == Q6:  # gguf-py cannot make Q6_K: random blocks with a sane scale
        b = rng.integers(0, 256, (shape[0], shape[1] // 256, 210), np.uint8)
        b[..., 208:] = (rng.random((*b.shape[:2], 1)) * 1e-4).astype(np.float16).view(np.uint8)
        w.add_tensor(name, b.reshape(shape[0], -1), raw_dtype=Q6)
    else:
        w.add_tensor(name, x.astype(np.float16 if kind == F16 else np.float32))


def save(w):
    w.write_header_to_file(), w.write_kv_data_to_file(), w.write_tensors_to_file(), w.close()


def target(path):
    w = gguf.GGUFWriter(path, "lfm3")
    w.add_block_count(len(TYPES)), w.add_feed_forward_length(FF)
    add(w, "token_embd.weight", (V, H), Q6), add(w, "output_norm.weight", (H,), F32)
    for i, t in enumerate(TYPES):
        b = f"blk.{i}."
        for n in ("attn_norm", "post_attention_norm", "ffn_norm", "post_ffw_norm"):
            add(w, b + n + ".weight", (H,), F32)
        if t == "c":
            add(w, b + "shortconv.in_proj.weight", (H, H), Q4), add(w, b + "shortconv.out_proj.weight", (H, H), Q4)
            add(w, b + "shortconv.conv.weight", (H, 7), F16)
        else:
            for n, N in (("q", H), ("k", 512), ("v", 512), ("gate", H)):
                add(w, b + f"attn_{n}.weight", (N, H), Q4)
            add(w, b + "attn_output.weight", (H, H), Q4)
            add(w, b + "attn_q_norm.weight", (128,), F32), add(w, b + "attn_k_norm.weight", (128,), F32)
        add(w, b + "ffn_gate.weight", (FF, H), Q4), add(w, b + "ffn_up.weight", (FF, H), Q4), add(w, b + "ffn_down.weight", (H, FF), Q4)
    save(w)


def drafter(path):
    w, L, rank = gguf.GGUFWriter(path, "dflash"), 2, 256
    w.add_block_count(L), w.add_feed_forward_length(FF), w.add_embedding_length(H), w.add_head_count(16), w.add_head_count_kv(4)
    w.add_key_length(128), w.add_layer_norm_rms_eps(1e-5), w.add_rope_freq_base(1000000.0), w.add_mask_token_id(124893)
    for k, v in (("block_size", 16), ("conv_kernel_size", 2), ("conv_group_size", 16), ("selector_rank", rank), ("selector_top_k", 8)):
        w.add_uint32("dflash." + k, v)
    w.add_array("dflash.target_layers", [3, 9, 15, 21, 24])
    add(w, "fc.weight", (H, 5 * H), Q4), add(w, "selector_hidden.weight", (rank, H), Q4)
    add(w, "enc.output_norm.weight", (H,), F32), add(w, "output_norm.weight", (H,), F32)
    add(w, "selector_predecessor.weight", (V, rank), Q8), add(w, "selector_successor.weight", (V, rank), Q8)
    for i in range(L):
        b = f"blk.{i}."
        add(w, b + "attn_norm.weight", (H,), F32), add(w, b + "ffn_norm.weight", (H,), F32)
        for n, N in (("attn_q", H), ("attn_k", 512), ("attn_v", 512), ("attn_output", H), ("ffn_gate", FF), ("ffn_up", FF)):
            add(w, b + n + ".weight", (N, H), Q4)
        add(w, b + "ffn_down.weight", (H, FF), Q4)
        add(w, b + "attn_q_norm.weight", (128,), F32), add(w, b + "attn_k_norm.weight", (128,), F32)
        for n in ("attn", "ffn"):
            add(w, b + n + "_conv_proj.weight", (4 * H // 16, H), Q4), add(w, b + n + "_conv_base", (4, H), F32)
    save(w)


def parse(path):  # and removes it: the disk holds one copy at a time
    raw = open(path, "rb").read()
    os.remove(path)
    lines = raw[: lfm.HEADER].split(b"\nend\n")[0].decode().split("\n")
    config = {k: v for k, _, v in (l.partition(" ") for l in lines if not l.startswith("tensor "))}
    blobs = {n: raw[int(o):int(o) + int(s)] for _, n, o, s in (l.split() for l in lines if l.startswith("tensor "))}
    order = [l for l in lines if l.startswith("tensor ")]
    return len(raw), config, order, blobs


def number(v):
    try:
        return float(v)
    except ValueError:
        return v


def compare(ours, theirs):
    (n, c, o, b), (n2, c2, o2, b2) = parse(ours), theirs
    assert (n, o) == (n2, o2), "file size or tensor table"
    assert {k: number(v) for k, v in c.items()} == {k: number(v) for k, v in c2.items()}, (c, c2)
    for name in b:
        if name == "head.err":  # a rounded-up bound, summed in another order
            x, y = (np.frombuffer(q[name], np.int16).astype(int) for q in (b, b2))
            assert np.abs(x - y).max() <= 1, name
        else:
            assert b[name] == b2[name], name
    print(f"{os.path.basename(ours)}: {len(b)} tensors match")


with tempfile.TemporaryDirectory() as d:
    p = lambda n: os.path.join(d, n)
    target(p("t.gguf")), drafter(p("d.gguf"))
    ids = np.sort(rng.choice(V, 1024, replace=False)).astype(np.int64)
    ids.astype(np.int32).tofile(p("vocab"))
    cfg = dict(hidden_size=H, head_dim=128, num_attention_heads=16, num_key_value_heads=4, intermediate_size=FF, vocab_size=V,
               conv_L_cache=7, sliding_window=256, norm_eps=1e-5, use_sandwich_norm=True, tie_word_embeddings=True,
               rope_parameters=dict(full_attention=dict(partial_rotary_factor=0.5, rope_theta=1000000.0),
                                    sliding_attention=dict(rope_theta=10000)))
    t = lfm.load_gguf_tensors(p("t.gguf"), cfg, TYPES)
    t.update(lfm.screen_head(t["embed"], 32))
    lfm.write_model(p("t.ref"), lfm.target_lines(cfg, TYPES, "int4") + ["group 32", "source LFM3-1.7B-QAD-Q4_0.gguf"], t, False)
    t_ref = parse(p("t.ref"))
    lines, dt = lfm.load_dflash2_tensors(p("d.gguf"))
    dt["lm_head"], dt["sel_succ"], dt["dvocab"] = t["embed"][ids], dt["sel_succ"][ids], ids.astype(np.int32)
    lfm.write_model(p("d.ref"), ["LFM1", "kind draft", *lines, "draft_vocab 1024", "format int4", "group 32"], dt, True, 32)
    d_ref = parse(p("d.ref"))
    del t, dt

    fw = os.path.join(xcframework, "ios-arm64-maccatalyst")
    open(p("main.mm"), "w").write(MAIN)
    subprocess.check_call(["xcrun", "clang++", "-O2", "-std=c++17", "-fobjc-arc", "-DLFM_CONVERT_TEST", "-target", "arm64-apple-ios27.0-macabi",
                           "-isysroot", subprocess.check_output(["xcrun", "--show-sdk-path"], text=True).strip(),
                           "-I", ENGINE, "-I", os.path.join(fw, "llama.framework", "Headers"), "-F", fw, "-framework", "llama",
                           "-framework", "Foundation", "-Wl,-rpath," + fw, os.path.join(ENGINE, "lfm_convert.mm"), p("main.mm"), "-o", p("conv")])
    run = lambda *a: subprocess.run([p("conv"), *a], capture_output=True, text=True)
    r = run(p("t.gguf"), p("d.gguf"), p("vocab"), p("t.bin"), p("d.bin"))
    assert r.returncode == 0, r.stderr
    compare(p("t.bin"), t_ref), compare(p("d.bin"), d_ref)

    # Refusals and a cancel leave nothing behind
    before = set(os.listdir(d))
    open(p("cut.gguf"), "wb").write(open(p("t.gguf"), "rb").read(50_000_000))
    for what, a in (("cancel", (p("t.gguf"), p("d.gguf"), p("vocab"), p("x"), p("y"), "3")),
                    ("cut short", (p("cut.gguf"), p("d.gguf"), p("vocab"), p("x"), p("y"))),
                    ("swapped", (p("d.gguf"), p("t.gguf"), p("vocab"), p("x"), p("y"))),
                    ("missing", (p("no.gguf"), p("d.gguf"), p("vocab"), p("x"), p("y")))):
        r = run(*a)
        assert r.returncode == 1 and r.stderr, what
        print(f"{what}: refused ({r.stderr.strip().splitlines()[-1]})")
    assert set(os.listdir(d)) - before == {"cut.gguf"}
print("ok")
