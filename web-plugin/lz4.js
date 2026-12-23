// Pure JS raw LZ4 block compressor (no frame header or uncompressed size prefix).
// Matches MemoMind Bridge display.updateImageLz4 contract.
export function compressLz4Block(bytes) {
  const n = bytes.length;
  if (n === 0) return new Uint8Array(0);
  const out = new Uint8Array(n + Math.floor(n / 255) + 16);
  const view = new DataView(bytes.buffer, bytes.byteOffset, n);
  const table = new Int32Array(4096).fill(-1);
  let pos = 0;
  let anchor = 0;
  let i = 0;

  function writeLengthExtension(len) {
    let remaining = len;
    while (remaining >= 255) {
      out[pos++] = 255;
      remaining -= 255;
    }
    out[pos++] = remaining;
  }

  function writeLiterals(end, matchCode) {
    const count = end - anchor;
    const tokenLit = Math.min(count, 15);
    const tokenMatch = Math.min(matchCode, 15);
    out[pos++] = (tokenLit << 4) | tokenMatch;
    if (count >= 15) writeLengthExtension(count - 15);
    out.set(bytes.subarray(anchor, end), pos);
    pos += count;
  }

  while (i <= n - 12) {
    const word = view.getUint32(i, true);
    const slot = Math.imul(word, 0x9e3779b1) >>> 20;
    const ref = table[slot];
    table[slot] = i;
    const offset = i - ref;
    if (ref < 0 || offset <= 0 || offset > 65535 || view.getUint32(ref, true) !== word) {
      i += 1;
      continue;
    }

    let end = i + 4;
    while (end < n - 5 && bytes[end] === bytes[end - offset]) {
      end += 1;
    }
    const matchCode = end - i - 4;
    writeLiterals(i, matchCode);
    out[pos++] = offset & 0xff;
    out[pos++] = (offset >>> 8) & 0xff;
    if (matchCode >= 15) writeLengthExtension(matchCode - 15);
    anchor = end;
    i = end;
  }

  writeLiterals(n, 0);
  return out.subarray(0, pos);
}
