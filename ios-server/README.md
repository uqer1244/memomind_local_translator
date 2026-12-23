# MemoASRLocalSpike

MemoMind One 스마트 안경용 온디바이스 다국어 음성 인식(ASR) 및 오프라인 번역 로컬 서버다. iPhone 16 Pro 백그라운드에서 CoreML ANE 추론, Apple 내장 오프라인 번역, 로컬 HTTP 서버, Dynamic Island 및 잠금화면 Live Activity를 함께 동작시키는 검증용 앱이다.

연동 Web 플러그인 문서는 [web-plugin README](../web-plugin/README.md)에 있다.

## 전체 구조

```text
안경 마이크 (Opus 16kHz)
  → MemoMind iOS 앱 (Web 플러그인 local-translator)
  → http://127.0.0.1:18649 (MemoASRLocalSpike)
  → Qwen3-ASR 0.6B CoreML (ANE + CPU) + Apple Translation (오프라인 데몬)
  → GRAY_4 / LZ4 프레임
  → web_bridge.gmp (안경 HUD) + Dynamic Island / 잠금화면 Live Activity
```

## 핵심 구현 및 선택 근거

- 외부 SwiftPM 의존성 0개 구성 (`CoreML`, `Accelerate`, `AVFoundation`, `Translation`, `NaturalLanguage`, `CoreLocation`, `Network`, `ActivityKit`, `WidgetKit`, `SwiftUI`)
- Xcode 27.2의 SwiftPM 태그 해석 오류로 외부 패키지 의존을 제거하고 Mel 추출, BPE 토크나이저, CoreML `MLState` 추론을 직접 구현
- MLX와 Metal GPU 명령은 iOS 백그라운드에서 실행되지 않아(`BackgroundExecutionNotPermitted`) `encoder`, `decoder_part1`, `decoder_part2`는 `.cpuAndNeuralEngine`, `embedding`은 `.cpuOnly`로 고정
- 오프라인 번역은 iOS 26 이상 `TranslationSession(installedSource:target:)`으로 시스템 데몬에서 처리해 앱 RAM 추가 점유 없이 실행
- 모니터링 대상 언어쌍 10종 (`en`, `ja`, `zh-Hans`, `es`, `fr`, `de`, `it`, `pt`, `ru`, `ar` → `ko`)
- 입력 오디오 포맷: WAV(`RIFF`), PCM16 LE, `GMOP` 프레이밍 16kHz 모노 Opus(`"GMOP"` 4바이트 매직 + `[u16be 길이 + 패킷]` 반복)
- `GMOP` Opus 디코딩은 외부 C 라이브러리 없이 CoreAudio `AVAudioConverter(kAudioFormatOpus)`로 처리
- Dynamic Island와 잠금화면 Live Activity는 Apple HIG 기준 concentric 패딩, `.keylineTint`, 라이트/다크 및 AOD(`isLuminanceReduced`) 모드를 적용
- 상태 표기 흐름: `로딩전` → `로딩중` → `대기중` → `녹음중` / `처리중` → `처리완료 · 대기중` / `오류`
- 잠금화면 카드에 최근 번역 결과 최대 3건 표시

## 실측 결과

### 백그라운드 추론 및 번역

| 언어쌍 | 음성 길이 | ASR 소요 시간 | RTFx | Apple 번역 소요 시간 | 비고 |
| --- | --- | --- | --- | --- | --- |
| EN → KO | 4.12s | ~1.4s | 2.9x | warm ~592ms | cold ~2.9s |
| JA → KO | 3.17s | ~1.3s | 2.4x | ~467–510ms | warm 반복 |
| ZH → KO | 3.84s | ~880ms | 4.3x | ~653–669ms | warm 반복 |
| KO → EN | 3.60s | ~1.33s | 2.7x | ~1,014ms | 초기 cold |

백그라운드 측정 중 여유 RAM은 약 `2,236–2,251 MB`를 유지했고 발열 상태는 `nominal`이었다. 크래시는 발생하지 않았다.

※ iPhone 16 Pro · `appState: background` · Tailscale 경유 HTTP 요청 · 16kHz 모노 WAV · Qwen3-ASR 0.6B CoreML (ANE + CPU) · Apple 오프라인 번역팩 10종 설치 상태

### 백그라운드 GPS Keep-Alive 대조 관찰

| 조건 | 응답 결과 | 해석 |
| --- | --- | --- |
| Xcode 디버거 연결 + GPS OFF | `HTTP 200` | 디버거 연결 중 iOS가 백그라운드 중단을 비활성화하는 착시 |
| 디버거 해제 + GPS OFF (1분 이상 대기) | `Connection refused` (`HTTP 000`) | 프로세스와 소켓 동결 확인 |
| 디버거 해제 + GPS OFF (직후 유예시간 내) | 첫 `/health`만 `HTTP 200`, 0.5초 뒤 `/transcribe`는 `Connection reset by peer`, 직후 `/health`는 6초 타임아웃 | 백그라운드 유예시간 종료 시점에 프로세스 동결 확인 |
| 디버거 해제 + GPS ON (1분 이상 대기) | 추가 검증 필요 | 미완료 |

## HTTP API

기본 포트는 `18649`이며 CORS(`Access-Control-Allow-Origin: *`)를 허용한다.

