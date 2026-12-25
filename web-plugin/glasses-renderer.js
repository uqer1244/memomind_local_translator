import { compressLz4Block } from './lz4.js';

const WIDTH = 600;
const HEIGHT = 350;
const BYTES_PER_ROW = WIDTH / 2; // 300 bytes in GRAY_4
const MAX_TILE_BYTES = 75000;
const MIN_FRAME_INTERVAL_MS = 120;
const RETRY_DELAYS_MS = [180, 400];
const LZ4_UNSUPPORTED_CODES = new Set(['METHOD_NOT_FOUND', 'CAPABILITY_UNAVAILABLE']);
const NON_RETRYABLE_CODES = new Set([
  'DEVICE_DISCONNECTED',
  'PERMISSION_DENIED',
  'UNAUTHORIZED',
  'INVALID_REQUEST',
  'PAYLOAD_TOO_LARGE',
  'STALE_RUNTIME',
  'RUNTIME_CLOSED',
  'RUNTIME_REPLACED',
]);

function delay(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function easeOutCubic(t) {
  const c = Math.max(0, Math.min(1, Number(t)));
  return 1 - (1 - c) ** 3;
}

function greenLevelForAge(age) {
  if (age <= 0) return 0xff;
  if (age === 1) return 0xaa;
  return 0x66;
}

function greenHex(g) {
  const clamped = Math.max(0, Math.min(255, Math.round(g)));
  return `#00${clamped.toString(16).padStart(2, '0')}00`;
}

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

function wrapAllLines(ctx, text, maxWidth) {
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
    }
    if (ctx.measureText(unit).width > maxWidth) {
      let chunk = '';
      for (const ch of Array.from(unit)) {
        if (ctx.measureText(chunk + ch).width <= maxWidth) {
          chunk += ch;
        } else {
          if (chunk) lines.push(chunk);
          chunk = ch;
        }
      }
      current = chunk;
    } else {
      current = unit;
    }
  }

  if (current) lines.push(current);
  return lines;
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
    this.lastSentAt = 0;
  }

  setLz4Supported(supported) {
    this.lz4Enabled = Boolean(supported);
  }

  resetSession() {
    this.pageCreated = false;
    this.previousFrame = null;
  }

  wrapTranslatedLines(text, displayMode = 'both') {
    const padX = 28;
    const maxTextWidth = WIDTH - padX * 2;
    const font = displayMode === 'translation'
      ? '700 34px -apple-system, BlinkMacSystemFont, sans-serif'
      : '700 31px -apple-system, BlinkMacSystemFont, sans-serif';
    this.ctx.font = font;
    return wrapAllLines(this.ctx, text, maxTextWidth);
  }

  drawLocal(state) {
    const ctx = this.ctx;
    ctx.fillStyle = '#000000';
    ctx.fillRect(0, 0, WIDTH, HEIGHT);

    const isRecording = state.phase === 'recording';
    const isInterim = Boolean(state.isInterim);
    const isSpeaking = state.vadState === 'speaking';
    const padX = 28;
    const maxTextWidth = WIDTH - padX * 2;

    ctx.textBaseline = 'middle';
    ctx.textAlign = 'left';

    const rawSource = (state.source || '').trim();
    const rawTranslated = (state.translated || '').trim();
    const source = isInterim && rawSource && !rawSource.endsWith('…') ? `${rawSource} …` : rawSource;
    const translated = isInterim && rawTranslated && !rawTranslated.endsWith('…') ? `${rawTranslated} …` : rawTranslated;
    const showBoth = state.displayMode !== 'translation';
    const mainColor = isInterim ? '#00cc00' : '#00ff00';
    const isRolling = state.captionFlow === 'rolling';
    const rollingLines = isRolling && Array.isArray(state.rollingLines) ? state.rollingLines : [];
    const liveInterimSource = (state.liveInterimSource || '').trim();
    const liveInterimTranslated = (state.liveInterimTranslated || '').trim();

    if (isRolling) {
      // Optional trailing source strip (no divider)
      if (showBoth && (liveInterimSource || rawSource)) {
        const topSrc = liveInterimSource || rawSource;
        ctx.font = '400 18px -apple-system, BlinkMacSystemFont, sans-serif';
        ctx.fillStyle = '#006600';
        const wrappedSrc = wrapAllLines(ctx, topSrc, maxTextWidth);
        const latestSrcLine = wrappedSrc.length > 0 ? wrappedSrc[wrappedSrc.length - 1] : '';
        if (latestSrcLine) {
          ctx.fillText(latestSrcLine, padX, 26, maxTextWidth);
        }
      }

      // Confirmed 3-line deck with clipped slide-up & 3-tier age brightness
      const scrollProgress = state.scrollProgress == null ? 1 : Number(state.scrollProgress);
      const exitingLines = Array.isArray(state.exitingLines) ? state.exitingLines : [];
      if (rollingLines.length > 0 || (scrollProgress < 1 && exitingLines.length > 0)) {
        const confirmedFont = showBoth
          ? '700 31px -apple-system, BlinkMacSystemFont, sans-serif'
          : '700 34px -apple-system, BlinkMacSystemFont, sans-serif';
        const lineHeight = showBoth ? 56 : 64;
        const startY = showBoth ? 86 : 66;
        const zone2Top = showBoth ? 54 : 24;
        const zone2Bottom = 244;
        const shownConfirmed = rollingLines.slice(0, 3).map((item, idx) => (
          typeof item === 'string' ? { id: idx, text: item, sentenceId: 0 } : item
        ));
        const shownCount = shownConfirmed.length;
        const sp = easeOutCubic(scrollProgress);
        const isScrolling = scrollProgress < 1;
        const shiftCount = Math.max(1, Number(state.scrollShiftCount) || 1);
        const slideOffset = isScrolling ? (1 - sp) * shiftCount * lineHeight : 0;
        const enterProgress = state.enterProgress == null ? 1 : Number(state.enterProgress);
        const ep = easeOutCubic(enterProgress);
        const enteringSet = new Set(Array.isArray(state.enteringLineIds) ? state.enteringLineIds : []);
        const prevAges = state.previousLineAges && typeof state.previousLineAges === 'object' ? state.previousLineAges : {};

        ctx.save();
        ctx.beginPath();
        ctx.rect(0, zone2Top, WIDTH, Math.max(0, zone2Bottom - zone2Top));
        ctx.clip();

        ctx.font = confirmedFont;
        if (isScrolling && exitingLines.length > 0) {
          const exitCount = exitingLines.length;
          ctx.globalAlpha = Math.max(0, 1 - sp);
          for (let eIdx = 0; eIdx < exitCount; eIdx += 1) {
            const exiting = exitingLines[eIdx];
            const exitText = typeof exiting === 'string' ? exiting : exiting.text;
            const prevAge = (typeof exiting === 'object' && exiting.id in prevAges) ? prevAges[exiting.id] : 2;
            ctx.fillStyle = greenHex(greenLevelForAge(prevAge));
            ctx.fillText(exitText, padX, startY - (exitCount - eIdx) * lineHeight + slideOffset, maxTextWidth);
          }
        }

        for (let i = 0; i < shownCount; i += 1) {
          const item = shownConfirmed[i];
          const targetAge = (shownCount - 1) - i;
          const targetG = greenLevelForAge(targetAge);
          let g = targetG;
          if (item.id in prevAges) {
            const prevG = greenLevelForAge(prevAges[item.id]);
            const t = isScrolling ? sp : (enterProgress < 1 ? ep : 1);
            g = prevG + (targetG - prevG) * t;
          }

          let y = startY + i * lineHeight + slideOffset;
          let opacity = 1;
          if (enteringSet.has(item.id)) {
            if (isScrolling) {
              opacity = 0.25 + 0.75 * sp;
            } else if (enterProgress < 1) {
              y += (1 - ep) * 16;
              opacity = 0.15 + 0.85 * ep;
            }
          }
          ctx.globalAlpha = opacity;
          if (targetAge === 0) {
            ctx.fillStyle = '#00ff00';
            ctx.fillRect(padX - 11, y - 14, 3.5, 28);
          }
          ctx.fillStyle = greenHex(g);
          ctx.fillText(item.text, padX, y, maxTextWidth);
        }
        ctx.restore();
      }

      // Live interim line (only when non-empty; no prefix, no divider, no placeholder)
      if (liveInterimTranslated) {
        const liveBody = liveInterimTranslated.endsWith('…')
          ? liveInterimTranslated
          : `${liveInterimTranslated}…`;
        ctx.font = '400 24px -apple-system, BlinkMacSystemFont, sans-serif';
        ctx.fillStyle = rollingLines.length > 0 ? '#008800' : '#00aa00';
        const liveWrapped = wrapAllLines(ctx, liveBody, maxTextWidth);
        const liveTailLine = liveWrapped.length > 0 ? liveWrapped[liveWrapped.length - 1] : '';
        if (liveTailLine) {
          ctx.fillText(liveTailLine, padX, 294, maxTextWidth);
        }
      }
    } else if (showBoth && source && translated) {
      ctx.font = '500 22px -apple-system, BlinkMacSystemFont, sans-serif';
      ctx.fillStyle = '#006600';
      const srcLines = wrapTextLines(ctx, source, maxTextWidth, 2);
      let y = 66;
      for (const line of srcLines) {
        ctx.fillText(line, padX, y);
        y += 30;
      }
      y += 28;

      ctx.font = '700 34px -apple-system, BlinkMacSystemFont, sans-serif';
      ctx.fillStyle = mainColor;
      const trLines = wrapTextLines(ctx, translated, maxTextWidth, 4);
      for (const line of trLines) {
        ctx.fillText(line, padX, y);
        y += 46;
      }
    } else if (source || translated) {
      const mainText = translated || source;
      ctx.font = '700 36px -apple-system, BlinkMacSystemFont, sans-serif';
      ctx.fillStyle = mainColor;
      const lines = wrapTextLines(ctx, mainText, maxTextWidth, 5);
      const lineHeight = 50;
      const totalH = lines.length * lineHeight;
      let y = Math.max(44, Math.round(175 - totalH / 2 + lineHeight / 2));
      for (const line of lines) {
        ctx.fillText(line, padX, y);
        y += lineHeight;
      }
    }

    // Bottom mic level bar (only while recording)
    if (isRecording) {
      const level = Math.max(0, Math.min(1, (Number(state.rms) || 0) * 9));
      const barY = 338;
      const barH = 4;
      ctx.fillStyle = '#003300';
      ctx.fillRect(padX, barY, maxTextWidth, barH);
      const fillW = Math.round(maxTextWidth * level);
      if (fillW > 0) {
        ctx.fillStyle = isSpeaking ? '#00ff00' : '#007700';
        ctx.fillRect(padX, barY, fillW, barH);
      }
    }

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

        if (this.lastSentAt > 0) {
          const waitMs = Math.max(0, MIN_FRAME_INTERVAL_MS - (Date.now() - this.lastSentAt));
          if (waitMs > 0) {
            await delay(waitMs);
            if (this.pendingState) {
              current = this.pendingState;
              this.pendingState = null;
            }
          }
        }

        for (let attempt = 0; attempt <= RETRY_DELAYS_MS.length; attempt += 1) {
          this.drawLocal(current);
          try {
            stats = await this.#pushCanvasToGlasses();
            if (stats.calls > 0) {
              this.lastSentAt = Date.now();
            }
            break;
          } catch (error) {
            this.previousFrame = null;
            if (NON_RETRYABLE_CODES.has(error?.code)) {
              this.pageCreated = false;
              this.pendingState = null;
              throw error;
            }
            if (this.pendingState) {
              break;
            }
            if (attempt < RETRY_DELAYS_MS.length) {
              if (attempt === 1) {
                this.pageCreated = false;
              }
              await delay(RETRY_DELAYS_MS[attempt]);
              if (this.pendingState) {
                break;
              }
              continue;
            }
            throw error;
          }
        }

        current = this.pendingState;
      }
      return { sent: true, ...stats };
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
            if (!LZ4_UNSUPPORTED_CODES.has(err?.code)) throw err;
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
