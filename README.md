# memomind_local_translator

MemoMind One 스마트 안경을 위한 온디바이스 다국어 음성 인식(`SenseVoiceSmall INT8`, `Apple STT`, `Qwen3-ASR 0.6B`) 및 오프라인 번역(`Apple Translation`) 로컬 서버와 MemoMind Web 플러그인 저장소다.

## 전체 구조

```text
안경 마이크 (Opus 16kHz)
  → MemoMind iOS 앱 (Web 플러그인 local-translator v0.2.0)
  → http://127.0.0.1:18649 (MemoASRLocalSpike)
  → STT 3종 선택 (SenseVoiceSmall INT8 / Apple STT / Qwen3-ASR 0.6B) + Apple Translation (오프라인 데몬)
  → GRAY_4 / LZ4 프레임
  → web_bridge.gmp (안경 HUD) + Dynamic Island / 잠금화면 Live Activity
```

## 저장소 구성

| 경로 | 설명 |
| --- | --- |
| `ios-server/` | iOS 로컬 서버 Xcode 프로젝트 (`MemoASRLocalSpike`, `MemoASRLocalSpikeWidget`, 외부 SwiftPM 의존성 0개) |
| `web-plugin/` | MemoMind PhoneSDK Bridge 2.0 Web 플러그인 소스 (`com.memolocal.translator` v0.2.0) |
| `dist/local-translator-0.2.0.mmpkg` | MemoMind Desktop Studio 바로 임포트용 빌드 패키지 (8개 파일, 31,315바이트) |
| `LICENSE` | 직접 작성한 소스코드·문서용 CC BY-NC 4.0 (비상업적 이용·공유 허용, 상업적 이용·재배포 금지) |

세부 문서는 [ios-server/README.md](ios-server/README.md)와 [web-plugin/README.md](web-plugin/README.md)에 있다.

## 음성 인식 엔진 3종 선택

| 엔진 | 구현 방식 | 특징 |
| --- | --- | --- |
| `sensevoice` | `SenseVoiceSmall INT8` CoreML (ANE+CPU) | 기본 선택, 비자기회귀 추론 (~235MB), 한·영·일·중·광둥어 자동 감지 |
| `apple` | iOS 26 `SpeechAnalyzer` / `SpeechTranscriber` | OS 시스템 데몬 실행 (앱 RAM 추가 점유 최소), 언어 지정 필요 |
| `qwen` | `Qwen3-ASR 0.6B` CoreML (ANE+CPU) | 다국어 10종+ 및 자동 언어 감지 |

## 실시간 통역 UX (v0.2.0)

- 적응형 에너지 VAD(`Accelerate` `vDSP_rmsqv`, 20ms 프레임, 300ms 프리롤)로 말끝 자동 분할
- `대화`(0.7초 무음 확정, 최대 12초) 및 `강의·회의`(1.2초 무음 확정, 최대 16초) 호흡 프리셋
- 발화 중 임시 자막 실시간 표시 및 확정 자막 제자리 교체 (확정 대기·완료 구간에 대한 구식 임시 자막 번역 스킵)
- 무음 대기 중 마지막 확정 자막을 안경 HUD에 유지
- `내 답변 전환` 버튼 및 안경 버튼 길게 누르기(대기 중)로 언어 방향 즉시 반전
- 구버전 서버(`POST /stream/start`가 `404` 반환) 감지 시 기존 5초 자동 전송 모드로 자동 폴백

## 빠른 시작

### 1. iOS 로컬 서버 빌드

1. `ios-server/MemoASRLocalSpike.xcodeproj`를 Xcode에서 열기
2. `MemoASRLocalSpike`, `MemoASRLocalSpikeWidget` 두 타깃의 `Signing & Capabilities`에서 본인 Apple Development Team 선택 (필요 시 Bundle Identifier 변경)
3. iOS 실기기에 빌드 후 실행 (백그라운드 헤드리스 오프라인 번역 및 `Apple STT`는 iOS 26.0 이상 필요)
4. 앱 내에서 위치 권한 `항상 허용` 부여 → Apple 번역팩 다운로드 → 엔진(`SenseVoice` / `Apple STT` / `Qwen3`) 준비 → `Live Activity 시작` → `GPS 시작`

### 2. MemoMind Desktop Studio 임포트

1. MemoMind Desktop Studio 실행 후 상단 `Import package`로 `dist/local-translator-0.2.0.mmpkg` 선택
2. 페어링용 안경 플러그인은 MemoMind Open Platform SDK의 `GlassSDK/build-host/.build/web_bridge/web_bridge.gmp` 선택
3. 기기 페어링 및 QR 설치 진행

## 백그라운드 실측 결과

### 3종 STT + Apple 오프라인 번역 (`2nd warm`)

| 언어쌍 | `SenseVoiceSmall INT8` (`Auto`) | `Apple STT` (언어 지정) | `Qwen3-ASR 0.6B` (`Auto`) |
| --- | ---: | ---: | ---: |
| EN → KO (4.12s) | 1,007ms *(390 · 10.6x + 617)* | 1,442ms *(211 · 19.6x + 1,231)* | 1,830ms *(1,254 · 3.3x + 576)* |
| JA → KO (3.17s) | 770ms *(330 · 9.6x + 440)* | 1,091ms *(222 · 14.3x + 869)* | 1,631ms *(1,223 · 2.6x + 408)* |
| ZH → KO (3.84s) | 976ms *(371 · 10.3x + 605)* | 1,470ms *(286 · 13.4x + 1,184)* | 1,436ms *(845 · 4.5x + 591)* |
| KO → EN (3.60s) | 819ms *(357 · 10.1x + 462)* | 1,435ms *(172 · 20.9x + 1,263)* | 1,858ms *(1,347 · 2.7x + 511)* |
| 여유 RAM / 발열 | ~2,320 MB / `nominal` | 3,323 MB / `nominal` | ~2,230 MB / `nominal` |

