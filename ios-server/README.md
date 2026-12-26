# MemoLocal (`MemoASRLocalSpike`)

MemoMind One 스마트 안경용 온디바이스 다국어 음성 인식(ASR) 및 오프라인 번역 로컬 서버다. iPhone 백그라운드에서 `Apple STT`(연속 스트리밍), `SenseVoiceSmall INT8`, `Qwen3-ASR 0.6B` 3종 엔진 전환, Apple 내장 오프라인 번역, 로컬 HTTP 서버, Dynamic Island 및 잠금화면 Live Activity, 번역 기록, 여행 지도를 제공한다. 옵션 `대화 지원`을 켜면 로컬 LLM(`Gemma 4 E2B`)으로 추천 답변과 정보 카드를 안경 HUD에 띄운다.

연동 Web 플러그인 문서는 [web-plugin README](../web-plugin/README.md)에 있다.

## 전체 구조

```text
안경 마이크 (Opus 16kHz)
  → MemoMind iOS 앱 (Web 플러그인 local-translator v0.2.8)
  → http://127.0.0.1:18649 (MemoLocal / MemoASRLocalSpike)
  → STT 3종 선택 (Apple STT / SenseVoiceSmall INT8 / Qwen3-ASR 0.6B)
  → Apple Translation (오프라인 데몬, 16슬롯 LRU 캐시·Task 공유)
  → 본질형 최신 3줄 GRAY_4 / LZ4 프레임
  → web_bridge.gmp (안경 HUD) + 앱 내 안경 HUD 시뮬레이터 + Live Activity + 번역 기록 / 여행 지도

[대화 지원 ON] 확정 자막 → Gemma 4 E2B 로컬 LLM (+ 필요 시 웹 검색)
  → 추천 답변 / 정보 카드 → 안경 HUD 최상위 오버레이
```

## 화면 예시

| 홈 | 번역 기록 | 여행 지도 |
| :---: | :---: | :---: |
| <img src="../docs/images/ios-server-light.png" alt="MemoLocal 홈 탭" width="220" /> | <img src="../docs/images/ios-history-light.png" alt="MemoLocal 번역 기록 탭" width="220" /> | <img src="../docs/images/ios-travel-map-light.png" alt="MemoLocal 여행 지도 탭" width="220" /> |

※ iPhone 18 Pro 시뮬레이터 데모 데이터 기준

## 핵심 구현 및 선택 근거

