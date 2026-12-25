#!/usr/bin/env python3
"""Convert pfnet/plamo-3-translate-0.8b (Safetensors) to a stateful INT4 CoreML model.

Outputs (outside git repo by default):
  - PLaMo3Translate08B-INT4.mlpackage
  - PLaMo3Translate08B-INT4.mlmodelc  (compiled via xcrun coremlcompiler)
  - tokenizer.jsonl
"""

from __future__ import annotations

import argparse
import json
import math
import os
import re
import shutil
import subprocess
import time
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import coremltools as ct
import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F
from huggingface_hub import snapshot_download
from safetensors.torch import load_file

REPO_ID = "pfnet/plamo-3-translate-0.8b"
PACKAGE_NAME = "PLaMo3Translate08B-INT4.mlpackage"
COMPILED_NAME = "PLaMo3Translate08B-INT4.mlmodelc"

BOUNDARY_CHAR = "\uee00"
BOUNDARY_TOKEN_ID = 10_000_000
INVALID_SCORE = -20_000_000
UNKNOWN_SCORE = -10_000_000
STOP_TOKEN_IDS = {1, 2, 3, 16}


# ---------------------------------------------------------------------------
# Pure-Python reference Plamo3Tokenizer (zero numba dependency)
# Exact match to pfnet/plamo-3-translate-0.8b/tokenization_plamo.py
# ---------------------------------------------------------------------------

class ReferencePlamo3Tokenizer:
    def __init__(
        self,
        jsonl_path: Path,
        break_spaces: int = 2,
        break_repeats: int = 4,
    ) -> None:
        self.tokens: List[str] = []
        self.bytes_map: List[int] = [0] * 256
        # Trie node: dict[int_codepoint, node_id], token_id, score_int
        self.children: List[Dict[int, int]] = [{}]
        self.node_token: List[int] = [-1]
        self.node_score: List[int] = [INVALID_SCORE]

        with open(jsonl_path, "r", encoding="utf-8") as f:
            for token_id, line in enumerate(f):
                line = line.strip()
                if not line:
                    continue
                row = json.loads(line)
                tok = str(row[0])
                score = float(row[1])
                typ = row[2] if len(row) > 2 else ""
                self.tokens.append(tok)
                if typ == "BYTE":
                    self.bytes_map[int(tok[3:5], 16)] = token_id
                    continue
                self._insert(tok, token_id, int(round(score * 1e4)))

        # Insert internal boundary char token
        self._insert(BOUNDARY_CHAR, BOUNDARY_TOKEN_ID, 0)

        self.sp_re = re.compile(r"(<\|plamo:[^|\s]{0,64}\|>)")
        self.break_re = re.compile(f"((.)\\2{{{break_repeats - 1},}}| {{{break_spaces},}})")

    def _insert(self, piece: str, token_id: int, score_int: int) -> None:
        node = 0
        for ch in piece:
            cp = ord(ch)
            nxt = self.children[node].get(cp)
            if nxt is None:
                nxt = len(self.children)
                self.children[node][cp] = nxt
                self.children.append({})
                self.node_token.append(-1)
                self.node_score.append(INVALID_SCORE)
            node = nxt
        self.node_token[node] = token_id
        self.node_score[node] = score_int

    def encode(self, text: str) -> List[int]:
        text = self.sp_re.sub(BOUNDARY_CHAR + r"\1" + BOUNDARY_CHAR, text)
        text = self.break_re.sub(BOUNDARY_CHAR + r"\1" + BOUNDARY_CHAR, text)
        data = [ord(ch) for ch in text]
        n = len(data)
        if n == 0:
            return []

        scores = [1 << 60] * (n + 1)
        scores[n] = 0
        best_len = [1] * (n + 1)
        best_tok = [-1] * (n + 1)

        for i in range(n - 1, -1, -1):
            node = 0
            matches: List[Tuple[int, int, int]] = []
            j = i
            while j < n:
                nxt = self.children[node].get(data[j])
                if nxt is None:
                    break
                node = nxt
                j += 1
                sc = self.node_score[node]
                if sc > INVALID_SCORE:
                    matches.append((j - i, self.node_token[node], sc))

            # Iterate longest -> shortest so strict `<` picks longest piece on ties.
            for length, tok_id, sc in reversed(matches):
                cand = scores[i + length] - sc
                if cand < scores[i]:
                    scores[i] = cand
                    best_len[i] = length
                    best_tok[i] = tok_id

            # Unknown single-scalar byte fallback (score = UNKNOWN_SCORE).
            cand = scores[i + 1] - UNKNOWN_SCORE
            if cand < scores[i]:
                scores[i] = cand
                best_len[i] = 1
                best_tok[i] = -1

        out: List[int] = []
        pos = 0
        while pos < n:
            tok_id = best_tok[pos]
            if tok_id >= 0:
                if tok_id != BOUNDARY_TOKEN_ID:
                    out.append(tok_id)
            else:
                for b in chr(data[pos]).encode("utf-8"):
                    out.append(self.bytes_map[b])
            pos += best_len[pos]
        return out

    def build_prompt_tokens(self, text: str, src: str, dst: str) -> List[int]:
        trimmed = text.strip()
        prompt = (
            "<|plamo:bos|><|plamo:tag|>dataset<|plamo:msg|>translation"
            f"<|plamo:tag|>input<|plamo:key|>lang<|plamo:val|>{src}<|plamo:msg|>{trimmed}"
            f"<|plamo:tag|>output<|plamo:key|>lang<|plamo:val|>{dst}<|plamo:msg|>"
        )
        return self.encode(prompt)

    def decode(self, token_ids: List[int]) -> str:
        buf = bytearray()
        for tid in token_ids:
            if tid in STOP_TOKEN_IDS or tid < 0 or tid >= len(self.tokens):
                continue
            tok = self.tokens[tid]
            if tok.startswith("<|plamo:") and tok.endswith("|>"):
                continue
            if len(tok) == 6 and tok.startswith("<0x") and tok.endswith(">"):
                buf.append(int(tok[3:5], 16))
            else:
                buf.extend(tok.encode("utf-8"))
        return buf.decode("utf-8", errors="replace").strip()


