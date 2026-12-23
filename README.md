# memomind_local_translator

MemoMind One 스마트 안경을 위한 온디바이스 다국어 음성 인식(`Qwen3-ASR 0.6B CoreML`) 및 오프라인 번역(`Apple Translation`) 로컬 서버와 MemoMind Web 플러그인 저장소다.

## 전체 구조

```text
안경 마이크 (Opus 16kHz)
  → MemoMind iOS 앱 (Web 플러그인 local-translator)
  → http://127.0.0.1:18649 (MemoASRLocalSpike)
  → Qwen3-ASR 0.6B CoreML (ANE + CPU) + Apple Translation (오프라인 데몬)
  → GRAY_4 / LZ4 프레임
  → web_bridge.gmp (안경 HUD) + Dynamic Island / 잠금화면 Live Activity
```

## 저장소 구성

| 경로 | 설명 |
| --- | --- |
| `ios-server/` | iOS 로컬 서버 Xcode 프로젝트 (`MemoASRLocalSpike`, `MemoASRLocalSpikeWidget`, 외부 SwiftPM 의존성 0개) |
| `web-plugin/` | MemoMind PhoneSDK Bridge 2.0 Web 플러그인 소스 (`com.memolocal.translator` v0.1.0) |
| `dist/local-translator-0.1.0.mmpkg` | MemoMind Desktop Studio 바로 임포트용 빌드 패키지 (7개 파일, 25,619바이트) |

세부 문서는 [ios-server/README.md](ios-server/README.md)와 [web-plugin/README.md](web-plugin/README.md)에 있다.

## 빠른 시작

### 1. iOS 로컬 서버 빌드

1. `ios-server/MemoASRLocalSpike.xcodeproj`를 Xcode에서 열기
2. `MemoASRLocalSpike`, `MemoASRLocalSpikeWidget` 두 타깃의 `Signing & Capabilities`에서 본인 Apple Development Team 선택 (필요 시 Bundle Identifier 변경)
3. iOS 실기기에 빌드 후 실행 (백그라운드 헤드리스 오프라인 번역은 iOS 26.0 이상 필요)
4. 앱 내에서 위치 권한 `항상 허용` 부여 → Apple 번역팩 다운로드 → `모델 로드` → `Live Activity 시작` → `GPS 시작`

### 2. MemoMind Desktop Studio 임포트

1. MemoMind Desktop Studio 실행 후 상단 `Import package`로 `dist/local-translator-0.1.0.mmpkg` 선택
2. 페어링용 안경 플러그인은 MemoMind Open Platform SDK의 `GlassSDK/build-host/.build/web_bridge/web_bridge.gmp` 선택
3. 기기 페어링 및 QR 설치 진행

## 실측 요약

### 백그라운드 추론 및 번역

| 언어쌍 | 음성 길이 | ASR 소요 시간 | RTFx | Apple 번역 소요 시간 | 비고 |
| --- | --- | --- | --- | --- | --- |
| EN → KO | 4.12s | ~1.4s | 2.9x | warm ~592ms | cold ~2.9s |
| JA → KO | 3.17s | ~1.3s | 2.4x | ~467–510ms | warm 반복 |
| ZH → KO | 3.84s | ~880ms | 4.3x | ~653–669ms | warm 반복 |
| KO → EN | 3.60s | ~1.33s | 2.7x | ~1,014ms | 초기 cold |

※ iPhone 16 Pro · `appState: background` · Tailscale 경유 HTTP 요청 · 16kHz 모노 WAV · Qwen3-ASR 0.6B CoreML (ANE + CPU) · Apple 오프라인 번역팩 10종 설치 상태 · 여유 RAM ~2,236–2,251 MB · 발열 `nominal`

### 백그라운드 GPS Keep-Alive 대조 관찰

| 조건 | 응답 결과 | 해석 |
| --- | --- | --- |
| Xcode 디버거 연결 + GPS OFF | `HTTP 200` | 디버거 연결 중 iOS 백그라운드 중단 비활성화 착시 |
| 디버거 해제 + GPS OFF (1분 이상 대기) | `Connection refused` (`HTTP 000`) | 프로세스·소켓 동결 확인 |
| 디버거 해제 + GPS OFF (직후 유예시간 내) | 첫 `/health`만 `HTTP 200`, 이후 `Connection reset by peer` 및 6초 타임아웃 | 유예시간 종료 시점 동결 확인 |
| 디버거 해제 + GPS ON (1분 이상 대기) | 추가 검증 필요 | 미완료 |

## 제약 사항 및 미검증 항목

### 확인된 제약

- iOS 백그라운드에서 Metal GPU 실행 불가 (`BackgroundExecutionNotPermitted`)
- 디버거를 해제한 실기기에서 GPS OFF 상태면 약 30초 유예시간 후 프로세스 동결
- Apple 오프라인 번역팩 다운로드는 포그라운드에서 사전 수행 필요

### 미검증 항목

- 디버거 해제 + GPS ON 조건의 장기 백그라운드 생존 여부
- MemoMind iOS 앱 WebView에서 `http://127.0.0.1:18649` 접근 가능 여부 (ATS 및 로컬 네트워크 권한)
- 실물 안경 마이크 `GMOP` Opus 디코딩 안정성 및 인식 품질
- 실물 안경 HUD 가독성 및 프레임 갱신 지연
- Desktop Studio 워크스페이스 자동 탐색·매칭 및 QR 설치 E2E

## 외부 구성 요소 및 약관

- Qwen3-ASR 0.6B CoreML 및 토크나이저 파일은 이 저장소에 포함하지 않으며, 앱 최초 실행 시 HuggingFace(`aufklarer/Qwen3-ASR-CoreML`, `aufklarer/Qwen3-ASR-0.6B-MLX-4bit`)에서 정적 파일 24개를 다운로드한다.
- `web-plugin/vendor/gm-plugin-web-sdk.esm.js`와 페어링 대상 `web_bridge.gmp`는 MemoMind Open Platform Terms(`https://open-platform.memo-mind.com/terms`) 적용 대상이다.
