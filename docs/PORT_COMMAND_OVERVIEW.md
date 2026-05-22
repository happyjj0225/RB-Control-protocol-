# 포트별 명령/데이터 흐름 핵심 정리

작성일: 2026-04-22  
대상 프로젝트: `KYOCHON_K1_TABLET`

이 문서는 현재 프로젝트 기준으로 각 포트가 대략 어떤 명령과 데이터를 주고받는지 빠르게 이해하기 위한 요약입니다.  
상세 구현은 `lib/services/tcp_service.dart`, `lib/services/bridge_service.dart`, `assets/config/tcp_config.json`을 기준으로 합니다.

---

## 1. 전체 구조 한눈에 보기

```text
K1 Tablet Flutter App
  |
  | TCP 29999  : 로봇 대시보드/제어 명령
  | TCP 30004  : 로봇 상태 피드백 수신
  | TCP 6601   : 로봇 스크립트와 조리 명령 송수신
  | HTTP 9000  : Bridge 서버로 상태/이벤트/생산 데이터 전송
  | WS 9000    : K1 화면 캡처 스트리밍
  |
Robot / Bridge / Vision System
```

현재 설정 파일 기준:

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

Windows 개발 환경에서는 일부 연결이 `localhost` 또는 `127.0.0.1`로 먼저 시도될 수 있습니다. 특히 6601은 시뮬레이터가 켜져 있으면 로컬 포트로 붙는 흐름이 있습니다.

---

## 2. 포트 요약표

| 포트 | 프로토콜 | 연결 대상 | 주 방향 | 역할 |
|---:|---|---|---|---|
| `29999` | TCP ASCII | 로봇 Dashboard/Command 포트 | K1 -> Robot 중심 | 로봇 활성화, 스크립트 실행/정지, 비상정지, 직접 제어 명령 |
| `30004` | TCP Binary | 로봇 Feedback 포트 | Robot -> K1 | 1440 bytes 단위 로봇 상태 피드백 수신 |
| `6601` | TCP ASCII | 로봇에서 실행 중인 K1 스크립트 서버 | 양방향 | 조리 작업 명령 송신 및 `*_START`, `*_END` 응답 수신 |
| `9000` | HTTP/WS | Bridge 서버 | K1 -> Bridge 중심 | 하트비트, 상태, 이벤트, 생산 데이터, 명령 로그, 화면 캡처 |
| `8080` | HTTP/WS | Vision Backend | Vision -> Bridge 중심 | 비전 프레임/AI 감지 결과. K1 앱이 직접 제어하는 핵심 포트는 아님 |
| `5173` | HTTP | Dashboard Frontend | Browser -> Dashboard | 관제/대시보드 화면. K1 조리 명령 흐름과는 분리 |
| `8888` | TCP localhost | Python feedback parser | K1 내부 보조 | 로봇 피드백 파싱 보조용. 기본 조리 명령 포트가 아님 |

---

## 3. `29999` - 로봇 제어/스크립트 실행 포트

### 역할

`29999`는 로봇 자체에 직접 명령을 보내는 포트입니다.  
조리 명령인 `INPUT_0`, `MOVE_2`, `OUTPUT_5` 같은 명령을 주로 보내는 곳은 아니고, 로봇 상태 제어와 스크립트 실행/정지에 사용됩니다.

### K1 -> Robot 대표 명령

`assets/config/direct_command.json` 기준:

| 분류 | 명령 예시 | 의미 |
|---|---|---|
| 로봇 활성화 | `EnableRobot(0.5)` | 로봇 Enable |
| 로봇 비활성화 | `DisableRobot()` | 로봇 Disable |
| 제어권 요청 | `RequestControl()` | TCP 제어권 요청 |
| TCP 모드 | `TCP ON` | TCP 제어 모드 전환 |
| 스크립트 실행 | `RunScript(blockly_dobot_0406)` | 로봇 내부 K1 스크립트 실행 |
| 스크립트 정지 | `Stop()` | 실행 중인 스크립트 정지 |
| 일시정지 해제 | `Continue()` | robotMode 10 일시정지 해제 |
| 에러 클리어 | `ClearError()` | 로봇 에러 초기화 |
| 비상정지 | `EmergencyStop(1)` | 비상정지 |
| 비상정지 해제 | `EmergencyStop(0)` | 비상정지 해제 |
| 그리퍼 | `ToolDO(1, 0)`, `ToolDO(2, 0)` 등 | 그리퍼 열기/닫기 |
| 직접 교시 | `StartDrag()`, `StopDrag()` | 직접 교시 시작/종료 |
| 상태 조회 | `RobotMode()` | 로봇 모드 조회. 1초 주기로 polling |