# ---------------------------------------------------------------------------
# Clean standalone Plamo3 module (exact math from modeling_plamo.py)
# ---------------------------------------------------------------------------

def _build_rope_tables(
    dim: int,
    max_seq_len: int,
    param: dict,
) -> Tuple[torch.Tensor, torch.Tensor]:
    base = float(param["rope_theta"])
    freq = base ** (torch.arange(0, dim, 2, dtype=torch.float32) / dim)
    if param.get("rope_type", "default") == "default":
        inv_freq = 1.0 / freq
        concentration = 1.0
    else:
        factor = float(param["factor"])
        beta_fast = float(param["beta_fast"])
        beta_slow = float(param["beta_slow"])
        orig_len = float(param["original_max_position_embeddings"])
        d_h = dim // 2
        low = d_h * math.log(orig_len / (beta_fast * 2.0 * math.pi)) / math.log(base)
        high = d_h * math.log(orig_len / (beta_slow * 2.0 * math.pi)) / math.log(base)
        interpolation = 1.0 / (factor * freq)
        extrapolation = 1.0 / freq
        ramp = (torch.arange(d_h, dtype=torch.float32) - low) / (high - low)
        mask = 1.0 - torch.clamp(ramp, 0.0, 1.0)
        inv_freq = interpolation * (1.0 - mask) + extrapolation * mask
        concentration = 0.1 * math.log(factor) + 1.0

    t = torch.arange(max_seq_len, dtype=torch.float32)
    freqs = torch.outer(t, inv_freq)
    emb = torch.cat((freqs, freqs), dim=-1)
    cos = emb.cos()[None, None, :, :] * concentration
    sin = emb.sin()[None, None, :, :] * concentration
    return cos, sin


