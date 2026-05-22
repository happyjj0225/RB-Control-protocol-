# 교촌 K1 튀김 조리 시스템 + AI Vision 종합 아키텍처 문서

> 작성일: 2026-04-08
> 대상 프로젝트: `KYOCHON_K1_TABLET`, `AI_Vision_Project`
> 문서 목적: 두 프로젝트의 구조, 통신, 스킬, 동기/비동기, 스레드, 비즈니스 로직 전반을 한 문서에서 파악할 수 있도록 종합 정리

---

## 목차

1. [전체 시스템 개요](#1-전체-시스템-개요)
2. [K1_TABLET 프로젝트](#2-k1_tablet-프로젝트)
3. [AI_Vision_Project](#3-ai_vision_project)
4. [두 프로젝트 간 연동](#4-두-프로젝트-간-연동)
5. [통신 프로토콜 전체 요약](#5-통신-프로토콜-전체-요약)
6. [동기/비동기 패턴 비교](#6-동기비동기-패턴-비교)
7. [배포 구조](#7-배포-구조)

---

## 1. 전체 시스템 개요

### 1.1 시스템 구성도

```
┌─────────────────────────────────────────────────────────────────────┐
│                        교촌 K1 매장 시스템                          │
└─────────────────────────────────────────────────────────────────────┘

  ┌──────────────┐       ┌──────────────┐       ┌──────────────┐
  │  K1 태블릿   │       │  PC (브릿지) │       │   Jetson     │
  │  (Flutter)   │       │  (Python)    │       │   (비전)     │
  │              │       │              │       │              │
  │  2560x1600   │       │  Bridge      │       │  OAK-D Lite  │
  │  Android     │       │  Server 9000 │       │  Camera      │
  │              │       │              │       │              │
  │              │       │  Dashboard   │       │  YOLOv8 ONNX │
  │              │       │  React 5173  │       │  Python 8080 │
  └──────┬───────┘       └──────┬───────┘       └──────┬───────┘
         │                      │                      │
         │   HTTP POST           │    WS /ws/vision     │
         ├──────────────────────►│◄─────────────────────┤
         │   /api/ping           │                      │
         │   /api/k1/events      │                      │
         │   /api/k1/production  │                      │
         │   /api/k1/status      │                      │
         │                      │                      │
         │         TCP 6601 ◄───►│  (관제 명령)         │
         │                      │                      │
  ┌──────┴───────┐              │                      │
  │   로봇 팔    │              │                      │
  │ (192.168.5.1)│              │                      │
  │  29999: 명령 │              │                      │
  │  30004: 피드백│              │                      │
  │  6601: 스크립트│             │                      │
  └──────────────┘              ▼                      ▼
                         SQLite (WAL)            YOLOv8 추론
                         bridge.db               매 프레임
```

### 1.2 프로젝트 역할 분담

| 프로젝트 | 언어/프레임워크 | 역할 |
|---------|----------------|------|
| **KYOCHON_K1_TABLET** | Flutter/Dart | 현장 태블릿 조리 제어 UI, 로봇 TCP 통신, 생산 기록 |
| **AI_Vision_Project** | Python (FastAPI) + React + Flutter | 비전 AI 감지, 중계 서버, 통합 대시보드, 다매장 관리 |

---

## 2. K1_TABLET 프로젝트

### 2.1 개요

- **앱명**: `flutter_k1_app`
- **플랫폼**: Android (태블릿 현장용), Windows (개발/관제용)
- **타겟 해상도**: 2560x1600 (Android), 2880x1920 (Windows)
- **Flutter SDK**: `^3.9.2`

### 2.2 주요 의존성 (pubspec.yaml)

```yaml
audioplayers: ^6.0.0           # 음성 가이드, 비프음
fl_chart: ^0.69.0              # 생산 현황 차트
sqflite: ^2.4.1                # 로컬 SQLite
sqflite_common_ffi: ^2.3.4+4   # 데스크톱 SQLite FFI
path_provider: ^2.1.4          # 파일 시스템
intl: ^0.20.2                  # 날짜/포맷
window_manager: ^0.5.1         # Windows 윈도우 관리
package_info_plus: ^8.0.0      # 앱 버전 정보
```

> TCP는 `dart:io` 기본 소켓, HTTP는 `dart:io` HttpClient 사용 (별도 패키지 없음).

### 2.3 디렉토리 구조

```
lib/
├── main.dart                           # 진입점, MainScreen (IndexedStack)
├── pages/
│   ├── home_page.dart                  # 메인 조리 화면 (4000줄+)
│   ├── settings_page.dart              # 제어 설정, 수동 복구
│   ├── log_data_page.dart              # 통신 로그
│   ├── production_stats_page.dart      # 생산 통계
│   └── error_recovery_page.dart        # 에러 복구
├── services/                           # 모두 싱글톤
│   ├── tcp_service.dart                # 142KB, 핵심 통신 엔진
│   ├── config_service.dart             # JSON 설정 로드
│   ├── sound_service.dart              # audioplayers
│   ├── bridge_service.dart             # HTTP 중계 서버
│   ├── production_data_service.dart    # 생산 기록 (JSON + SQLite)
│   ├── log_service.dart                # 프로그램 로그
│   ├── macro_service.dart              # 자동 매크로 투입
│   ├── simulator_service.dart          # TCP 시뮬레이션
│   ├── auto_update_service.dart        # OTA 업데이트
│   └── screen_capture_service.dart     # 스크린 캡처
├── models/
│   ├── basket_state.dart               # 조리 바스켓 상태 (copyWith 불변)
│   ├── fryer_state.dart                # 수동/사이드 튀김기 상태
│   ├── complete_tray_state.dart        # 완료 트레이
│   └── robot_feedback_data.dart        # 1440 bytes 바이너리 파싱
├── widgets/
│   ├── header_widget.dart              # 헤더 (로봇 상태 LED, 매장명)
│   ├── slot_grid.dart                  # 6개 바스켓 그리드
│   ├── slot_card.dart                  # 개별 바스켓 카드
│   ├── status_panel.dart               # 투입/완료 영역
│   ├── pre_fryer_card.dart             # 수동 조리/사이드 튀김기
│   ├── error_recovery_dialog.dart      # 비상정지 복구 (7단계)
│   ├── chicken_menu_popup.dart         # 치킨 메뉴 선택
│   └── side_menu_popup.dart            # 사이드 메뉴 선택
└── config/
    ├── tcp_config.dart                 # TCP 설정 데이터 클래스
    └── menu_config.dart                # 메뉴 설정 데이터 클래스

assets/
├── config/
│   ├── tcp_config.json                 # 로봇/서버 IP, 포트
│   ├── menu_config.json                # 메뉴 시간, 우선순위, AI 스케줄러
│   ├── direct_command.json             # 29999 포트 직접 명령어
│   └── server_command.json             # 6601 서버 명령어 매핑
├── images/                             # UI 자산
└── sound/                              # 음성/비프음
```

### 2.4 상태 관리 패턴

- **Provider/Riverpod 미사용**
- **싱글톤 서비스** + **setState** + **StreamController broadcast**
- **불변 상태 모델** (`copyWith` 패턴)

```dart
// BasketState 예시 (models/basket_state.dart)
class BasketState {
  final int basketNumber;
  MenuConfig? selectedMenu;
  bool isPreFrying;
  bool isCooking;
  bool isShaking;
  bool isShaping;
  int preFryRemainingTime;
  int cookRemainingTime;
  bool isWaiting;           // 목적지 바스켓 예약 상태
  int? pendingMoveTo;       // 1번 → N번 이동 예정
  bool isMoving;            // 1번 바스켓 이동 중
  bool isArrivingSoon;      // 목적지 곧 도착
  bool isUnavailable;       // 사용 불가
  bool isOutputting;        // 꺼내기 중
  bool isOvercooking;       // 오버쿡 중
  int overcookTime;         // 오버쿡 경과 초
  bool hasShakingCompleted; // 흔들기 완료
  bool hasShapingCompleted; // 성형 완료
  bool isStopped;           // 비상정지/충돌

  BasketState copyWith({...}) { /* ... */ }
}
```

### 2.5 서비스 레이어 — TcpService (핵심)

`lib/services/tcp_service.dart` (3,661줄, 약 142KB)

#### 2.5.1 3개 포트 통신

| 포트 | 용도 | 방향 | 데이터 형식 |
|------|------|------|-------------|
| **29999** | 로봇 명령어 | TX → 로봇 | ASCII (`RunScript()`, `Stop()` 등) |
| **30004** | 로봇 피드백 | RX ← 로봇 | 1440 bytes 바이너리 (5~10ms 주기) |
| **6601** | 스크립트 서버 | RX/TX ↔ 스크립트 | ASCII (`INPUT_0`, `MOVE_START_1` 등) |

#### 2.5.2 주요 스트림 컨트롤러

```dart
// broadcast StreamController들 (tcp_service.dart 라인 50~61)
final StreamController<String>   _commandController;         // 29999 수신
final StreamController<String>   _feedbackController;        // 30004 원본
final StreamController<RobotFeedbackData> _robotFeedbackDataController;
final StreamController<String>   _serverController;          // 6601 수신
final StreamController<String>   _outOffController;          // OUT_*_OFF 전용
final StreamController<int>      _queueUpdateController;     // 큐 변경
final StreamController<bool>     _runningStateController;    // RUNNING 상태
final StreamController<void>     _emergencyStopController;   // 비상정지 감지
final StreamController<void>     _collisionClearedController;// 복구 완료
final StreamController<void>     _gripErrorController;       // GRIP_ERROR
```

#### 2.5.3 명령어 큐 + 우선순위

```dart
final Queue<String> _commandQueue = Queue<String>();
final Map<String, Map<String, dynamic>> _pendingCommands = {};  // {command: {time, retry_count}}
String? _reexecutionCommand;  // 재수행 슬롯 (복구 시 사용)
```

**우선순위 (menu_config.json)**

```json
{
  "recipe": {
    "OUTPUT": 0, "INPUT": 1, "SHAPING": 2, "MOVE": 3, "SHAKE": 4, "CLEAN": 4
  },
  "production": {
    "E_OUTPUT": 0, "E_SHAPING_OUTPUT": 0, "INPUT": 1, "MOVE": 2,
    "OUTPUT": 3, "SHAPING_OUTPUT": 3, "SHAPING": 4, "SHAKE": 5, "CLEAN": 5
  }
}
```

#### 2.5.4 재전송 시스템

```dart
const maxRetryCount = 10;  // 최대 10회 재시도

void _startRetryTimer() {
  _retryTimer = Timer.periodic(const Duration(milliseconds: 500), (_) async {
    await _checkPendingCommands();
    // START 응답 미수신 명령 재전송
  });
}
```

#### 2.5.5 RUNNING 상태 관리 규칙

> **절대 규칙**: `MOTION_END`는 `isRunning`을 변경하지 않는다.
> `_isRunning`은 오직 `*_END` 응답(`INPUT_END`, `MOVE_END`, `OUTPUT_END` 등)에만 `false`로 변경.

### 2.6 명령어 흐름 (4단계)

```
사용자 입력 → 큐 삽입 → TX → *_START → *_MOTION_START → *_MOTION_END → *_END
                         │        │                │              │
                         │        RUNNING=true    메뉴 전달      RUNNING=false
                         │                        상태 전환     큐 재개
                         큐에서 제거
```

#### MOVE 흐름

```
_checkAndAddMoveCommand() → 큐 추가
→ MOVE_START_N: 큐에서 제거, RUNNING=true
→ MOVE_MOTION_START: 1번 이동 중, 목적지 곧 도착
→ MOVE_MOTION_END: 메뉴 전달 + 1번 사용불가 (팔 복귀 중)
→ MOVE_END: RUNNING=false + 1번 사용불가 해제
```

#### OUTPUT 흐름

```
OUTPUT_START → OUTPUT_MOTION_START → OUTPUT_MOTION_END → OUTPUT_END
    ↓                                        ↓                ↓
RUNNING=true                         바스켓 초기화      RUNNING=false
                                     타이머 정지       생산 기록 추가
                                                     완료음성 재생
```

#### SHAKE 흐름

```
SHAKE_START → (타이머 일시정지) → SHAKE_MOTION_END → SHAKE_END
                                                         ↓
                                                   타이머 재개
```

#### SHAPING 흐름

```
SHAPING_START → SHAPING_MOTION_START → SHAPING_MOTION_END → SHAPING_END
                                                ↓                  ↓
                                     hasShapingCompleted     RUNNING=false
                                     타이머 재개
```

### 2.7 비즈니스 로직 핵심

#### 2.7.1 초벌 → 1번 바스켓 → 분배 흐름

```
1. 사용자 메뉴 선택 (예: "한마리+간장")
2. 수동 조리 튀김기에서 초벌 (120초)
3. 초벌 완료 → 1번 바스켓 이동 팝업
4. 1번 바스켓에 메뉴 전달
5. 1번 → 2~6번 이동 (MOVE 명령어)
6. 각 바스켓에서 조리 진행
7. 조리 완료 → OUTPUT → 완료 트레이 배출
```

#### 2.7.2 오버쿡 감지 (3% 초과)

- `menu_config.json`: `overcookTimePercent: 3`
- 예: 총 조리 720초 → 오버쿡 한계 `720 * 3% = 21.6초`
- 생산량/AI 모드: 한계 도달 시 **E_OUTPUT** (긴급 꺼내기)
- 조리 준수 모드: 1번 바스켓만 예외적으로 **OUTPUT_0** 생성

#### 2.7.3 흔들기/성형 트리거

```dart
// menu_config.json
// "한마리+간장": "120,720,120"
//   preFryTime=120, cookTime=720, shapeStartTime=120

// 성형 트리거 조건
if (cookRemainingTime == shapeStartRemainingTime && !hasShapingCompleted) {
  // SHAPING_N 또는 SHAPING2_N 큐에 추가
}

// 흔들기 트리거 조건
final shakeTime = cookTime * shakeTimePercent / 100;  // 720 * 35% = 252초
if (cookRemainingTime == shakeTime) {
  // SHAKE_N 큐에 추가
}
```

#### 2.7.4 AI 스마트 스케줄러

```json
{
  "aiScheduler": {
    "enabled": true,
    "lookaheadSeconds": 30,          // 흔들기 30초 미리
    "shapingLookaheadSeconds": 120,  // 성형 120초 미리
    "aiModeBasketThreshold": 4       // 바스켓 4개 이상 시 AI 모드
  }
}
```

- 로봇 유휴 시간 감지 → 필요한 명령을 **미리** 큐에 삽입
- 생산 효율 극대화 (로봇이 대기하지 않도록)

#### 2.7.5 바스켓 busy 조건

```dart
isBasketBusy = isOutputting || isShaking || isShaping || isMoving
             || isArrivingSoon || isWaiting;
```

- `isCooking`, `isPreFrying`, `isWaiting(조리 대기)`는 busy가 아님 → 메뉴 비우기 가능
- busy 시: 메뉴 비우기, 사용 불가 설정 차단
- **강제 꺼내기 예외**: 관리자 비밀번호(`1991`) 입력 시 busy 상태에서도 해제 가능

### 2.8 에러 복구 메커니즘

#### 2.8.1 비상정지 복구 (7단계)

1. 비상정지 해제 (`EmergencyStop(0)`)
2. 클리어 + 활성화 (`ClearError()` + `EnableRobot(0.5)`)
3. 그리퍼 열기 (수동 확인)
4. 바스켓 확인 (수동 확인)
5. 직접 교시 시작
6. 직접 교시 완료
7. 스크립트 실행 → 재수행 / 다음 명령

#### 2.8.2 충돌 복구 (6단계)

- 비상정지 해제 제외, 2~7단계만 실행

#### 2.8.3 GRIP_ERROR 복구 (4단계 팝업)

`GRIP_ERROR` 메시지 수신 시 자동 팝업 표시:

1. 그리퍼 열기 (`ToolDO(1, 0)`)
2. 교시 시작 (`StartDrag()`)
3. 교시 완료 (`StopDrag()`)
4. 스크립트 실행 (`RunScript()`) → 재수행 / 다음 명령

- **재수행 슬롯 자동 보존**: GRIP_ERROR 시 `_reexecutionCommand`에 현재 명령 저장
- 스크립트 재시작 후 `Connect_Success` 수신 시 자동 재수행

#### 2.8.4 스크립트 재시작 시 자동 재수행

```dart
// 6601 onDone 시점
if (_lastWorkCommand != null && !_lastCommandMotionEndReceived) {
  _reexecutionCommand = _lastWorkCommand;  // 재수행 슬롯 보존
  _pendingCommands.clear();
  setRunningState(false);
}

// Connect_Success 수신 시
if (_reexecutionCommand != null) {
  _processQueue();  // 자동 재수행
}
```

### 2.9 비동기 패턴

#### async/await

```dart
// 소켓 연결 (타임아웃)
Future<bool> connectToRobot() async {
  try {
    _commandSocket = await Socket.connect(host, 29999)
        .timeout(const Duration(seconds: 3));
    _commandSocket!.listen(/* ... */);
    return true;
  } catch (e) { return false; }
}

// 명령어 전송 후 대기
await _serverSocket!.add(utf8.encode(message));
await Future.delayed(const Duration(milliseconds: 100));
```

#### StreamSubscription 관리

```dart
class _HomePageState extends State<HomePage> {
  StreamSubscription<String>? _serverSubscription;
  StreamSubscription<RobotFeedbackData>? _feedbackSubscription;

  @override
  void initState() {
    _serverSubscription = _tcpService.serverStream.listen(_onServerMessage);
    _feedbackSubscription = _tcpService.robotFeedbackDataStream.listen(_onFeedback);
  }

  @override
  void dispose() {
    _serverSubscription?.cancel();
    _feedbackSubscription?.cancel();
    super.dispose();
  }
}
```

#### Timer.periodic (메인 타이머 틱)

```dart
// home_page.dart: 조리 타이머 + 상태 업데이트
_timer = Timer.periodic(const Duration(seconds: 1), (_) {
  _updateBasketTimers();
  _checkMoveConditions();
  _checkOvercook();
  _sendBridgeStatus();  // 3초마다
  setState(() {});
});
```

### 2.10 UI 스케일링

```dart
// 플랫폼별 기준 해상도
double get targetWidth => Platform.isWindows ? 2880.0 : 2560.0;
double get targetHeight => Platform.isWindows ? 1920.0 : 1600.0;
double get platformUIScale => Platform.isWindows ? 1.125 : 1.0;

// 모든 UI 요소에 scale factor 적용
final scale = min(screenWidth / targetWidth, screenHeight / targetHeight)
            * platformUIScale;

Text('메뉴', style: TextStyle(fontSize: 42 * scale));
SizedBox(height: 20 * scale);
```

### 2.11 설정 파일

#### tcp_config.json

```json
{
  "robot": {
    "host": "192.168.5.1",
    "port": 29999,
    "feedbackPort": 30004
  },
  "server": {
    "host": "192.168.5.1",
    "port": 6601
  }
}
```

#### menu_config.json (핵심 구조)

```json
{
  "globalSettings": {
    "shakeTimePercent": 35,
    "overcookTimePercent": 3
  },
  "commandPriority": {
    "recipe":     {"OUTPUT": 0, "INPUT": 1, "SHAPING": 2, "MOVE": 3, "SHAKE": 4},
    "production": {"E_OUTPUT": 0, "E_SHAPING_OUTPUT": 0, "INPUT": 1, "MOVE": 2,
                   "OUTPUT": 3, "SHAPING_OUTPUT": 3, "SHAPING": 4, "SHAKE": 5}
  },
  "aiScheduler": {
    "enabled": true,
    "lookaheadSeconds": 30,
    "shapingLookaheadSeconds": 120,
    "aiModeBasketThreshold": 4
  },
  "menuConfig": {
    "한마리+간장": "120,720,120",
    "한마리+허니갈릭": "120,720,0",
    "순살+간장": "60,540,120",
    "테스트+테스트": "5,120,0"
  },
  "sideConfig": {
    "치즈볼": "0,330,0",
    "웨지감자": "0,240,0"
  }
}
```

---

## 3. AI_Vision_Project

### 3.1 개요

**목적**: 교촌 종합관제모니터링시스템
- K1 태블릿과 연동하여 다매장 통합 관리
- YOLOv8 기반 튀김 상태(정상/오버쿡) 자동 감지
- 실시간 대시보드 및 생산 분석

### 3.2 기술 스택

| 계층 | 기술 |
|------|------|
| **비전 서버** | Python 3.x, FastAPI, Uvicorn, OpenCV, Ultralytics YOLOv8, ONNX Runtime |
| **카메라** | DepthAI SDK, Luxonis OAK-D Lite (1920x1080, 30fps) |
| **브리지 서버** | Python 3.x, FastAPI, aiosqlite, WebSocket |
| **대시보드** | React 18.3 + TypeScript + Vite, Recharts, Leaflet |
| **배포** | Docker Compose, Jetson Nano (프로덕션 비전) |
| **DB** | SQLite WAL 모드 |

### 3.3 디렉토리 구조

```
AI_Vision_Project/
├── backend/                    # 비전 서버 (Jetson Nano)
│   ├── main.py                 # FastAPI + WebSocket (/ws)
│   ├── detector.py             # YOLOv8 ONNX 추론
│   ├── camera.py               # DepthAI OAK-D Lite
│   ├── bridge_client.py        # 중계 서버 클라이언트
│   ├── recorder.py             # 검은 상자 순환 버퍼 MP4
│   ├── fire_detector.py        # HSV 화염 감지
│   ├── config.py
│   ├── models/frying_yolov8.onnx  # 12.3 MB
│   └── config/settings.json
│
├── bridge/                     # 브리지 서버 (PC)
│   ├── main.py                 # 623줄, 18개 라우터 등록
│   ├── database.py             # aiosqlite ORM
│   ├── models.py               # Pydantic 데이터 모델
│   ├── config.py
│   ├── routers/                # 18개 API 라우터
│   │   ├── k1_router.py        # K1 이벤트/생산/상태 수신
│   │   ├── vision_router.py    # 비전 감지 수신
│   │   ├── analytics_router.py # 생산 통계
│   │   ├── dashboard_router.py # 대시보드 상태
│   │   ├── config_router.py    # 매장 설정
│   │   ├── store_router.py     # 매장 관리
│   │   ├── deploy_router.py    # Docker Compose 제어
│   │   ├── training_router.py  # YOLO 학습
│   │   ├── sync_router.py
│   │   ├── snapshot_router.py
│   │   ├── recordings_router.py
│   │   ├── compare_router.py
│   │   ├── report_router.py
│   │   ├── auth_router.py
│   │   ├── app_router.py
│   │   ├── system_settings_router.py
│   │   ├── ai_router.py        # Claude API 연동
│   │   └── tools_router.py
│   ├── services/
│   │   ├── ws_manager.py       # WebSocket 브로드캐스트
│   │   ├── heartbeat.py        # 20초 타임아웃 하트비트
│   │   ├── k1_recorder.py      # K1 화면 녹화 (순환 버퍼)
│   │   ├── snapshot_saver.py
│   │   ├── sync_service.py     # 24h 감지, 7d 로그 정리
│   │   ├── trainer.py          # YOLO 학습 스레드
│   │   ├── deployer.py         # docker-compose 제어
│   │   ├── system_logger.py
│   │   └── data_retention.py
│   ├── frontend/               # React Dashboard (Vite)
│   │   ├── src/
│   │   │   ├── components/     # 25개 컴포넌트
│   │   │   │   ├── AnalyticsTab/
│   │   │   │   ├── MonitorTab/
│   │   │   │   ├── K1Tab/
│   │   │   │   ├── K1Production/
│   │   │   │   ├── CompareTab/
│   │   │   │   ├── CameraView/
│   │   │   │   └── AIChatWidget/
│   │   │   ├── App.tsx
│   │   │   └── main.tsx
│   │   └── package.json
│   ├── data/
│   │   ├── bridge.db           # SQLite
│   │   ├── recordings/         # MP4
│   │   └── training_captures/
│   └── config.json
│
├── training/                   # YOLOv8 학습 파이프라인
│   ├── train.py                # Ultralytics API
│   ├── evaluate.py
│   ├── predict.py
│   ├── export_onnx.py
│   ├── prepare_data.py
│   ├── config.yaml             # 50 epochs, batch 8
│   ├── dataset.yaml            # train/val 경로
│   └── models/frying_detection/
│
├── dataset/                    # YOLO 데이터셋
│   ├── images/                 # 29 MB
│   └── labels/                 # 378 KB
│
├── docker-compose.yml          # 3개 서비스
├── run.bat                     # 윈도우 통합 실행
└── CLAUDE.md                   # 프로젝트 가이드
```

### 3.4 Backend (비전 서버)

#### 3.4.1 주요 파일

- **`main.py`** (371줄) — FastAPI 진입점
  - `@app.websocket("/ws")`: 프레임 스트리밍 (매초 15fps)
  - `@app.get("/api/status")`: 카메라/모델/연결 상태
  - `@app.get("/api/frame/latest")`: 최신 프레임 base64 JPEG
  - `lifespan`: 시작 시 Camera, Detector 초기화

- **`detector.py`** (179줄) — YOLOv8 추론
  ```python
  class YoloDetector:
      def __init__(self, model_path="models/frying_yolov8.onnx"):
          self._model = YOLO(path, task="detect")

      def detect(self, frame) -> tuple[list[dict], float]:
          results = self._model.predict(frame, conf=0.5, iou=0.45, imgsz=640)
          return detections, inference_time_ms

      def detect_zones(self, frame, zones, stream_w, stream_h):
          # ROI 영역별 추론 (마스킹 + 크롭)
  ```

- **`camera.py`** (100줄) — DepthAI 카메라
  ```python
  class Camera:
      def open(self, width=1920, height=1080, fps=30) -> bool:
          # DepthAI v2/v3 자동 감지
      def grab_frame(self) -> np.ndarray:
          # 매 프레임 반환
  ```

- **`recorder.py`** — 검은 상자 순환 버퍼 MP4
  - `deque(maxlen=30*fps)`: 30초 버퍼
  - 이벤트 감지 시 백그라운드 스레드에서 15초 추가 녹화 후 MP4 생성

- **`fire_detector.py`** — HSV 색상 공간 화염 감지
  - 처리 시간 < 1ms
  - `confirm_frames=4`: 4프레임 연속 감지 시 확정

- **`bridge_client.py`** (250줄) — 브리지 통신
  - 10초 주기 하트비트 `POST /api/ping`
  - 감지 결과 배치 전송 `POST /api/vision/detections`
  - WebSocket 릴레이 `/ws/vision-feed`
  - 오프라인 큐 (JSON 파일)

#### 3.4.2 WebSocket 데이터 포맷

```json
{
  "type": "frame",
  "timestamp": 1234567890,
  "frame": {
    "data": "base64_jpeg...",
    "width": 1920,
    "height": 1080
  },
  "inference": {
    "available": true,
    "detections": [
      {
        "class_id": 0,
        "class_name": "done",
        "class_name_ko": "정상",
        "confidence": 0.95,
        "bbox": {"x": 100, "y": 200, "width": 50, "height": 60},
        "zone_id": "basket_1"
      }
    ],
    "zone_status": {"basket_1": {"class_name": "done", "confidence": 0.95}},
    "inference_time_ms": 45.0
  },
  "stats": {"fps": 15.0, "total_frames": 1000}
}
```

### 3.5 Bridge (중계 서버)

#### 3.5.1 데이터베이스 테이블 (SQLite WAL)

```sql
-- 비전 감지 기록
CREATE TABLE vision_detections (
  id INTEGER PRIMARY KEY,
  detection_id TEXT UNIQUE,
  timestamp TEXT,
  state TEXT,              -- "done" | "overcooked"
  confidence REAL,
  bbox TEXT,               -- JSON
  frame_number INTEGER,
  synced_at TEXT
);

-- K1 이벤트
CREATE TABLE k1_events (
  id INTEGER PRIMARY KEY,
  event_id TEXT UNIQUE,
  timestamp TEXT,
  event_type TEXT,         -- INPUT_START, OUTPUT_END, EMERGENCY 등
  basket_index INTEGER,
  menu_name TEXT,
  details TEXT,
  store_id TEXT
);

-- K1 생산 기록
CREATE TABLE k1_production (
  id INTEGER PRIMARY KEY,
  record_id TEXT UNIQUE,
  timestamp TEXT,
  menu_name TEXT,
  cook_time_sec INTEGER,
  overcook_time_sec INTEGER,
  basket_index INTEGER,
  store_id TEXT
);

-- 매장 관리
CREATE TABLE stores (id TEXT PRIMARY KEY, name TEXT, location TEXT);
CREATE TABLE store_configs (store_id TEXT PRIMARY KEY, config_json TEXT);

-- 로그
CREATE TABLE system_logs (
  id INTEGER PRIMARY KEY, timestamp TEXT,
  level TEXT, source TEXT, message TEXT
);

-- 녹화 메타
CREATE TABLE recordings (
  id INTEGER PRIMARY KEY, filename TEXT,
  event_type TEXT, event_time TEXT,
  duration_sec REAL, file_path TEXT
);

-- 스냅샷
CREATE TABLE detection_snapshots (
  id INTEGER PRIMARY KEY, timestamp TEXT,
  state TEXT, confidence REAL, image_path TEXT
);

-- 동기화 상태
CREATE TABLE sync_state (
  source TEXT PRIMARY KEY,
  last_sync_timestamp TEXT,
  last_sync_id TEXT
);
```

#### 3.5.2 핵심 라우터

**k1_router.py** (350줄)
```python
@router.post("/events")         # K1 이벤트 배치 수신, 중복 제거
@router.post("/production")     # K1 생산 기록 배치
@router.post("/status")         # K1 실시간 상태
@router.get("/status")
@router.get("/production")      # 날짜별 조회
@router.get("/stats")           # 일일 통계
@router.get("/sync-check")      # DB 리셋 감지용
@router.post("/request-resync") # K1 재동기화 요청
```

**vision_router.py**
```python
@router.post("/detections")     # 감지 배치 수신 (max 20)
```

**analytics_router.py** (400줄)
```python
@router.get("/daily-trend")     # 일일 추이 (7일)
@router.get("/hourly-pattern")  # 시간대 패턴
@router.get("/menu-ranking")    # 메뉴 순위 Top 5
@router.get("/quality-trend-ai") # Claude AI 기반 품질 분석
```

**오버쿡 심각도 분류**:
```python
def overcook_severity(overcook_sec, cook_sec) -> str:
    ratio = overcook_sec / cook_sec
    if ratio <= 0.03:  return ""         # 무시
    if ratio <= 0.10:  return "minor"    # 경미
    if ratio <= 0.25:  return "warning"  # 경고
    return "critical"                    # 심각
```

**dashboard_router.py**
```python
@router.get("/status")    # 연결 상태 + DB 통계
@router.get("/stats")     # 비전 통계
@router.get("/logs")      # 시스템 로그
@router.get("/detections")
```

**config_router.py** (500줄)
```python
@router.get("/{store_id}/config")
@router.put("/{store_id}/config")
@router.patch("/{store_id}/config/global-settings")
@router.patch("/{store_id}/config/menus")
@router.patch("/{store_id}/config/ai-scheduler")
@router.patch("/{store_id}/config/command-priority")
@router.get("/config/global")                      # 마스터 설정
```

**deploy_router.py**
```python
@router.get("/status")      # docker ps
@router.post("/up")         # docker-compose up -d --build
@router.post("/down")
@router.post("/restart")
```

**training_router.py**
```python
@router.post("/start")      # 백그라운드 스레드로 YOLO 학습 시작
@router.post("/export-onnx")
@router.get("/status")
@router.get("/logs")
```

#### 3.5.3 WebSocket 엔드포인트

```python
@app.websocket("/ws/vision-feed")  # 비전 → 브리지 (프레임 릴레이)
@app.websocket("/ws/live")         # 대시보드 구독 (브로드캐스트)
@app.websocket("/ws/k1-screen")    # K1 태블릿 MediaProjection 프레임
```

**브로드캐스트 메시지 타입**:
- `vision_frame`, `k1_screen`, `k1_status`, `k1_event`, `k1_production`
- `heartbeat_update`, `fire_alert`

#### 3.5.4 하트비트 (heartbeat.py)

```python
_last_ping: dict[str, datetime]  # "vision:default", "k1:GN-001" 등

def ping(source, store_id, network_info=None):
    _last_ping[f"{source}:{store_id}"] = datetime.now()

def is_alive(source, store_id, timeout_sec=20.0) -> bool:
    last = _last_ping.get(f"{source}:{store_id}")
    return last and (datetime.now() - last).seconds < timeout_sec
```

#### 3.5.5 ROI 필터링

```python
_BASKET_ROI_MAP = {
    "basket_outer_123": [0, 1, 2],
    "basket_outer_456": [3, 4, 5],
}

async def _filter_detections_by_roi(frame_data: dict) -> dict:
    """바스켓 이동/출력 중 → 해당 ROI의 오버쿡 감지 억제 (오탐 제거)"""
```

### 3.6 학습 파이프라인 (training/)

```python
# train.py
def train(config_path="config.yaml", **overrides):
    results = model.train(
        data="dataset.yaml",
        epochs=50,
        batch=8,
        imgsz=640,
        lr0=0.01,
        optimizer="auto",
        patience=15,        # Early stopping
        hsv_h=0.015,        # Data augmentation
        scale=0.5,
        fliplr=0.5,
        mosaic=1.0
    )
```

**config.yaml**:
```yaml
model: "yolov8n.pt"
input_size: 640
num_classes: 2
class_names:
  0: "done"
  1: "overcooked"
onnx_export_path: "../backend/models/frying_yolov8.onnx"
```

**데이터셋 크기**:
- 이미지: 29 MB
- 라벨: 378 KB (YOLO 텍스트 형식)

### 3.7 React 대시보드 (bridge/frontend/)

**주요 탭**:
- **AnalyticsTab**: 생산 통계, 일일 추이, 시간대 패턴
- **MonitorTab**: 실시간 카메라 피드, 감지 결과
- **K1Tab**: K1 상태 (바스켓, 튀김기, 트레이)
- **K1Production**: K1 생산 데이터
- **CompareTab**: 다매장 비교
- **CameraView**: 라이브 카메라 뷰
- **AIChatWidget**: Claude API 기반 질의

**기술 스택**:
- React 18.3 + TypeScript 5.5
- Vite 5.4 (빌드)
- Recharts 3.7 (차트)
- Leaflet (지도)

### 3.8 Python 동기/비동기 패턴

#### async/await (FastAPI 기반)

| 파일 | 컨텍스트 |
|------|---------|
| `bridge/main.py` | 모든 라우터 핸들러 |
| `bridge/database.py` | `get_db()`, `init_db()` (aiosqlite) |
| `bridge/services/ws_manager.py` | WebSocket 브로드캐스트 |
| `backend/main.py` | WebSocket `/ws` |
| `backend/bridge_client.py` | HTTP POST, WS 송신 |

#### 스레드 (threading.Thread)

| 모듈 | 용도 |
|------|------|
| `backend/recorder.py` | MP4 인코딩 (daemon) |
| `backend/bridge_client.py` | 오프라인 큐 처리 (daemon) |
| `bridge/services/trainer.py` | YOLO 학습 (daemon) |
| `bridge/services/k1_recorder.py` | K1 화면 녹화 (daemon) |

#### asyncio.subprocess

| 모듈 | 용도 |
|------|------|
| `bridge/services/deployer.py` | Docker Compose 명령 |

#### 큐/파이프라인

| 항목 | 구현 |
|------|------|
| 순환 버퍼 | `collections.deque(maxlen=N)` |
| WebSocket 브로드캐스트 | `WSManager` (in-memory list) |
| 데이터 동기화 | `sync_state` 테이블 (last_sync_id) |
| 오프라인 큐 | JSON 파일 |

---

## 4. 두 프로젝트 간 연동

### 4.1 K1 태블릿 → Bridge 서버 API

| API | 메서드 | 주기 | 데이터 |
|-----|--------|------|--------|
| `/api/ping` | POST | 10초 | `{"source": "k1", "store_id": "K1-DT-001"}` |
| `/api/k1/events` | POST | 이벤트 발생 시 | `K1EventBatch` (배치) |
| `/api/k1/production` | POST | OUTPUT_END 시 | `K1ProductionBatch` |
| `/api/k1/status` | POST | 3초 | `K1StatusUpdate` (바스켓/튀김기/트레이) |
| `/api/stores/{store_id}/config` | GET | 주기적 폴링 | 매장 설정 (메뉴, AI 스케줄러) |
| `/api/k1/sync-check` | GET | DB 리셋 감지 | `{production_count, event_count}` |

### 4.2 K1 → Bridge 데이터 모델

#### K1 이벤트
```json
{
  "events": [
    {
      "event_id": "evt_001",
      "timestamp": "2026-04-08T12:30:45.123+00:00",
      "event_type": "INPUT_START",
      "basket_index": 0,
      "menu_name": "한마리+간장",
      "details": "{}"
    }
  ],
  "store_id": "K1-DT-001"
}
```

#### K1 생산 기록
```json
{
  "records": [
    {
      "record_id": "prod_001",
      "timestamp": "2026-04-08T12:31:45+00:00",
      "menu_name": "한마리+간장",
      "cook_time_sec": 720,
      "overcook_time_sec": 0,
      "basket_index": 0
    }
  ],
  "store_id": "K1-DT-001"
}
```

#### K1 상태 (실시간)
```json
{
  "store_id": "K1-DT-001",
  "baskets": [
    {
      "index": 0,
      "menu_name": "한마리+간장",
      "cook_remaining_sec": 300,
      "cook_total_sec": 720,
      "overcook_sec": 0,
      "is_cooking": true,
      "is_overcooking": false,
      "is_shaping": false,
      "is_shaking": false,
      "is_outputting": false,
      "is_moving": false,
      "is_empty": false
    }
  ],
  "fryers": [...],
  "trays": [...],
  "queue": [...],
  "pending": [...],
  "operating_mode": "recipe"
}
```

### 4.3 UUID 기반 중복 방지

- K1에서 `event_id`, `record_id`를 UUID로 생성
- Bridge의 `UNIQUE` 제약조건이 중복 삽입 방지
- 오프라인 시 K1 로컬 큐에 저장 → 재접속 시 배치 전송

### 4.4 DB 리셋 감지 (resync)

```
K1 → Bridge: GET /api/k1/sync-check
Bridge → K1: {production_count: 100, event_count: 200}

K1 로컬: "어 내 count가 더 많은데?" → DB 리셋됨
K1 → Bridge: POST /api/k1/request-resync

다음 ping:
K1 → Bridge: POST /api/ping
Bridge → K1: {"resync": true}

K1이 모든 로컬 데이터 재전송
```

### 4.5 비전 → K1 영향 (간접)

- 비전 서버는 K1과 직접 통신하지 않음
- 비전 → Bridge 감지 결과 전달
- Bridge의 대시보드에서 K1 상태와 비전 감지 결과를 **함께** 표시
- ROI 필터링: Bridge가 K1 상태(`is_moving`, `is_outputting`)를 확인하여 해당 바스켓의 오버쿡 감지를 억제

---

## 5. 통신 프로토콜 전체 요약

### 5.1 포트 맵

| 포트 | 프로토콜 | 역할 | 소속 |
|------|---------|------|------|
| **29999** | TCP | 로봇 명령어 (RunScript, Stop) | 로봇 |
| **30004** | TCP | 로봇 피드백 (1440 bytes 바이너리) | 로봇 |
| **6601** | TCP | 스크립트 서버 (INPUT, MOVE, OUTPUT) | 로봇 |
| **8080** | HTTP/WS | 비전 서버 (/ws, /api/*) | 비전 Backend |
| **9000** | HTTP/WS | 브리지 서버 (/api/*, /ws/live) | Bridge |
| **5173** | HTTP | 대시보드 (Vite) | Bridge Frontend |

### 5.2 메시지 종류별 경로

| 메시지 | 경로 | 프로토콜 |
|--------|------|---------|
| 로봇 제어 (`RunScript`) | K1 → 29999 | TCP ASCII |
| 로봇 상태 (1440 bytes) | 로봇 → K1 | TCP 바이너리 |
| 조리 명령 (`INPUT_0`) | K1 → 6601 | TCP ASCII |
| 조리 응답 (`OUTPUT_START_1`) | 6601 → K1 | TCP ASCII |
| K1 하트비트 | K1 → Bridge | HTTP POST `/api/ping` |
| K1 이벤트 | K1 → Bridge | HTTP POST `/api/k1/events` |
| K1 생산 | K1 → Bridge | HTTP POST `/api/k1/production` |
| K1 상태 | K1 → Bridge | HTTP POST `/api/k1/status` |
| 비전 프레임 | Backend → Bridge | WebSocket `/ws/vision-feed` |
| 비전 감지 | Backend → Bridge | HTTP POST `/api/vision/detections` |
| 비전 하트비트 | Backend → Bridge | HTTP POST `/api/ping` |
| 대시보드 구독 | Browser → Bridge | WebSocket `/ws/live` |
| K1 화면 캡처 | K1 → Bridge | WebSocket `/ws/k1-screen` |

### 5.3 시간별 데이터 레이트

| 스트림 | 주기 | 크기 | 총 대역폭 |
|--------|------|------|----------|
| 로봇 피드백 (30004) | 5~10ms | 1440 B | ~140 KB/s |
| 비전 프레임 (8080/ws) | 66ms (15fps) | ~100 KB (JPEG) | ~1.5 MB/s |
| K1 상태 (/api/k1/status) | 3초 | ~2 KB | ~700 B/s |
| 하트비트 (/api/ping) | 10초 | ~500 B | ~50 B/s |

---

## 6. 동기/비동기 패턴 비교

### 6.1 K1_TABLET (Dart/Flutter)

| 패턴 | 사용처 |
|------|--------|
| **async/await** | Socket 연결, 명령어 전송, 파일 I/O, HTTP 요청 |
| **StreamController.broadcast** | TcpService의 모든 이벤트 스트림 (다수 구독자) |
| **StreamSubscription.cancel()** | dispose 시 메모리 누수 방지 |
| **Timer.periodic** | 조리 타이머 (1초 틱), 하트비트 (10초), 재전송 (500ms) |
| **Future.delayed** | 명령 사이 딜레이, 재시도 backoff |
| **WidgetsBinding.addPostFrameCallback** | setState 후 안전한 후속 작업 |

### 6.2 AI_Vision_Project (Python)

| 패턴 | 사용처 |
|------|--------|
| **async/await + FastAPI** | 모든 라우터, WebSocket 핸들러 |
| **aiosqlite** | 비동기 SQLite 접근 (Bridge) |
| **threading.Thread (daemon)** | MP4 인코딩, YOLO 학습, K1 화면 녹화 |
| **asyncio.subprocess** | Docker Compose 명령 실행 |
| **collections.deque(maxlen)** | 순환 버퍼 (recorder, k1_recorder) |
| **WSManager.broadcast()** | WebSocket 다수 클라이언트 전송 |
| **오프라인 JSON 큐** | Bridge 연결 불가 시 로컬 저장 |

### 6.3 공통 패턴

| 패턴 | K1 | AI_Vision |
|------|-----|-----------|
| 우선순위 큐 | `Queue<String>` + 우선순위 삽입 | 없음 (단순 FIFO) |
| 재전송 | 500ms 타이머 + pending map | 오프라인 큐 재전송 |
| 하트비트 | 10초 HTTP POST | 10초 HTTP POST + 20초 timeout |
| 복구 로직 | 재수행 슬롯 (`_reexecutionCommand`) | sync_state 테이블 |
| 상태 스트림 | StreamController | WebSocket broadcast |

---

## 7. 배포 구조

### 7.1 개발 환경 (Windows PC)

```
PC (개발자 머신)
├── KYOCHON_K1_TABLET (Flutter Windows desktop)
│   └── C:/flutter/bin/flutter run -d windows
├── AI_Vision_Project/bridge (Python FastAPI)
│   └── python main.py         → localhost:9000
├── AI_Vision_Project/backend (Python FastAPI)
│   └── python main.py         → localhost:8080
└── AI_Vision_Project/bridge/frontend (Vite)
    └── npm run dev            → localhost:5173
```

**실행 스크립트**: `AI_Vision_Project/run.bat`
- 4개 프로세스 동시 실행 (별도 터미널)
- `__pycache__` 자동 정리
- 브라우저 자동 오픈 (`localhost:5173`)
- Enter 시 모두 종료 (taskkill)

### 7.2 프로덕션 환경 (매장)

```
매장 네트워크 (192.168.5.0/24)
├── K1 태블릿 (Android)                   ← Flutter APK 배포
│   ├── 192.168.5.100
│   └── APK: build/app/outputs/flutter-apk/app-release.apk
│
├── PC (Bridge + Dashboard)               ← Docker Compose
│   ├── 192.168.5.4
│   ├── Bridge:    9000
│   └── Dashboard: 5173
│
├── Jetson Nano (Vision Backend)          ← Docker
│   ├── 192.168.5.26
│   ├── Backend:   8080
│   └── OAK-D Lite 카메라 연결
│
└── 로봇 (Dobot)
    ├── 192.168.5.1
    ├── 29999: 명령어
    ├── 30004: 피드백
    └── 6601:  스크립트 서버
```

### 7.3 Docker Compose (AI_Vision_Project)

```yaml
services:
  bridge-server:
    build: ./bridge
    ports: ["9000:9000"]
    volumes:
      - bridge-data:/app/data

  bridge-dashboard:
    build: ./bridge/frontend
    ports: ["5173:80"]
    depends_on: [bridge-server]

  vision-server:
    build: ./backend
    ports: ["8080:8080"]
    volumes:
      - vision-data:/app/data
      - ./backend/models:/app/models
    depends_on: [bridge-server]

volumes:
  bridge-data:
  vision-data:
```

### 7.4 K1 태블릿 배포 명령어

```bash
# APK 빌드 (Android arm64)
C:/flutter/bin/flutter build apk --release --target-platform android-arm64

# 태블릿 설치 (기존 앱 덮어쓰기)
adb install -r build/app/outputs/flutter-apk/app-release.apk

# 설정
- 앱 이름: 후라이드봇_K1
- 매장 ID: K1-DT-001
- Bridge URL: http://192.168.5.4:9000
```

---

## 부록 A. 주요 파일 경로 요약

### K1_TABLET

| 파일 | 경로 | 크기/줄수 |
|------|------|----------|
| 진입점 | `lib/main.dart` | ~400줄 |
| 메인 화면 | `lib/pages/home_page.dart` | 4000줄+ |
| TCP 서비스 | `lib/services/tcp_service.dart` | 3661줄 (142KB) |
| 설정 서비스 | `lib/services/config_service.dart` | ~600줄 |
| 바스켓 모델 | `lib/models/basket_state.dart` | ~115줄 |
| 설정 페이지 | `lib/pages/settings_page.dart` | 3800줄+ |
| 에러 복구 | `lib/widgets/error_recovery_dialog.dart` | ~800줄 |

### AI_Vision_Project

| 파일 | 경로 | 크기/줄수 |
|------|------|----------|
| 비전 진입점 | `backend/main.py` | 371줄 |
| YOLO 추론 | `backend/detector.py` | 179줄 |
| 카메라 | `backend/camera.py` | 100줄 |
| 브리지 클라이언트 | `backend/bridge_client.py` | 250줄 |
| 브리지 진입점 | `bridge/main.py` | 623줄 |
| 데이터 모델 | `bridge/models.py` | 152줄 |
| K1 라우터 | `bridge/routers/k1_router.py` | 350줄 |
| 분석 라우터 | `bridge/routers/analytics_router.py` | 400줄 |
| 설정 라우터 | `bridge/routers/config_router.py` | 500줄 |
| 학습 스크립트 | `training/train.py` | 93줄 |

---

## 부록 B. 핵심 비즈니스 규칙 체크리스트

### K1_TABLET 절대 규칙

- ✅ **`MOTION_END`는 `isRunning`을 절대 변경하지 않는다**
- ✅ **`_isRunning`은 오직 `*_END` 응답만 `false`로 변경**
- ✅ **1번 바스켓은 초벌 거치대 → 사용 불가 설정 불가**, 메뉴 비우기만 허용
- ✅ **바스켓 busy 조건**: `isOutputting || isShaking || isShaping || isMoving || isArrivingSoon || isWaiting`
- ✅ **조리 준수 모드에서 1번 바스켓(i==0)은 예외적으로 오버쿡 시 OUTPUT 생성**
- ✅ **강제 꺼내기는 관리자 비밀번호(`1991`) 인증 필수**

### 명령어 우선순위

```
조리 준수: OUTPUT(0) > INPUT(1) > SHAPING(2) > MOVE(3) > SHAKE/CLEAN(4)
생산량/AI: E_OUTPUT(0) > INPUT(1) > MOVE(2) > OUTPUT(3) > SHAPING(4) > SHAKE(5)
```

### 복구 흐름

- **비상정지**: 7단계 (해제 → 클리어+활성화 → 그리퍼 열기 → 바스켓 확인 → 교시 시작/완료 → 스크립트)
- **충돌**: 6단계 (비상정지 해제 제외)
- **GRIP_ERROR**: 4단계 (그리퍼 열기 → 교시 시작/완료 → 스크립트)
- 모두 완료 후: **재수행** 또는 **다음 명령 진행** 선택 (motion_end 기준 자동 판단)

### 연동 규칙

- **UUID 기반 중복 방지** (event_id, record_id)
- **배치 전송**: K1 → Bridge (성능 최적화)
- **오프라인 큐**: 연결 불가 시 로컬 저장, 재접속 시 배치 전송
- **20초 타임아웃**: Bridge가 판단하는 연결 상태 (하트비트 2회 miss)
- **3% 오버쿡 한계**: `totalCookTime * 3%` 초과 시 오버쿡 판정

---

**문서 작성일**: 2026-04-08
**작성 도구**: Claude Code (Opus 4.6 1M context)
**참조 프로젝트**:
- `c:\Workspace\KYOCHON_K1_TABLET` (Flutter/Dart)
- `c:\Workspace\AI_Vision_Project` (Python + React)