### Tool/Gripper 명령을 보내는 방식

툴 관련 명령은 `6601` 조리 큐로 보내지 않고, `29999` 로봇 직접 명령 포트로 보냅니다.  
현재 프로젝트에서 그리퍼 제어는 `assets/config/direct_command.json`의 `GRIPPER` 항목을 읽어 `ToolDO(...)` 문자열로 변환한 뒤 전송합니다.

설정 매핑:

```json
{
  "GRIPPER": {
    "idle_1": "ToolDO(1, 1)",
    "idle_2": "ToolDO(2, 1)",
    "open_1": "ToolDO(1, 0)",
    "open_2": "ToolDO(2, 1)",
    "close_1": "ToolDO(1, 1)",
    "close_2": "ToolDO(2, 0)"
  }
}
```

앱에서 호출하는 형태:

```dart
await TcpService.instance.controlGripper('open_1');
await TcpService.instance.controlGripper('close_1');
```

내부 전송 경로:

```text
controlGripper(action)
  -> sendRobotCommand('GRIPPER', action)
  -> ConfigService.getRobotCommand('GRIPPER', action)
  -> sendCommand('ToolDO(...)')
  -> TCP 29999 socket.add(utf8.encode(command))
  -> socket.flush()
```

즉, 최종적으로 로봇에는 아래처럼 ASCII 문자열이 `29999` 포트로 전송됩니다.

```text
K1 -> 29999: ToolDO(1, 1)
K1 -> 29999: ToolDO(2, 1)
K1 -> 29999: ToolDO(1, 0)
K1 -> 29999: ToolDO(2, 1)
```

#### OPEN 시퀀스

`controlGripper('open_1')`을 호출하면 단일 명령 하나만 보내는 것이 아니라, 아래 4개 명령을 순서대로 보냅니다.

| 순서 | 설정 키 | 실제 전송 문자열 | 의미 |
|---:|---|---|---|
| 1 | `idle_1` | `ToolDO(1, 1)` | 1번 출력 기본 상태 |
| 2 | `idle_2` | `ToolDO(2, 1)` | 2번 출력 기본 상태 |
| 3 | `open_1` | `ToolDO(1, 0)` | 그리퍼 열기 동작 |
| 4 | `open_2` | `ToolDO(2, 1)` | 2번 출력 유지 |

흐름:

```text
UI/복구화면
  -> controlGripper('open_1')
  -> 29999: ToolDO(1, 1)
  -> 29999: ToolDO(2, 1)
  -> 29999: ToolDO(1, 0)
  -> 29999: ToolDO(2, 1)
```

#### CLOSE 시퀀스

`controlGripper('close_1')`을 호출하면 아래 4개 명령을 순서대로 보냅니다.

| 순서 | 설정 키 | 실제 전송 문자열 | 의미 |
|---:|---|---|---|
| 1 | `idle_1` | `ToolDO(1, 1)` | 1번 출력 기본 상태 |
| 2 | `idle_2` | `ToolDO(2, 1)` | 2번 출력 기본 상태 |
| 3 | `close_1` | `ToolDO(1, 1)` | 1번 출력 유지 |
| 4 | `close_2` | `ToolDO(2, 0)` | 그리퍼 닫기 동작 |

흐름:

```text
UI/복구화면
  -> controlGripper('close_1')
  -> 29999: ToolDO(1, 1)
  -> 29999: ToolDO(2, 1)
  -> 29999: ToolDO(1, 1)
  -> 29999: ToolDO(2, 0)
```

#### 개별 ToolDO 명령

`open_1`, `close_1` 외의 액션을 직접 넣으면 해당 매핑 하나만 전송합니다.

```dart
await TcpService.instance.controlGripper('idle_1');
```

전송:

```text
K1 -> 29999: ToolDO(1, 1)
```

중요 포인트:

