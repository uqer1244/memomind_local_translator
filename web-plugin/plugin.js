import { createGMPlugin } from './vendor/gm-plugin-web-sdk.esm.js';
import { GlassesRenderer } from './glasses-renderer.js';

const STORAGE_KEY = 'memolocal.translator.settings.v2';
const DEFAULT_SERVER_URL = 'http://127.0.0.1:18649';
const STREAM_CHUNK_FRAMES = 5; // 100ms @ 20ms/frame
const REALTIME_MAX_MS = 60 * 60 * 1000; // 1h safety limit
const MANUAL_MAX_FRAMES = 750; // 15s @ 20ms/frame
const FALLBACK_CONTINUOUS_FRAMES = 250; // 5s @ 20ms/frame (legacy server fallback)
const GMOP_MAGIC = [0x47, 0x4d, 0x4f, 0x50]; // "GMOP"

const SHORT_LANG = {
  auto: 'AUTO',
  korean: 'KO',
  ko: 'KO',
  english: 'EN',
  en: 'EN',
  japanese: 'JA',
  ja: 'JA',
  chinese: 'ZH',
  zh: 'ZH',
  'zh-hans': 'ZH',
  spanish: 'ES',
  es: 'ES',
  french: 'FR',
  fr: 'FR',
  german: 'DE',
  de: 'DE',
  off: '',
};

const el = (id) => document.getElementById(id);

const ui = {
  phasePill: el('phase-pill'),
  phaseLabel: el('phase-label'),
  hostStatus: el('host-status'),
  glassesStatus: el('glasses-status'),
  audioStatus: el('audio-status'),
  serverStatus: el('server-status'),
  serverMeta: el('server-meta'),
  notice: el('notice'),
  previewCanvas: el('hud-preview'),
  vadMeter: document.querySelector('.vad-meter'),
  vadLabel: el('vad-label'),
  vadMeterFill: el('vad-meter-fill'),
  btnRecord: el('btn-record'),
  btnCancel: el('btn-cancel'),
  btnReply: el('btn-reply'),
  btnHealth: el('btn-health'),
  btnTestHud: el('btn-test-hud'),
  btnClearHistory: el('btn-clear-history'),
  serverUrl: el('server-url'),
  asrEngine: el('asr-engine'),
  appleMode: el('apple-mode'),
  sourceLang: el('source-lang'),
  targetLang: el('target-lang'),
  captureMode: el('capture-mode'),
  vadProfile: el('vad-profile'),
  captionFlow: el('caption-flow'),
  captionHold: el('caption-hold'),
  readingSpeed: el('reading-speed'),
  readingSpeedLabel: el('reading-speed-label'),
  displayMode: el('display-mode'),
  pickupMode: el('pickup-mode'),
  interimEnabled: el('interim-enabled'),
  noiseReduction: el('noise-reduction'),
  historyList: el('history-list'),
};

const gm = createGMPlugin({ timeoutMs: 12000 });
const renderer = new GlassesRenderer(gm, ui.previewCanvas);

const state = {
  bridgeReady: false,
  deviceConnected: false,
  canDisplay: false,
  canAudio: false,
  canStorage: false,
  serverReachable: false,
  phase: 'ready',
  statusLabel: '대기중',
  source: '',
  translated: '',
  elapsedMs: 0,
  langPair: 'AUTO→KO',
  isInterim: false,
  currentSegmentId: 0,
  finalizedSegmentKeys: new Set(),
  lastConfirmed: { source: '', translated: '', elapsedMs: 0, langPair: 'AUTO→KO' },
  liveInterimSource: '',
  liveInterimTranslated: '',
  liveInterimSegId: 0,
  vadState: null,
  rms: 0,
  lastRenderedMicLevel: -1,
  streamSessionId: null,
  isRealtimeSession: false,
  replyMode: false,
  savedBeforeReply: null,
  history: [],
  rollingQueue: [],
  nextLineId: 1,
  nextSentenceId: 0,
  exitingLines: [],
  scrollShiftCount: 0,
  previousLineAges: {},
  scrollProgress: 1,
  enteringLineIds: new Set(),
  enterProgress: 1,
  animTimers: [],
  captionExpireTimer: null,
  activeCapture: null,
  captureStopping: false,
  captureCancelled: false,
  captureTimer: null,
  vadHudTimer: null,
  lastNoticeWasDisplayError: false,
  streamQueue: Promise.resolve(),
  uploadQueue: Promise.resolve(),
  subscriptions: [],
};

function shortCode(lang) {
  const key = String(lang || '').trim().toLowerCase();
  return SHORT_LANG[key] ?? key.slice(0, 2).toUpperCase();
}

function buildLangPair(src = ui.sourceLang.value, dst = ui.targetLang.value) {
  const s = shortCode(src) || 'AUTO';
  const d = shortCode(dst);
  return d && d !== s ? `${s}→${d}` : s;
}

function getServerUrl() {
  return ui.serverUrl.value.trim().replace(/\/+$/, '') || DEFAULT_SERVER_URL;
}

function setNotice(text, isError = false, { isDisplayError = false } = {}) {
  state.lastNoticeWasDisplayError = Boolean(isDisplayError);
  ui.notice.textContent = text;
  ui.notice.classList.toggle('error', isError);
}

function updateVadMeter() {
  if (!ui.vadMeter || !ui.vadLabel || !ui.vadMeterFill) return;
  const pct = Math.min(100, Math.round(Math.max(0, state.rms) * 900));
  ui.vadMeterFill.style.width = `${state.activeCapture ? pct : 0}%`;

  if (!state.activeCapture) {
    ui.vadMeter.dataset.state = 'idle';
    ui.vadLabel.textContent = state.isInterim ? '임시 자막' : '대기중';
    return;
  }
  if (!state.isRealtimeSession) {
    ui.vadMeter.dataset.state = 'speaking';
    ui.vadLabel.textContent = '녹음 중';
    return;
  }
  if (state.isInterim) {
    ui.vadMeter.dataset.state = 'speaking';
    ui.vadLabel.textContent = '임시 자막 갱신중';
  } else if (state.vadState === 'speaking') {
    ui.vadMeter.dataset.state = 'speaking';
    ui.vadLabel.textContent = '발화 감지';
  } else {
    ui.vadMeter.dataset.state = 'silence';
    ui.vadLabel.textContent = '무음 대기';
  }
}