괄호 안 수치는 `ASR 소요 시간 · RTFx + Apple 번역 소요 시간`이다.

※ iPhone 16 Pro · Xcode 디버거 미연결 · `appState: background` · `bgLocationActive: true` · Tailscale 경유 · 16kHz 모노 WAV · Apple 오프라인 번역팩 10종

관찰 내용은 다음과 같다.

- 백그라운드 총합 지연은 `SenseVoiceSmall INT8`이 가장 짧다. 4개국어 자동 감지가 모두 정확했고, 한국어 원문에 SentencePiece 띄어쓰기 잔여가 있으나 번역 결과는 정상이다.
- `Apple STT`는 ASR 단독 속도(`172~286ms`, `13~21x`)와 앱 메모리 절감(`3,323 MB` 여유)에서 유리하다. 다만 백그라운드 실행 시 직후 `Apple 번역`이 평소 대비 약 2배(`869~1,263ms`)로 늘어나는 현상이 관찰됐으며, 시스템 데몬 리소스 경합 가능성이 있다.
- `Qwen3-ASR 0.6B`는 `1.44~1.86초`이나 10개국어 이상 자동 감지와 원문 띄어쓰기 품질이 가장 안정적이다.

### 실시간 VAD 스트리밍 (`SenseVoiceSmall INT8`, `conversation` 프로필)

| 구간 | 이벤트 | ASR + 번역 | 합계 | 말끝→확정 |
| --- | --- | ---: | ---: | ---: |
| `seg=1` (EN → KO) | `INTERIM` | 250ms + 360ms | 610ms | — |
| `seg=1` (EN → KO) | `FINAL` | 317ms + 603ms | 920ms | 1,023ms |
| `seg=2` (JA → KO) | `INTERIM` | 249ms + 394ms | 643ms | — |
| `seg=2` (JA → KO) | `FINAL` | 292ms + 481ms | 773ms | 804ms |

※ `en.wav`(4.12s) + 무음 1.2s + `ja.wav`(3.17s) + 무음 1.2s = 총 9.69초 (200ms PCM16 청크 49개) · 전체 완료 10.00초 · `appState: background` · `bgLocationActive: true`

동일 조건 `Qwen3-ASR 0.6B` 경합 개선 후 포그라운드 기준 말끝→확정은 `seg=1` `2,220ms`, `seg=2` `2,363ms`였다.

### 백그라운드 GPS Keep-Alive 대조 관찰

| 조건 | 응답 결과 | 해석 |
| --- | --- | --- |
| Xcode 디버거 연결 + GPS OFF | `HTTP 200` | 디버거 연결 중 iOS 백그라운드 중단 비활성화 착시 |
| 디버거 해제 + GPS OFF (1분 이상 대기) | `Connection refused` (`HTTP 000`) | 프로세스·소켓 동결 확인 |
| 디버거 해제 + GPS OFF (직후 유예시간 내) | 첫 `/health`만 `HTTP 200`, 이후 `Connection reset by peer` 및 6초 타임아웃 | 유예시간 종료 시점 동결 확인 |
| 디버거 해제 + GPS ON (8분 연속 유지) | `HTTP 200` 및 백그라운드 3종 엔진 핫스왑·추론 성공 | `uptime 489초`, 발열 `nominal` |

## 제약 사항 및 미검증 항목

### 확인된 제약

- iOS 백그라운드에서 Metal GPU 실행 불가 (`BackgroundExecutionNotPermitted`)
- 디버거를 해제한 실기기에서 GPS OFF 상태면 약 30초 유예시간 후 프로세스 동결
- Apple 오프라인 번역팩 다운로드는 포그라운드에서 사전 수행 필요
- `Apple STT`는 자동 언어 감지를 지원하지 않아 입력 언어 지정 필요

### 미검증 항목

- MemoMind iOS 앱 WebView에서 `http://127.0.0.1:18649` 접근 가능 여부 (ATS 및 로컬 네트워크 권한)
- 실물 안경 마이크 `GMOP` Opus 디코딩 안정성 및 인식 품질
- 실물 안경 HUD 가독성 및 프레임 갱신 지연
- Desktop Studio 워크스페이스 자동 탐색·매칭 및 QR 설치 E2E

## 라이선스 및 서드파티 고지

- 이 저장소에서 직접 작성한 소스코드와 문서는 [CC BY-NC 4.0](LICENSE)을 따른다. 출처를 표시하면 비상업적 목적으로 사용·수정·공유할 수 있으며, 상업적 이용 및 상업적 재배포는 허용하지 않는다.
- `web-plugin/vendor/gm-plugin-web-sdk.esm.js`와 페어링 대상 `web_bridge.gmp`는 MemoMind Open Platform Terms(`https://open-platform.memo-mind.com/terms`) 적용 대상이다.
- `Qwen3-ASR 0.6B CoreML`과 토크나이저 파일은 이 저장소에 포함하지 않으며, 앱 최초 실행 시 HuggingFace(`aufklarer/Qwen3-ASR-CoreML`, `aufklarer/Qwen3-ASR-0.6B-MLX-4bit`)에서 정적 파일 24개를 다운로드한다. 각 업스트림 라이선스를 따른다.
- `SenseVoiceSmall INT8 CoreML` 파일도 이 저장소에 포함하지 않으며, 선택 시 HuggingFace(`FluidInference/sensevoice-small-coreml`)에서 정적 파일 9개를 다운로드한다. FunASR Model License 등 업스트림 조건을 따른다.