- Tool/Gripper 명령은 `_commandQueue`, `pendingCommands`, `*_START`, `*_END` 흐름을 타지 않습니다.
- 조리 작업 명령처럼 `6601`의 ACK를 기다리지 않습니다.
- `sendCommand()`에서 29999 소켓이 없으면 `connectToRobot()`으로 재연결을 시도한 뒤 다시 보냅니다.
- 비상정지/충돌 복구 화면에서 “그리퍼 열기” 버튼을 누르면 실제로는 `controlGripper('open_1')`이 호출됩니다.

### Robot -> K1 대표 응답

`29999` 응답은 문자열로 들어옵니다. 프로젝트에서는 `commandStream`으로 흘려보내며, `RobotMode()` 응답은 로그 스팸을 줄이기 위해 별도 취급합니다.

중요 포인트:

- `connectToRobot()`이 `192.168.5.1:29999`에 연결합니다.
- `sendCommand()`가 이 포트로 직접 ASCII 명령을 보냅니다.
- 스크립트 실행은 먼저 `29999`에 `RunScript(...)`를 보낸 뒤, 2초 정도 후 `6601` 연결을 시도하는 흐름입니다.
- 로봇 모드 조회는 1초마다 `RobotMode()`를 보냅니다.

---

## 4. `30004` - 로봇 피드백 바이너리 포트

### 역할

`30004`는 로봇 상태를 계속 수신하는 읽기 중심 포트입니다.  
명령을 보내는 포트라기보다 로봇의 현재 상태, 에러, 실행 모드, 관절/TCP 값 등을 받는 포트입니다.

### Robot -> K1 데이터

`RobotFeedbackData.fromBytes()` 기준으로 1440 bytes 단위 패킷을 파싱합니다.

대표 필드:

| 필드 | 의미 |
|---|---|
| `robotMode` | 로봇 모드. 5=활성화, 7=실행 모드, 9=에러 감지, 10=일시정지, 11=충돌 감지 등 |
| `programState` | 스크립트 실행 상태. `1.0`이면 Running |
| `digitalInputs` / `digitalOutputs` | 로봇 I/O 상태 |
| `errorStatus` | 에러 상태 |
| `collisionState` | 충돌 상태 |
| `qActual`, `toolVectorActual` | 관절값, TCP 위치 |

### K1 내부 처리

- 수신 버퍼에 데이터를 누적합니다.
- 1440 bytes 이상 쌓이면 한 패킷씩 잘라 파싱합니다.
- 파싱된 데이터는 `robotFeedbackDataStream`으로 UI/상태 로직에 전달됩니다.
- `robotMode == 7`이면 스크립트 실행 중으로 판단하고, 필요하면 `6601` 연결을 시도합니다.
- `robotMode == 9` 또는 `11`이면 에러/충돌 복구 흐름의 트리거가 됩니다.

중요 포인트:

- `30004`는 빠르게 반복 수신되는 바이너리 상태 스트림입니다.
- 조리 명령 성공/실패의 직접 ACK는 주로 `6601`의 `*_START`, `*_END` 메시지를 봅니다.
- 스크립트 ON/OFF 판단은 코드상 `6601`의 `SCRIPT_ON`보다 `30004`의 `robotMode`를 더 신뢰하는 구조입니다.

---

## 5. `6601` - 조리 작업 명령/응답 포트

### 역할

`6601`이 실제 조리 작업 명령의 핵심 포트입니다.  
K1 앱이 `INPUT_0`, `MOVE_2`, `OUTPUT_5` 같은 작업 명령을 보내고, 로봇 스크립트가 `INPUT_START_0`, `MOVE_END_2` 같은 응답을 돌려줍니다.

### 연결 흐름

1. K1이 `29999`로 `RunScript(blockly_dobot_0406)` 전송
2. 로봇 내부 스크립트가 실행됨
3. K1이 `6601`에 TCP 연결 시도
4. 스크립트가 `Connect_Success`를 보내면 K1이 연결 성공으로 판단
5. 필요 시 완료 트레이 초기화 명령 `INIT_OUT_*`를 먼저 전송
6. 이후 명령 큐에서 작업 명령을 하나씩 전송

### K1 -> Script 대표 명령