- 외부 SwiftPM 의존성 0개 구성 (`CoreML`, `Accelerate`, `AVFoundation`, `Speech`, `Translation`, `NaturalLanguage`, `CoreLocation`, `MapKit`, `Network`, `ActivityKit`, `WidgetKit`, `SwiftUI`)
- `Apple STT` 연속 스트리밍: `DictationTranscriber([.volatileResults, .frequentFinalization])` 기본(`dictation`) 및 `SpeechTranscriber([.volatileResults, .fastResults])`(`speech`) 선택, 영구 `AVAudioConverter`로 100ms 청크 연속 입력(`.noDataNow` 반환)
- 프로필 연동 문장·절 단위 커밋(`LiveCommitTuning`) 및 앵커 기반 중복 방지: `media` / `conversation`(기본) / `lecture`별 임계값·호흡 멈춤 확정(`650ms` / `800ms` / `1,100ms`), 종결/쉼표 분리, EN·JA·KO 경계 정교화
- 16슬롯 LRU 번역 캐시 및 진행 중 `Task` 공유: 실시간(`interim`)과 확정(`final`) 문장이 일치할 때 중복 번역을 생략해 `캐시 0ms` 반환
- 유휴 조건부 워밍업 및 `interim` 경합 완화: `/stream/start` 시점 워밍업 뒤 25초 주기 갱신은 감지된 언어쌍(`liveWarmSource`) 기준 20초 이상 유휴일 때만 실행(`minIdleSec`). `interim` 디바운스 `200ms`, `final` 대기·실행 중 `interim` 양보
- 확정 문장 배치 번역: 이전 요청 대기 중 쌓인 `final` 조각을 줄바꿈으로 이어 한 번에 번역하고(`translateLiveBatch`), 응답 줄 수가 맞지 않거나 실패하면 조각별 순차 번역으로 폴백 (직렬 대기 제거, 짧은 조각에 인접 문맥 반영)
- 문장부호 정리: 세그먼트 머리에 남은 이전 문장 종결부호를 제거하고, 번역할 내용이 없는 `final`은 이벤트를 내보내지 않음
- 커밋 임계값 상수화: 영어 `liveFallbackMinUnits = 6`, 일본어·중국어 `liveGuardCJKChars = 2` / `liveCJKPunctMinIndex = 3` / `liveCJKBoundaryMinUnits = 8` / `liveCJKScanStart = 5`, 실시간 번역 최소 `liveCJKInterimMinChars = 3`
- `SenseVoiceSmall INT8` 및 `Qwen3-ASR 0.6B`: MLX와 Metal GPU 명령이 iOS 백그라운드에서 실행되지 않아(`BackgroundExecutionNotPermitted`) CoreML 모델은 `.cpuAndNeuralEngine`, 전처리·임베딩은 `.cpuOnly`로 고정
- 오프라인 번역: iOS 26 이상 `TranslationSession(installedSource:target:)`으로 시스템 데몬에서 처리해 앱 RAM 추가 점유 없이 실행 (모니터링 대상 언어쌍 10종: `en`, `ja`, `zh-Hans`, `es`, `fr`, `de`, `it`, `pt`, `ru`, `ar` → `ko`)
- 입력 오디오 포맷: WAV(`RIFF`), PCM16 LE, `GMOP` 프레이밍 16kHz 모노 Opus(`"GMOP"` 4바이트 매직 + `[u16be 길이 + 패킷]` 반복, CoreAudio `AVAudioConverter(kAudioFormatOpus)` 디코딩)
- 4탭 앱 UI: `홈`(`실시간 현황`·`대화 지원`·`음성 인식`·`번역`·`GPS` 섹션 — 백그라운드 `:18649` HTTP 서버는 자동 유지), `안경 HUD`(`600×350 GRAY_4` 본질형 최신 3줄 시뮬레이터, 로컬 iPhone 마이크 16kHz PCM16 실시간 스트리밍, EN/JA/정보 카드 데모, 외부 미러링, 전체 화면 모달), `번역 기록`(검색·언어쌍 칩·날짜 그룹·Markdown 내보내기), `여행 지도`(`MapKit` 이중 스트로크 경로·50m 스팟 클러스터링·전체 화면 보기·GPX 1.1 내보내기)
- UI 디자인 시스템: `DesignSystem.swift`의 공용 토큰(`DS`)과 카드·섹션 라벨·필·버튼 스타일로 4탭을 통일하고 시스템 라이트/다크 색상을 사용
- 대화 지원: `ConversationSupportSettings` 상위 스위치(기본 OFF, `UserDefaults`) 아래에 로컬 LLM, 추천 답변, 정보 카드가 묶이고, 모든 자동 트리거와 수동 버튼은 이 스위치가 켜져 있을 때만 동작한다. 끄면 `unloadLLMModel()`로 LLM을 언로드한다
- 로컬 LLM: `Gemma 4 E2B` Stateful `MLState`(텍스트 전용, ~3.7GB, `Gemma4StatefulEngine(computeUnits: .cpuAndNeuralEngine)`, MLX/Metal 미사용)을 단일 인스턴스로 유지하고 `runFreshText` / `runReplyStep1Stateful`로 호출한다
- 추천 답변: `ReplyTriggerDetector` 1차 필터 → 최근 대화 문맥으로 답변 2~3개 생성(`LocalLLMService+ReplySuggest`, `ReplySuggestionParser`) → `interim` 선행 생성(`중간자막 선행 생성`) → 사용자가 소리 내어 말한 답변을 `SpokenReplyMatcher`·`EnglishPronouncer`/`JapanesePronouncer`(CMUdict·가나 발음 매칭)로 자동 선택
- 정보 카드: `InfoTriggerDetector` 1차 필터 → 0.45초 디바운스 → `WebSearchClient`(날씨 `wttr.in`, 한국어 위키백과 OpenSearch, DuckDuckGo Instant Answer) → `LocalLLMService+InfoCard`가 `종류|제목|본문` 카드 생성 또는 `없음` → `HUDInfoCardState`로 HUD 최상위 표시, 12초 자동 닫힘(4초 쿨다운)
- Dynamic Island 및 잠금화면 Live Activity: Apple HIG 기준 적응형 투명 카드, 시맨틱 상태 색상, AOD(`isLuminanceReduced`) 대응, Expanded 좌상단 2줄 헤더(`상태` + `GPS`/경고 배지)로 긴 자막 시 하단 잘림 방지, Xcode `#Preview` 4종 포함
- 시뮬레이터 전용(`#if targetEnvironment(simulator)`) 데모 로더 및 `-ui-demo` / `-ui-demo-phase` / `-ui-tab` 런치 인자 지원 (실기기 빌드 미포함)

