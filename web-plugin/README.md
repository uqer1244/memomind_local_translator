# MemoLocal Translator

MemoMind PhoneSDK Bridge 2.0 기반 H5 플러그인(`com.memolocal.translator`, v0.2.8)이다. 안경 마이크로 수음한 Opus 오디오를 로컬 번역 서버(`http://127.0.0.1:18649`)로 실시간 스트리밍하고, 확정·실시간 자막을 MemoMind One 본질형 최신 3줄 안경 HUD에 렌더링한다.

로컬 서버 구현과 백그라운드 검증 기록은 [ios-server README](../ios-server/README.md)에 있다.

## 주요 기능

- 음성 인식 엔진 선택(`서버 기본` / `Apple STT` / `SenseVoice` / `Qwen3-ASR 0.6B`) 및 `Apple STT` 스트리밍 모드 선택(`dictation` 반응 우선 ~0.7초 / `speech` 정확 우선 ~1.2초)
- 본질형 단색 그린 안경 HUD (`600×350` `GRAY_4`)
  - 헤더·푸터·구분선·안내/대기 문구·화살표 접두사 제거 (녹음 중 우상단 `4px` 상태 점 1개만 표시)
  - 원문 1줄(`원문 + 번역` 모드, `18px #006600`)
  - 확정 최신 3줄(`원문 + 번역`: `31px Bold` / `번역만`: `34px Bold`): 4번째 줄이 들어오면 가장 오래된 줄을 즉시 위로 밀어내고, 종결부호 없는 조각은 마지막 줄에 이어 붙여 줄바꿈한다
  - 3단계 밝기 그라데이션: 과거 `#006600` → 직전 `#00AA00` → 최신 `#00FF00` + 최신 줄 왼쪽 강조 바(`3.5×28`), BLE 안전한 3단계 슬라이드업 애니메이션(`0.35 → 0.72 → 1.0`)
  - 실시간 임시 번역 1줄(`24px Regular #008800`, 내용 있을 때만 표시)
- 기본 발화 호흡 `대화`(`conversation`), 기본 전환 속도 `1.0x` (기존 v2 저장값 1회 자동 마이그레이션)
- 렌더 전송 안정화: `LZ4` 영구 강등 수정(`METHOD_NOT_FOUND` / `CAPABILITY_UNAVAILABLE`일 때만 해제), 최대 타일 `75,000`바이트, 최소 프레임 간격 `120ms`, 제한된 재시도(`[180, 400]ms`)
- 실시간 스트리밍 모드(기본): `GMOP` 청크 스트리밍(`/stream/start`, `/chunk`, `/stop`, `/cancel`)
- 발화 호흡 프리셋: `대화`(0.7초 무음 확정) / `강의·회의`(1.2초 무음 확정)
- `내 답변 전환` 버튼 및 안경 버튼 길게 누르기(대기 중)로 언어 방향 즉시 반전
- 언어 동기화(`POST /language`): 서버 연결, 듣기·번역 언어 변경, `내 답변 전환` 시 iOS 서버 UI 및 Live Activity로 자동 전송
- 수동 한 문장 모드(최대 15초, 750프레임) 및 구버전 서버 5초 자동 전송 폴백
- 안경 버튼 이벤트(`gm.device-events`) 제어: 1회 듣기/마무리 종료, 2회 원문+번역/번역만 전환, 길게 취소(듣기 중) / 내 답변(대기 중)
- `GMOP` 프레이밍(`"GMOP"` 4바이트 매직 + `[u16be 길이 + 패킷]` 반복)으로 Opus 20ms 패킷 직렬화
- 폰 화면 내 HUD 미리보기 캔버스, VAD RMS 미터, 임시·확정 구분 자막 기록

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

빌드된 패키지는 저장소의 `../dist/local-translator-0.2.8.mmpkg`에 있다. Desktop Studio 상단 `Import package` 버튼으로 `local-translator-0.2.8.mmpkg`를 불러온다.

페어링 대상 안경 플러그인(`web_bridge.gmp`)은 이 저장소에 포함하지 않는다. MemoMind Open Platform SDK의 `GlassSDK/build-host/.build/web_bridge/web_bridge.gmp`를 함께 선택해 페어링한다.

## 로컬 미리보기, 패키징, 페어링 점검

아래 명령은 MemoMind Open Platform SDK(`PhoneSDK/` 및 저장소 루트) 환경에서 `examples/local-translator`로 배치했을 때 기준이다.

### Browser Studio 미리보기 (`PhoneSDK/` 기준)

```bash
node tools/run-browser-studio.mjs --plugin examples/local-translator --port 4189
```

### 패키지 빌드 (`PhoneSDK/` 기준)

```bash
npm run pack:plugin -- examples/local-translator dist/local-translator-0.2.8.mmpkg
```

### 페어링 메타데이터 프리플라이트 (저장소 루트 기준)

```bash
python3 .agents/skills/memomind-example-app/scripts/check_pair.py \
  --delivery \
  --web PhoneSDK/dist/local-translator-0.2.8.mmpkg \
  --glass GlassSDK/examples/web_bridge/manifest.json \
  --gmp GlassSDK/build-host/.build/web_bridge/web_bridge.gmp
```

## 파일 구조

| 파일 | 역할 |
| --- | --- |
| `manifest.json` | 플러그인 ID, Bridge 2.0 권한, `web_bridge` 페어링 메타데이터 |
| `index.html` | 폰 화면 UI 마크업 (`#apple-mode`, `#reading-speed` 등) |
| `style.css` | 폰 화면 UI 스타일 |
| `plugin.js` | Bridge 연동, 오디오 수음, `GMOP` 패킷화, HTTP 통신, 롤링 자막 큐 |
| `glasses-renderer.js` | `600×350` 3-Zone `GRAY_4` 캔버스 변환 및 차분 타일 전송·재시도 제어 |
| `lz4.js` | 타일 페이로드용 순수 JS LZ4 블록 압축 |
| `vendor/gm-plugin-web-sdk.esm.js` | 번들된 PhoneSDK 웹 클라이언트 |

## 검증 상태

### 완료

- `node --check` 문법 검사 및 HUD·LZ4 재시도 단위 테스트 통과
- `dist/local-translator-0.2.8.mmpkg` 패키징 완료 (8개 파일)
- `check_pair.py --delivery` 메타데이터 및 GMP 식별자 검사 통과
- MemoMind iOS 앱 포그라운드에서 `http://127.0.0.1:18649` 로컬 서버 통신 및 실물 안경 마이크 수음·HUD 렌더링 동작 확인

### 확인된 제약 및 미확인

- MemoMind iOS 앱이 백그라운드로 내려가면 `마이크 시작 실패: not foreground` 오류로 수음이 중단됨
- Desktop Studio 워크스페이스 자동 탐색·매칭 및 QR 설치 E2E 미확인