function updateControls() {
  const recording = Boolean(state.activeCapture);
  const isRealtimeMode = ui.captureMode.value === 'realtime';

  ui.btnRecord.disabled = !state.bridgeReady || !state.canAudio || state.captureStopping;
  if (recording) {
    ui.btnRecord.textContent = state.isRealtimeSession ? '듣기 종료' : '전송 및 중지';
  } else {
    ui.btnRecord.textContent = isRealtimeMode ? '실시간 듣기 시작' : '듣기 시작';
  }
  ui.btnRecord.classList.toggle('recording', recording);
  ui.btnCancel.disabled = !recording;

  ui.btnReply.classList.toggle('active', state.replyMode);
  ui.btnReply.setAttribute('aria-pressed', String(state.replyMode));
  ui.btnReply.textContent = state.replyMode
    ? `내 답변 모드 · ${buildLangPair()} (해제)`
    : '내 답변 전환 · 꺼짐';

  ui.phasePill.dataset.phase = state.phase;
  ui.phaseLabel.textContent = state.statusLabel;
  updateVadMeter();
}

const MAX_ROLLING_LINES = 3;
const CAPTION_HOLD_OPTIONS = new Set([0, 5, 8, 15, 30]);
const TERMINAL_PUNCT_RE = /[.?!。？！…]["'”’)\]]*$/;

function getCaptionHoldSec() {
  const raw = Number(ui.captionHold?.value);
  if (!Number.isFinite(raw)) return 8;
  const rounded = Math.round(raw);
  return CAPTION_HOLD_OPTIONS.has(rounded) ? rounded : 8;
}

function getReadingSpeed() {
  const raw = Number(ui.readingSpeed?.value);
  if (!Number.isFinite(raw)) return 1.0;
  return Math.max(0.5, Math.min(4.0, Math.round(raw * 10) / 10));
}

function getRollingVisibleMax() {
  return MAX_ROLLING_LINES;
}

function isNoSpaceTargetLang() {
  const key = String(ui.targetLang?.value || '').trim().toLowerCase();
  return ['japanese', 'ja', 'chinese', 'zh', 'zh-hans', 'zh-hant'].includes(key);
}

function updateReadingSpeedLabel() {
  if (ui.readingSpeedLabel) {
    ui.readingSpeedLabel.textContent = `${getReadingSpeed().toFixed(1)}x`;
  }
}

function clearAnimTimers() {
  if (Array.isArray(state.animTimers)) {
    for (const id of state.animTimers) clearTimeout(id);
  }
  state.animTimers = [];
}

function startScrollAnim(droppedLines, shiftCount, prevAges, newIds) {
  clearAnimTimers();
  state.exitingLines = droppedLines;
  state.scrollShiftCount = shiftCount;
  state.previousLineAges = prevAges;
  state.enteringLineIds = newIds;
  state.enterProgress = 1;
  state.scrollProgress = 0.35;
  state.animTimers.push(setTimeout(() => {
    state.scrollProgress = 0.72;
    void renderHud();
  }, 120));
  state.animTimers.push(setTimeout(() => {
    state.scrollProgress = 1;
    state.exitingLines = [];
    state.scrollShiftCount = 0;
    state.enteringLineIds = new Set();
    state.previousLineAges = {};
    state.animTimers = [];
    void renderHud();
  }, 240));
}

function startEnterAnim(newIds, prevAges) {
  if (!newIds || newIds.size === 0) return;
  clearAnimTimers();
  state.exitingLines = [];
  state.scrollShiftCount = 0;
  state.scrollProgress = 1;
  state.previousLineAges = prevAges;
  state.enteringLineIds = newIds;
  state.enterProgress = 0.45;
  state.animTimers.push(setTimeout(() => {
    state.enterProgress = 1;
    state.enteringLineIds = new Set();
    state.previousLineAges = {};
    state.animTimers = [];
    void renderHud();
  }, 120));
}

function clearCaptionExpireTimer() {
  if (state.captionExpireTimer) {
    clearTimeout(state.captionExpireTimer);
    state.captionExpireTimer = null;
  }
}

function scheduleCaptionExpiration() {
  clearCaptionExpireTimer();
  const holdSec = getCaptionHoldSec();
  if (holdSec <= 0) return;
  const holdMs = holdSec * 1000;
  const flow = ui.captionFlow?.value || 'rolling';

  if (flow === 'rolling') {
    if (state.rollingQueue.length === 0) return;
    const oldest = state.rollingQueue[0];
    const updatedAt = typeof oldest === 'object' && Number.isFinite(oldest.updatedAt)
      ? oldest.updatedAt
      : Date.now();
    const delayMs = Math.max(50, (updatedAt + holdMs) - Date.now());
    state.captionExpireTimer = setTimeout(() => {
      state.captionExpireTimer = null;
      if (state.rollingQueue.length === 0) return;
      const now = Date.now();
      const prevCount = state.rollingQueue.length;
      const prevAges = {};
      for (let i = 0; i < prevCount; i += 1) {
        const item = state.rollingQueue[i];
        if (item && typeof item === 'object') {
          prevAges[item.id] = (prevCount - 1) - i;
        }
      }
      const dropped = [];
      while (state.rollingQueue.length > 0) {
        const head = state.rollingQueue[0];
        const ts = typeof head === 'object' && Number.isFinite(head.updatedAt) ? head.updatedAt : 0;
        if (now - ts >= holdMs - 40) {
          dropped.push(state.rollingQueue.shift());
        } else {
          break;
        }
      }
      if (dropped.length > 0) {
        if (state.rollingQueue.length === 0 && !state.liveInterimTranslated) {
          state.source = '';
          state.translated = '';
        }
        startScrollAnim(dropped.slice(-MAX_ROLLING_LINES), Math.min(dropped.length, MAX_ROLLING_LINES), prevAges, new Set());
        void renderHud();
      }
      scheduleCaptionExpiration();
    }, delayMs);
    return;
  }

  if (!state.isInterim && (state.source || state.translated)) {
    state.captionExpireTimer = setTimeout(() => {
      state.captionExpireTimer = null;
      if (!state.isInterim) {
        state.source = '';
        state.translated = '';
        void renderHud();
      }
    }, holdMs);
  }
}

function clearRollingQueue() {
  clearAnimTimers();
  clearCaptionExpireTimer();
  state.rollingQueue = [];
  state.nextSentenceId = 0;
  state.exitingLines = [];
  state.scrollShiftCount = 0;
  state.previousLineAges = {};
  state.scrollProgress = 1;
  state.enteringLineIds = new Set();
  state.enterProgress = 1;
  state.liveInterimSource = '';
  state.liveInterimTranslated = '';
  state.liveInterimSegId = 0;
}

function enqueueRollingText(text) {
  const clean = String(text || '').trim();
  if (!clean) return;

  const now = Date.now();
  const prevCount = state.rollingQueue.length;
  const prevAges = {};
  for (let i = 0; i < prevCount; i += 1) {
    const item = state.rollingQueue[i];
    if (item && typeof item === 'object') {
      prevAges[item.id] = (prevCount - 1) - i;
    }
  }

  const newIds = new Set();

  if (state.rollingQueue.length > 0) {
    const lastItem = state.rollingQueue[state.rollingQueue.length - 1];
    const lastText = typeof lastItem === 'string' ? lastItem : lastItem.text;
    if (!TERMINAL_PUNCT_RE.test(lastText)) {
      state.rollingQueue.pop();
      const sid = typeof lastItem === 'object' ? lastItem.sentenceId : state.nextSentenceId;
      const prevId = typeof lastItem === 'object' ? lastItem.id : state.nextLineId++;
      const sep = isNoSpaceTargetLang() ? '' : ' ';
      const mergedLines = renderer.wrapTranslatedLines(lastText + sep + clean, ui.displayMode.value);
      for (let idx = 0; idx < mergedLines.length; idx += 1) {
        const id = idx === 0 ? prevId : state.nextLineId++;
        state.rollingQueue.push({ id, text: mergedLines[idx], sentenceId: sid, updatedAt: now });
        if (idx > 0) {
          newIds.add(id);
        }
      }
    } else {
      state.nextSentenceId += 1;
      const sid = state.nextSentenceId;
      const lines = renderer.wrapTranslatedLines(clean, ui.displayMode.value);
      for (let idx = 0; idx < lines.length; idx += 1) {
        const id = state.nextLineId++;
        state.rollingQueue.push({ id, text: lines[idx], sentenceId: sid, updatedAt: now });
        newIds.add(id);
      }
    }
  } else {
    state.nextSentenceId += 1;
    const sid = state.nextSentenceId;
    const lines = renderer.wrapTranslatedLines(clean, ui.displayMode.value);
    for (let idx = 0; idx < lines.length; idx += 1) {
      const id = state.nextLineId++;
      state.rollingQueue.push({ id, text: lines[idx], sentenceId: sid, updatedAt: now });
      newIds.add(id);
    }
  }

  if (state.rollingQueue.length > MAX_ROLLING_LINES) {
    const overflow = state.rollingQueue.length - MAX_ROLLING_LINES;
    const dropped = state.rollingQueue.splice(0, overflow);
    const survivingIds = new Set(state.rollingQueue.map((item) => item.id));
    const visibleNewIds = new Set(Array.from(newIds).filter((id) => survivingIds.has(id)));
    startScrollAnim(dropped.slice(-MAX_ROLLING_LINES), Math.min(overflow, MAX_ROLLING_LINES), prevAges, visibleNewIds);
  } else if (newIds.size > 0) {
    startEnterAnim(newIds, prevAges);
  }

  scheduleCaptionExpiration();
}

function buildHudState() {
  state.langPair = buildLangPair();
  const visibleLines = state.rollingQueue.slice(0, MAX_ROLLING_LINES);
  const latestSentenceId = visibleLines.length > 0
    ? (typeof visibleLines[visibleLines.length - 1] === 'object' ? visibleLines[visibleLines.length - 1].sentenceId : 0)
    : 0;
  return {
    phase: state.phase,
    statusLabel: state.statusLabel,
    langPair: state.langPair,
    elapsedMs: state.elapsedMs,
    source: state.source,
    translated: state.translated,
    displayMode: ui.displayMode.value,
    isInterim: state.isInterim,
    vadState: state.vadState,
    rms: state.activeCapture ? state.rms : 0,
    isRealtime: state.isRealtimeSession,
    replyMode: state.replyMode,
    captionFlow: ui.captionFlow?.value || 'rolling',
    rollingLines: visibleLines,
    latestSentenceId,
    exitingLines: state.exitingLines,
    scrollShiftCount: state.scrollShiftCount,
    previousLineAges: state.previousLineAges,
    scrollProgress: state.scrollProgress,
    enteringLineIds: Array.from(state.enteringLineIds || []),
    enterProgress: state.enterProgress,
    rollingWaiting: 0,
    rollingProgress: 0,
    readingSpeed: getReadingSpeed(),
    liveInterimSource: state.liveInterimSource,
    liveInterimTranslated: state.liveInterimTranslated,
  };
}

function clearVadHudTimer() {
  if (state.vadHudTimer) {
    clearTimeout(state.vadHudTimer);
    state.vadHudTimer = null;
  }
}

function scheduleVadHudRender() {
  clearVadHudTimer();
  state.vadHudTimer = setTimeout(() => {
    state.vadHudTimer = null;
    void renderHud();
  }, 180);
}

async function renderHud() {
  clearVadHudTimer();
  const hudState = buildHudState();
  state.lastRenderedMicLevel = Math.min(1, Math.max(0, (Number(hudState.rms) || 0) * 9));
  updateControls();
  try {
    const res = await renderer.render(hudState, {
      connected: state.deviceConnected,
      canDisplay: state.canDisplay,
    });
    if (res?.sent && state.lastNoticeWasDisplayError) {
      setNotice('안경 화면 연결 복구됨', false);
    }
  } catch (error) {
    const code = error?.code ? ` (${error.code})` : '';
    setNotice(`안경 화면 갱신 실패${code}: ${error?.message || error}`, true, { isDisplayError: true });
  }
}

function renderHistory() {
  ui.historyList.textContent = '';
  if (state.history.length === 0) {
    const li = document.createElement('li');
    li.className = 'history-empty';
    li.textContent = '아직 번역 기록이 없습니다.';
    ui.historyList.appendChild(li);
    return;
  }

  for (const item of state.history.slice(0, 20)) {
    const li = document.createElement('li');
    li.className = `history-item${item.isInterim ? ' interim' : ''}`;

    const top = document.createElement('div');
    top.className = 'history-top';

    const left = document.createElement('span');
    left.className = 'history-meta-left';
    const badge = document.createElement('span');
    badge.className = `history-badge${item.isInterim ? ' interim' : ''}`;
    badge.textContent = item.isInterim ? '임시' : '확정';
    const pairSpan = document.createElement('span');
    pairSpan.textContent = item.langPair;
    left.append(badge, pairSpan);

    const msSpan = document.createElement('span');
    msSpan.textContent = item.timingText;
    top.append(left, msSpan);

    li.appendChild(top);

    if (item.source) {
      const src = document.createElement('div');
      src.className = 'history-src';
      src.textContent = item.source;
      li.appendChild(src);
    }

    const dst = document.createElement('div');
    dst.className = 'history-dst';
    dst.textContent = item.translated || item.source;
    li.appendChild(dst);

    ui.historyList.appendChild(li);
  }
}

function upsertHistoryItem(entry) {
  if (entry.key) {
    const idx = state.history.findIndex((item) => item.key === entry.key);
    if (idx >= 0) {
      state.history[idx] = entry;
      renderHistory();
      return;
    }
  }
  state.history.unshift(entry);
  if (state.history.length > 30) state.history.length = 30;
  renderHistory();
}

function commitConfirmed(source, translated, elapsedMs, langPair) {
  state.lastConfirmed = { source, translated, elapsedMs, langPair };
}

async function saveSettings() {
  if (!state.canStorage) return;
  try {
    await gm.storage.set(STORAGE_KEY, {
      serverUrl: ui.serverUrl.value.trim(),
      asrEngine: ui.asrEngine.value,
      appleMode: ui.appleMode?.value || 'dictation',
      sourceLang: ui.sourceLang.value,
      targetLang: ui.targetLang.value,
      captureMode: ui.captureMode.value,
      vadProfile: ui.vadProfile.value,
      captionFlow: ui.captionFlow.value,
      captionHoldSec: getCaptionHoldSec(),
      readingSpeed: getReadingSpeed(),
      displayMode: ui.displayMode.value,
      pickupMode: ui.pickupMode.value,
      interimEnabled: ui.interimEnabled.checked,
      noiseReduction: ui.noiseReduction.checked,
      pacingDefaultsMigrated: true,
    });
  } catch {
    // Optional storage failure should never break translation.
  }
}

async function loadSettings() {
  if (!state.canStorage) return;
  try {
    const saved = await gm.storage.get(STORAGE_KEY);
    const value = saved?.value ?? saved;
    if (!value || typeof value !== 'object') return;
    if (typeof value.serverUrl === 'string' && value.serverUrl) ui.serverUrl.value = value.serverUrl;
    if (typeof value.asrEngine === 'string') ui.asrEngine.value = value.asrEngine;
    if (typeof value.appleMode === 'string' && ui.appleMode) ui.appleMode.value = value.appleMode;
    if (typeof value.sourceLang === 'string') ui.sourceLang.value = value.sourceLang;
    if (typeof value.targetLang === 'string') ui.targetLang.value = value.targetLang;
    if (typeof value.captureMode === 'string') ui.captureMode.value = value.captureMode;
    if (typeof value.vadProfile === 'string') ui.vadProfile.value = value.vadProfile;
    if (typeof value.captionFlow === 'string') ui.captionFlow.value = value.captionFlow;
    if (typeof value.captionHoldSec === 'number' && CAPTION_HOLD_OPTIONS.has(value.captionHoldSec) && ui.captionHold) {
      ui.captionHold.value = String(value.captionHoldSec);
    }
    if (typeof value.readingSpeed === 'number' && Number.isFinite(value.readingSpeed)) {
      ui.readingSpeed.value = String(Math.max(0.5, Math.min(4.0, value.readingSpeed)));
      updateReadingSpeedLabel();
    }
    if (typeof value.displayMode === 'string') ui.displayMode.value = value.displayMode;
    if (typeof value.pickupMode === 'string') ui.pickupMode.value = value.pickupMode;
    if (typeof value.interimEnabled === 'boolean') ui.interimEnabled.checked = value.interimEnabled;
    if (typeof value.noiseReduction === 'boolean') ui.noiseReduction.checked = value.noiseReduction;

    if (!value.pacingDefaultsMigrated) {
      if (value.readingSpeed === 1.6) {
        ui.readingSpeed.value = '1.0';
        updateReadingSpeedLabel();
      }
      if (value.vadProfile === 'media') {
        ui.vadProfile.value = 'conversation';
      }
      void saveSettings();
    }
  } catch {
    // Ignore optional storage load error.
  }
}

async function notifyServerPhase(phase, label) {
  try {
    const url = `${getServerUrl()}/status?phase=${encodeURIComponent(phase)}&label=${encodeURIComponent(label)}`;
    await fetch(url, { method: 'POST' });
  } catch {
    // Non-blocking hint for Dynamic Island status.
  }
}

async function syncLanguageToServer() {
  try {
    await fetch(`${getServerUrl()}/language`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        lang: ui.sourceLang.value,
        target: ui.targetLang.value,
      }),
    });
  } catch {
    // Non-blocking sync; older servers without /language ignore safely.
  }
}