## 백그라운드 실측 결과

### `Apple STT` 연속 스트리밍 모드 비교 (`Dictation` vs `Speech`)

| 모드 (`appleMode`) | 첫 원문 단어 | 첫 원문 확정 | 첫 실시간 번역 | 첫 확정 번역 | 출력 특성 |
| --- | ---: | ---: | ---: | ---: | --- |
| **`dictation`** (기본) | **725ms** | **1,827ms** | **1,634ms** | **2,543ms** | 0.1~0.3초 단위 연속 출력 |
| `speech` | 1,225ms | 2,130ms | — | — | 약 1.0초 주기 배치 출력 |

※ iPhone 16 Pro · `en_long.wav` (5.93초, Samantha TTS) · 100ms PCM16 청크 스트리밍 · `appState: background` · `bgLocationActive: true`
※ 번역 열(`첫 실시간 번역`, `첫 확정 번역`)은 워밍업·배치 번역 적용 전 측정값이다. 원문 인식 열은 현재도 유효하다.

### 실시간 번역 지연 (워밍업·배치 번역 적용 후, 포그라운드)

| 시나리오 | 첫 `interim` (번역) | 첫 `final` (번역) |
| --- | ---: | ---: |
| EN → KO, 콜드 (앱 재실행 직후) | 2,437ms (1,532ms) | 3,232ms (584ms) |
| EN → KO, 정상 | 1,212ms (267ms) | 2,803ms (816ms) |
| JA → KO | 1,494ms (412ms) | 1,824ms (0ms, 캐시) |
| 60초 무음 뒤 첫 번역 | — | 524ms (적용 전 2,577ms) |

- 개선 전(동일 하니스, 이전 빌드): EN 콜드 첫 `interim` 3,637ms (번역 2,801ms), 첫 `final` 3,961ms (번역 2,481ms) · JA 첫 `interim` 1,943ms (번역 583ms), 첫 `final` 2,280ms (번역 262ms)
- 배치 경로 확인: 3배속으로 밀어 넣은 실행에서 `final` 6개가 단일 요청(1,136~1,141ms 공유)으로 처리됐고, 인접 문맥이 반영돼 `over the lazy dog` → "게으른 개 위에"로 개선됐다 (조각 단독 번역 시 "게으른 사람 위에")
- 청크 왕복: 4회 실행 모두 150ms 초과 0건(최대 106~131ms, 평균 25~34ms). 이전 빌드에서는 회당 3~5건의 1.0~1.3초 스톨이 있었다

※ iPhone 16 Pro · Tailscale 경유 · `engine: apple` / `appleMode: dictation` · `profile: conversation` · `interimEnabled: true` · 100ms PCM16 청크 · 합성 음성 `en_long.pcm` (8.15초, Samantha TTS) / `ja_long.pcm` (8.62초, Kyoko TTS) · 2026-12-23 측정
※ 개선 후 수치는 앱을 재실행한 직후 `appState: active`(포그라운드)에서, 개선 전 수치는 `appState: background`에서 측정했다. 같은 앱 상태에서의 비교는 미검증이다.

### 3종 STT + Apple 오프라인 번역 (`2nd warm`)

**엔진별 요약 (4개 언어 평균)**

| 엔진 | 평균 합계 | 평균 ASR | 평균 번역 | 여유 RAM | 자동 감지 |
| --- | ---: | ---: | ---: | ---: | --- |
| **Apple STT** (iOS 26 · 기본) | **0.64초** | **0.14초 (27.2x)** | **0.50초** | **3.3 GB** | 미지원 |
| **SenseVoiceSmall INT8** | **0.89초** | 0.36초 (10.1x) | 0.53초 | ~2.3 GB | 한·영·일·중 |
| **Qwen3-ASR 0.6B** | **1.69초** | 1.17초 (3.3x) | 0.52초 | ~2.2 GB | 10개국어+ |

**언어별 합계 시간 (`ASR + 번역`)**

