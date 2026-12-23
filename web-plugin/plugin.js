import { createGMPlugin } from './vendor/gm-plugin-web-sdk.esm.js';
import { GlassesRenderer } from './glasses-renderer.js';

const STORAGE_KEY = 'memolocal.translator.settings.v1';
const DEFAULT_SERVER_URL = 'http://127.0.0.1:18649';
const MANUAL_MAX_FRAMES = 750; // 15s @ 20ms/frame
const CONTINUOUS_WINDOW_FRAMES = 250; // 5s @ 20ms/frame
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
  btnRecord: el('btn-record'),
  btnCancel: el('btn-cancel'),
  btnHealth: el('btn-health'),
  btnTestHud: el('btn-test-hud'),
  btnClearHistory: el('btn-clear-history'),
  serverUrl: el('server-url'),
  sourceLang: el('source-lang'),
  targetLang: el('target-lang'),
  captureMode: el('capture-mode'),
  displayMode: el('display-mode'),
  pickupMode: el('pickup-mode'),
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
  history: [],
  activeCapture: null,
  captureStopping: false,
  captureCancelled: false,
  captureTimer: null,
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

function setNotice(text, isError = false) {
  ui.notice.textContent = text;
  ui.notice.classList.toggle('error', isError);
}

function updateControls() {
  const recording = Boolean(state.activeCapture);
  ui.btnRecord.disabled = !state.bridgeReady || !state.canAudio || state.captureStopping;
  ui.btnRecord.textContent = recording ? '전송 및 중지' : '듣기 시작';
  ui.btnRecord.classList.toggle('recording', recording);
  ui.btnCancel.disabled = !recording;

  ui.phasePill.dataset.phase = state.phase;
  ui.phaseLabel.textContent = state.statusLabel;
}

async function renderHud() {
  state.langPair = buildLangPair();
  updateControls();
  try {
    await renderer.render(
      {
        phase: state.phase,
        statusLabel: state.statusLabel,
        langPair: state.langPair,
        elapsedMs: state.elapsedMs,
        source: state.source,
        translated: state.translated,
        displayMode: ui.displayMode.value,
      },
      {
        connected: state.deviceConnected,
        canDisplay: state.canDisplay,
      },
    );
  } catch (error) {
    setNotice(`안경 화면 갱신 실패: ${error?.message || error}`, true);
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
    li.className = 'history-item';

    const top = document.createElement('div');
    top.className = 'history-top';
    const pairSpan = document.createElement('span');
    pairSpan.textContent = item.langPair;
    const msSpan = document.createElement('span');
    msSpan.textContent = item.timingText;
    top.append(pairSpan, msSpan);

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

function pushHistory(entry) {
  state.history.unshift(entry);
  if (state.history.length > 30) state.history.length = 30;
  renderHistory();
}

async function saveSettings() {
  if (!state.canStorage) return;
  try {
    await gm.storage.set(STORAGE_KEY, {
      serverUrl: ui.serverUrl.value.trim(),
      sourceLang: ui.sourceLang.value,
      targetLang: ui.targetLang.value,
      captureMode: ui.captureMode.value,
      displayMode: ui.displayMode.value,
      pickupMode: ui.pickupMode.value,
      noiseReduction: ui.noiseReduction.checked,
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
    if (typeof value.sourceLang === 'string') ui.sourceLang.value = value.sourceLang;
    if (typeof value.targetLang === 'string') ui.targetLang.value = value.targetLang;
    if (typeof value.captureMode === 'string') ui.captureMode.value = value.captureMode;
    if (typeof value.displayMode === 'string') ui.displayMode.value = value.displayMode;
    if (typeof value.pickupMode === 'string') ui.pickupMode.value = value.pickupMode;
    if (typeof value.noiseReduction === 'boolean') ui.noiseReduction.checked = value.noiseReduction;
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
    ui.serverMeta.textContent = `${data.appState || '?'} · ${data.availableMemoryMB ?? '?'}MB · 번역팩 ${packs}`;
    if (data.modelState !== 'ready') {
      setNotice(`서버 연결됨 (모델 상태: ${data.modelState}). 아이폰 앱에서 모델 로드를 완료하세요.`, true);
    } else {
      setNotice(`로컬 서버 연결 완료 (${url}) · 준비됨`);
    }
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
  await renderHud();

  const sampleText = 'The train leaves at six, not seven.';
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
    pushHistory({
      langPair: `${shortCode(data.sourceLanguage)}→${shortCode(data.targetLanguage)}`,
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

function enqueueTranscribe(packets) {
  if (!packets || packets.length === 0) return;
  const payload = buildGmopPayload(packets);
  const srcLang = ui.sourceLang.value;
  const targetLang = ui.targetLang.value;
  const qs = new URLSearchParams();
  if (srcLang && srcLang !== 'Auto') qs.set('lang', srcLang);
  if (targetLang && targetLang !== 'Off') qs.set('target', targetLang);

  state.uploadQueue = state.uploadQueue.then(async () => {
    state.phase = 'processing';
    state.statusLabel = '처리중';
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

      const pair = buildLangPair(data.language || srcLang, data.targetLanguage || targetLang);
      const timing = data.translateMs != null
        ? `ASR ${data.asrMs}ms + 번역 ${data.translateMs}ms`
        : `ASR ${data.asrMs ?? data.elapsedMs}ms`;

      if (state.source || state.translated) {
        pushHistory({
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

async function startCapture() {
  if (!state.bridgeReady || !state.canAudio || state.activeCapture || state.captureStopping) return;

  const isContinuous = ui.captureMode.value === 'continuous';
  const options = {
    profile: 'reliable',
    pickupMode: ui.pickupMode.value,
    noiseReduction: ui.noiseReduction.checked,
  };

  state.captureCancelled = false;
  state.phase = 'recording';
  state.statusLabel = '녹음중';
  setNotice(isContinuous ? '연속 5초 단위로 안경 마이크 수음 중…' : '안경 마이크 녹음 중… (최대 15초)');
  await renderHud();
  void notifyServerPhase('recording', '녹음중');

  let capture;
  try {
    capture = await gm.audio.openCapture(options);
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

  if (!isContinuous) {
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

        if (isContinuous && packets.length >= CONTINUOUS_WINDOW_FRAMES) {
          const batch = packets.splice(0, packets.length);
          if (!state.captureCancelled) enqueueTranscribe(batch);
        } else if (!isContinuous && frameCount >= MANUAL_MAX_FRAMES) {
          break;
        }
      }

      if (!isContinuous && frameCount >= MANUAL_MAX_FRAMES) {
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

async function stopCapture(cancel = false) {
  const capture = state.activeCapture;
  if (!capture || state.captureStopping) return;
  state.captureCancelled = cancel;
  state.captureStopping = true;
  clearTimeout(state.captureTimer);
  state.captureTimer = null;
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
      if (['suspended', 'stopped', 'failed'].includes(lifecycle) && state.activeCapture) {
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
  renderHistory();
});

for (const input of [ui.serverUrl, ui.sourceLang, ui.targetLang, ui.captureMode, ui.displayMode, ui.pickupMode, ui.noiseReduction]) {
  input.addEventListener('change', () => {
    void saveSettings();
    void renderHud();
  });
}

void initialize();