| 명령 | 의미 |
|---|---|
| `INPUT_0` | 1번 바스켓에 투입 |
| `INPUT_N` | N번 바스켓에 투입 |
| `MOVE_N` | 1번 바스켓에서 N번 바스켓으로 이동 |
| `OUTPUT_N` | N번 바스켓 꺼내기 |
| `E_OUTPUT_N` | 긴급 꺼내기 |
| `SHAPING_N` | N번 바스켓 성형 |
| `SHAPING2_N` | 별도 성형 타입 |
| `SHAPING_OUTPUT_N` | 성형 후 꺼내기 |
| `E_SHAPING_OUTPUT_N` | 긴급 성형 후 꺼내기 |
| `SHAKE_N` | N번 바스켓 흔들기 |
| `CLEAN_N` | 청소/정리 동작 |
| `INIT_OUT_1_ON` | 완료 트레이 1 상태 초기화 |
| `INIT_OUT_2_ON` | 완료 트레이 2 상태 초기화 |
| `INIT_OUT_BOTH_ON` | 완료 트레이 양쪽 ON 상태 초기화 |
| `INIT_OUT_BOTH_OFF` | 완료 트레이 양쪽 OFF 상태 초기화 |
| `MANUAL_OUT_1_OFF` | 물리 OUT 1 수동 비우기 |
| `MANUAL_OUT_2_OFF` | 물리 OUT 2 수동 비우기 |
| `Stop()` | 스크립트 정지. `server_command.json`에 정의 |

### Script -> K1 대표 응답

작업 명령은 대체로 아래 형태의 응답을 가집니다.

```text
{COMMAND}_START_N
{COMMAND}_MOTION_START_N
{COMMAND}_MOTION_END_N
{COMMAND}_END_N
```

대표 예시:

| 응답 | K1에서의 의미 |
|---|---|
| `Connect_Success` | 6601 연결 성공. 이후 큐 처리 가능 |
| `INPUT_START_0` | 투입 동작 시작. 큐/pending에서 `INPUT_0` 제거 |
| `INPUT_END_0` | 투입 동작 완료. RUNNING 해제 |
| `MOVE_START_2` | 이동 동작 시작. 큐/pending에서 `MOVE_2` 제거 |
| `MOVE_MOTION_START_2` | 실제 이동 모션 시작 |
| `MOVE_MOTION_END_2` | 실제 이동 모션 종료. 메뉴 전달/상태 전환 처리 |
| `MOVE_END_2` | 이동 작업 전체 완료. RUNNING 해제 |
| `OUTPUT_START_5` | 꺼내기 시작. 큐/pending에서 `OUTPUT_5` 제거 |
| `OUTPUT_MOTION_END_5` | 실제 꺼내기 모션 종료. 바스켓 초기화/생산 기록 준비 |
| `OUTPUT_END_5` | 꺼내기 작업 완료. RUNNING 해제 |
| `E_OUTPUT_START_N` | 긴급 꺼내기 시작 |
| `SHAPING_START_N` | 성형 시작 |
| `SHAPING_END_N` | 성형 완료 |
| `GRIP_ERROR` | 그리퍼 에러. 복구 플로우 진입 |
| `OUT_1_OFF`, `OUT_2_OFF` | 완료 트레이 배출 OFF 이벤트. 별도 스트림으로 분리 |
| `INIT_OUT_*_OKAY` | 완료 트레이 초기화 ACK. 대기 중인 큐 처리 재개 |

### 큐 처리 핵심

`6601` 명령은 바로 소켓에 무작정 쓰지 않고 `_commandQueue`를 거칩니다.

핵심 규칙:

- 한 번에 하나의 작업 명령만 처리합니다.
- 명령 전송 직후 `RUNNING = true`로 보고 `*_START`를 기다립니다.
- 큐에서 명령을 제거하는 시점은 전송 직후가 아니라 `*_START` 수신 시점입니다.
- `*_END` 수신 시 `RUNNING = false`가 되고 다음 명령 처리가 재개됩니다.
- `*_MOTION_END`는 실제 모션 종료 이벤트로 쓰지만, RUNNING 해제 기준은 아닙니다.
- 전송했는데 `*_START`가 오지 않으면 `pendingCommands`에서 재전송 대상으로 관리합니다.

### 우선순위 개념

대략적인 우선순위는 아래와 같습니다. 숫자가 낮을수록 먼저 처리됩니다.