| 언어쌍 (음성 길이) | Apple STT | SenseVoice | Qwen3-ASR |
| --- | ---: | ---: | ---: |
| EN → KO (4.12s) | **0.76초** (0.17 + 0.60) | 1.01초 (0.39 + 0.62) | 1.83초 (1.25 + 0.58) |
| JA → KO (3.17s) | **0.53초** (0.13 + 0.41) | 0.77초 (0.33 + 0.44) | 1.63초 (1.22 + 0.41) |
| ZH → KO (3.84s) | **0.70초** (0.13 + 0.57) | 0.98초 (0.37 + 0.61) | 1.44초 (0.85 + 0.59) |
| KO → EN (3.60s) | **0.56초** (0.12 + 0.44) | 0.82초 (0.36 + 0.46) | 1.86초 (1.35 + 0.51) |

※ iPhone 16 Pro · Xcode 디버거 미연결 · `appState: background` · `bgLocationActive: true` · 발열 `nominal` · Tailscale 경유 · 16kHz 모노 WAV · Apple 오프라인 번역팩 10종

## 대화 지원 상세

### 사용 방법

- 꼭지: 홈 탭 `대화 지원` 스위치 → 로컬 LLM 섹션(`Gemma 4 E2B` 준비, 대화 테스트)
- HUD 탭 `엔진 및 자막 설정`의 하위 토글(대화 지원 ON 상태에서만 노출): `추천 답변 자동 표시`, `중간자막 선행 생성`, `추천 개수`(2/3), `정보 카드 자동 표시`, `웹 검색`
- HUD 탭 `조작`: `추천 답변`/`정보 카드` 수동 생성 버튼, `2회` 터치로 `내 답변 전환`(언어 방향 반전)
- 데모: `안경 HUD` 탭 재생 메뉴의 `정보 카드 데모`(LLM 미로드 시 내장 예시 카드로 폴백, 캐시된 LLM이 있으면 자동 로드 후 실제 검색·생성), `-info-card-demo` 런치 인자(위 1회만 트리거)

### 처리 경로

```text
final 자막 (상대 발화)
  ├─ InfoTriggerDetector 통과 → 0.45s 디바운스 → 웹 검색 → Gemma 4 E2B 판단/요약
  │    ├─ 카드 있음 → HUD 정보 카드(12 초)
  │    └─ 없음 → 추천 답변 경로로 폴백
  └─ ReplyTriggerDetector 통과 → Gemma 4 E2B 추천 답변 생성 → HUD 추천 답변 오버레이
       └─ 사용자가 말한 문장과 발음 매칭 → 자동 선택
```

실기기 로그(`-info-card-demo`, iPhone 16 Pro)에서 캐시된 LLM 자동 로드 → `prefill 426 tok in 3012ms` → `decode 27 tok in 888ms` → 카드 생성 총 3,932ms를 확인했다.

## HTTP API

기본 포트는 `18649`이며 CORS(`Access-Control-Allow-Origin: *`)를 허용한다.

| 메서드 및 경로 | 설명 |
| --- | --- |
| `GET /health` | 서버·앱 상태, GPS 활성 여부, 모델 상태, 활성 엔진 및 엔진별 상태, 여유 RAM, 발열, 로컬 IP, 설치된 번역팩 목록 반환 |
| `GET /logs` | 최근 서버 요청 로그 및 최근 확정 자막(`recentCaptions`) 반환 |
| `POST /engine` | 활성 STT 엔진 전환 (`engine`: `apple` / `sensevoice` / `qwen`, 선택적 `load`: `true`) |
| `POST /language` | MemoMind 앱의 듣기·번역 언어 설정 수신 (`lang`, `target`) 및 앱 UI·Live Activity 즉시 반영 |
| `POST /status?phase=...&label=...` | 외부 플러그인에서 Dynamic Island 상태 동기화 (`recording`, `processing`, `loading`, `ready`, `error`) |
| `POST /transcribe?lang=...&target=...&engine=...` | WAV / PCM16 / `GMOP` Opus 바이너리 수신 후 ASR 및 선택적 번역 실행 |
| `POST /benchmark?lang=...&target=...&engine=...` | 앱에 저장된 샘플 오디오로 ASR 및 번역 벤치마크 실행 |
| `POST /translate` | JSON(`text`, `source`, `target`) 또는 원문 텍스트 단독 오프라인 번역 실행 |
| `POST /stream/start` | 실시간 스트리밍 세션 시작 (`lang`, `target`, `appleMode`: `dictation` / `speech`, `profile`: `conversation` / `lecture`, `interimEnabled`, `engine`) |
| `POST /stream/chunk?sessionId=...` | `GMOP` Opus 또는 PCM16 청크 수신, VAD 상태·RMS 및 준비된 임시/확정 자막 이벤트 반환 |
| `POST /stream/stop?sessionId=...` | 남은 발화 구간을 확정 추론까지 대기 후 세션 종료 및 최종 이벤트 반환 |
| `POST /stream/cancel?sessionId=...` | 진행 중 실시간 세션을 즉시 취소하고 버퍼 폐기 |