async function checkHealth() {
  const url = `${getServerUrl()}/health`;
  ui.serverStatus.textContent = '확인 중';
  try {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 5000);
    const res = await fetch(url, { signal: controller.signal });
    clearTimeout(timer);
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    const data = await res.json();
    state.serverReachable = true;
    ui.serverStatus.textContent = data.modelState === 'ready' ? '준비됨' : '연결됨';
    const packs = Array.isArray(data.installedTranslationPacks) ? data.installedTranslationPacks.length : 0;
    const activeEngine = data.activeEngine ? `${data.activeEngine} · ` : '';
    ui.serverMeta.textContent = `${activeEngine}${data.appState || '?'} · ${data.availableMemoryMB ?? '?'}MB · 번역팩 ${packs}`;
    if (data.modelState !== 'ready') {
      setNotice(`서버 연결됨 (모델 상태: ${data.modelState}). 아이폰 앱에서 모델 로드를 완료하세요.`, true);
    } else {
      setNotice(`로컬 서버 연결 완료 (${url}) · 준비됨`);
    }
    void syncLanguageToServer();
    return data;
  } catch (error) {
    state.serverReachable = false;
    ui.serverStatus.textContent = '미연결';
    ui.serverMeta.textContent = '연결 실패';
    setNotice(`로컬 서버 응답 없음 (${url}): ${error?.message || error}`, true);
    return null;
  }
}

