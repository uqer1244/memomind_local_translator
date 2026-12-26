<!-- prettier-ignore -->
<div align="center">

# memomind_local_translator

**MemoMind One 스마트 안경용 온디바이스 실시간 통역**<br>
음성 인식 3종(`Apple STT` · `SenseVoiceSmall INT8` · `Qwen3-ASR 0.6B`)과 Apple 오프라인 번역을 iPhone 로컬 서버에서 처리하고, 안경 HUD · iOS 앱 · Live Activity로 자막을 띄운다. 로컬 LLM(`Gemma 4 E2B`) 기반 **대화 지원**(추천 답변 · 정보 카드)은 옵션으로 켠다.

![iOS](https://img.shields.io/badge/iOS-26.0%2B-000000?style=flat-square&logo=apple&logoColor=white)
![Swift](https://img.shields.io/badge/Swift-5.0-F05138?style=flat-square&logo=swift&logoColor=white)
![Plugin](https://img.shields.io/badge/plugin-v0.2.10-007700?style=flat-square)
[![License](https://img.shields.io/badge/License-CC_BY--NC_4.0-8A8A8A?style=flat-square)](LICENSE)

[개요](#개요) • [동작 구조](#동작-구조) • [저장소 구성](#저장소-구성) • [화면 예시](#화면-예시) • [음성 인식 엔진](#음성-인식-엔진-3종) • [실시간 통역](#실시간-스트리밍-통역-v0210) • [대화 지원](#대화-지원로컬-llm) • [빠른 시작](#빠른-시작) • [실측 결과](#실측-결과) • [제약](#제약-및-확인-상태)

</div>

## 개요

안경 마이크로 들어온 음성을 MemoMind iOS 앱의 Web 플러그인이 iPhone 로컬 서버(`http://127.0.0.1:18649`)로 스트리밍하고, 서버가 인식·번역한 자막을 다시 안경 HUD와 iOS 앱에 그린다.

- **온디바이스 처리** — 음성 인식과 번역은 모두 기기 안에서 끝난다(`SpeechAnalyzer`, `TranslationSession`, CoreML 모델). 네트워크는 최초 실행 시 번역팩·모델 다운로드에만 필요하다.
- **엔진 3종 선택** — 기본 `Apple STT`(가장 빠르고 여유 RAM이 가장 큼), 자동 언어 감지가 필요하면 `SenseVoiceSmall INT8`, 10개국어 이상을 다뤄야 하면 `Qwen3-ASR 0.6B`.
- **문장 끝을 기다리지 않는 통역** — 100ms 청크 연속 스트리밍, 의미 단위 마이크로 커밋, 번역 세션 워밍업과 확정 문장 배치 번역으로 첫 자막 지연을 줄였다.
- **대화 지원 (옵션)** — 홈 탭 `대화 지원` 스위치를 켜면 로컬 LLM(`Gemma 4 E2B Stateful`)이 상대 발화를 읽고 안경 HUD에 **추천 답변**과 **정보 카드**를 띄운다. 정보 카드는 필요할 때만 웹 검색(날씨·위키백과·DuckDuckGo) 결과를 근거로 만든다.
- **안경 HUD + iOS 앱** — 미니멀 최신 3줄 안경 자막(단계별 밝기·슬라이드업), 앱 내 안경 HUD 시뮬레이터, 번역 기록·검색·내보내기, 여행 지도(GPX), Dynamic Island / 잠금화면 Live Activity.

> [!IMPORTANT]
> 실기기 **iOS 26.0 이상**이 필요하다. 배포 타깃은 iOS 18.0이지만 `SpeechAnalyzer`·`TranslationSession` 경로가 iOS 26 API를 쓴다. 안경 마이크 수음은 MemoMind iOS 앱이 **포그라운드**일 때만 동작하고, iOS 백그라운드에서는 Metal GPU 실행이 막힌다.

## 동작 구조

```text
안경 마이크 (Opus 16kHz)
  → MemoMind iOS 앱 (Web 플러그인 local-translator v0.2.8)
  → http://127.0.0.1:18649 (MemoLocal / MemoASRLocalSpike)
  → STT 3종 선택 (Apple STT 연속 스트리밍 / SenseVoiceSmall INT8 / Qwen3-ASR 0.6B)
  → Apple Translation (오프라인 데몬, 16슬롯 LRU 캐시·Task 공유)
  → 본질형 최신 3줄 GRAY_4 / LZ4 프레임
  → web_bridge.gmp (안경 HUD) + 앱 내 안경 HUD 시뮬레이터 + Live Activity + 번역 기록 / 여행 지도

[대화 지원 ON] 확정 자막 → Gemma 4 E2B 로컬 LLM (+ 필요 시 웹 검색)
  → 추천 답변 / 정보 카드 → 안경 HUD 최상위 오버레이
```

## 저장소 구성

| 경로 | 설명 |
| --- | --- |
| `ios-server/` | iOS 로컬 서버 Xcode 프로젝트 (`MemoASRLocalSpike`, `MemoASRLocalSpikeWidget`, 외부 SwiftPM 의존성 0개) |
| `web-plugin/` | MemoMind PhoneSDK Bridge 2.0 Web 플러그인 소스 (`com.memolocal.translator` v0.2.10) |
| `dist/local-translator-0.2.10.mmpkg` | MemoMind Desktop Studio 임포트용 빌드 패키지 (8개 파일, 37,003바이트) |
| `docs/images/` | iOS 앱(`MemoLocal`) 라이트/다크 모드 화면 예시 이미지 |
| `LICENSE` | 직접 작성한 소스코드·문서용 CC BY-NC 4.0 (비상업적 이용·공유 허용, 상업적 이용·재배포 금지) |

세부 문서는 [ios-server/README.md](ios-server/README.md)와 [web-plugin/README.md](web-plugin/README.md)에 있다.

## 화면 예시

`MemoLocal` iOS 앱은 `홈` · `안경 HUD` · `번역 기록` · `여행 지도` 4탭이다. 아래 이미지는 `홈` · `번역 기록` · `여행 지도` 화면이다.

| 홈 | 번역 기록 | 여행 지도 |
| :---: | :---: | :---: |
| <img src="docs/images/ios-server-light.png" alt="MemoLocal 홈 탭 라이트 모드" width="240" /> | <img src="docs/images/ios-history-light.png" alt="MemoLocal 번역 기록 탭 라이트 모드" width="240" /> | <img src="docs/images/ios-travel-map-light.png" alt="MemoLocal 여행 지도 탭 라이트 모드" width="240" /> |

<details>
<summary>다크 모드 화면 예시</summary>

| 홈 | 번역 기록 | 여행 지도 |
| :---: | :---: | :---: |
| <img src="docs/images/ios-server-dark.png" alt="MemoLocal 홈 탭 다크 모드" width="240" /> | <img src="docs/images/ios-history-dark.png" alt="MemoLocal 번역 기록 탭 다크 모드" width="240" /> | <img src="docs/images/ios-travel-map-dark.png" alt="MemoLocal 여행 지도 탭 다크 모드" width="240" /> |

</details>

※ iPhone 18 Pro 시뮬레이터 데모 데이터 기준

## 음성 인식 엔진 3종

| 엔진 | 구현 방식 | 특징 |
| --- | --- | --- |
| `apple` | iOS 26 `SpeechAnalyzer` (`DictationTranscriber` 기본 / `SpeechTranscriber`) | 기본 선택, 100ms 연속 스트리밍, OS 시스템 데몬 실행 (앱 RAM 추가 점유 최소), 언어 지정 필요 |
| `sensevoice` | `SenseVoiceSmall INT8` CoreML (ANE+CPU) | 비자기회귀 추론 (~235MB), 한·영·일·중·광둥어 자동 감지 |
| `qwen` | `Qwen3-ASR 0.6B` CoreML (ANE+CPU) | 다국어 10종+ 및 자동 언어 감지 |

> [!TIP]
> 입력 언어를 미리 지정할 수 있으면 기본값 `apple`이 가장 빠르고 여유 RAM이 크다. 언어를 모르면 `sensevoice`(한·영·일·중 자동 감지), 10개국어 이상을 다뤄야 하면 `qwen`을 고른다.

## 실시간 스트리밍 통역 (`v0.2.10`)

### 연속 스트리밍 및 번역 파이프라인

- `Apple STT` 연속 스트리밍: VAD 절단 없이 100ms PCM16 청크를 영구 `AVAudioConverter`로 `SpeechAnalyzer`에 직접 입력
- 모드 선택(`appleMode`): 반응 우선 `dictation`(`DictationTranscriber`, 기본값) 및 정확 우선 `speech`(`SpeechTranscriber`)
- 프로필 연동 문장·절 단위 커밋(`LiveCommitTuning`): `media` / `conversation`(기본) / `lecture`별로 커밋 임계값과 호흡 멈춤 확정(`pauseCommitMs`: `650ms` / `800ms` / `1,100ms`)을 분리해 짧은 구절 절단을 줄였다
- 문장부호·언어별 경계 정교화: 종결부호(`. ? ! 。 ？ ！`)와 쉼표류(`, ; 、 ，`)를 분리하고, 영어 경계어에서 전치사·부정사·단순 연결어를 제외했다. 한국어 종결·연결 어미(`요/다/까/죠/는데/지만/니까/해서` 등)와 일본어 절 종결(`ます/です/から/けど/ので` 등)·`て/で` 경계를 별도로 처리한다
- 앵커 기반 접두사 매칭: `isFinal` 및 호흡 멈춤 확정(`commitPausedTail`) 시 앞 단어 수정으로 인한 중복 출력 방지
- 번역 LRU 캐시(16슬롯) 및 진행 중 `Task` 공유: 실시간(`interim`)과 확정(`final`) 문장이 일치할 때 중복 번역을 생략해 `캐시 0ms` 반환
- 유휴 조건부 워밍업: `/stream/start` 시점에 언어쌍을 먼저 데우고, 이후 25초 주기 갱신은 감지된 언어쌍(`liveWarmSource`) 기준 20초 이상 유휴일 때만 실행해 활성 번역과의 경합을 피한다
- `interim` 경합 완화: `interim` 디바운스를 `200ms`로 늘리고 `final` 대기·실행 중에는 `interim` 번역을 잠시 양보한다
- 확정 문장 배치 번역: 이전 요청 대기 중 쌓인 `final` 조각을 줄바꿈으로 이어 한 번에 번역하고, 응답 줄 수가 맞지 않거나 실패하면 조각별 순차 번역으로 폴백 (직렬 대기 제거, 짧은 조각에 인접 문맥 반영)
- 문장부호 정리: 세그먼트 머리에 남은 이전 문장 종결부호를 제거하고, 번역할 내용이 없는 `final`은 이벤트를 내보내지 않음
- `SenseVoice` / `Qwen3` 경로: 적응형 에너지 VAD(`vDSP_rmsqv`, 20ms 프레임, 300ms 프리롤)와 `대화`(0.7초 무음 확정) / `강의·회의`(1.2초 무음 확정) 프리셋 유지

### 안경 HUD (MemoMind One 본질형 최신 3줄)

- 불필요한 크롬 제거: 상단 헤더, 하단 푸터, 구분선, 안내·대기 문구, 화살표 접두사를 모두 없애고 녹음 중 우상단 상태 점 1개(`발화 #00FF00` / `무음 #005500`)만 남겼다
- 원문 1줄(`원문 + 번역` 모드, `18pt #006600`) + 확정 최신 3줄(`원문 + 번역`: `31pt Bold`, 행간 `56` / `번역만`: `34pt Bold`, 행간 `64`) + 실시간 임시 번역 1줄(`24pt Regular #008800`, 내용 있을 때만)
- 최신 3줄 즉시 윈도우 및 조각 이어붙이기: 대기 큐와 지연 롤링 타이머를 제거해 4번째 줄이 들어오면 가장 오래된 줄을 즉시 위로 밀어내고, 종결부호 없는 조각은 마지막 줄에 이어 붙여 줄바꿈한다
- 3단계 밝기 그라데이션(`GRAY_4` 4비트 호환): 과거 `#006600` → 직전 `#00AA00` → 최신 `#00FF00` + 최신 줄 왼쪽 강조 바(`3.5×28`), 줄이 올라갈 때 위치와 밝기가 함께 감쇠하며 Zone 2 클리핑 슬라이드업 애니메이션 적용(웹 플러그인은 BLE 안전한 3단계 스텝)
- 일시적 `BUSY`/`TIMEOUT` 오류에서 `LZ4`가 영구 비활성화되던 문제 수정, 타일 최대 크기 `75,000`바이트, 최소 프레임 간격 `120ms`, 제한된 재시도(`[180, 400]ms`)
- `내 답변 전환` 버튼 및 안경 버튼 길게 누르기(대기 중)로 언어 방향 반전
- 언어 선택 단일화: 듣기·번역 언어는 MemoMind 앱에서 설정하고, 연결·변경·`내 답변 전환` 시 `POST /language`로 iOS 서버 및 Live Activity에 자동 반영

### iOS 앱 4탭 및 Live Activity

- `홈` 탭: `실시간 현황`(상태·최근 자막), `대화 지원` 스위치(켜면 로컬 LLM 섹션 노출), `음성 인식` 엔진 선택·준비, `번역` 엔진 선택·오프라인 언어팩·진단 테스트, `GPS` (백그라운드 `:18649` HTTP 서버는 MemoMind 앱 연동을 위해 자동 유지)
- `안경 HUD` 탭: `600×350 GRAY_4` Canvas 시뮬레이터, 로컬 iPhone 마이크 16kHz PCM16 실시간 스트리밍(`AVAudioEngine`), 영어(`EN→KO`)·일본어(`JA→KO`)·정보 카드 데모, 외부 MemoMind 앱 스트림 미러링, 안경 버튼 시뮬레이션(`1회`/`2회`/`길게`), 전체 화면 모달, 실시간 `INTERIM`/`FINAL` 이벤트 기록
- UI 디자인 시스템: 공통 토큰(`DesignSystem.swift`)과 카드·라벨·버튼 컴포넌트로 4탭 스타일 통일, 시스템 라이트/다크 색상 대응
- `번역 기록` 탭: 로컬 JSON(`translation_history_v1.json`, 최대 1,000건), 검색, 언어쌍 필터 칩, 날짜별 그룹, `캐시 0ms` 표시, 복사·스와이프 삭제, Markdown(`.md`) 내보내기
- `여행 지도` 탭: Apple `MapKit` 이동 경로 `MapPolyline`(이중 외곽선), 50m 단위 번역 스팟 클러스터링 핀, 역지오코딩, 전체 화면 지도 보기, GPX 1.1 내보내기
- Dynamic Island / 잠금화면 Live Activity: Apple HIG 기준 적응형 투명 카드, 상태별 시맨틱 컬러, AOD(`isLuminanceReduced`) 대응, Expanded 좌상단 2줄 헤더(`상태` + `GPS`/경고 배지)로 긴 자막 시 하단 잘림 방지

## 대화 지원 (로컬 LLM)

`대화 지원`은 홈 탭 스위치 하나로 켜는 통합 옵션이다(기본 OFF, `UserDefaults` 영속). 끄면 로컬 LLM도 언로드된다.

- **로컬 LLM** — `Gemma 4 E2B` Stateful `MLState`(텍스트 전용, ~3.7GB, CoreML CPU+ANE, MLX/Metal 비사용으로 백그라운드 제약 회피). 최초 사용 시 다운로드가 필요하고, 이후에는 캐시에서 로드한다.
- **추천 답변** — 상대 발화가 `final`로 확정되면 `ReplyTriggerDetector`가 답변이 필요한 문장인지 판단하고, 최근 대화 문맥으로 답변 2~3개를 만들어 안경 HUD 최상위 오버레이로 띄운다. `중간자막 선행 생성`을 켜면 `interim` 단계에서 미리 생성을 시작하고, 사용자가 추천 문장을 소리 내어 말하면 `SpokenReplyMatcher`(영어·일본어 발음 매칭)가 자동 선택한다. 안경 2회 터치로 `내 답변 전환`(언어 방향 반전) 모드를 쓴다.
- **정보 카드** — `final` 발화를 `InfoTriggerDetector`가 1차 필터링한 뒤 0.45초 디바운스 후 로컬 LLM이 `종류|제목|본문` 카드를 만들지 판단한다. `웹 검색`을 켜면 날씨(`wttr.in`), 위키백과(`ko.wikipedia.org` OpenSearch), DuckDuckGo Instant Answer 결과를 근거로 요약하고, 관련 정보가 없으면 `없음`으로 끝내 기존 추천 답변 경로로 폴백한다. 카드는 HUD 최상위에 표시되고 12초 뒤 자동으로 닫힌다.
- **모든 하위 기능은 `대화 지원` ON 상태에서만 동작한다.** 추천 답변 자동 표시, 중간자막 선행 생성, 추천 개수(2/3), 정보 카드 자동 표시, 웹 검색 토글은 `안경 HUD` 탭 설정에 있다.
- **데모** — `안경 HUD` 탭 재생 메뉴의 `정보 카드 데모`(LLM 미로드 시 내장 예시 카드 폴백) 또는 `-info-card-demo` 런치 인자(캐시된 LLM이 있으면 자동 로드 후 실제 검색·생성). HUD 조작 행의 `정보 카드`·`추천 답변` 버튼으로 수동 생성 가능.

## 빠른 시작

### 사전 준비

- iOS 26 SDK를 포함한 Xcode와 Apple Development Team
- iOS 26.0 이상 실기기 — 시뮬레이터는 `SpeechAnalyzer` / `TranslationSession` 온디바이스 자산 실행이 제한되어 UI·로컬 HTTP·GPS 경로 확인용으로만 쓴다
- MemoMind Desktop Studio와 페어링용 안경 플러그인 `web_bridge.gmp`
- 앱 최초 실행 시 Apple 오프라인 번역팩(포그라운드에서 다운로드)과 `SenseVoice` / `Qwen3` 모델 파일을 받을 네트워크

### 1. iOS 로컬 서버 빌드

1. `ios-server/MemoASRLocalSpike.xcodeproj`를 Xcode에서 열기
2. `MemoASRLocalSpike`, `MemoASRLocalSpikeWidget` 두 타깃의 `Signing & Capabilities`에서 본인 Apple Development Team 선택 (필요 시 Bundle Identifier 변경)
3. iOS 실기기에 빌드 후 실행 (백그라운드 헤드리스 오프라인 번역 및 `Apple STT`는 iOS 26.0 이상 필요)
4. 앱 내에서 위치 권한 `항상 허용` 부여 → Apple 번역팩 다운로드 → 엔진(`Apple STT` / `SenseVoice` / `Qwen3`) 준비 → `아일랜드` 활성화 → `GPS` 유지 활성화
5. 대화 지원을 쓸 때는 홈 탭 `대화 지원` 스위치를 켜고 `로컬 LLM`에서 `Gemma 4 E2B`를 준비한다(최초 다운로드 ~3.7GB, 이후 캐시 로드). 안경 HUD 탭 재생 메뉴 `정보 카드 데모`로 HUD 카드 표시를 확인한다.

### 2. MemoMind Desktop Studio 임포트

1. MemoMind Desktop Studio 실행 후 상단 `Import package`로 `dist/local-translator-0.2.10.mmpkg` 선택
2. 페어링용 안경 플러그인은 MemoMind Open Platform SDK의 `GlassSDK/build-host/.build/web_bridge/web_bridge.gmp` 선택
3. 기기 페어링 및 QR 설치 진행

## 실측 결과

측정 조건은 각 표 아래에 적었다.

### `Apple STT` 연속 스트리밍 모드 비교 (`Dictation` vs `Speech`)

| 모드 (`appleMode`) | 첫 원문 단어 | 첫 원문 확정 | 첫 실시간 번역 | 첫 확정 번역 | 출력 특성 |
| --- | ---: | ---: | ---: | ---: | --- |
| **`dictation`** (기본) | **725ms** | **1,827ms** | **1,634ms** | **2,543ms** | 0.1~0.3초 단위 연속 출력 |
| `speech` | 1,225ms | 2,130ms | — | — | 약 1.0초 주기 배치 출력 |

※ iPhone 16 Pro · `en_long.wav` (5.93초, Samantha TTS) · 100ms PCM16 청크 스트리밍 · `appState: background` · `bgLocationActive: true`
※ 번역 열(`첫 실시간 번역`, `첫 확정 번역`)은 워밍업·배치 번역 적용 전 측정값이다. 원문 인식 열은 현재도 유효하다.

### 문장 우선 커밋·16슬롯 LRU 캐시 실기기 테스트 (`v0.2.8`)

| 시나리오 | 프로필 | `final` 수 | 첫 `interim` | 첫 `final` | 캐시 적중 (`0ms`) | 청크 평균/최대 | `>200ms` 스톨 |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| EN → KO (`8.43s`) | `media` | 4 | 1,309ms | 2,506ms | 4 / 4 (100%) | 4.9 / 28.9ms | 0 |
| EN → KO (`8.43s`) | `conversation` | 3 | 1,305ms | 3,009ms | 3 / 3 (100%) | 4.5 / 30.8ms | 0 |
| EN → KO (`8.43s`) | `lecture` | 2 | 1,307ms | 7,507ms | 1 / 2 | 4.2 / 9.5ms | 0 |
| JA → KO (`8.68s`) | `conversation` | 4 | 1,836ms | 3,605ms | 2 / 4 | 4.8 / 31.0ms | 0 |
| KO → EN (`8.87s`) | `conversation` | 5 | 1,005ms | 6,108ms | 2 / 5 | 4.7 / 23.3ms | 0 |

※ iPhone 16 Pro · iOS 27.2.1 · USB 직결(`169.254.254.47:18649`) · `engine: apple` / `appleMode: dictation` · `appState: active` · `bgLocationActive: true` · 100ms PCM16 청크 · 합성 음성 `Samantha` / `Kyoko` / `Yuna` · 2026-12-25 측정

관찰된 후속 개선 포인트는 다음과 같다.

- EN: `Dictation`이 문장 사이 마침표를 빠뜨리면 `fallbackMinUnits`가 명사구 중간을 자를 수 있다.
- KO: `Dictation`이 짧은 숨 고르기에 마침표를 찍으면 2어절 조각(`"다음 주."`, `"다시 가."`)이 분리될 수 있다.
- JA: `Dictation`의 `.frequentFinalization`이 문장 끝 직전에 `isFinal`을 내보내는 사례가 있었다.

### 정보 카드 생성 (실기기, 데모 문장)

| 단계 | 값 |
| --- | ---: |
| 로컬 LLM 준비(캐시 로드) | 약 3초 내 ready |
| 프롬프트 prefill (426 토큰) | 3,012ms (141.4 tok/s) |
| 카드 생성 decode (27 토큰) | 888ms (29.3 tok/s) |
| 웹 검색 포함 총 소요 | 3,932ms |

※ iPhone 16 Pro · iOS 27.2.1 · `engine: apple` · `profile: conversation` · `Gemma 4 E2B` 대화 지원 ON · 웹 검색 ON · 데모 문장 `Is the Tsukiji market open on Sundays?` · 2026-12-26 측정. 웹 검색은 위키백과·DuckDuckGo 결과 2건을 사용했다. 검색 스니펫 품질에 따라 카드 내용 정확도가 달라진다.

### 실시간 번역 지연 (워밍업·배치 번역 적용 후)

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

> [!NOTE]
> 개선 후 수치는 앱을 재실행한 직후 `appState: active`(포그라운드)에서, 개선 전 수치는 `appState: background`에서 측정했다. 같은 앱 상태에서의 비교는 미검증이다.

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

관찰 내용은 다음과 같다.

- `Apple STT`는 백그라운드 평균 `0.64초`로 3종 중 가장 빠르고 여유 RAM(`3.3 GB`)이 가장 크다. 자동 언어 감지는 지원하지 않아 입력 언어를 지정해야 한다.
- `dictation` 모드는 `speech` 대비 첫 원문 단어가 `500ms` 빠르나, 합성 음성(`en_long.wav`)에서 `"build"`를 `"spill"`로 오인식한 사례가 있었다. 정확도가 우선이면 `speech` 모드를 선택한다.
- `SenseVoiceSmall INT8`은 평균 `0.89초`로 자동 언어 감지(한·영·일·중)가 필요할 때 적합하다.
- `Qwen3-ASR 0.6B`는 평균 `1.69초`이나 10개국어 이상 자동 감지와 원문 띄어쓰기 품질이 가장 안정적이다.

### 실시간 VAD 스트리밍 (`SenseVoiceSmall INT8`, `conversation` 프로필)

| 구간 | 이벤트 | ASR + 번역 | 합계 | 말끝→확정 |
| --- | --- | ---: | ---: | ---: |
| `seg=1` (EN → KO) | `INTERIM` | 250ms + 360ms | 610ms | — |
| `seg=1` (EN → KO) | `FINAL` | 317ms + 603ms | 920ms | 1,023ms |
| `seg=2` (JA → KO) | `INTERIM` | 249ms + 394ms | 643ms | — |
| `seg=2` (JA → KO) | `FINAL` | 292ms + 481ms | 773ms | 804ms |

※ `en.wav`(4.12s) + 무음 1.2s + `ja.wav`(3.17s) + 무음 1.2s = 총 9.69초 (200ms PCM16 청크 49개) · 전체 완료 10.00초 · `appState: background` · `bgLocationActive: true`

## 제약 및 확인 상태

### 확인된 제약 및 실기기 동작

- MemoMind iOS 앱 포그라운드에서 `http://127.0.0.1:18649` 로컬 서버 통신 및 실물 안경 마이크 `GMOP` Opus 디코딩·HUD 렌더링 동작 확인
- MemoMind iOS 앱이 백그라운드로 내려가면 `마이크 시작 실패: not foreground` 오류로 수음이 중단되는 플랫폼 제약 확인
- iOS 백그라운드에서 Metal GPU 실행 불가 (`BackgroundExecutionNotPermitted`)
- 디버거를 해제한 실기기에서 GPS OFF 상태면 약 30초 유예시간 후 프로세스 동결
- Apple 오프라인 번역팩 다운로드는 포그라운드에서 사전 수행 필요
- `Apple STT`는 자동 언어 감지를 지원하지 않아 입력 언어 지정 필요
- 대화 지원의 로컬 LLM(`Gemma 4 E2B`)은 텍스트 전용 ~3.7GB 모델로 최초 다운로드에 네트워크·저장 공간이 필요하다. 웹 검색을 쓰려면 네트워크가 필요하다
- 정보 카드는 웹 검색 스니펫과 로컬 LLM 출력에 의존하므로, 무관한 스니펫이 섞이거나 부정확한 카드가 생성될 수 있다
- iOS 시뮬레이터에서는 `SpeechAnalyzer` / `TranslationSession` 온디바이스 자산 실행이 제한되며, UI·로컬 HTTP·GPS 경로 시뮬레이션 테스트용으로 사용

### 미검증 항목

- 장시간 야외 이동 시 `여행 기록 · 25m` 모드의 배터리 소모 및 GPS 경로 정밀도
- Desktop Studio 워크스페이스 자동 탐색·매칭 및 QR 설치 E2E
- 워밍업·배치 번역 경로의 `appState: background` 상태 재측정, 10분 이상 장시간 세션, 25초 워밍업이 실제 발화 번역과 겹칠 때의 간섭
- 실제 마이크·블루투스 대화에서 추천 답변·정보 카드 자동 트리거 빈도와 정확도, 장시간 로컬 LLM 상주 시 RAM·발열
- 안경 HUD 실기기에서 정보 카드 렌더링(시뮬레이터 Canvas 기준으로만 확인)

## 서드파티 구성 요소

- `web-plugin/vendor/gm-plugin-web-sdk.esm.js`와 페어링 대상 `web_bridge.gmp`는 MemoMind Open Platform Terms(`https://open-platform.memo-mind.com/terms`) 적용 대상이다.
- `Qwen3-ASR 0.6B CoreML`과 토크나이저 파일은 이 저장소에 포함하지 않으며, 앱 최초 실행 시 HuggingFace(`aufklarer/Qwen3-ASR-CoreML`, `aufklarer/Qwen3-ASR-0.6B-MLX-4bit`)에서 정적 파일 24개를 다운로드한다. 각 업스트림 라이선스를 따른다.
- `SenseVoiceSmall INT8 CoreML` 파일도 이 저장소에 포함하지 않으며, 선택 시 HuggingFace(`FluidInference/sensevoice-small-coreml`)에서 정적 파일 9개를 다운로드한다. FunASR Model License 등 업스트림 조건을 따른다.
- 대화 지원용 `Gemma 4 E2B` Stateful 모델 가중치도 저장소에 포함하지 않으며, 앱에서 준비할 때 다운로드한다. 각 업스트림 라이선스를 따른다.
- 이 저장소에서 직접 작성한 소스코드와 문서의 이용 조건은 [LICENSE](LICENSE)(CC BY-NC 4.0)에 정리되어 있다.