## 빌드 및 실행

### 요구 환경

- macOS 및 Xcode 26/27 이상
- iOS 18.0 이상 실기기 (백그라운드 헤드리스 오프라인 번역 및 `Apple STT`는 iOS 26.0 이상 필요)
- 최초 1회 모델 다운로드용 인터넷 연결 (`Qwen3-ASR`: HuggingFace 정적 파일 24개, `SenseVoiceSmall INT8`: 정적 파일 9개)

다운로드된 모델, 번역 기록(`translation_history_v1.json`), 여행 경로(`travel_log_v1.json`)는 앱 컨테이너의 `Application Support/MemoASRLocalSpike/` 하위에 저장된다.

### CLI 빌드

```bash
xcodebuild \
  -project ios-server/MemoASRLocalSpike.xcodeproj \
  -scheme MemoASRLocalSpike \
  -destination 'id=<DEVICE_UDID>' \
  -allowProvisioningUpdates \
  build
```

Xcode에서 열 때는 두 타깃(`MemoASRLocalSpike`, `MemoASRLocalSpikeWidget`)의 `Signing & Capabilities`에서 본인 Apple Development Team을 선택하고 필요 시 Bundle Identifier를 변경해 빌드한다.

### 시뮬레이터 실행

- `MemoASRLocalSpike.xcodeproj`를 열고 `iPhone 18 Pro` 등 시뮬레이터 타깃으로 실행 가능
- 시뮬레이터 메뉴 `Features → Location`으로 여행 지도 경로 테스트 가능
- 툴바 `sparkles` 메뉴로 데모 자막·번역 기록·여행 경로 데이터 로드 가능
- 제약: `SpeechAnalyzer` / `TranslationSession` 온디바이스 자산은 시뮬레이터에서 제한됨

## 디렉터리 구조

### `MemoASRLocalSpike/`