async function runTranslateAndDisplayTest() {
  state.phase = 'processing';
  state.statusLabel = '처리중';
  state.isInterim = false;
  await renderHud();

  const isRolling = ui.captionFlow?.value === 'rolling';
  const sampleText = isRolling
    ? 'The train leaves at six, not seven, so please check the platform right away. After we arrive at the station, we will meet near the north exit and head straight to the conference hall.'
    : 'The train leaves at six, not seven.';
  const target = ui.targetLang.value === 'Off' ? 'Korean' : ui.targetLang.value;
  try {
    const res = await fetch(`${getServerUrl()}/translate`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ text: sampleText, source: 'en', target }),
    });
    const data = await res.json();
    if (!res.ok || !data.ok) {
      throw new Error(data.error || `HTTP ${res.status}`);
    }
    state.phase = 'ready';
    state.statusLabel = '대기중';
    state.source = data.sourceText || sampleText;
    state.translated = data.translatedText || '';
    state.elapsedMs = data.elapsedMs || 0;
    state.isInterim = false;
    const pair = `${shortCode(data.sourceLanguage)}→${shortCode(data.targetLanguage)}`;
    commitConfirmed(state.source, state.translated, state.elapsedMs, pair);
    if (isRolling) {
      clearRollingQueue();
      enqueueRollingText(state.translated || state.source);
    } else {
      scheduleCaptionExpiration();
    }
    upsertHistoryItem({
      key: `test-${Date.now()}`,
      isInterim: false,
      langPair: pair,
      source: state.source,
      translated: state.translated,
      timingText: `번역 ${data.elapsedMs}ms`,
    });
    setNotice(`테스트 성공: "${state.translated}" (${data.elapsedMs}ms)`);
    await renderHud();
  } catch (error) {
    state.phase = 'error';
    state.statusLabel = '오류';
    setNotice(`번역 테스트 실패: ${error?.message || error}`, true);
    await renderHud();
  }
}