def _rotate_half(x: torch.Tensor) -> torch.Tensor:
    half = x.shape[-1] // 2
    return torch.cat((-x[..., half:], x[..., :half]), dim=-1)


class PlamoRMSNormFolded(nn.Module):
    def __init__(self, hidden_size: int, eps: float = 1e-6) -> None:
        super().__init__()
        self.weight = nn.Parameter(torch.ones(hidden_size, dtype=torch.float32))
        self.eps = eps

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        orig_dtype = x.dtype
        xf = x.float()
        var = xf.pow(2).mean(-1, keepdim=True)
        out = xf * torch.rsqrt(var + self.eps)
        return out.to(orig_dtype) * self.weight.to(orig_dtype)


class PlamoAttention(nn.Module):
    def __init__(
        self,
        hidden_size: int,
        num_q_heads: int,
        num_kv_heads: int,
        head_dim: int,
        eps: float,
        layer_idx: int,
        cos: torch.Tensor,
        sin: torch.Tensor,
        k_cache: torch.Tensor,
        v_cache: torch.Tensor,
        use_state: bool,
    ) -> None:
        super().__init__()
        self.hidden_size = hidden_size
        self.num_q_heads = num_q_heads
        self.num_kv_heads = num_kv_heads
        self.head_dim = head_dim
        self.q_dim = num_q_heads * head_dim
        self.k_dim = num_kv_heads * head_dim
        self.v_dim = num_kv_heads * head_dim
        self.scale = head_dim ** -0.5
        self.layer_idx = layer_idx
        self.use_state = use_state

        self.qkv_proj = nn.Linear(hidden_size, self.q_dim + self.k_dim + self.v_dim, bias=False)
        self.o_proj = nn.Linear(self.q_dim, hidden_size, bias=False)
        self.q_norm = PlamoRMSNormFolded(head_dim, eps=eps)
        self.k_norm = PlamoRMSNormFolded(head_dim, eps=eps)

        self.register_buffer("cos_buf", cos, persistent=False)
        self.register_buffer("sin_buf", sin, persistent=False)
        # References to parent shared cache tensors (not registered as duplicate buffers).
        self._k_cache = k_cache
        self._v_cache = v_cache

    def forward(
        self,
        hidden_states: torch.Tensor,
        causal_mask: torch.Tensor,
        past_k: Optional[torch.Tensor] = None,
        past_v: Optional[torch.Tensor] = None,
    ) -> Tuple[torch.Tensor, Optional[torch.Tensor], Optional[torch.Tensor]]:
        bsz, q_len, _ = hidden_states.shape
        qkv = self.qkv_proj(hidden_states)
        q, k, v = torch.split(qkv, [self.q_dim, self.k_dim, self.v_dim], dim=-1)
        q = q.view(bsz, q_len, self.num_q_heads, self.head_dim).transpose(1, 2)
        k = k.view(bsz, q_len, self.num_kv_heads, self.head_dim).transpose(1, 2)
        v = v.view(bsz, q_len, self.num_kv_heads, self.head_dim).transpose(1, 2)

        attn_dtype = q.dtype
        q = self.q_norm(q)
        k = self.k_norm(k)

        end_step = causal_mask.shape[-1]
        begin_step = end_step - q_len

        if self.use_state:
            self._k_cache[self.layer_idx, :, :, begin_step:end_step, :] = k
            self._v_cache[self.layer_idx, :, :, begin_step:end_step, :] = v
            k_all = self._k_cache[self.layer_idx, :, :, :end_step, :]
            v_all = self._v_cache[self.layer_idx, :, :, :end_step, :]
            new_k, new_v = None, None
        else:
            if past_k is not None:
                k_all = torch.cat((past_k, k), dim=2)
                v_all = torch.cat((past_v, v), dim=2)
            else:
                k_all = k
                v_all = v
            new_k, new_v = k_all, v_all

        # Per modeling_plamo.py: RoPE applied AFTER KV update using absolute position IDs.
        cos_q = self.cos_buf[:, :, begin_step:end_step, :].to(q.dtype)
        sin_q = self.sin_buf[:, :, begin_step:end_step, :].to(q.dtype)
        cos_k = self.cos_buf[:, :, :end_step, :].to(k_all.dtype)
        sin_k = self.sin_buf[:, :, :end_step, :].to(k_all.dtype)

        q = (q * cos_q) + (_rotate_half(q) * sin_q)
        k_rot = (k_all * cos_k) + (_rotate_half(k_all) * sin_k)

        # Compute attention in fp32 for numerical stability in CoreML FP16 mode.
        qf = q.float()
        kf = k_rot.float()
        vf = v_all.float()
        scores = torch.matmul(qf, kf.transpose(2, 3)) * self.scale
        scores = scores + causal_mask.float()
        weights = F.softmax(scores, dim=-1, dtype=torch.float32)
        out = torch.matmul(weights, vf).to(attn_dtype)
        out = out.transpose(1, 2).contiguous().view(bsz, q_len, self.q_dim)
        return self.o_proj(out), new_k, new_v


