# K1 Tablet 프로젝트 면접 대비 문서

> **프로젝트**: KYOCHON K1 Tablet — 튀김 조리 로봇 제어 산업용 태블릿 앱
> **대상**: 신스타프리젠츠 면접
> **작성일**: 2026-04-10
> **개발자**: Hyunsu Kim

---

## 목차

1. [프로젝트 한 줄 요약](#1-프로젝트-한-줄-요약)
2. [시스템 구성도](#2-시스템-구성도)
3. [핵심 스펙](#3-핵심-스펙)
4. [예상 질문 & 답변](#4-예상-질문--답변)
   - [A. 프로젝트 전반](#a-프로젝트-전반)
   - [B. 아키텍처 / 상태관리](#b-아키텍처--상태관리)
   - [C. 로봇 통신 (TCP)](#c-로봇-통신-tcp)
   - [D. 비전 AI](#d-비전-ai)
   - [E. UI / UX](#e-ui--ux)
   - [F. 운영 / 배포](#f-운영--배포)
   - [G. 트러블슈팅](#g-트러블슈팅)
5. [기술 스택](#5-기술-스택)
6. [어필 포인트](#6-어필-포인트)

---

## 1. 프로젝트 한 줄 요약

**교촌치킨 매장의 튀김 조리 로봇을 제어하는 Flutter 태블릿 앱.**
Galaxy Tab S9 기반으로 6개 바스켓의 조리 사이클(투입→조리→흔들기→꺼내기)을 실시간 관리하고, 로봇팔과 TCP로 통신하며, YOLOv8 비전 AI로 오버쿡을 자동 판별합니다.

**규모**: Dart 코드 약 10,000 라인 (tcp_service 3,700 / home_page 4,700 / vision_ai 820 + α)

---

## 2. 시스템 구성도

```
┌─────────────────────────────────────────────────────────┐
│               Galaxy Tab S9 (K1 Tablet App)             │
│                                                          │
│  ┌──────────────┐   ┌──────────────┐   ┌─────────────┐ │
│  │  HomePage    │   │ Settings /   │   │   Error     │ │
│  │ (6 baskets)  │   │  Log / Stats │   │  Recovery   │ │
│  └──────┬───────┘   └──────────────┘   └─────────────┘ │
│         │                                                │
│  ┌──────▼────────────────────────────────────────────┐ │
│  │  TcpService (싱글톤)                               │ │
│  │  - 명령 큐 + 우선순위 + 재전송                     │ │
│  │  - StreamController broadcast (5개 스트림)         │ │
│  └──────┬─────────────────────┬────────────────┬────┘ │
│         │                     │                │       │
│  ┌──────▼──────┐   ┌─────────▼────┐   ┌───────▼─────┐ │
│  │ VisionAI    │   │ ConfigService│   │ BridgeSvc   │ │
│  │ (YOLOv8)    │   │ (JSON 설정)  │   │ (HTTP 중계) │ │
│  └──────┬──────┘   └──────────────┘   └───────┬─────┘ │
│         │                                      │       │
└─────────┼──────────────────────────────────────┼───────┘
          │                                      │
          │ MediaProjection                      │ HTTP
          │ (화면 캡처)                          │
          ▼                                      ▼
    [IP 카메라 영상]                    [중계 서버 9000]
                                                 │
┌────────────────────┐   TCP 29999/30004         │
│   Robot Arm (UR)   │◄──────────────┐           │
│  - 튀김 바스켓 6개 │                │           │
│  - 초벌 거치대     │           ┌────▼────┐      │
└────────────────────┘           │   PC    │◄────┘
                                 │ Server  │
                                 │  6601   │
                                 └─────────┘
```

---

## 3. 핵심 스펙

| 항목 | 내용 |
|---|---|
| 타겟 디바이스 | Galaxy Tab S9 (2560x1600, Landscape) |
| 플랫폼 | Android (운영) + Windows (개발/시뮬) |
| 프레임워크 | Flutter 3.x / Dart |
| 상태관리 | `setState` + `StreamController` broadcast (Provider/Riverpod 미사용) |
| 바스켓 수 | 6개 + 초벌 거치대 1개 |
| 로봇 통신 | TCP 29999 (명령), 30004 (피드백 1440 bytes) |
| 서버 통신 | TCP 6601 (PC 서버), HTTP 9000 (중계) |
| 비전 AI | YOLOv8 (normal / warning / overcook) |
| 추론 엔진 | ONNX Runtime (Windows), TFLite (Android) |
| 주요 의존성 | `audioplayers`, `fl_chart`, `sqflite`, `window_manager`, `onnxruntime`, `tflite_flutter` |

---

## 4. 예상 질문 & 답변

### A. 프로젝트 전반

#### Q1. K1 Tablet이 어떤 시스템인지 설명해주세요.

교촌치킨 매장의 **튀김 조리 로봇을 제어하는 산업용 태블릿 앱**입니다.

매장 직원이 메뉴 버튼을 누르면
1. 태블릿이 로봇에 TCP 명령을 보내고
2. 로봇이 치킨을 바스켓에 투입 → 초벌 거치 → 본조리 → 흔들기 → 꺼내기 사이클을 자동 수행하며
3. 태블릿은 6개 바스켓의 상태를 실시간 표시하고
4. 비전 AI가 조리 종료 시점에 오버쿡 여부를 판별해 운영자에게 경고합니다.

교촌에서 자체 개발한 교촌만의 조리 시스템으로, 매장 자동화 프로젝트의 핵심입니다.

#### Q2. 본인이 담당한 영역은?

**저는 Flutter 태블릿 앱의 전 영역을 혼자 설계·구현했습니다.**
- UI/UX 전체 (홈, 설정, 로그, 에러 복구, 생산 통계)
- 로봇 TCP 통신 프로토콜 (명령 큐, 1440 바이트 바이너리 피드백 파싱)
- 비전 AI 파이프라인 (YOLO 학습 → ONNX/TFLite 듀얼 배포 → 추론 → 후처리)
- Android 네이티브 플러그인 (MediaProjection 화면 캡처)
- 중계 서버 HTTP 통신, 오프라인 큐, 매장 데이터 집계

#### Q3. 왜 Flutter를 선택했나요?

3가지 이유입니다.

1. **크로스 플랫폼 요구**: 개발은 Windows에서 시뮬레이터로, 배포는 Android 태블릿으로. 한 코드베이스로 둘 다 커버 필요
2. **TCP 소켓 자유도**: `dart:io`로 raw TCP 소켓을 직접 다룰 수 있음. React Native는 네이티브 모듈을 거쳐야 함
3. **UI 생산성**: 산업용 앱이지만 UI 상태가 많고(바스켓 6개 × 조리 단계 × 타이머), 핫 리로드로 빠르게 반복 개선 가능

---

### B. 아키텍처 / 상태관리

#### Q4. 왜 Provider/Riverpod을 안 쓰고 setState + Stream을 썼나요?

**의도적인 선택**이었습니다.

- 상태를 가진 핵심 서비스가 `TcpService` 단 하나이고, 이미 싱글톤으로 관리됨
- `TcpService`가 5개 `StreamController` broadcast로 이벤트를 뿌리면, 위젯은 `StreamBuilder`나 `listen`으로 구독
- 중간에 Provider 계층을 넣어봐야 **한 번 더 감싸는 것 이상의 가치가 없음**
- 산업용 앱이라 외부 상태관리 라이브러리 버전 업에 묶이는 것도 부담

결과적으로 **의존성은 줄이고, 흐름은 더 명시적**이 됐습니다.

#### Q5. 바스켓 상태는 어떻게 모델링했나요?

**`BasketState` 불변 객체 + `copyWith` 패턴**입니다.

```dart
class BasketState {
  final bool isCooking;
  final bool isShaking;
  final bool isOutputting;
  final bool isMoving;
  final bool isWaiting;
  final bool isPreFrying;
  final String? menuName;
  final DateTime? cookStartTime;
  // ...

  BasketState copyWith({...}) => BasketState(...);
}
```

- 모든 상태 변경은 `copyWith`로 새 인스턴스 생성 → 예측 가능
- **busy 판정**은 조합으로 계산: `isOutputting || isShaking || isShaping || isMoving || isArrivingSoon || isWaiting`
- `isCooking`과 `isPreFrying`은 busy가 **아님** → 사용자가 메뉴 비우기 가능 (실제 비즈니스 요구)

#### Q6. 네비게이션은 어떻게 했나요?

**`IndexedStack`** 입니다.

- 0: HomePage (메인)
- 1: SettingsPage
- 3: ErrorRecoveryPage

`Navigator.push`로 쌓지 않고 `IndexedStack`으로 **모든 페이지를 메모리에 상주**시켰습니다. 이유는:
- 탭 전환 시 상태가 날아가면 안 됨 (조리 타이머가 돌고 있음)
- 매 이동마다 TCP 재구독하면 이벤트 누락 가능
- 산업용 앱이라 RAM보다 **응답성**이 중요

---

### C. 로봇 통신 (TCP)

#### Q7. 로봇과의 통신 프로토콜을 설명해주세요.

**3개의 TCP 포트**를 사용합니다.

| 포트 | 용도 | 방향 | 특징 |
|---|---|---|---|
| 29999 | 로봇 명령 | Tablet → Robot | 텍스트 기반 명령 |
| 30004 | 로봇 피드백 | Robot → Tablet | **1440 바이트 바이너리**, 주기적 |
| 6601 | PC 서버 | 양방향 | 명령/상태 중계 |

30004 포트는 UR(Universal Robots) 계열의 **RTDE 유사 포맷**으로 추정되며, 1440 바이트 패킷을 offset 기반으로 파싱합니다.

#### Q8. 명령어 큐는 어떻게 설계했나요?

**우선순위 큐 + 재전송 타이머** 구조입니다.

**우선순위 (낮을수록 우선)**
```
0: E_OUTPUT   (긴급 꺼내기 — 오버쿡)
1: OUTPUT     (일반 꺼내기)
2: INPUT      (투입)
3: SHAPING    (정형)
4: MOVE       (1번→N번 이동)
5: SHAKE / CLEAN
```

**핵심 규칙**
- 한 번에 하나의 명령만 실행 (`_isRunning` 플래그)
- 명령 실행 중 새 명령이 들어오면 큐에 삽입 정렬
- 로봇 응답 지연 시 재전송 타이머 가동
- `*_END` 응답이 와야만 `_isRunning = false` (절대 규칙)

#### Q9. MOTION_END와 END의 차이는?

이게 프로젝트에서 **가장 중요한 절대 규칙**입니다.

- `*_MOTION_END`: **물리적 동작만** 완료 (메뉴 전달, 상태 전환용)
- `*_END`: **명령 전체** 완료 (isRunning 해제)

예를 들어 MOVE 명령:
```
MOVE_START_N         → 큐에서 제거
MOVE_MOTION_START    → 1번 이동 중
MOVE_MOTION_END      → 메뉴 전달 + 1번 사용불가 (로봇팔 아직 복귀 중)
MOVE_END             → isRunning=false + 1번 사용불가 해제
```

**실수 시나리오**: MOTION_END에서 isRunning을 풀면 로봇팔이 아직 움직이는 중에 다음 명령이 나가버려 **충돌**. 실제로 초기에 겪은 버그입니다.

#### Q10. 1번 바스켓의 특수 규칙은 왜 있나요?

1번 바스켓은 **초벌 거치대 역할**을 겸합니다. 조리된 치킨을 2~6번 바스켓으로 옮겨 본조리를 이어가는 구조라서:

- 1번은 "사용불가" 설정 불가 (항상 초벌 경로로 사용됨)
- 메뉴 비우기만 허용 (수동으로 초벌을 제거한 경우)
- MOVE 명령 실행 중에는 1번 임시 사용불가
- 1번 사용불가 해제 시 대기 중이던 MOVE 명령 재평가 필수

이런 특수 케이스를 코드에 명시적으로 주석 + 가드로 박아뒀습니다.

---

### D. 비전 AI

#### Q11. 오버쿡 판별은 어떻게 구현했나요?

**YOLOv8 커스텀 모델 + 색상 기반 후처리** 하이브리드입니다.

1. **입력**: 640x640, IP 카메라 영상을 MediaProjection으로 캡처
2. **YOLO 분류**: `normal` / `warning` / `overcook` 3클래스, `[1, 7, 8400]` 출력
3. **색상 기반 영역 검출**: 40x40 그리드 샘플링 + HSV 채도 필터 + Connected Component Labeling (BFS)
4. **하이브리드 결합**: 분류는 YOLO, 위치(bbox)는 색상 분석 결과
5. **후처리**: NMS (IoU 0.4), 면적 필터, 최소 크기 필터

**이유**: 소량 데이터로 학습된 YOLO가 bbox를 전체 이미지로 감싸버리는 문제를 **모델 재학습 없이** 후처리 엔지니어링으로 해결.

#### Q12. Windows와 Android 추론 엔진이 다른데 어떻게 관리하나요?

**플랫폼 분기 + 공통 인터페이스**입니다.

```dart
if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
  return await _initializeOnnx();   // ONNX Runtime, BCHW
} else {
  return await _initializeTfLite(); // TFLite, BHWC
}
```

- 동일한 `Detection` 모델로 결과 정규화 → UI는 엔진을 모름
- 학습 시 ONNX와 TFLite 둘 다 export → `assets/models/` 교체만으로 배포
- ONNX는 Windows 한글 경로 이슈 회피를 위해 `fromBuffer` 사용

#### Q13. 비전 추론 성능은?

실시간 스트림 추론은 **발열/배터리 이슈**로 불가능해서 **조건부 트리거** 전략을 씁니다.

- 조리 타이머 **80% 도달 이후에만** 추론 활성화
- 80% 전에는 오버쿡이 사실상 발생하지 않으므로 낭비 없음
- ONNX 세션: `IntraOpNumThreads(4)` + `GraphOptimizationLevel.ortEnableAll`
- 추론 후 네이티브 텐서 명시적 `release()` (메모리 릭 방지)

> 상세 비전 Q&A는 [INTERVIEW_K1_VISION.md](INTERVIEW_K1_VISION.md) 참고

---

### E. UI / UX

#### Q14. 해상도 대응은 어떻게 했나요?

**Scale 팩터 기반 반응형**입니다.

```dart
final scale = min(screenWidth / 2560, screenHeight / 1600);
// 이후 모든 크기에 scale 곱함
Text('메뉴', style: TextStyle(fontSize: 38 * scale))
Padding(padding: EdgeInsets.all(12 * scale))
```

- 기준 해상도: 2560x1600 (Galaxy Tab S9)
- `MediaQuery` 기반 보정
- Flutter의 `flex` 레이아웃과 병행해서 **다양한 태블릿 대응**

#### Q15. 색상 체계는 어떻게 정의했나요?

**상태별 의미 있는 색상**을 일관되게 사용합니다.

| 색상 | 코드 | 의미 |
|---|---|---|
| 빨강 | `#E74C3C` | 위험/꺼내기/오버쿡 |
| 진한 주황 | `#E65100` | 경고 (조리 80%+) |
| 초록 | `#22c55e` | 정상/완료 |
| 파랑 | `#3498DB` | 이동 예정 정보 |
| 주황 | `#F39C12` | 동작 중 상태 |
| 다크레드 | `#B71C1C` | 비상정지 게이지 |

매장 운영자가 **한눈에** 상태를 파악할 수 있도록, 기술적 표현이 아니라 **색상 기반 직관**으로 설계했습니다.

#### Q16. 비상정지는 어떻게 구현했나요?

**1.5초 롱프레스 게이지**입니다.

- 실수로 눌러서 로봇이 멈추면 큰 손실 → 의도 확인 필요
- 1.5초 롱프레스 + 다크레드 게이지 채움 애니메이션
- 생산 현황 영역과 **분리선으로 물리적 구분**
- 애니메이션은 **심플하게** (매장 직원이 집중해야 할 정보에 방해 안 되게)

실제 매장 피드백에서 "심플한 게 좋다"는 피드백을 받아 과한 애니메이션을 걷어냈습니다.

---

### F. 운영 / 배포

#### Q17. 중계 서버와는 어떻게 통신하나요?

**HTTP 기반 + 오프라인 큐**입니다.

- **Ping**: `POST /api/ping` 10초 간격 하트비트 (`source: "k1"`)
- **이벤트**: `POST /api/k1/events` (바스켓 상태 변화, 에러)
- **생산 데이터**: `POST /api/k1/production` (메뉴별 조리 통계)
- **오프라인 대응**: 네트워크 끊기면 로컬 SQLite 큐 → 재접속 시 **배치 전송**
- **중복 방지**: 각 이벤트에 UUID 부여 → 서버에서 중복 제거

매장 WiFi가 불안정해도 **데이터 유실 없음**이 핵심 요구사항이었습니다.

#### Q18. 설정 파일은 어떻게 관리하나요?

**JSON 기반 + 핫 리로드**입니다.

- `assets/config/tcp_config.json`: 로봇/서버 IP, 포트
- `assets/config/menu_config.json`: 메뉴별 조리 시간, 흔들기 %, 오버쿡 %, 명령 우선순위
- `ConfigService`가 로드 + 캐시
- `clearCache()`로 리로드 가능 → **앱 재시작 없이 설정 변경 반영**

매장마다 메뉴 구성이 다르고, 조리 시간이 계절·고객 선호에 따라 조정되기 때문에 **운영 중 설정 변경**이 중요했습니다.

#### Q19. 배포는 어떻게 하나요?

**현재**: USB/ADB + 수동 APK 복사
```bash
flutter build apk --release --target-platform android-arm64
adb install -r build/app/outputs/flutter-apk/app-release.apk
```

**진행 중**: Firebase App Distribution 원격 배포 셋업 (2026-04-09 시작, 첫 업로드 직전 중단 상태)
- 매장이 전국에 분산되어 있어 원격 배포 필수
- 버전 관리, 롤백, 점진적 배포 가능

---

### G. 트러블슈팅

#### Q20. 가장 어려웠던 버그는?

**"MOTION_END에서 isRunning 해제로 인한 로봇팔 충돌"**

**증상**: 가끔 로봇팔이 예상 경로를 벗어나 다른 바스켓과 충돌

**원인**: MOVE_MOTION_END를 받고 isRunning을 false로 풀면, 로봇팔이 아직 복귀 중인데 다음 OUTPUT 명령이 발사됨

**해결**:
1. MOTION_END는 "물리 동작 완료" 신호일 뿐 명령 완료가 아님을 재정의
2. `_*_END`만 `isRunning = false`로 변경한다는 **절대 규칙** 수립
3. 코드에 주석으로 박고 CLAUDE.md에 기록 → AI 도구도 이 규칙을 지키도록

**교훈**: 프로토콜 문서를 그대로 믿지 말고, **실제 로봇 동작 타이밍을 관측**해서 규칙을 세워야 한다.

#### Q21. 소량 학습 데이터 문제는 어떻게 해결했나요?

Q11에서 언급한 **YOLO 박스가 전체 이미지를 감싸는 문제**입니다.

- **잘못된 접근**: "데이터를 더 모으자" → 매장 운영 중 수집 비용 + 라벨링 비용 + 재학습 시간
- **올바른 접근**: 문제 재정의 — "분류는 잘하지만 위치는 못 잡는다"
- **해결**: 색상 기반 CCL 후처리 추가 (100줄 이하) → 모델 재학습 0회로 UX 회복

#### Q22. 크로스 플랫폼 이슈는 없었나요?

있었습니다.

1. **ONNX Windows 한글 경로 이슈**
   - `OrtSession(path)` 사용 시 한글 경로에서 실패
   - 해결: `OrtSession.fromBuffer(bytes)`로 바이트 로드

2. **TFLite 모델 포맷 차이**
   - ONNX는 BCHW, TFLite는 BHWC
   - 해결: 플랫폼별 입력 전처리 분기

3. **MediaProjection은 Android 전용**
   - Windows에서는 시뮬레이터로 대체
   - `SimulatorService`가 하드웨어 없이 TCP 응답을 모사

---

## 5. 기술 스택

### Frontend
- **Flutter 3.x** (Dart)
- `window_manager` (데스크톱 창 제어)
- `fl_chart` (생산 통계 차트)

### 통신
- `dart:io` (raw TCP)
- `http` (중계 서버)

### 데이터
- `sqflite` (로컬 DB, 오프라인 큐)
- JSON 설정 (`ConfigService` + 캐시)

### 멀티미디어
- `audioplayers` (음성 안내)
- `image` (이미지 전처리)

### ML
- `onnxruntime` (Windows/Desktop)
- `tflite_flutter` (Android)
- YOLOv8 커스텀 학습 모델

### Android 네이티브
- **Kotlin** FlutterPlugin
- MediaProjection + VirtualDisplay + ImageReader
- MethodChannel / EventChannel

### 빌드/배포
- Gradle (`--target-platform android-arm64`)
- ADB 설치 / Firebase App Distribution (진행 중)

---

## 6. 어필 포인트

### 🎯 혼자 풀스택을 커버
- UI, 통신, 네이티브 플러그인, ML 파이프라인까지 **단독 설계·구현**
- 약 10,000 라인의 Dart 코드 + Kotlin 네이티브 모듈

### 🎯 산업용 안정성 요구를 이해
- 명령 우선순위 큐 + 재전송 + 충돌 방지 가드
- `MOTION_END` vs `END` 같은 미묘한 타이밍 규칙을 **코드에 명문화**
- 오프라인 큐 + UUID 중복 방지로 데이터 무결성 보장

### 🎯 실용주의 의사결정
- Provider 안 쓰고 Stream으로 충분 → 의존성 최소화
- OpenCV 없이 100줄 직접 구현 → APK 크기·빌드 복잡도 절감
- 모델 재학습 대신 후처리 → 비용 없는 UX 개선
- 카메라 SDK 대신 MediaProjection → 기존 파이프라인 재사용

### 🎯 현장 피드백 반영
- 매장 운영자 피드백으로 애니메이션 간소화
- 비상정지 롱프레스 게이지 추가
- 1번 바스켓 특수 규칙은 실제 운영 흐름에서 역설계

### 🎯 문제 재정의 능력
- YOLO bbox 품질 문제 → "분류는 잘함, 위치는 못함"으로 재정의 → 후처리로 해결
- 실시간 추론 부담 → "80% 이후에만" 조건부 트리거로 해결

---

**레포지토리**: `c:\Workspace\KYOCHON_K1_TABLET`
**관련 문서**:
- [INTERVIEW_K1_VISION.md](INTERVIEW_K1_VISION.md) — 비전 AI 상세 Q&A
- [ARCHITECTURE_OVERVIEW.md](ARCHITECTURE_OVERVIEW.md) — 시스템 아키텍처
- [CLAUDE.md](../CLAUDE.md) — 프로젝트 규칙 및 절대 제약