function buildGmopPayload(packets) {
  let total = GMOP_MAGIC.length;
  for (const pkt of packets) total += 2 + pkt.length;
  const out = new Uint8Array(total);
  out.set(GMOP_MAGIC, 0);
  let offset = GMOP_MAGIC.length;
  for (const pkt of packets) {
    out[offset++] = (pkt.length >> 8) & 0xff;
    out[offset++] = pkt.length & 0xff;
    out.set(pkt, offset);
    offset += pkt.length;
  }
  return out;
}

function toggleReplyMode() {
  if (!state.replyMode) {
    const prevSrc = ui.sourceLang.value;
    const prevDst = ui.targetLang.value;
    state.savedBeforeReply = { sourceLang: prevSrc, targetLang: prevDst };

    let nextSrc = 'Korean';
    let nextDst = 'English';
    if (prevDst && prevDst !== 'Off') {
      nextSrc = prevDst;
      if (prevSrc && prevSrc !== 'Auto' && prevSrc !== prevDst) {
        nextDst = prevSrc;
      } else {
        nextDst = prevDst === 'Korean' ? 'English' : 'Korean';
      }
    }
    ui.sourceLang.value = nextSrc;
    ui.targetLang.value = nextDst;
    state.replyMode = true;
    setNotice(`내 답변 모드 켜짐 (${buildLangPair()})`);
  } else {
    if (state.savedBeforeReply) {
      ui.sourceLang.value = state.savedBeforeReply.sourceLang;
      ui.targetLang.value = state.savedBeforeReply.targetLang;
    }
    state.savedBeforeReply = null;
    state.replyMode = false;
    setNotice(`내 답변 모드 해제 (${buildLangPair()})`);
  }

  void saveSettings();
  void syncLanguageToServer();
  if (state.activeCapture) {
    setNotice(`언어 방향 변경됨 (${buildLangPair()}) · 다음 듣기 시작부터 적용됩니다.`);
  }
  void renderHud();
}

function applyStreamEvent(ev, sessionId) {
  if (!ev || !ev.segmentId) return;
  const key = `${sessionId}:${ev.segmentId}`;

  if (ev.kind === 'interim') {
    if (state.finalizedSegmentKeys.has(key)) return;
    state.isInterim = true;
    state.currentSegmentId = ev.segmentId;
    state.liveInterimSegId = ev.segmentId;
    state.liveInterimSource = ev.text || '';
    state.liveInterimTranslated = ev.translatedText || ev.text || '';
    state.source = ev.text || '';
    state.translated = ev.translatedText || '';
    state.elapsedMs = ev.elapsedMs || 0;
    const pair = buildLangPair(ev.language || ui.sourceLang.value, ev.targetLanguage || ui.targetLang.value);
    upsertHistoryItem({
      key,
      isInterim: true,
      langPair: pair,
      source: state.source,
      translated: state.translated,
      timingText: `임시 · ${ev.elapsedMs}ms`,
    });
    return;
  }

  if (ev.kind === 'final') {
    state.finalizedSegmentKeys.add(key);
    state.isInterim = false;
    state.currentSegmentId = ev.segmentId;
    if (ev.segmentId >= state.liveInterimSegId) {
      state.liveInterimSource = '';
      state.liveInterimTranslated = '';
    }
    state.source = ev.text || '';
    state.translated = ev.translatedText || '';
    state.elapsedMs = ev.elapsedMs || 0;
    const pair = buildLangPair(ev.language || ui.sourceLang.value, ev.targetLanguage || ui.targetLang.value);
    const engineTag = ev.engine ? `[${ev.engine}] ` : '';
    const timing = ev.translateMs != null
      ? `${engineTag}ASR ${ev.asrMs}ms + 번역 ${ev.translateMs}ms`
      : `${engineTag}ASR ${ev.asrMs ?? ev.elapsedMs}ms`;
    commitConfirmed(state.source, state.translated, state.elapsedMs, pair);
    if (ui.captionFlow?.value === 'rolling') {
      enqueueRollingText(state.translated || state.source);
    } else {
      scheduleCaptionExpiration();
    }
    upsertHistoryItem({
      key,
      isInterim: false,
      langPair: pair,
      source: state.source,
      translated: state.translated,
      timingText: timing,
    });
    if (ev.translationError) {
      setNotice(`인식 완료 (${ev.asrMs}ms) · 번역 실패: ${ev.translationError}`, true);
    } else {
      setNotice(`확정 (${timing}): ${state.translated || state.source}`);
    }
  }
}