class PlamoMLP(nn.Module):
    def __init__(self, hidden_size: int, intermediate_size: int) -> None:
        super().__init__()
        self.gate_up_proj = nn.Linear(hidden_size, intermediate_size * 2, bias=False)
        self.down_proj = nn.Linear(intermediate_size, hidden_size, bias=False)

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        h = self.gate_up_proj(x)
        h0, h1 = h.chunk(2, dim=-1)
        return self.down_proj(F.silu(h0) * h1)


class PlamoDecoderLayer(nn.Module):
    def __init__(self, attn: PlamoAttention, hidden_size: int, intermediate_size: int, eps: float) -> None:
        super().__init__()
        self.mixer = attn
        self.mlp = PlamoMLP(hidden_size, intermediate_size)
        self.pre_mixer_norm = PlamoRMSNormFolded(hidden_size, eps=eps)
        self.post_mixer_norm = PlamoRMSNormFolded(hidden_size, eps=eps)
        self.pre_mlp_norm = PlamoRMSNormFolded(hidden_size, eps=eps)
        self.post_mlp_norm = PlamoRMSNormFolded(hidden_size, eps=eps)

    def forward(
        self,
        hidden_states: torch.Tensor,
        causal_mask: torch.Tensor,
        past_k: Optional[torch.Tensor] = None,
        past_v: Optional[torch.Tensor] = None,
    ) -> Tuple[torch.Tensor, Optional[torch.Tensor], Optional[torch.Tensor]]:
        residual = hidden_states
        h = self.pre_mixer_norm(hidden_states)
        h, nk, nv = self.mixer(h, causal_mask, past_k, past_v)
        h = self.post_mixer_norm(h)
        hidden_states = residual + h

        residual = hidden_states
        h = self.pre_mlp_norm(hidden_states)
        h = self.mlp(h)
        h = self.post_mlp_norm(h)
        hidden_states = residual + h
        return hidden_states, nk, nv


