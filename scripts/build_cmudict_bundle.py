#!/usr/bin/env python3
"""Build a compact raw-deflate CMU Pronouncing Dictionary bundle for iOS.

Output format: UTF-8 lines of `word\tPH1 PH2 ...\n` (stress digits stripped),
compressed with raw RFC-1951 deflate (wbits=-15) for NSData.decompressed(using: .zlib).
"""

import argparse
import os
import re
import sys
import urllib.request
import zlib

CMUDICT_URL = "https://raw.githubusercontent.com/cmusphinx/cmudict/master/cmudict.dict"
WORD_RE = re.compile(r"^[a-z']+$")
STRESS_RE = re.compile(r"[0-9]")


def build_bundle(output_path: str, input_path: str | None = None) -> None:
    if input_path:
        with open(input_path, "r", encoding="utf-8") as f:
            raw_text = f.read()
    else:
        print(f"Downloading {CMUDICT_URL} ...")
        with urllib.request.urlopen(CMUDICT_URL, timeout=30) as resp:
            raw_text = resp.read().decode("utf-8")

    entries: dict[str, str] = {}
    for raw_line in raw_text.splitlines():
        line = raw_line.strip()
        if not line or line.startswith(";;;"):
            continue
        if "#" in line:
            line = line.split("#", 1)[0].strip()
        parts = line.split()
        if len(parts) < 2:
            continue
        word = parts[0].lower()
        # Skip alternate pronunciation variants like word(2), word(3).
        if "(" in word:
            continue
        if not WORD_RE.match(word):
            continue
        if word in entries:
            continue
        phones = [STRESS_RE.sub("", p.upper()) for p in parts[1:]]
        entries[word] = " ".join(phones)

    payload_lines = [f"{w}\t{entries[w]}" for w in sorted(entries.keys())]
    payload = ("\n".join(payload_lines) + "\n").encode("utf-8")

    compressor = zlib.compressobj(level=9, wbits=-15)
    compressed = compressor.compress(payload) + compressor.flush()

    # Round-trip check
    decompressed = zlib.decompress(compressed, wbits=-15)
    assert decompressed == payload, "Decompression round-trip mismatch!"

    os.makedirs(os.path.dirname(os.path.abspath(output_path)), exist_ok=True)
    with open(output_path, "wb") as f:
        f.write(compressed)

    print(
        f"Wrote {output_path}: {len(entries):,} entries, "
        f"raw={len(payload)/1024:.1f} KB, compressed={len(compressed)/1024:.1f} KB"
    )


def main() -> None:
    default_out = os.path.normpath(
        os.path.join(
            os.path.dirname(__file__),
            "..",
            "ios-server",
            "MemoASRLocalSpike",
            "cmudict_en.zlib",
        )
    )
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", default=None, help="Optional local cmudict.dict path")
    parser.add_argument("--output", default=default_out, help="Output .zlib file path")
    args = parser.parse_args()
    build_bundle(args.output, args.input)


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        sys.exit(1)