function enqueueStreamChunk(sessionId, packets) {
  if (!sessionId || !packets || packets.length === 0) return;
  const payload = buildGmopPayload(packets);

  state.streamQueue = state.streamQueue.then(async () => {
    if (state.captureCancelled || state.streamSessionId !== sessionId) return;
    try {
      const res = await fetch(`${getServerUrl()}/stream/chunk?sessionId=${encodeURIComponent(sessionId)}`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/octet-stream' },
        body: payload,
      });
      const data = await res.json();
      if (!res.ok || !data.ok) {
        throw new Error(data.error || `HTTP ${res.status}`);
      }
      const prevVad = state.vadState;
      state.vadState = data.vadState || 'silence';
      state.rms = typeof data.rms === 'number' ? data.rms : 0;

      const events = Array.isArray(data.events) ? data.events : [];
      for (const ev of events) {
        applyStreamEvent(ev, sessionId);
      }

      updateVadMeter();
      const level = Math.min(1, Math.max(0, state.rms * 9));
      if (events.length > 0) {
        clearVadHudTimer();
        void renderHud();
      } else if (prevVad !== state.vadState || Math.abs(level - state.lastRenderedMicLevel) >= 0.06) {
        scheduleVadHudRender();
      }
    } catch (error) {
      if (!state.captureCancelled) {
        setNotice(`스트림 청크 오류: ${error?.message || error}`, true);
      }
    }
  });
}

function enqueueTranscribe(packets) {
  if (!packets || packets.length === 0) return;
  const payload = buildGmopPayload(packets);
  const srcLang = ui.sourceLang.value;
  const targetLang = ui.targetLang.value;
  const qs = new URLSearchParams();
  if (ui.asrEngine.value && ui.asrEngine.value !== 'auto') qs.set('engine', ui.asrEngine.value);
  if (srcLang && srcLang !== 'Auto') qs.set('lang', srcLang);
  if (targetLang && targetLang !== 'Off') qs.set('target', targetLang);

  state.uploadQueue = state.uploadQueue.then(async () => {
    state.phase = 'processing';
    state.statusLabel = '처리중';
    state.isInterim = false;
    await renderHud();

    try {
      const res = await fetch(`${getServerUrl()}/transcribe?${qs.toString()}`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/octet-stream' },
        body: payload,
      });
      const data = await res.json();
      if (!res.ok || !data.ok) {
        throw new Error(data.error || `HTTP ${res.status}`);
      }

      const stillRecording = Boolean(state.activeCapture);
      state.phase = stillRecording ? 'recording' : 'ready';
      state.statusLabel = stillRecording ? '녹음중' : '대기중';
      state.source = data.text || '';
      state.translated = data.translatedText || '';
      state.elapsedMs = data.elapsedMs || 0;
      state.isInterim = false;

      const pair = buildLangPair(data.language || srcLang, data.targetLanguage || targetLang);
      const engineTag = data.engine ? `[${data.engine}] ` : '';
      const timing = data.translateMs != null
        ? `${engineTag}ASR ${data.asrMs}ms + 번역 ${data.translateMs}ms`
        : `${engineTag}ASR ${data.asrMs ?? data.elapsedMs}ms`;

      if (state.source || state.translated) {
        commitConfirmed(state.source, state.translated, state.elapsedMs, pair);
        upsertHistoryItem({
          key: `single-${Date.now()}`,
          isInterim: false,
          langPair: pair,
          source: state.source,
          translated: state.translated,
          timingText: timing,
        });
      }

      if (data.translationError) {
        setNotice(`인식 완료 (${data.asrMs}ms) · 번역 실패: ${data.translationError}`, true);
      } else {
        setNotice(`완료 (${timing}): ${state.translated || state.source || '(무음)'}`);
      }
      scheduleCaptionExpiration();
      await renderHud();
    } catch (error) {
      const stillRecording = Boolean(state.activeCapture);
      state.phase = stillRecording ? 'recording' : 'error';
      state.statusLabel = stillRecording ? '녹음중' : '오류';
      setNotice(`전송/인식 실패: ${error?.message || error}`, true);
      await renderHud();
    }
  });
}