```text
재수행 슬롯(_reexecutionCommand)
  > E_OUTPUT / E_SHAPING_OUTPUT
  > INPUT
  > MOVE
  > OUTPUT / SHAPING_OUTPUT
  > SHAPING / SHAPING2
  > SHAKE / CLEAN
```

재수행 슬롯은 일반 큐와 별개로 최우선입니다. 충돌/비상정지/6601 연결 끊김/GRIP_ERROR 복구 후, 중단된 작업을 먼저 다시 수행하기 위한 장치입니다.

---

## 6. `9000` - Bridge 서버 HTTP/WebSocket

### 역할

`9000`은 로봇 제어 포트가 아니라 운영 데이터 동기화와 관제용 포트입니다.  
K1 앱은 Bridge 서버로 하트비트, 이벤트, 생산 기록, 현재 상태, 명령 로그를 보냅니다.

Windows에서는 기본적으로:

```text
http://localhost:9000
```

Android 운영 환경에서는 기본적으로:

```text
http://192.168.5.100:9000
```

### K1 -> Bridge HTTP

| API | 주기/시점 | 내용 |
|---|---|---|
| `POST /api/ping` | 10초마다 | K1 하트비트. `source: "k1"`, `store_id` 전송 |
| `POST /api/k1/events` | 이벤트 발생 시 또는 배치 동기화 | `INPUT_START`, `OUTPUT_END`, 비상정지 등 이벤트 |
| `POST /api/k1/production` | 생산 기록 발생 시 또는 배치 동기화 | 메뉴, 조리 시간, 오버쿡 시간, 바스켓 번호 |
| `POST /api/k1/status` | 약 3초마다 | 바스켓/튀김기/완료트레이/큐 상태 |
| `POST /api/k1/command-log` | 명령 로그 버퍼가 쌓였을 때 | `6601` TX/RX 명령 로그 |
| `GET /api/k1/sync-check` | 재연결 시 | Bridge DB 리셋 여부 확인 |
| `GET /api/stores/{store_id}/config` | 시작 및 15초마다 | 중앙 설정 조회 |
| `GET /api/vision/detections/latest` | 3초마다 | 최신 비전 감지 요약 조회 |
| `GET /api/app/version` | 업데이트 확인 | 앱 버전 확인 |
| `GET /api/app/download` | 업데이트 다운로드 | APK 다운로드 |

### K1 -> Bridge WebSocket

| WS | 내용 |
|---|---|
| `/ws/k1-screen` | K1 화면 캡처 프레임 스트리밍 |

중요 포인트:

- Bridge 전송 데이터는 먼저 로컬 DB에 저장하고, 서버 연결 가능 시 동기화합니다.
- Bridge 서버가 꺼져 있어도 조리 명령 자체는 `29999`, `30004`, `6601`이 살아 있으면 계속 동작할 수 있습니다.
- Bridge는 관제/동기화 계층이고, 로봇 실시간 제어의 핵심 경로는 아닙니다.

---

## 7. `8080`, `5173` - 비전/대시보드 포트

이 프로젝트의 K1 앱 코드에서 직접 조리 명령을 보내는 핵심 포트는 아닙니다. 다만 전체 시스템 문맥에서는 함께 쓰입니다.

### `8080` Vision Backend

| 방향 | 내용 |
|---|---|
| Vision Backend -> Bridge | 비전 프레임 WebSocket, 감지 결과 HTTP 전송 |
| Bridge -> K1 | K1은 Bridge의 `9000` API를 통해 최신 감지 요약을 조회 |

대표 경로:

- WebSocket `/ws`
- HTTP `/api/vision/detections`
- Bridge relay `/ws/vision-feed`

### `5173` Dashboard Frontend

대시보드 화면 포트입니다.  
브라우저가 접속해서 Bridge 서버의 상태, K1 상태, 비전 감지 결과를 보는 용도입니다.

---

## 8. 중요한 상태 개념

### RUNNING

`RUNNING`은 로봇이 현재 작업 명령을 수행 중인지 나타내는 앱 내부 상태입니다.

```text
명령 전송 또는 *_START 수신 -> RUNNING = true
*_END 수신                 -> RUNNING = false
```

중요한 점:

- `*_MOTION_END`는 실제 모션 종료 신호지만, 작업 전체 종료는 아닐 수 있습니다.
- 그래서 이 프로젝트에서는 `*_END`를 RUNNING 해제 기준으로 봅니다.

### Command Queue

