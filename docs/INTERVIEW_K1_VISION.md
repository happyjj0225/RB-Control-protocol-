# K1 비전 AI 면접 예상 질문 & 답변

> 신스타프리젠츠 면접 대비 자료
> K1 튀김 조리 로봇 제어 태블릿 — 비전 AI(오버쿡 판별) 관련
> 작성일: 2026-04-10

---

## 목차

1. [프로젝트 개요](#1-프로젝트-개요)
2. [비전 AI 핵심 질문](#2-비전-ai-핵심-질문)
3. [아키텍처 / 시스템 통합](#3-아키텍처--시스템-통합)
4. [심화·트러블슈팅](#4-심화트러블슈팅)
5. [마무리 어필 포인트](#5-마무리-어필-포인트)
6. [기술 스택 요약](#6-기술-스택-요약)

---

## 1. 프로젝트 개요

### Q1. K1 프로젝트는 어떤 시스템인가요? 본인의 역할은?

교촌치킨 매장의 튀김 조리 로봇을 제어하는 산업용 태블릿 앱입니다.
Galaxy Tab S9 (2560x1600 landscape) 기반 Flutter 앱으로, 로봇팔과 TCP로 통신하며 6개 바스켓의 조리 상태를 실시간 관리합니다.

**담당 영역**
- Flutter 앱 전체 아키텍처 설계/구현
- 로봇 TCP 통신 프로토콜 (29999 명령, 30004 피드백 1440바이트 바이너리 파싱, 6601 PC 서버)
- 명령어 큐 + 우선순위 + 재전송 로직
- **오버쿡 판별 비전 AI 파이프라인** (YOLOv8 학습·배포·추론·후처리)
- Android MediaProjection 기반 화면 캡처 네이티브 플러그인

---

### Q2. 왜 Flutter를 선택했나요?

개발 중에는 Windows에서 로봇 시뮬레이터로 테스트하고, 배포는 Android 태블릿으로 해야 했습니다.
Flutter는 단일 코드베이스로 두 플랫폼을 모두 지원하면서도 `dart:io`로 raw TCP 소켓을 다룰 수 있어서 선택했습니다.
실제로 Windows/Android 동일 UI·동일 로직으로 운영 중입니다.

---

## 2. 비전 AI 핵심 질문

### Q3. 오버쿡 판별은 어떻게 구현했나요?

**YOLOv8 커스텀 모델**을 학습시켜 3클래스 분류 + 객체 검출을 수행합니다.

| 항목 | 값 |
|---|---|
| 입력 해상도 | 640 x 640 |
| 클래스 | `normal` / `warning` / `overcook` |
| 출력 shape | `[1, 7, 8400]` (cx, cy, w, h, 3 class prob) |
| Confidence threshold | 0.5 |
| IoU threshold (NMS) | 0.4 |

매장에서 수집한 치킨 이미지를 라벨링해서 학습했고, NMS로 중복 박스를 제거합니다.

---

### Q4. Windows와 Android 추론 엔진을 어떻게 분리했나요?

**플랫폼별 듀얼 런타임** 구조입니다.

| 플랫폼 | 엔진 | 패키지 | 입력 레이아웃 |
|---|---|---|---|
| Windows/데스크톱 | ONNX Runtime | `onnxruntime` | BCHW `[1, 3, 640, 640]` Float32 |
| Android | TFLite | `tflite_flutter` | BHWC `[1, 640, 640, 3]` Float32 |

```dart
if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
  return await _initializeOnnx();
} else {
  return await _initializeTfLite();
}
```

- 동일한 `Detection` 모델로 결과를 정규화해서 UI는 엔진을 모르게 설계
- ONNX는 Windows 한글 경로 인코딩 이슈 회피를 위해 `OrtSession.fromBuffer`로 바이트 로드
- 추론 후 `inputTensor.release()`, output 텐서 명시적 해제로 네이티브 메모리 릭 방지

---

### Q5. 카메라 입력은 어떻게 받나요?

조리기 상단 IP 카메라 영상을 태블릿이 이미 표시하고 있었기 때문에, **Android MediaProjection API**로 화면을 직접 캡처했습니다.

**파이프라인**
1. `MediaProjectionManager` 권한 획득
2. `VirtualDisplay` + `ImageReader`로 프레임 획득 (Kotlin)
3. Bitmap → JPEG → Base64 인코딩
4. `EventChannel`로 Flutter에 스트림 전달
5. Flutter에서 `Uint8List` → `VisionAiService.analyzeImage()`

**장점**
- 카메라 SDK 추가 의존성 불필요
- 기존 영상 파이프라인을 그대로 활용 → 안정적
- 전경 서비스 + 알림으로 백그라운드 캡처 안정화

구현 위치: [ScreenCapturePlugin.kt](../android/app/src/main/kotlin/com/kyochon/k1_tablet_v2/ScreenCapturePlugin.kt)

---

### Q6. YOLO 바운딩 박스가 부정확한 경우는 어떻게 처리했나요?

**가장 어려웠던 실전 이슈**였습니다.

**문제**: 학습 데이터가 소량이다 보니 YOLO가 **전체 이미지를 감싸는 박스**를 리턴하는 경우가 많았음

**해결: 색상 기반 Fallback 파이프라인**

1. **그리드 샘플링**: 이미지를 40x40 그리드로 분할, 각 셀에서 3x3 픽셀 샘플링
2. **치킨 색상 판별** (`_isChickenColor`):
   - RGB → HSV 채도 계산
   - 갈색/금색/주황 영역 판별 (채도 ≥ 0.15, R > G > B)
   - 회색(메탈 프라이어)·파란색·너무 밝음/어두움 제외
3. **Connected Component Labeling (BFS)**: 치킨 영역 클러스터링 → 바운딩 박스 추출
4. **필터링**:
   - 이미지의 90% 초과 박스 제외
   - 컴포넌트 크기 < 전체 그리드의 3% 제외 (노이즈)
   - 가장자리 1셀 마진 강제 제외 (프레임 오인식 방지)
5. **최대 5개 박스** 반환

**하이브리드 전략**
- **분류(class)** 는 YOLO 신뢰 → 모델이 잘하는 것
- **위치(bbox)** 는 색상 분석 결과에 YOLO 클래스를 입혀서 그림
- 색상 분석 실패 시에만 YOLO 박스(85% 미만) 사용

**의미**: 모델 재학습 없이 **후처리 엔지니어링만으로 UX 품질 개선**

구현 위치: [lib/services/vision_ai_service.dart:350-521](../lib/services/vision_ai_service.dart#L350-L521)

---

### Q7. 추론 성능은 어떻게 최적화했나요?

| 최적화 | 내용 |
|---|---|
| ONNX 멀티스레드 | `setIntraOpNumThreads(4)` |
| 그래프 최적화 | `GraphOptimizationLevel.ortEnableAll` |
| 모델 핫 업데이트 | 매 실행마다 assets → appDocDir 복사 |
| 메모리 관리 | 입출력 텐서 명시적 `release()` |
| 색상 분석 복잡도 | 40x40 그리드 + 3x3 샘플링 = O(14,400) |
| UI 블로킹 방지 | 추론은 `async` 비동기 처리 |
| **호출 빈도 제어** | 조리 타이머 **80% 이후에만** 추론 트리거 |

**트리거 전략**의 근거: 80% 전에는 의미 있는 오버쿡이 발생하지 않음 → 전체 조리 시간 중 약 20%만 AI가 구동 → 발열/배터리 이슈 회피

---

### Q8. 오탐을 줄이기 위해 어떤 장치를 두었나요?

1. **채도 필터**: 회색(메탈 프라이어), 파란색 계열 컷
2. **밝기 필터**: RGB < 40 (그림자) / RGB > 240 (조명 반사) 제외
3. **최소 크기 필터**: 전체 그리드의 3% 미만 컴포넌트는 노이즈로 판정
4. **가장자리 마진**: 그리드 1셀 테두리는 무조건 제외
5. **NMS**: IoU 0.4로 중복 박스 제거
6. **면적 상한**: 이미지의 85~90% 초과 박스 제외

---

## 3. 아키텍처 / 시스템 통합

### Q9. 비전 결과를 로봇 제어와 어떻게 연동했나요?

**흐름**
```
VisionAiService.analyzeImage()
  → OvercookAnalysisResult (status: overcook)
  → TcpService 명령 큐에 E_OUTPUT(우선순위 0) 추가
  → 로봇팔이 최우선으로 해당 바스켓 꺼냄
  → StreamController broadcast로 UI 상태 전파
  → setState + copyWith 불변 패턴으로 리빌드
```

**명령 우선순위**

| 우선순위 | 명령 | 의미 |
|---|---|---|
| 0 | E_OUTPUT | 긴급 꺼내기 (오버쿡) |
| 1 | OUTPUT | 일반 꺼내기 |
| 2 | INPUT | 투입 |
| 3 | SHAPING | 정형 |
| 4 | MOVE | 이동 |
| 5 | SHAKE / CLEAN | 흔들기 / 청소 |

오버쿡은 **최우선 꺼내기**로 처리되어 다른 작업을 앞지릅니다.

---

### Q10. 학습 데이터는 어떻게 수집·관리했나요?

- **수집**: 매장 운영 중 캡처한 프레임을 타임스탬프와 함께 저장
- **라벨링**: normal / warning / overcook 3단계 수동 라벨링
- **편향 제거**: 조명 조건(주간/야간), 조리 단계(초벌/본조리), 치킨 부위별 분포 조절
- **재학습 파이프라인**: 데이터 추가 → 학습 → ONNX/TFLite 동시 export → `assets/models/` 교체 → 앱 재빌드만으로 배포

---

## 4. 심화·트러블슈팅

### Q11. 가장 어려웠던 문제는?

**문제**: 초기 YOLO 모델이 소량 데이터로 학습되어 박스가 전체 이미지를 감싸버림

**재정의**: "분류는 모델이 잘하지만 위치는 못 잡는다"

**해결**: 모델 재학습 대신 **색상 기반 CCL 후처리** 추가
- 분류는 YOLO, 위치는 색상 분석 → 하이브리드 결합
- 라벨링 비용 없이 UX 품질 회복

**배운 점**: 모델에 과투자하지 않고 **문제를 올바르게 재정의**하는 것이 더 큰 레버리지를 줄 수 있다.

---

### Q12. 왜 OpenCV 대신 직접 구현했나요?

| 고려 | OpenCV | 직접 구현 |
|---|---|---|
| Android 빌드 복잡도 | 네이티브 바인딩 필요 | 없음 |
| Windows 빌드 | 별도 세팅 필요 | 없음 |
| APK 크기 | 크게 증가 | +0 |
| 필요 기능 | 전체의 1% 미만만 사용 | 필요한 것만 |
| 유지보수 | 외부 의존 | 100줄 내 직접 관리 |

필요한 기능이 **그리드 샘플링 + BFS 컴포넌트 라벨링**뿐이어서, `package:image`만으로 100줄 수준에 직접 구현했습니다. 의존성 최소화가 유지보수에 유리했습니다.

---

### Q13. 실시간성을 위한 트레이드오프는?

**선택**: 매 프레임 추론 대신 **조건부 추론**

**근거**
- 조리 타이머 80% 전에는 오버쿡이 사실상 발생하지 않음
- 매 프레임 돌리면 태블릿 발열, 배터리 소모, UI 프레임 드랍

**구현**
- 80% 도달 시점부터 비전 추론 활성화
- UI에는 `진한 주황 #E65100`으로 "경고" 시각화
- 운영자가 AI 판단 전에도 시각적으로 인지 가능

---

## 5. 마무리 어필 포인트

### 풀스택 커버리지
- **Flutter UI** (Dart)
- **TCP 바이너리 프로토콜** (1440 바이트 피드백 파싱, 명령 큐·재전송)
- **Kotlin 네이티브 플러그인** (MediaProjection, EventChannel)
- **ML 파이프라인** (YOLO 학습 → ONNX/TFLite 배포 → 추론 → 후처리)

### 제약 조건 하의 엔지니어링
- **환경 제약**: 매장 조명 변화, 소량 학습 데이터
- **안정성**: 산업용 명령 우선순위·재전송 큐
- **크로스 플랫폼**: Windows 개발 ↔ Android 운영 동일 코드

### 실용주의 의사결정
- 모델 재학습 대신 후처리로 UX 회복
- OpenCV 없이 100줄 직접 구현
- Hot-swappable 모델 배포 구조
- 카메라 SDK 대신 MediaProjection으로 파이프라인 단순화

---

## 6. 기술 스택 요약

### Frontend / App
- **Flutter** (Dart), **IndexedStack** 네비게이션
- **StreamController** broadcast 기반 상태 전파
- **copyWith 불변 패턴**으로 `BasketState` 관리
- Provider/Riverpod 없이 `setState` + Stream

### 통신
- `dart:io` raw TCP 소켓
- 29999: 로봇 명령
- 30004: 로봇 피드백 (1440 bytes 바이너리)
- 6601: PC 서버
- 우선순위 큐 + 재전송 타이머
- HTTP 중계 서버 + 10초 하트비트

### 비전 AI
- **YOLOv8** 커스텀 학습 (3-class)
- **ONNX Runtime** (Windows)
- **TFLite** (Android)
- `package:image` (이미지 디코딩·리사이즈)
- 자체 구현: CCL(BFS), NMS, 색상 기반 영역 검출

### Android 네이티브
- **Kotlin** FlutterPlugin
- **MediaProjection** + VirtualDisplay + ImageReader
- MethodChannel / EventChannel

### 배포
- `flutter build apk --release --target-platform android-arm64`
- Firebase App Distribution (진행 중)

---

**작성**: Hyunsu Kim
**프로젝트**: KYOCHON K1 Tablet v2
**레포지토리**: `c:\Workspace\KYOCHON_K1_TABLET`
