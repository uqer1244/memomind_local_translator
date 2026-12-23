import { compressLz4Block } from './lz4.js';

const WIDTH = 600;
const HEIGHT = 350;
const BYTES_PER_ROW = WIDTH / 2; // 300 bytes in GRAY_4
const MAX_TILE_BYTES = 52500;

function bytesToBase64(bytes) {
  let binary = '';
  const chunkSize = 0x8000;
  for (let i = 0; i < bytes.length; i += chunkSize) {
    binary += String.fromCharCode(...bytes.subarray(i, i + chunkSize));
  }
  return btoa(binary);
}

function packGray4(rgba) {
  const out = new Uint8Array(BYTES_PER_ROW * HEIGHT);
  // Use green channel (optical waveguide display is monochrome green).
  for (let i = 0, g = 1; i < out.length; i += 1, g += 8) {
    out[i] = (rgba[g] & 0xf0) | (rgba[g + 4] >> 4);
  }
  return out;
}

function* diffTiles(current, previous) {
  let left = 0;
  let right = BYTES_PER_ROW - 1;
  let top = 0;
  let bottom = HEIGHT - 1;

  if (previous) {
    left = BYTES_PER_ROW;
    right = -1;
    top = HEIGHT;
    bottom = -1;

    for (let i = 0; i < current.length; i += 1) {
      if (current[i] === previous[i]) continue;
      const x = i % BYTES_PER_ROW;
      const y = (i / BYTES_PER_ROW) | 0;
      if (x < left) left = x;
      if (x > right) right = x;
      if (y < top) top = y;
      bottom = y;
    }
    if (bottom < 0) return;
  }

  const stride = right - left + 1;
  const maxRows = Math.max(1, Math.floor(MAX_TILE_BYTES / stride));

  for (let y = top; y <= bottom; y += maxRows) {
    const height = Math.min(maxRows, bottom - y + 1);
    const tile = new Uint8Array(stride * height);
    for (let r = 0; r < height; r += 1) {
      const srcOffset = (y + r) * BYTES_PER_ROW + left;
      tile.set(current.subarray(srcOffset, srcOffset + stride), r * stride);
    }
    yield {
      geometry: {
        x: left * 2,
        y,
        width: stride * 2,
        height,
        stride,
      },
      tile,
    };
  }
}

function wrapTextLines(ctx, text, maxWidth, maxLines) {
  const clean = String(text || '').replace(/\s+/g, ' ').trim();
  if (!clean) return [];

  const lines = [];
  const hasSpaces = clean.includes(' ');
  const units = hasSpaces ? clean.split(' ') : Array.from(clean);

  let current = '';
  for (const unit of units) {
    const sep = hasSpaces && current ? ' ' : '';
    const candidate = current + sep + unit;
    if (ctx.measureText(candidate).width <= maxWidth) {
      current = candidate;
      continue;
    }
    if (current) {
      lines.push(current);
      if (lines.length === maxLines) {
        lines[maxLines - 1] = ellipsize(ctx, lines[maxLines - 1], maxWidth);
        return lines;
      }
    }
    // Single word wider than maxWidth: break by character.
    if (ctx.measureText(unit).width > maxWidth) {
      let chunk = '';
      for (const ch of Array.from(unit)) {
        if (ctx.measureText(chunk + ch).width <= maxWidth) {
          chunk += ch;
        } else {
          if (chunk) {
            lines.push(chunk);
            if (lines.length === maxLines) {
              lines[maxLines - 1] = ellipsize(ctx, lines[maxLines - 1], maxWidth);
              return lines;
            }
          }
          chunk = ch;
        }
      }
      current = chunk;
    } else {
      current = unit;
    }
  }

  if (current && lines.length < maxLines) {
    lines.push(current);
  }
  return lines;
}

function ellipsize(ctx, text, maxWidth) {
  let out = text;
  while (out.length > 1 && ctx.measureText(`${out}…`).width > maxWidth) {
    out = out.slice(0, -1);
  }
  return `${out}…`;
}

export class GlassesRenderer {
  constructor(gm, previewCanvas = null) {
    this.gm = gm;
    this.canvas = document.createElement('canvas');
    this.canvas.width = WIDTH;
    this.canvas.height = HEIGHT;
    this.ctx = this.canvas.getContext('2d', { willReadFrequently: true });
    this.previewCanvas = previewCanvas;
    this.previewCtx = previewCanvas ? previewCanvas.getContext('2d') : null;

    this.pageCreated = false;
    this.previousFrame = null;
    this.lz4Enabled = true;
    this.presenting = false;
    this.pendingState = null;
    this.latestState = null;
  }

  setLz4Supported(supported) {
    this.lz4Enabled = Boolean(supported);
  }

