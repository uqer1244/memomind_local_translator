# MemoLocal Translator

MemoMind PhoneSDK Bridge 2.0 기반 H5 플러그인(`com.memolocal.translator`, v0.2.0)이다. 안경 마이크로 수음한 Opus 오디오를 로컬 번역 서버(`http://127.0.0.1:18649`)로 실시간 전송하고, 임시·확정 자막을 안경 HUD에 렌더링한다.

로컬 서버 구현과 백그라운드 검증 기록은 [ios-server README](../ios-server/README.md)에 있다.

## 주요 기능

- 음성 인식 엔진 선택(`서버 기본` / `SenseVoice` / `Apple STT` / `Qwen3-ASR 0.6B`) 및 자막 기록 내 엔진 태그 표시
- 실시간 VAD 모드(기본): 200ms `GMOP` 청크 스트리밍(`/stream/start`, `/chunk`, `/stop`, `/cancel`) 및 말끝 자동 분할
- 발화 호흡 프리셋: `대화`(0.7초 무음 확정) / `강의·회의`(1.2초 무음 확정)
- 임시 자막 실시간 표시 및 확정 자막 제자리 교체 (안경 HUD는 무음 대기 중에도 마지막 확정 자막 유지)
- `내 답변 전환` 버튼 및 안경 버튼 길게 누르기(대기 중)로 언어 방향 즉시 반전
- 수동 한 문장 모드(최대 15초, 750프레임) 및 구버전 서버 5초 자동 전송 폴백
- 안경 버튼 이벤트(`gm.device-events`) 제어: 1회 듣기/마무리 종료, 2회 원문+번역/번역만 전환, 길게 취소(듣기 중) / 내 답변(대기 중)
- `GMOP` 프레이밍(`"GMOP"` 4바이트 매직 + `[u16be 길이 + 패킷]` 반복)으로 Opus 20ms 패킷 직렬화
- `600×350` 단색 그린 `GRAY_4` 캔버스 렌더링 및 차분 타일 `LZ4` 압축 전송
- 폰 화면 내 HUD 미리보기 캔버스, VAD RMS 미터, 임시·확정 구분 자막 기록
- 로컬 서버 상태 확인(`GET /health`) 및 Dynamic Island 상태 동기화(`POST /status`)

## 페어링 및 권한

커스텀 GMP를 새로 작성하지 않고 기존 `com.gm.example.web-bridge` v2(`web_bridge.gmp`)와 페어링한다.

### 기기 요구 사항 (`deviceRequirements`)

- `preferredPluginId`: `com.gm.example.web-bridge`
- 필수 프로토콜: `gm.scene` (`1.0` 이상), `gm.device-events` (`1.0` 이상)

### 권한 (`permissions`)

| 권한 | 필수 여부 | 용도 |
| --- | --- | --- |
| `display` | 필수 | 안경 화면에 원문과 번역 자막 표시 |
| `audio.capture` | 필수 | 안경 마이크로 음성 수음 |
| `network` | 필수 | 로컬 번역 서버(`127.0.0.1:18649`) 통신 |
| `device.events` | 필수 | 안경 버튼(`button`) 및 연결 상태(`connection`) 수신 |
| `storage` | 선택 | 서버 주소 및 언어/표시 설정 저장 |
| `device.info` | 선택 | 연결된 안경 정보 표시 |

## MemoMind Desktop Studio 임포트

빌드된 패키지는 저장소의 `../dist/local-translator-0.2.0.mmpkg`에 있다. Desktop Studio 상단 `Import package` 버튼으로 `local-translator-0.2.0.mmpkg`를 불러온다.

페어링 대상 안경 플러그인(`web_bridge.gmp`)은 이 저장소에 포함하지 않는다. MemoMind Open Platform SDK의 `GlassSDK/build-host/.build/web_bridge/web_bridge.gmp`를 함께 선택해 페어링한다.

## 로컬 미리보기, 패키징, 페어링 점검

아래 명령은 MemoMind Open Platform SDK(`PhoneSDK/` 및 저장소 루트) 환경에서 `examples/local-translator`로 배치했을 때 기준이다.

### Browser Studio 미리보기 (`PhoneSDK/` 기준)

```bash
node tools/run-browser-studio.mjs --plugin examples/local-translator --port 4189
```

### 패키지 빌드 (`PhoneSDK/` 기준)

```bash
npm run pack:plugin -- examples/local-translator dist/local-translator-0.2.0.mmpkg
```

### 페어링 메타데이터 프리플라이트 (저장소 루트 기준)

```bash
python3 .agents/skills/memomind-example-app/scripts/check_pair.py \
  --delivery \
  --web PhoneSDK/dist/local-translator-0.2.0.mmpkg \
  --glass GlassSDK/examples/web_bridge/manifest.json \
  --gmp GlassSDK/build-host/.build/web_bridge/web_bridge.gmp
```

## 파일 구조

| 파일 | 역할 |
| --- | --- |
| `manifest.json` | 플러그인 ID, Bridge 2.0 권한, `web_bridge` 페어링 메타데이터 |
| `index.html` | 폰 화면 UI 마크업 |
| `style.css` | 폰 화면 UI 스타일 |
| `plugin.js` | Bridge 연동, 오디오 수음, `GMOP` 패킷화, HTTP 통신, 상태 관리 |
| `glasses-renderer.js` | `600×350` `GRAY_4` 캔버스 변환 및 차분 타일 전송 |
| `lz4.js` | 타일 페이로드용 순수 JS LZ4 블록 압축 |
| `vendor/gm-plugin-web-sdk.esm.js` | 번들된 PhoneSDK 웹 클라이언트 |

## 검증 상태

### 완료

- `node --check` 문법 검사 통과 (`lz4.js`, `glasses-renderer.js`, `plugin.js`)
- `dist/local-translator-0.2.0.mmpkg` 패키징 완료 (8개 파일, 31,315바이트)
- `check_pair.py --delivery` 메타데이터 및 GMP 식별자 검사 통과
- Browser Studio 스모크 테스트 (`HTTP 200`)

### 미확인

- Desktop Studio 워크스페이스 자동 탐색·매칭 및 QR 설치
- MemoMind iOS 앱 WebView에서 `http://127.0.0.1:18649` 접근 (ATS 및 권한 정책)
- 실물 안경 마이크 수음 → iOS `GMOP` Opus 디코딩 → 추론·번역 → 안경 HUD E2E 동작
