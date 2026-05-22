# CLAUDE.md

K1 Tablet (튀김조리시스템 K1) - 산업용 로봇 제어 Flutter 태블릿 앱. Galaxy Tab S9 (2560x1600, landscape).

## Build & Run

```bash
flutter pub get
flutter run -d windows          # Windows 개발
flutter build apk --release --target-platform android-arm64  # Android 배포
adb install build/app/outputs/flutter-apk/app-release.apk
```

flutter 경로: `C:/flutter/bin/flutter`

## 아키텍처

### 네비게이션
`IndexedStack` in `MainScreen` (lib/main.dart):
- 0: HomePage (메인 조리 제어)
- 1: SettingsPage (설정/수동복구/큐상태)
- 3: ErrorRecoveryPage

### 상태관리
- Provider/Riverpod 없음, 직접 `setState` + `StreamController` broadcast
- `BasketState`: copyWith() 불변 패턴, 6개 바스켓 상태 추적
- `FryerState`: 초벌 상태

### 핵심 서비스 (싱글톤)

**TcpService** (`lib/services/tcp_service.dart`) - 142KB, 가장 중요
- 29999: 로봇 명령어 포트
- 30004: 로봇 피드백 포트 (1440 bytes 바이너리 파싱)
- 6601: PC 서버 연결 (명령 송수신)
- 명령어 큐 + 우선순위 + 재전송 타이머
- 스트림: serverStream, commandStream, feedbackStream, queueUpdateStream, runningStateStream

**ConfigService** - JSON 설정 로드 (assets/config/), 캐시, clearCache()로 리로드
**SoundService** - 음성 안내 재생 (audioplayers)
**BridgeService** - 중계서버 HTTP 통신 + 하트비트 (10초 간격)
**SimulatorService** - 하드웨어 없이 TCP 시뮬레이션

### 설정 파일 (assets/config/)
- `tcp_config.json`: 로봇/서버 IP, 포트
- `menu_config.json`: 메뉴별 조리시간, 흔들기%, 오버쿡%, 운영모드, 명령어 우선순위

## 절대 규칙

### MOTION_END는 isRunning을 절대 변경하지 않는다
- `_isRunning`은 오직 `*_END` 응답만 false로 변경
- `*_MOTION_END`는 물리적 동작 완료만 표시 (메뉴 전달, 상태 전환 등)
- 예: MOVE_END만 isRunning=false, MOVE_MOTION_END는 메뉴 전달만 처리

### 1번 바스켓 특수 규칙
- 초벌 거치대 → 사용불가 설정 불가
- 메뉴 비우기만 허용 (수동으로 초벌 제거한 경우)
- 사용불가 해제 시 `_checkAndAddMoveCommand()` 재평가 필수

### 바스켓 busy 조건
```dart
isBasketBusy = isOutputting || isShaking || isShaping || isMoving || isArrivingSoon || isWaiting;
```
- isCooking, isPreFrying, isWaiting(조리대기)는 busy가 아님 → 메뉴 비우기 가능
- busy일 때: 메뉴 비우기, 사용불가 설정 차단

### 명령어 우선순위
E_OUTPUT(0) > OUTPUT(1) > INPUT(2) > SHAPING(3) > MOVE(4) > SHAKE/CLEAN(5)

## 명령어 흐름

### MOVE (1번→N번 바스켓 이동)
```
_checkAndAddMoveCommand() → 큐 추가
→ MOVE_START_N: 큐에서 제거, isRunning 확인
→ MOVE_MOTION_START: 1번 이동중, 목적지 곧 도착
→ MOVE_MOTION_END: 메뉴 전달 + 1번 사용불가 (로봇팔 복귀중)
→ MOVE_END: isRunning=false + 1번 사용불가 해제
```

### OUTPUT (N번 바스켓 꺼내기)
```
OUTPUT_START → OUTPUT_MOTION_END → OUTPUT_END (isRunning=false)
```

### SHAKE (N번 바스켓 흔들기)
```
SHAKE_START → 타이머 일시정지 → SHAKE_MOTION_END → SHAKE_END (isRunning=false, 타이머 재개)
```

## UI 규칙

### 스케일링
모든 UI는 scale 팩터 적용: `fontSize: 38 * scale`, `padding: 12 * scale`
```dart
final scale = min(screenWidth / 2560, screenHeight / 1600);
```

### 색상 체계
- 빨강 `#E74C3C`: 위험/꺼내기/오버쿡
- 진한 주황 `#E65100`: 경고 (조리 80%+)
- 초록 `#22c55e`: 정상/완료
- 파랑 `#3498DB`: 이동 예정 정보
- 주황 `#F39C12`: 동작 중 상태

### 비상정지
- 1.5초 롱프레스 게이지 (다크레드 #B71C1C 채움)
- 생산현황과 분리선으로 구분
- 애니메이션은 심플하게 (사용자 선호)

### 완료 대기 표시
- 1번 바스켓 이동예정이면 `(→N번)` 파란색으로 표시
- 꺼내기중/오버쿡: 빨강, 80%+: 진한 주황, 기본: 검정

## 통신

### Bridge 중계서버
- URL: Windows→localhost:9000, Android→192.168.5.4:9000
- POST /api/ping (source: "k1", 10초 간격)
- POST /api/k1/events, /api/k1/production
- 오프라인 큐 → 재접속 시 배치 전송
- UUID 기반 중복 방지

### PC IP
- 192.168.5.4

## 의존성
- `audioplayers: ^6.0.0` - 음성
- `fl_chart: ^0.69.0` - 차트
- `sqflite: ^2.4.1` - SQLite
- `window_manager: ^0.5.1` - 데스크톱 윈도우
- TCP: `dart:io` (웹 플랫폼 불가)