class Plamo3Standalone(nn.Module):
    def __init__(self, cfg: dict, state_dict: dict, max_context_size: int, use_state: bool) -> None:
        super().__init__()
        self.vocab_size = int(cfg["vocab_size"])
        self.hidden_size = int(cfg["hidden_size"])
        self.num_layers = int(cfg["num_hidden_layers"])
        self.num_q_heads = int(cfg["num_attention_heads"])
        self.num_kv_heads = int(cfg["num_key_value_heads"])
        self.head_dim = int(cfg["head_dim"])
        self.intermediate_size = int(cfg["intermediate_size"])
        self.eps = float(cfg["rms_norm_eps"])
        self.pattern = int(cfg["sliding_window_pattern"])
        self.embed_scale = (self.hidden_size ** 0.5) if cfg.get("scale_embedding", False) else 1.0
        self.use_state = use_state

        self.kv_cache_shape = (self.num_layers, 1, self.num_kv_heads, max_context_size, self.head_dim)
        k_buf = torch.zeros(self.kv_cache_shape, dtype=torch.float32)
        v_buf = torch.zeros(self.kv_cache_shape, dtype=torch.float32)
        if use_state:
            self.register_buffer("keyCache", k_buf)
            self.register_buffer("valueCache", v_buf)
        else:
            self._dummy_k = k_buf
            self._dummy_v = v_buf

        cos_full, sin_full = _build_rope_tables(self.head_dim, max_context_size, cfg["rope_parameters"]["full_attention"])
        cos_local, sin_local = _build_rope_tables(self.head_dim, max_context_size, cfg["rope_parameters"]["sliding_attention"])

        self.embed_tokens = nn.Embedding(self.vocab_size, self.hidden_size)
        layers = []
        for idx in range(self.num_layers):
            is_full = ((idx + 1) % self.pattern == 0)
            cos, sin = (cos_full, sin_full) if is_full else (cos_local, sin_local)
            attn = PlamoAttention(
                hidden_size=self.hidden_size,
                num_q_heads=self.num_q_heads,
                num_kv_heads=self.num_kv_heads,
                head_dim=self.head_dim,
                eps=self.eps,
                layer_idx=idx,
                cos=cos,
                sin=sin,
                k_cache=self.keyCache if use_state else self._dummy_k,
                v_cache=self.valueCache if use_state else self._dummy_v,
                use_state=use_state,
            )
            layers.append(PlamoDecoderLayer(attn, self.hidden_size, self.intermediate_size, self.eps))
        self.layers = nn.ModuleList(layers)
        self.norm = PlamoRMSNormFolded(self.hidden_size, eps=self.eps)
        lm_out = state_dict["lm_head.weight"].shape[0]
        self.lm_head = nn.Linear(self.hidden_size, lm_out, bias=False)

        self._load_weights(state_dict)

    def _load_weights(self, sd: dict) -> None:
        with torch.no_grad():
            self.embed_tokens.weight.copy_(sd["model.embed_tokens.weight"].float())
            self.lm_head.weight.copy_(sd["lm_head.weight"].float())
            self.norm.weight.copy_(sd["model.norm.weight"].float() + 1.0)

            post_mixer_offset = 1.0 / 5.0
            post_mlp_offset = 1.0 / (5.0 ** 1.5)

            for i, layer in enumerate(self.layers):
                p = f"model.layers.layers.{i}."
                if (p + "mixer.qkv_proj.weight") not in sd:
                    p = f"model.layers.{i}."
                layer.mixer.qkv_proj.weight.copy_(sd[p + "mixer.qkv_proj.weight"].float())
                layer.mixer.o_proj.weight.copy_(sd[p + "mixer.o_proj.weight"].float())
                layer.mixer.q_norm.weight.copy_(sd[p + "mixer.q_norm.weight"].float() + 1.0)
                layer.mixer.k_norm.weight.copy_(sd[p + "mixer.k_norm.weight"].float() + 1.0)
                layer.mlp.gate_up_proj.weight.copy_(sd[p + "mlp.gate_up_proj.weight"].float())
                layer.mlp.down_proj.weight.copy_(sd[p + "mlp.down_proj.weight"].float())
                layer.pre_mixer_norm.weight.copy_(sd[p + "pre_mixer_norm.weight"].float() + 1.0)
                layer.post_mixer_norm.weight.copy_(sd[p + "post_mixer_norm.weight"].float() + post_mixer_offset)
                layer.pre_mlp_norm.weight.copy_(sd[p + "pre_mlp_norm.weight"].float() + 1.0)
                layer.post_mlp_norm.weight.copy_(sd[p + "post_mlp_norm.weight"].float() + post_mlp_offset)

    def forward(self, input_ids: torch.Tensor, causal_mask: torch.Tensor) -> torch.Tensor:
        h = self.embed_tokens(input_ids.long()) * self.embed_scale
        for layer in self.layers:
            h, _, _ = layer(h, causal_mask, None, None)
        h = self.norm(h)
        logits = self.lm_head(h[:, -1:, :])
        return logits