| 메서드 및 경로 | 설명 |
| --- | --- |
| `GET /health` | 서버·앱 상태, GPS 활성 여부, 모델 상태, 여유 RAM, 발열, 로컬 IP, 설치된 번역팩 목록 반환 |
| `POST /status?phase=...&label=...` | 외부 플러그인에서 Dynamic Island 상태 동기화 (`recording`, `processing`, `loading`, `ready`, `error`) |
| `POST /transcribe?lang=...&target=...` | WAV / PCM16 / `GMOP` Opus 바이너리 수신 후 ASR 및 선택적 번역 실행 |
| `POST /benchmark?lang=...&target=...` | 앱에 저장된 샘플 오디오로 ASR 및 번역 벤치마크 실행 |
| `POST /translate` | JSON(`text`, `source`, `target`) 또는 원문 텍스트 단독 오프라인 번역 실행 |

## 빌드 및 실행

### 요구 환경

- macOS 및 Xcode 26/27 이상
- iOS 18.0 이상 실기기 (백그라운드 헤드리스 오프라인 번역은 iOS 26.0 이상 필요)
- 최초 1회 모델 다운로드용 인터넷 연결 (HuggingFace `aufklarer/Qwen3-ASR-CoreML` 및 `aufklarer/Qwen3-ASR-0.6B-MLX-4bit`의 정적 파일 24개)

다운로드된 모델과 토크나이저 파일은 앱 컨테이너의 `Application Support/MemoASRLocalSpike/qwen3-asr-coreml/`에 저장된다.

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

### 앱 실행 순서

1. 위치 권한 `항상 허용` 부여
2. 앱 내 번역 섹션에서 사용할 Apple 오프라인 번역팩 다운로드
3. `모델 로드` 실행
4. `Live Activity 시작` 실행
5. 백그라운드 유지가 필요하면 `GPS 시작` 실행

### curl 확인 예시

```bash
curl http://<IPHONE_IP>:18649/health

curl -X POST "http://<IPHONE_IP>:18649/transcribe?target=ko" \
  -H "Content-Type: audio/wav" \
  --data-binary @sample.wav
```

## 디렉터리 구조

### `MemoASRLocalSpike/`

| 파일 | 역할 |
| --- | --- |
| `MemoASRLocalSpikeApp.swift` | 앱 진입점 |
| `ContentView.swift` | 상태 뷰모델(`SpikeViewModel`) 및 제어 UI |
| `LocalHTTPServer.swift` | `NWListener` 기반 `:18649` HTTP 서버 및 라우팅 |
| `ASREngine.swift` | ASR 액터, WAV/PCM16/`GMOP` Opus 디코딩 |
| `Qwen3CoreMLRunner.swift` | 정적 모델 24개 다운로드 및 CoreML `MLState` 추론 |
| `Qwen3MelExtractor.swift` | `Accelerate` 기반 128-bin Slaney log-mel 추출 |
| `Qwen3Tokenizer.swift` | `Foundation` 기반 GPT-2 바이트 레벨 BPE 토크나이저 |
| `AppleTranslationService.swift` | `Translation.framework` 오프라인 번역 및 언어 감지 |
| `BackgroundKeepAlive.swift` | `CLLocationManager` 3km 저전력 백그라운드 유지 및 heartbeat 타이머 |
| `LiveActivityAttributes.swift` | Live Activity 상태 모델 및 최근 자막 구조체 |
| `LiveActivityManager.swift` | ActivityKit 시작·갱신·종료 및 스로틀링 |
| `AudioRecorderHelper.swift` | 벤치마크용 테스트 음성 녹음 보조 |
| `NetworkUtils.swift` | 로컬 IPv4, 여유 메모리, 발열, 앱 상태 조회 |
| `Info.plist` | 백그라운드 위치, Live Activity, 로컬 네트워크 권한 설정 |

### `MemoASRLocalSpikeWidget/`

| 파일 | 역할 |
| --- | --- |
| `MemoASRLocalSpikeWidgetBundle.swift` | 위젯 번들 등록 |
| `MemoASRLiveActivity.swift` | Dynamic Island 및 잠금화면 Live Activity UI |
| `Info.plist` | 위젯 확장 설정 |

## 제약 사항 및 미검증 항목

### 확인된 제약

- iOS 백그라운드에서 Metal GPU 실행 불가 (`BackgroundExecutionNotPermitted`)
- 디버거를 해제한 실기기에서 GPS OFF 상태면 약 30초 유예시간 후 프로세스 동결
- Apple 오프라인 번역팩 다운로드는 포그라운드 화면에서 사전 수행 필요
- 현재 언어쌍 모니터링 UI는 `en/ja/zh-Hans/es/fr/de/it/pt/ru/ar → ko` 10쌍 기준

### 미검증 항목

- 디버거 해제 + GPS ON 상태의 장기 백그라운드 생존 여부
- MemoMind iOS 앱 WebView에서 `http://127.0.0.1:18649` 접근 가능 여부 (ATS 및 로컬 네트워크 권한)
- 실물 안경 마이크 `GMOP` Opus 입력의 디코딩 안정성 및 인식 품질
- 실물 안경 HUD 가독성과 프레임 갱신 지연

## 다음 단계

- 디버거 해제 + GPS ON 조건에서 1분 이상 백그라운드 생존 및 `/transcribe` 대조 테스트
- Desktop Studio를 통한 `local-translator-0.1.0.mmpkg` + `web_bridge.gmp` 실기기 설치 및 E2E 검증
- `Qwen3CoreMLRunner`, `AppleTranslationService`, `LocalHTTPServer`를 공유하는 macOS 타깃 추가 (`Qwen3-ASR 1.7B` 검토 포함)