조리 작업 명령은 `_commandQueue`에 들어갑니다.

```text
UI/타이머/AI 로직
  -> addCommand()
  -> _commandQueue
  -> _processQueue()
  -> 6601 전송
  -> *_START 수신 시 큐에서 제거
  -> *_END 수신 시 다음 명령 처리
```

### Pending Commands

`pendingCommands`는 “전송했지만 아직 START 응답을 못 받은 명령”입니다.

```text
6601 전송 성공
  -> pendingCommands[command] 추가
  -> *_START 수신
  -> pendingCommands에서 제거
```

START가 안 오면 재전송/복구 판단에 사용됩니다.

### Reexecution Command

`_reexecutionCommand`는 복구 후 반드시 먼저 다시 수행해야 하는 명령입니다.

생기는 대표 상황:

- `6601` 연결이 작업 중 끊김
- `GRIP_ERROR` 수신
- 충돌/비상정지 복구 중 현재 작업을 보존해야 함

큐보다 우선 처리됩니다.

---

## 9. 대표 시나리오

### 스크립트 시작

```text
K1 -> 29999: RunScript(blockly_dobot_0406)
K1 -> 6601 : TCP 연결 시도
6601 -> K1 : Connect_Success
K1 -> 6601 : INIT_OUT_* 전송 가능
6601 -> K1 : INIT_OUT_*_OKAY
K1         : 큐 처리 시작
```

### 투입

```text
K1 -> 6601 : INPUT_0
6601 -> K1 : INPUT_START_0
K1         : INPUT_0을 queue/pending에서 제거, RUNNING 유지
6601 -> K1 : INPUT_END_0
K1         : RUNNING=false, 다음 명령 처리
```

### 이동

```text
K1 -> 6601 : MOVE_2
6601 -> K1 : MOVE_START_2
6601 -> K1 : MOVE_MOTION_START_2
6601 -> K1 : MOVE_MOTION_END_2
K1         : 메뉴/바스켓 상태 전달 처리
6601 -> K1 : MOVE_END_2
K1         : RUNNING=false
```

### 꺼내기

```text
K1 -> 6601 : OUTPUT_5
6601 -> K1 : OUTPUT_START_5
6601 -> K1 : OUTPUT_MOTION_END_5
K1         : 바스켓 초기화, 생산 기록 준비
6601 -> K1 : OUTPUT_END_5
K1         : RUNNING=false, 생산/이벤트를 Bridge(9000)로 동기화
```

### 비상정지/충돌 복구

```text
30004 -> K1 : robotMode 9 또는 11 감지
K1          : 큐 일시정지, 현재 작업 보존 가능
K1 -> 29999: EmergencyStop(0), ClearError(), EnableRobot(0.5) 등 복구 명령
K1 -> 29999: RunScript(...)
6601 -> K1 : Connect_Success
K1          : _reexecutionCommand가 있으면 큐보다 먼저 재수행
```

---

## 10. 가장 헷갈리기 쉬운 포인트

1. `29999`와 `6601`은 둘 다 TCP ASCII지만 역할이 다릅니다.
   - `29999`: 로봇 제어/스크립트 실행/에러 클리어
   - `6601`: 조리 작업 명령과 작업 응답

2. `30004`는 명령 포트가 아니라 상태 피드백 포트입니다.
   - 1440 bytes 바이너리 패킷을 계속 받습니다.
   - 로봇 모드, 에러, 충돌, 스크립트 실행 상태 판단에 중요합니다.

3. `6601`에서 큐 명령은 전송 직후 제거하지 않습니다.
   - `*_START` 응답을 받아야 큐/pending에서 제거합니다.
   - 그래야 전송 실패나 연결 끊김 때 재시도/복구가 가능합니다.

4. `*_MOTION_END`와 `*_END`는 다릅니다.
   - `*_MOTION_END`: 실제 모션이 끝난 시점
   - `*_END`: 작업 전체가 끝난 시점
   - 다음 명령 진행 기준은 기본적으로 `*_END`입니다.

5. Bridge `9000`은 조리 제어 핵심 경로가 아닙니다.
   - 운영 데이터, 관제, 생산 기록, 명령 로그, 화면 캡처용입니다.
   - Bridge 장애가 곧바로 로봇 TCP 조리 명령 장애를 의미하지는 않습니다.