def make_prefill_mask(q_len: int) -> np.ndarray:
    mask = np.full((1, 1, q_len, q_len), -65504.0, dtype=np.float16)
    for q in range(q_len):
        mask[0, 0, q, : q + 1] = 0.0
    return mask


def run_torch_decode(model: Plamo3Standalone, tok: ReferencePlamo3Tokenizer, src: str, dst: str, text: str, max_new: int = 80) -> str:
    ids = tok.build_prompt_tokens(text, src, dst)
    with torch.no_grad():
        past_k: List[Optional[torch.Tensor]] = [None] * model.num_layers
        past_v: List[Optional[torch.Tensor]] = [None] * model.num_layers

        inp = torch.tensor([ids], dtype=torch.int32)
        mask = torch.from_numpy(make_prefill_mask(len(ids))).float()
        h = model.embed_tokens(inp.long()) * model.embed_scale
        for i, layer in enumerate(model.layers):
            h, nk, nv = layer(h, mask, None, None)
            past_k[i], past_v[i] = nk, nv
        logits = model.lm_head(model.norm(h[:, -1:, :]))
        next_tok = int(logits[0, -1].argmax().item())

        gen: List[int] = []
        for _ in range(max_new):
            if next_tok in STOP_TOKEN_IDS:
                break
            gen.append(next_tok)
            inp = torch.tensor([[next_tok]], dtype=torch.int32)
            end_step = len(ids) + len(gen)
            mask = torch.zeros((1, 1, 1, end_step), dtype=torch.float32)
            h = model.embed_tokens(inp.long()) * model.embed_scale
            for i, layer in enumerate(model.layers):
                h, nk, nv = layer(h, mask, past_k[i], past_v[i])
                past_k[i], past_v[i] = nk, nv
            logits = model.lm_head(model.norm(h[:, -1:, :]))
            next_tok = int(logits[0, -1].argmax().item())
    return tok.decode(gen)


def run_coreml_decode(mlmodel: ct.models.MLModel, tok: ReferencePlamo3Tokenizer, src: str, dst: str, text: str, max_new: int = 80) -> Tuple[str, float]:
    t0 = time.time()
    ids = tok.build_prompt_tokens(text, src, dst)
    state = mlmodel.make_state()
    prefill_inp = np.array([ids], dtype=np.int32)
    prefill_mask = make_prefill_mask(len(ids))
    out = mlmodel.predict({"inputIds": prefill_inp, "causalMask": prefill_mask}, state=state)
    logits = np.asarray(out["logits"])
    next_tok = int(np.argmax(logits[0, -1, :]))

    gen: List[int] = []
    for _ in range(max_new):
        if next_tok in STOP_TOKEN_IDS:
            break
        gen.append(next_tok)
        end_step = len(ids) + len(gen)
        step_inp = np.array([[next_tok]], dtype=np.int32)
        step_mask = np.zeros((1, 1, 1, end_step), dtype=np.float16)
        out = mlmodel.predict({"inputIds": step_inp, "causalMask": step_mask}, state=state)
        logits = np.asarray(out["logits"])
        next_tok = int(np.argmax(logits[0, -1, :]))
    dt = (time.time() - t0) * 1000.0
    return tok.decode(gen), dt