| 디렉터리 | 파일 | 역할 |
| --- | --- | --- |
| `App/` | `MemoASRLocalSpikeApp.swift`, `ContentView.swift`, `SpikeViewModel*.swift` | 앱 진입점, 4탭 네비게이션, 상태 뷰모델·엔진·진단 런치 인자 |
| `App/Views/` | `DesignSystem.swift`, `HomeDashboardView.swift`, `LiveStatusSectionView.swift`, `LocalLLMSectionView.swift`, `SpeechTranslationSectionView.swift`, `GPSSectionView.swift` | 홈 탭 섹션 UI 및 공용 디자인 토큰 |
| `ASR/` | `ASREngine.swift`, `AppleSpeechRunner.swift`, `SenseVoiceCoreMLRunner.swift`, `Qwen3CoreMLRunner.swift`, `Qwen3MelExtractor.swift`, `Qwen3Tokenizer.swift` | 3종 STT 엔진, WAV/PCM16/`GMOP` Opus 디코딩 |
| `Streaming/` | `RealtimeStreamManager.swift`, `StreamProtocolModels.swift`, `LiveClauseCommitter.swift`, `AdaptiveSpeechSegmenter.swift`, `PersistentAudioDecoder.swift` | 연속 스트리밍·절 경계 커밋·앵커 중복 방지·번역 캐시 공유·VAD 스케줄링 |
| `Translation/` | `AppleTranslationService.swift`, `PLaMo3TranslateCoreMLRunner.swift`, `Plamo3Tokenizer.swift` | Apple 오프라인 번역과 PLaMo 3 번역 백엔드 |
| `LLM/` | `LocalLLMService.swift`, `LocalLLMService+ReplySuggest.swift`, `LocalLLMService+InfoCard.swift`, `LocalLLMTypes.swift` | Gemma 4 E2B Stateful 로컬 LLM 로드·추론, 추천 답변·정보 카드 프롬프트 |
| `ReplyAssist/` | `ReplyTriggerDetector.swift`, `ReplySuggestionParser.swift`, `SpokenReplyMatcher.swift`, `ReplyAssistModels.swift`, `InfoTriggerDetector.swift`, `InfoAssistModels.swift`, `WebSearchClient.swift`, `Pronouncers/` | 답변 필요 판단, 발화 답변 발음 매칭, 정보 카드 트리거, 웹 검색 |
| `Features/HUD/` | `GlassesHUDSimulator*.swift`, `GlassesHUDCanvasView.swift`, `GlassesHUDTextWrapper.swift`, `GlassesHUDSimulatorView.swift`, `HUDModels.swift`, `LocalMicStreamCapturer.swift` | HUD 상태·로컬 마이크 캡처, 최신 3줄 롤링·추천 답변/정보 카드 오버레이·데모, Canvas 렌더러와 설정 UI |
| `Features/History/` | `TranslationHistoryStore.swift`, `TranslationHistoryView.swift` | 번역 기록 JSON 영속화·Markdown 내보내기·기록 UI |
| `Features/Travel/` | `TravelLogStore.swift`, `TravelMapView.swift` | GPS 경로·50m 스팟 클러스터링·역지오코딩·GPX 내보내기·지도 UI |
| `LiveActivity/` | `LiveActivityAttributes.swift`, `LiveActivityManager.swift` | Live Activity 상태 모델·ActivityKit 시작·갱신·스로틀링 |
| `Server/` | `LocalHTTPServer.swift`, `HTTPProtocolCodec.swift`, `HTTPServerTypes.swift` | `NWListener` 기반 `:18649` HTTP 서버·프로토콜 코덱 |
| `Shared/` | `ConversationSupportSettings.swift`, `BackgroundKeepAlive.swift`, `AudioRecorderHelper.swift`, `NetworkUtils.swift`, `ActivityShareSheet.swift` | 대화 지원 설정, 백그라운드 GPS 유지, 벤치마크 녹음, 네트워크·메모리 조회 |
| `Resources/` | `cmudict_en.zlib` | 영어 발음 매칭용 CMU 발음사전 |
| `Info.plist` | | 표시 이름(`MemoLocal`), URL scheme(`memoasrspike`), 백그라운드 위치·음성·Live Activity 권한 |

### `MemoASRLocalSpikeWidget/`

| 파일 | 역할 |
| --- | --- |
| `MemoASRLocalSpikeWidgetBundle.swift` | 위젯 번들 등록 |
| `MemoASRLiveActivity.swift` | Dynamic Island(좌상단 2줄 헤더·하단 번역 카드), 잠금화면 Live Activity, `#Preview` 4종 |
| `Info.plist` | 위젯 확장 설정 |

## 제약 사항 및 미검증 항목

### 확인된 제약

- iOS 백그라운드에서 Metal GPU 실행 불가 (`BackgroundExecutionNotPermitted`)
- 디버거를 해제한 실기기에서 GPS OFF 상태면 약 30초 유예시간 후 프로세스 동결
- Apple 오프라인 번역팩 다운로드는 포그라운드 화면에서 사전 수행 필요
- `Apple STT`는 자동 언어 감지를 지원하지 않아 입력 언어 지정 필요
- 현재 언어쌍 모니터링 UI는 `en/ja/zh-Hans/es/fr/de/it/pt/ru/ar → ko` 10쌍 기준
- 대화 지원의 `Gemma 4 E2B`는 텍스트 전용 ~3.7GB 모델로 최초 다운로드에 네트워크·저장 공간이 필요하고, 웹 검색에는 네트워크가 필요하다
- 정보 카드는 웹 검색 스니펫과 로컬 LLM 출력에 의존하므로 무관한 스니펫이 섞이거나 부정확한 카드가 생성될 수 있다

### 미검증 항목

- 장시간 야외 이동 시 `여행 기록 · 25m` 모드의 배터리 소모 및 GPS 경로 정밀도
- macOS 타깃 공유 빌드 및 `Qwen3-ASR 1.7B` 추론 성능
- 워밍업·배치 번역 경로의 `appState: background` 상태 재측정, 10분 이상 장시간 세션, 25초 워밍업이 실제 발화 번역과 겹칠 때의 간섭
- 실제 마이크·블루투스 대화에서 추천 답변·정보 카드 자동 트리거 빈도와 정확도, 장시간 로컬 LLM 상주 시 RAM·발열
- 안경 HUD 실기기에서 정보 카드·추천 답변 렌더링(시뮬레이터 Canvas 기준으로만 확인)