  resetSession() {
    this.pageCreated = false;
    this.previousFrame = null;
  }

  drawLocal(state) {
    const ctx = this.ctx;
    ctx.fillStyle = '#000000';
    ctx.fillRect(0, 0, WIDTH, HEIGHT);

    const statusText = state.statusLabel || '대기중';
    const isRecording = state.phase === 'recording';
    const isProcessing = state.phase === 'processing';
    const isError = state.phase === 'error';
    const isInterim = Boolean(state.isInterim);
    const isRealtime = Boolean(state.isRealtime);
    const isSpeaking = state.vadState === 'speaking';
    const isReply = Boolean(state.replyMode);

    // Top bar
    const padX = 28;
    ctx.textBaseline = 'middle';
    ctx.textAlign = 'left';

    // Status indicator shape (high-contrast monochrome green for GRAY_4)
    if (isRealtime && isRecording && !isSpeaking && !isProcessing) {
      ctx.strokeStyle = '#00bb00';
      ctx.lineWidth = 2.5;
      ctx.beginPath();
      ctx.arc(padX + 7, 34, 6, 0, Math.PI * 2);
      ctx.stroke();
    } else if (isSpeaking || (isRecording && !isRealtime)) {
      ctx.fillStyle = '#00ff00';
      ctx.beginPath();
      ctx.arc(padX + 7, 34, 7, 0, Math.PI * 2);
      ctx.fill();
    } else if (isProcessing) {
      ctx.fillStyle = '#00cc00';
      ctx.fillRect(padX + 1, 28, 12, 12);
    } else {
      ctx.fillStyle = '#008800';
      ctx.beginPath();
      ctx.arc(padX + 7, 34, 5, 0, Math.PI * 2);
      ctx.fill();
    }

    let leftLabel = statusText;
    if (isRealtime && isRecording) {
      leftLabel = isSpeaking ? '실시간 · 발화' : '실시간 · 대기';
    }
    ctx.fillStyle = isError ? '#00ff00' : '#00dd00';
    ctx.font = '700 21px -apple-system, BlinkMacSystemFont, sans-serif';
    ctx.fillText(leftLabel, padX + 24, 35);

    ctx.textAlign = 'right';
    ctx.fillStyle = isInterim ? '#00cc00' : '#00aa00';
    ctx.font = '600 17px -apple-system, BlinkMacSystemFont, sans-serif';
    const rightMeta = [];
    if (state.langPair) rightMeta.push(state.langPair);
    if (isInterim) {
      rightMeta.push('임시');
    } else if (state.elapsedMs > 0) {
      rightMeta.push(state.elapsedMs >= 1000 ? `${(state.elapsedMs / 1000).toFixed(1)}s` : `${state.elapsedMs}ms`);
    }
    if (isReply) rightMeta.push('답변');
    ctx.fillText(rightMeta.join(' · '), WIDTH - padX, 35);

    // Subtle divider
    ctx.strokeStyle = '#004400';
    ctx.lineWidth = 1.5;
    ctx.beginPath();
    ctx.moveTo(padX, 62);
    ctx.lineTo(WIDTH - padX, 62);
    ctx.stroke();

    // Main caption region (keeps last final caption visible while waiting in silence)
    const maxTextWidth = WIDTH - padX * 2;
    ctx.textAlign = 'left';

    const rawSource = (state.source || '').trim();
    const rawTranslated = (state.translated || '').trim();
    const source = isInterim && rawSource && !rawSource.endsWith('…') ? `${rawSource} …` : rawSource;
    const translated = isInterim && rawTranslated && !rawTranslated.endsWith('…') ? `${rawTranslated} …` : rawTranslated;
    const showBoth = state.displayMode !== 'translation';
    const mainColor = isInterim ? '#00cc00' : '#00ff00';

    if (!source && !translated) {
      ctx.fillStyle = '#00bb00';
      ctx.font = '600 25px -apple-system, BlinkMacSystemFont, sans-serif';
      const emptyMsg = isRecording
        ? (isRealtime ? (isSpeaking ? '말씀을 인식하는 중…' : '조용히 듣고 있습니다…') : '듣고 있습니다…')
        : isProcessing
          ? '음성 인식 · 번역 중…'
          : (state.hint || '버튼 1회로 듣기 시작');
      ctx.fillText(emptyMsg, padX, 172, maxTextWidth);
    } else if (showBoth && source && translated) {
      ctx.font = '500 22px -apple-system, BlinkMacSystemFont, sans-serif';
      ctx.fillStyle = isInterim ? '#008800' : '#009900';
      const srcLines = wrapTextLines(ctx, source, maxTextWidth, 2);
      let y = 104;
      for (const line of srcLines) {
        ctx.fillText(line, padX, y);
        y += 30;
      }

      // Soft inner divider
      ctx.strokeStyle = '#003800';
      ctx.lineWidth = 1;
      ctx.beginPath();
      ctx.moveTo(padX, y - 6);
      ctx.lineTo(WIDTH - padX, y - 6);
      ctx.stroke();
      y += 22;

      ctx.font = '700 31px -apple-system, BlinkMacSystemFont, sans-serif';
      ctx.fillStyle = mainColor;
      const trLines = wrapTextLines(ctx, translated, maxTextWidth, 4);
      for (const line of trLines) {
        ctx.fillText(line, padX, y);
        y += 40;
      }
    } else {
      const mainText = translated || source;
      ctx.font = '700 34px -apple-system, BlinkMacSystemFont, sans-serif';
      ctx.fillStyle = mainColor;
      const lines = wrapTextLines(ctx, mainText, maxTextWidth, 5);
      const lineHeight = 44;
      const totalH = lines.length * lineHeight;
      let y = Math.max(108, Math.round(182 - totalH / 2 + lineHeight / 2));
      for (const line of lines) {
        ctx.fillText(line, padX, y);
        y += lineHeight;
      }
    }

    // Footer hint
    ctx.strokeStyle = '#003800';
    ctx.lineWidth = 1;
    ctx.beginPath();
    ctx.moveTo(padX, HEIGHT - 46);
    ctx.lineTo(WIDTH - padX, HEIGHT - 46);
    ctx.stroke();

    ctx.fillStyle = '#008800';
    ctx.font = '500 16px -apple-system, BlinkMacSystemFont, sans-serif';
    ctx.textAlign = 'left';
    let footerLeft;
    if (isRecording && isRealtime) {
      footerLeft = '1회: 마무리 종료 · 2회: 표시 · 길게: 취소';
    } else if (isRecording) {
      footerLeft = '1회: 전송 · 길게: 취소';
    } else {
      footerLeft = '1회: 듣기 · 2회: 표시 · 길게: 내 답변';
    }
    ctx.fillText(footerLeft, padX, HEIGHT - 23);

    ctx.textAlign = 'right';
    ctx.fillText(showBoth ? '원문+번역' : '번역만', WIDTH - padX, HEIGHT - 23);

    // Mirror to phone UI preview canvas
    if (this.previewCtx) {
      this.previewCtx.drawImage(this.canvas, 0, 0, this.previewCanvas.width, this.previewCanvas.height);
    }
  }