def dir_size_mb(path: Path) -> float:
    total = 0
    for root, _, files in os.walk(path):
        for fn in files:
            total += os.path.getsize(os.path.join(root, fn))
    return total / (1024 * 1024)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--out-dir", required=True)
    parser.add_argument("--max-context", type=int, default=1024)
    parser.add_argument("--granularity", choices=["per_block", "per_channel"], default="per_block")
    parser.add_argument("--block-size", type=int, default=32)
    parser.add_argument("--quant-mode", choices=["mixed48", "int8", "int4", "fp16"], default="mixed48")
    parser.add_argument("--skip-compile", action="store_true")
    args = parser.parse_args()

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)

    print(f"[1/6] Downloading {REPO_ID} ...")
    local_repo = Path(snapshot_download(
        repo_id=REPO_ID,
        allow_patterns=["config.json", "model.safetensors", "tokenizer.jsonl", "tokenizer_config.json", "generation_config.json"],
    ))
    cfg = json.loads((local_repo / "config.json").read_text(encoding="utf-8"))
    tok_src = local_repo / "tokenizer.jsonl"
    shutil.copy2(tok_src, out_dir / "tokenizer.jsonl")

    print("[2/6] Loading tokenizer & Safetensors ...")
    tok = ReferencePlamo3Tokenizer(tok_src)
    sd = load_file(str(local_repo / "model.safetensors"), device="cpu")
    # Print a couple of key names to verify structure.
    sample_keys = [k for k in sd.keys() if "layers." in k][:6]
    print("  sample layer keys:", sample_keys)

    tests = [
        ("en", "ko", "The train leaves at six, not seven."),
        ("ja", "ko", "この電車は原宿駅に停まりますか？"),
        ("ko", "en", "시부야 교차로 방면 왼쪽 출구로 나가 주세요."),
    ]

    print("[3/6] Running PyTorch reference greedy decode ...")
    torch_ref = Plamo3Standalone(cfg, sd, max_context_size=args.max_context, use_state=False).eval()
    ref_outputs = {}
    for src, dst, text in tests:
        res = run_torch_decode(torch_ref, tok, src, dst, text)
        ref_outputs[(src, dst)] = res
        print(f"  [PyTorch {src}->{dst}] {text} => {res}")
    del torch_ref

    print("[4/6] Tracing & converting to stateful CoreML ...")
    stateful = Plamo3Standalone(cfg, sd, max_context_size=args.max_context, use_state=True).eval()
    del sd

    sample_ids = torch.zeros((1, 4), dtype=torch.int32)
    sample_mask = torch.from_numpy(make_prefill_mask(4)).float()
    traced = torch.jit.trace(stateful, (sample_ids, sample_mask), strict=False)
    kv_shape = stateful.kv_cache_shape
    del stateful

    q_dim = ct.RangeDim(lower_bound=1, upper_bound=args.max_context, default=1)
    k_dim = ct.RangeDim(lower_bound=1, upper_bound=args.max_context, default=1)

    inputs = [
        ct.TensorType(shape=(1, q_dim), dtype=np.int32, name="inputIds"),
        ct.TensorType(shape=(1, 1, q_dim, k_dim), dtype=np.float16, name="causalMask"),
    ]
    outputs = [ct.TensorType(dtype=np.float16, name="logits")]
    states = [
        ct.StateType(wrapped_type=ct.TensorType(shape=kv_shape, dtype=np.float16), name="keyCache"),
        ct.StateType(wrapped_type=ct.TensorType(shape=kv_shape, dtype=np.float16), name="valueCache"),
    ]

    mlmodel = ct.convert(
        traced,
        inputs=inputs,
        outputs=outputs,
        states=states,
        compute_precision=ct.precision.FLOAT16,
        minimum_deployment_target=ct.target.iOS18,
        skip_model_load=True,
    )
    del traced

    print(f"[5/6] Quantizing mode={args.quant_mode} ({args.granularity}, block_size={args.block_size}) ...")
    if args.quant_mode == "int8":
        op_cfg = ct.optimize.coreml.OpLinearQuantizerConfig(
            mode="linear_symmetric",
            dtype="int8",
            granularity="per_channel",
        )
        mlmodel = ct.optimize.coreml.linear_quantize_weights(
            mlmodel,
            config=ct.optimize.coreml.OptimizationConfig(global_config=op_cfg),
        )
    elif args.quant_mode == "mixed48":
        # Keep embeddings & lm_head (large 107K vocab) in INT8, compress decoder linears to INT4 per-block.
        # Apply INT8 to gather + lm_head, INT4 to remaining linear layers.
        int8_cfg = ct.optimize.coreml.OpLinearQuantizerConfig(
            mode="linear_symmetric",
            dtype="int8",
            granularity="per_channel",
        )
        q4_kwargs = dict(mode="linear_symmetric", dtype="int4", granularity=args.granularity)
        if args.granularity == "per_block":
            q4_kwargs["block_size"] = args.block_size
        int4_cfg = ct.optimize.coreml.OpLinearQuantizerConfig(**q4_kwargs)
        # Inspect MIL ops via op_name_configs isn't needed; linear_quantize_weights takes op_type_configs + weight threshold.
        quant_cfg = ct.optimize.coreml.OptimizationConfig(
            global_config=int4_cfg,
            op_type_configs={"gather": int8_cfg},
        )
        # Also keep lm_head (output dim >= 100000) in INT8 via op_name_configs.
        prog = mlmodel._mil_program
        lm_head_names = {}
        for fn in prog.functions.values():
            for op in fn.operations:
                if op.op_type == "linear":
                    w = op.inputs.get("weight")
                    if w is not None and len(w.shape) == 2 and w.shape[0] >= 50000:
                        lm_head_names[op.name] = int8_cfg
        if lm_head_names:
            print(f"  Keeping lm_head op(s) in INT8: {list(lm_head_names.keys())}")
            quant_cfg = ct.optimize.coreml.OptimizationConfig(
                global_config=int4_cfg,
                op_type_configs={"gather": int8_cfg},
                op_name_configs=lm_head_names,
            )
        mlmodel = ct.optimize.coreml.linear_quantize_weights(mlmodel, config=quant_cfg)
    elif args.quant_mode == "int4":
        q_kwargs = dict(mode="linear_symmetric", dtype="int4", granularity=args.granularity)
        if args.granularity == "per_block":
            q_kwargs["block_size"] = args.block_size
        op_cfg = ct.optimize.coreml.OpLinearQuantizerConfig(**q_kwargs)
        mlmodel = ct.optimize.coreml.linear_quantize_weights(
            mlmodel,
            config=ct.optimize.coreml.OptimizationConfig(global_config=op_cfg),
        )
    else:
        print("  Keeping full FP16 weights (no quantization).")

    pkg_path = out_dir / PACKAGE_NAME
    if pkg_path.exists():
        shutil.rmtree(pkg_path)
    mlmodel.save(str(pkg_path))
    print(f"  Saved {pkg_path} ({dir_size_mb(pkg_path):.1f} MB)")

    print("[6/6] Verifying CoreML model decode quality (CPU_AND_NE) ...")
    mlmodel_loaded = ct.models.MLModel(str(pkg_path), compute_units=ct.ComputeUnit.CPU_AND_NE)
    for src, dst, text in tests:
        res, ms = run_coreml_decode(mlmodel_loaded, tok, src, dst, text)
        print(f"  [CoreML  {src}->{dst} {ms:.0f}ms] {text} => {res}")
        print(f"    (ref: {ref_outputs[(src, dst)]})")

    if not args.skip_compile:
        print("Compiling .mlmodelc via xcrun coremlcompiler ...")
        comp_path = out_dir / COMPILED_NAME
        if comp_path.exists():
            shutil.rmtree(comp_path)
        subprocess.check_call(["xcrun", "coremlcompiler", "compile", str(pkg_path), str(out_dir)])
        print(f"  Compiled {comp_path} ({dir_size_mb(comp_path):.1f} MB)")

    # Save exact reference token IDs for Swift parity testing.
    parity = []
    for src, dst, text in tests:
        ids = tok.build_prompt_tokens(text, src, dst)
        parity.append({"src": src, "dst": dst, "text": text, "ids": ids})
    (out_dir / "tokenizer_parity.json").write_text(json.dumps(parity, ensure_ascii=False, indent=2), encoding="utf-8")
    print("DONE!")


if __name__ == "__main__":
    main()