async function startRealtimeCapture() {
  const profile = ui.vadProfile.value;
  const effectiveInterim = ui.interimEnabled.checked;
  const body = {
    engine: ui.asrEngine.value === 'auto' ? null : ui.asrEngine.value,
    appleMode: ui.appleMode?.value || 'dictation',
    lang: ui.sourceLang.value === 'Auto' ? null : ui.sourceLang.value,
    target: ui.targetLang.value === 'Off' ? null : ui.targetLang.value,
    profile,
    interimEnabled: effectiveInterim,
  };

  let sessionData;
  try {
    const res = await fetch(`${getServerUrl()}/stream/start`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
    });
    if (res.status === 404) {
      setNotice('구버전 서버 감지: 5초 자동 전송 모드로 동작합니다.');
      await startLegacyCapture(true);
      return;
    }
    sessionData = await res.json();
    if (!res.ok || !sessionData.ok) {
      throw new Error(sessionData.error || `HTTP ${res.status}`);
    }
  } catch (error) {
    state.phase = 'error';
    state.statusLabel = '오류';
    setNotice(`실시간 세션 시작 실패: ${error?.message || error}`, true);
    await renderHud();
    return;
  }

  const sessionId = sessionData.sessionId;
  state.captureCancelled = false;
  state.streamSessionId = sessionId;
  state.isRealtimeSession = true;
  state.vadState = 'silence';
  state.rms = 0;
  state.phase = 'recording';
  state.statusLabel = '실시간 듣기';
  const profileName = sessionData.profile === 'media'
    ? '영상·연속'
    : sessionData.profile === 'lecture'
      ? '강의·회의'
      : '대화';
  setNotice(
    `실시간 VAD 듣기 시작 (${profileName} · 임시 자막 ${sessionData.interimEnabled ? '켜짐' : '꺼짐'})`,
  );
  await renderHud();

  let capture;
  try {
    capture = await gm.audio.openCapture({
      profile: 'reliable',
      pickupMode: ui.pickupMode.value,
      noiseReduction: ui.noiseReduction.checked,
    });
  } catch (error) {
    void fetch(`${getServerUrl()}/stream/cancel?sessionId=${encodeURIComponent(sessionId)}`, { method: 'POST' }).catch(() => {});
    state.streamSessionId = null;
    state.isRealtimeSession = false;
    state.vadState = null;
    state.phase = 'error';
    state.statusLabel = '오류';
    setNotice(`마이크 시작 실패: ${error?.message || error}`, true);
    await renderHud();
    return;
  }

  state.activeCapture = capture;
  state.streamQueue = Promise.resolve();
  updateControls();

  state.captureTimer = setTimeout(() => {
    if (state.activeCapture === capture) {
      setNotice('1시간 안전 상한에 도달해 실시간 듣기를 마무리합니다.');
      void stopCapture(false);
    }
  }, REALTIME_MAX_MS);

  const packets = [];
  const reader = capture.stream.getReader();
  try {
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      if (!value || !Array.isArray(value.frameLengths)) continue;

      let offset = 0;
      for (const len of value.frameLengths) {
        if (!Number.isInteger(len) || len < 1 || offset + len > value.data.length) continue;
        packets.push(value.data.slice(offset, offset + len));
        offset += len;

        if (packets.length >= STREAM_CHUNK_FRAMES) {
          const batch = packets.splice(0, packets.length);
          if (!state.captureCancelled) enqueueStreamChunk(sessionId, batch);
        }
      }
    }
  } catch (error) {
    if (!state.captureCancelled) {
      setNotice(`오디오 스트림 오류: ${error?.message || error}`, true);
    }
  } finally {
    reader.releaseLock();
    clearTimeout(state.captureTimer);
    state.captureTimer = null;

    if (state.activeCapture === capture) {
      state.activeCapture = null;
    }

    if (state.captureCancelled) {
      void fetch(`${getServerUrl()}/stream/cancel?sessionId=${encodeURIComponent(sessionId)}`, { method: 'POST' }).catch(() => {});
      clearRollingQueue();
      if (state.isInterim) {
        state.isInterim = false;
        state.source = state.lastConfirmed.source;
        state.translated = state.lastConfirmed.translated;
        state.elapsedMs = state.lastConfirmed.elapsedMs;
        state.history = state.history.filter((item) => !item.isInterim);
        renderHistory();
      }
      state.streamSessionId = null;
      state.isRealtimeSession = false;
      state.vadState = null;
      state.rms = 0;
      state.liveInterimSource = '';
      state.liveInterimTranslated = '';
      state.phase = 'ready';
      state.statusLabel = '대기중';
      setNotice('실시간 듣기가 취소되었습니다.');
      await renderHud();
    } else {
      if (packets.length > 0) {
        enqueueStreamChunk(sessionId, packets.splice(0, packets.length));
      }
      state.phase = 'processing';
      state.statusLabel = '마무리 중';
      await renderHud();

      await state.streamQueue;
      try {
        const stopRes = await fetch(`${getServerUrl()}/stream/stop?sessionId=${encodeURIComponent(sessionId)}`, {
          method: 'POST',
        });
        if (stopRes.ok) {
          const stopData = await stopRes.json();
          const finals = Array.isArray(stopData.events) ? stopData.events : [];
          for (const ev of finals) {
            applyStreamEvent(ev, sessionId);
          }
        }
      } catch (error) {
        setNotice(`세션 마무리 오류: ${error?.message || error}`, true);
      }

      state.streamSessionId = null;
      state.isRealtimeSession = false;
      state.vadState = null;
      state.rms = 0;
      state.liveInterimSource = '';
      state.liveInterimTranslated = '';
      state.phase = 'ready';
      state.statusLabel = '대기중';
      await renderHud();
    }
    updateControls();
  }
}

async function startLegacyCapture(isFallbackContinuous = false) {
  state.captureCancelled = false;
  state.isRealtimeSession = false;
  state.vadState = null;
  state.phase = 'recording';
  state.statusLabel = '녹음중';
  setNotice(isFallbackContinuous ? '연속 5초 단위로 안경 마이크 수음 중…' : '안경 마이크 녹음 중… (최대 15초)');
  await renderHud();
  void notifyServerPhase('recording', '녹음중');

  let capture;
  try {
    capture = await gm.audio.openCapture({
      profile: 'reliable',
      pickupMode: ui.pickupMode.value,
      noiseReduction: ui.noiseReduction.checked,
    });
  } catch (error) {
    state.phase = 'error';
    state.statusLabel = '오류';
    setNotice(`마이크 시작 실패: ${error?.message || error}`, true);
    void notifyServerPhase('ready', '대기중');
    await renderHud();
    return;
  }

  state.activeCapture = capture;
  updateControls();

  const packets = [];
  let frameCount = 0;

  if (!isFallbackContinuous) {
    state.captureTimer = setTimeout(() => {
      if (state.activeCapture === capture) {
        void stopCapture(false);
      }
    }, MANUAL_MAX_FRAMES * 20);
  }

  const reader = capture.stream.getReader();
  try {
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      if (!value || !Array.isArray(value.frameLengths)) continue;

      let offset = 0;
      for (const len of value.frameLengths) {
        if (!Number.isInteger(len) || len < 1 || offset + len > value.data.length) continue;
        packets.push(value.data.slice(offset, offset + len));
        offset += len;
        frameCount += 1;

        if (isFallbackContinuous && packets.length >= FALLBACK_CONTINUOUS_FRAMES) {
          const batch = packets.splice(0, packets.length);
          if (!state.captureCancelled) enqueueTranscribe(batch);
        } else if (!isFallbackContinuous && frameCount >= MANUAL_MAX_FRAMES) {
          break;
        }
      }

      if (!isFallbackContinuous && frameCount >= MANUAL_MAX_FRAMES) {
        void stopCapture(false);
        break;
      }
    }
  } catch (error) {
    if (!state.captureCancelled) {
      setNotice(`오디오 스트림 오류: ${error?.message || error}`, true);
    }
  } finally {
    reader.releaseLock();
    clearTimeout(state.captureTimer);
    state.captureTimer = null;

    if (state.activeCapture === capture) {
      state.activeCapture = null;
    }

    if (!state.captureCancelled && packets.length > 0) {
      enqueueTranscribe(packets);
    } else if (state.captureCancelled) {
      state.phase = 'ready';
      state.statusLabel = '대기중';
      setNotice('녹음이 취소되었습니다.');
      void notifyServerPhase('ready', '대기중');
      await renderHud();
    } else {
      state.phase = 'ready';
      state.statusLabel = '대기중';
      void notifyServerPhase('ready', '대기중');
      await renderHud();
    }
    updateControls();
  }
}