  async render(state, { connected = false, canDisplay = false } = {}) {
    this.latestState = state;
    this.drawLocal(state);
    if (!connected || !canDisplay) return { sent: false };

    if (this.presenting) {
      this.pendingState = state;
      return { sent: false, queued: true };
    }

    this.presenting = true;
    try {
      let current = state;
      let stats = { bytes: 0, calls: 0, compressed: false };
      while (current) {
        this.pendingState = null;
        this.drawLocal(current);
        stats = await this.#pushCanvasToGlasses();
        current = this.pendingState;
      }
      return { sent: true, ...stats };
    } catch (error) {
      this.previousFrame = null;
      throw error;
    } finally {
      this.presenting = false;
    }
  }

  async #pushCanvasToGlasses() {
    if (!this.pageCreated) {
      await this.gm.display.createPage();
      this.pageCreated = true;
      this.previousFrame = null;
    }

    const rgba = this.ctx.getImageData(0, 0, WIDTH, HEIGHT).data;
    const frameBytes = packGray4(rgba);
    const baseline = this.previousFrame;
    this.previousFrame = null; // Force full repaint if a partial write fails.

    let bytes = 0;
    let calls = 0;
    let compressed = false;

    for (const { geometry, tile } of diffTiles(frameBytes, baseline)) {
      let sentLz4 = false;
      if (this.lz4Enabled && typeof this.gm.display.updateImageLz4 === 'function') {
        const packed = compressLz4Block(tile);
        if (packed.length + 4 < tile.length) {
          try {
            await this.gm.display.updateImageLz4({
              ...geometry,
              decodedSize: tile.length,
              dataBase64: bytesToBase64(packed),
            });
            bytes += packed.length;
            calls += 1;
            compressed = true;
            sentLz4 = true;
          } catch (err) {
            if (err?.code === 'DEVICE_DISCONNECTED') throw err;
            this.lz4Enabled = false;
          }
        }
      }

      if (!sentLz4) {
        await this.gm.display.updateImage({
          ...geometry,
          dataBase64: bytesToBase64(tile),
        });
        bytes += tile.length;
        calls += 1;
      }
    }

    this.previousFrame = frameBytes;
    return { bytes, calls, compressed };
  }
}