async function startCapture() {
  if (!state.bridgeReady || !state.canAudio || state.activeCapture || state.captureStopping) return;
  if (ui.captureMode.value === 'realtime') {
    await startRealtimeCapture();
  } else {
    await startLegacyCapture(false);
  }
}

async function stopCapture(cancel = false) {
  const capture = state.activeCapture;
  if (!capture || state.captureStopping) return;
  state.captureCancelled = cancel;
  state.captureStopping = true;
  clearTimeout(state.captureTimer);
  state.captureTimer = null;
  clearVadHudTimer();
  updateControls();
  try {
    await capture.stop();
  } catch {
    // Stream finalizer will clean up state.
  } finally {
    state.captureStopping = false;
    updateControls();
  }
}

function toggleDisplayMode() {
  ui.displayMode.value = ui.displayMode.value === 'both' ? 'translation' : 'both';
  void saveSettings();
  void renderHud();
}

function handleGlassesButton(event) {
  const button = String(event?.button || '').toLowerCase();
  const action = String(event?.action || '').toLowerCase();
  if (button && button !== 'primary') return;

  if (action === 'single') {
    if (state.activeCapture) void stopCapture(false);
    else void startCapture();
  } else if (action === 'double') {
    toggleDisplayMode();
  } else if (action === 'long') {
    if (state.activeCapture) void stopCapture(true);
    else toggleReplyMode();
  }
}

function cleanupSubscriptions() {
  for (const off of state.subscriptions) {
    try { off?.(); } catch {}
  }
  state.subscriptions = [];
}

async function initialize() {
  renderHistory();
  await renderHud();

  try {
    await gm.ready();
  } catch (error) {
    ui.hostStatus.textContent = '실패';
    setNotice(`MemoMind 브리지 초기화 실패: ${error?.message || error}`, true);
    return;
  }

  state.bridgeReady = true;
  ui.hostStatus.textContent = '연결됨';

  let caps = {};
  try {
    caps = await gm.runtime.getCapabilities();
  } catch (error) {
    setNotice(`기능 조회 실패: ${error?.message || error}`, true);
  }

  const methods = new Set(Array.isArray(caps.methods) ? caps.methods : []);
  state.canDisplay = Array.isArray(caps.display) && caps.display.includes('gray4') && methods.has('display.createPage');
  state.canAudio = Boolean(caps.audio) && methods.has('audio.openCapture') && methods.has('audio.stopCapture');
  state.canStorage = methods.has('storage.get') && methods.has('storage.set');
  renderer.setLz4Supported(methods.has('display.updateImageLz4'));

  ui.audioStatus.textContent = state.canAudio ? '사용 가능' : '미지원';

  await loadSettings();
  await checkHealth();

  if (methods.has('device.getInfo')) {
    try {
      const info = await gm.device.getInfo();
      state.deviceConnected = info?.connected !== false;
    } catch {
      state.deviceConnected = false;
    }
  } else {
    state.deviceConnected = Boolean(state.canDisplay);
  }
  ui.glassesStatus.textContent = state.deviceConnected ? '연결됨' : '미연결';

  cleanupSubscriptions();
  state.subscriptions.push(
    gm.device.onButton(handleGlassesButton),
    gm.device.onConnection((event) => {
      const connected = Boolean(event?.connected);
      state.deviceConnected = connected;
      ui.glassesStatus.textContent = connected ? '연결됨' : '미연결';
      if (!connected) {
        renderer.resetSession();
        if (state.activeCapture) void stopCapture(true);
      } else {
        void renderHud();
      }
    }),
    gm.on('runtime.lifecycleChanged', ({ state: lifecycle }) => {
      // Do not cancel capture on `suspended` (background/lock-screen) so Host
      // can continue streaming if supported; only clean up on terminal states.
      if (['stopped', 'failed'].includes(lifecycle) && state.activeCapture) {
        void stopCapture(true);
      }
    }),
  );

  if (methods.has('device.subscribeEvents')) {
    try {
      await gm.device.subscribeEvents(['button', 'connection']);
    } catch (error) {
      setNotice(`버튼 이벤트 구독 실패: ${error?.message || error}`, true);
    }
  }

  updateControls();
  await renderHud();
}

ui.btnRecord.addEventListener('click', () => {
  if (state.activeCapture) void stopCapture(false);
  else void startCapture();
});
ui.btnCancel.addEventListener('click', () => void stopCapture(true));
ui.btnReply.addEventListener('click', () => toggleReplyMode());
ui.btnHealth.addEventListener('click', () => {
  void saveSettings();
  void checkHealth();
});
ui.btnTestHud.addEventListener('click', () => {
  void saveSettings();
  void runTranslateAndDisplayTest();
});
ui.btnClearHistory.addEventListener('click', () => {
  state.history = [];
  state.finalizedSegmentKeys.clear();
  clearRollingQueue();
  renderHistory();
  void renderHud();
});

ui.readingSpeed?.addEventListener('input', () => {
  updateReadingSpeedLabel();
  renderer.drawLocal(buildHudState());
});
ui.readingSpeed?.addEventListener('change', () => {
  updateReadingSpeedLabel();
  void saveSettings();
  void renderHud();
});

for (const input of [
  ui.serverUrl,
  ui.asrEngine,
  ui.appleMode,
  ui.sourceLang,
  ui.targetLang,
  ui.captureMode,
  ui.vadProfile,
  ui.captionFlow,
  ui.captionHold,
  ui.displayMode,
  ui.pickupMode,
  ui.interimEnabled,
  ui.noiseReduction,
]) {
  input.addEventListener('change', () => {
    void saveSettings();
    if (input === ui.sourceLang || input === ui.targetLang) {
      void syncLanguageToServer();
    }
    if (input === ui.captionHold || input === ui.captionFlow) {
      scheduleCaptionExpiration();
    }
    void renderHud();
  });
}

updateReadingSpeedLabel();
void initialize();
