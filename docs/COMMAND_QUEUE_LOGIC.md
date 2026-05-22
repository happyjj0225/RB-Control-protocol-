# 명령어 큐 처리 로직 문서

## 목차
1. [명령어 종류](#명령어-종류)
2. [명령어 우선순위](#명령어-우선순위)
3. [명령어 제거 로직](#명령어-제거-로직)
4. [명령어 변환 로직](#명령어-변환-로직)
5. [성형 억제 로직](#성형-억제-로직)
6. [RUNNING 상태 관리](#running-상태-관리)
7. [재전송 로직](#재전송-로직)
8. [특수 케이스](#특수-케이스)

---

## 명령어 종류

### 일반 명령어
| 명령어 | 설명 | 예시 |
|--------|------|------|
| `INPUT_X` | X번 바스켓에 투입 | `INPUT_0` (1번 바스켓) |
| `MOVE_X` | 1번 바스켓에서 X번 바스켓으로 이동 | `MOVE_2` (2번 바스켓으로) |
| `OUTPUT_X` | X번 바스켓에서 꺼내기 | `OUTPUT_5` (6번 바스켓) |
| `SHAPING_X` | X번 바스켓 성형 | `SHAPING_3` |
| `SHAPING_OUTPUT_X` | X번 바스켓 성형 후 꺼내기 | `SHAPING_OUTPUT_4` |
| `SHAKE_X` | X번 바스켓 흔들기 | `SHAKE_0` |
| `CLEAN_X` | X번 바스켓 청소 | `CLEAN_0` |

### 긴급(Emergency) 명령어
| 명령어 | 설명 | 예시 |
|--------|------|------|
| `E_OUTPUT_X` | X번 바스켓 긴급 꺼내기 | `E_OUTPUT_0` |
| `E_SHAPING_OUTPUT_X` | X번 바스켓 긴급 성형+꺼내기 | `E_SHAPING_OUTPUT_0` |

> **참고**: 바스켓 인덱스는 0부터 시작 (0=1번 바스켓, 5=6번 바스켓)

---

## 명령어 우선순위

명령어는 우선순위에 따라 큐에 삽입됩니다. 숫자가 낮을수록 먼저 처리됩니다.

```
우선순위: INPUT_0(-1) > E_OUTPUT/E_SHAPING_OUTPUT(0) > INPUT(1) > MOVE(2) > OUTPUT/SHAPING_OUTPUT(3) > SHAPING(4) > SHAKE/CLEAN(5)
```

### 우선순위 표

| 우선순위 | 명령어 | 설명 |
|----------|--------|------|
| -1 | `INPUT_0` | 최우선 (1번 바스켓 투입) |
| 0 | `E_OUTPUT_X`, `E_SHAPING_OUTPUT_X` | 긴급 꺼내기 |
| 1 | `INPUT_X` (X≠0) | 일반 투입 |
| 2 | `MOVE_X` | 이동 |
| 3 | `OUTPUT_X`, `SHAPING_OUTPUT_X` | 일반 꺼내기 |
| 4 | `SHAPING_X` | 성형 |
| 5 | `SHAKE_X`, `CLEAN_X` | 흔들기/청소 |
| 99 | 기타 | 알 수 없는 명령어 |

### 삽입 로직
- 같은 우선순위 내에서는 **FIFO(선입선출)** 방식
- 새 명령어는 자신보다 낮은 우선순위 명령어 앞에 삽입됨

```dart
// 예시: 큐에 [MOVE_2, OUTPUT_3]이 있을 때 E_OUTPUT_0 추가
// 결과: [E_OUTPUT_0, MOVE_2, OUTPUT_3]
```

---

## 명령어 제거 로직

명령어는 **START 메시지를 수신할 때** 큐에서 제거됩니다.

### 제거 트리거

| 수신 메시지 | 제거되는 명령어 | 함수 |
|-------------|-----------------|------|
| `INPUT_START_X` | `INPUT_X` | `removeInputCommand()` |
| `MOVE_START_X` | `MOVE_X` | `removeMoveCommand()` |
| `OUTPUT_START_X` | `OUTPUT_X` (E_OUTPUT 제외) | `removeOutputOnlyCommand()` |
| `E_OUTPUT_START_X` | `E_OUTPUT_X` | `removeEOutputCommand()` |
| `SHAPING_START_X` | `SHAPING_X` | `removeShapingCommand()` |
| `SHAPING_OUTPUT_START_X` | `SHAPING_OUTPUT_X` (E_ 제외) | `removeShapingOutputOnlyCommand()` |
| `E_SHAPING_OUTPUT_START_X` | `E_SHAPING_OUTPUT_X` | `removeEShapingOutputCommand()` |

### 일괄 제거

| 함수 | 설명 | 트리거 |
|------|------|--------|
| `removeAllMoveCommands()` | 모든 MOVE 명령어 제거 | E_OUTPUT_0/E_SHAPING_OUTPUT_0 추가 시 |
| `removeAllShapingCommands()` | 모든 SHAPING 명령어 제거 | 성형 억제 조건 충족 시 |
| `clearQueue()` | 전체 큐 초기화 | 수동 초기화 시 |

### 제거 흐름도

```
[명령어 전송]
    ↓
[로봇이 명령어 수신]
    ↓
[로봇이 START 메시지 반환]
    ↓
[앱에서 START 메시지 수신]
    ↓
[해당 명령어 큐에서 제거]
    ↓
[pending_commands에서 제거]
```

---

## 명령어 변환 로직

### E_OUTPUT vs E_SHAPING_OUTPUT 자동 선택

오버쿡 한계 도달 시 긴급 명령어가 자동 생성됩니다:

```dart
// 조건: 오버쿡 한계 도달 + 생산량 위주 모드
if (newOvercookTime == overcookLimit && isProductionMode) {
    final needsShaping = basket.selectedMenu!.shapeTime > 0;
    final isShapingStarted = basket.isShaping;

    // 성형 필요 + 성형 미시작 → E_SHAPING_OUTPUT
    // 그 외 → E_OUTPUT
    final emergencyCommand = (needsShaping && !isShapingStarted)
        ? 'E_SHAPING_OUTPUT_$i'
        : 'E_OUTPUT_$i';
}
```

### 결정 흐름도

```
[오버쿡 한계 도달]
    ↓
[생산량 위주 모드?]
    ├─ No → 명령어 생성 안 함
    └─ Yes ↓
         [성형 필요? (shapeTime > 0)]
             ├─ No → E_OUTPUT_X
             └─ Yes ↓
                  [성형 시작됨?]
                      ├─ Yes → E_OUTPUT_X
                      └─ No → E_SHAPING_OUTPUT_X
```

---

## 성형 억제 로직

### 조건
조리시간이 **45초 이내** 남은 메뉴가 하나라도 있으면 성형 명령어가 억제됩니다.

### 체크 함수: `_hasMenuWith45SecRemaining()`

```dart
bool _hasMenuWith45SecRemaining() {
    for (int i = 0; i < _basketStates.length; i++) {
        final basket = _basketStates[i];
        if (basket.selectedMenu != null) {
            // 조건 1: remaining_time <= 45초 && > 0
            if (basket.cookRemainingTime <= 45 && basket.cookRemainingTime > 0) {
                return true;
            }
            // 조건 2: 초벌시간 <= 30초 또는 초벌 완료
            // (이 경우도 45초 이내로 판단)
        }
    }
    return false;
}
```

### 억제 동작
1. 타이머 틱마다 `_hasMenuWith45SecRemaining()` 체크
2. 조건 충족 시 `removeAllShapingCommands()` 호출
3. 모든 `SHAPING_X` 명령어 제거 (단, `SHAPING_OUTPUT_X`는 제외)

```dart
if (_hasMenuWith45SecRemaining()) {
    _tcpService.removeAllShapingCommands();
}
```

---

## RUNNING 상태 관리

### 상태 정의
- `RUNNING = true`: 로봇이 명령어를 실행 중
- `RUNNING = false`: 로봇이 대기 중

### 상태 전환

| 이벤트 | RUNNING 상태 |
|--------|--------------|
| `*_START` 수신 | `true` |
| `*_END` 수신 | `false` |

### 큐 처리 규칙
- `RUNNING = true`일 때: 큐에 명령어 추가 가능, 전송은 대기
- `RUNNING = false`일 때: 큐의 다음 명령어 전송

```dart
if (!_isRunning) {
    _processQueue();  // 다음 명령어 처리
} else {
    // 큐 처리는 END 메시지 수신 후 재개
}
```

---

## 재전송 로직

### pending_commands 관리
명령어 전송 시 `pending_commands`에 추가, START 수신 시 제거

```dart
// 전송 시
_pendingCommands[message] = {
    'time': DateTime.now(),
    'retry_count': 0,
};

// START 수신 시
_clearPendingCommand(command);
```

### 재전송 타이머
3초마다 `_checkPendingCommands()` 호출

```dart
Timer.periodic(Duration(seconds: 3), (timer) {
    _checkPendingCommands();
});
```

### 재전송 조건
1. 명령어 전송 후 3초 경과
2. RUNNING 상태가 아님 (다른 명령어 실행 중 아님)
3. 아직 START 메시지를 받지 못함

### 재전송 흐름도

```
[명령어 전송]
    ↓
[pending_commands에 추가]
    ↓
[3초 대기]
    ↓
[START 수신?]
    ├─ Yes → pending_commands에서 제거
    └─ No ↓
         [RUNNING 상태?]
             ├─ Yes → 재전송 안 함 (대기)
             └─ No → 재전송 (retry_count++)
```

---

## 특수 케이스

### 1. E_OUTPUT_0/E_SHAPING_OUTPUT_0 추가 시

1번 바스켓(인덱스 0)에 긴급 꺼내기 명령어가 추가되면:

```dart
if (upperMessage == 'E_OUTPUT_0' || upperMessage == 'E_SHAPING_OUTPUT_0') {
    // 1. 모든 MOVE 명령어 제거
    removeAllMoveCommands();

    // 2. 1번 바스켓의 pendingMoveTo 상태 초기화
    _basketStates[0] = _basketStates[0].copyWith(
        clearPendingMoveTo: true,
        isWaiting: false,
        isArrivingSoon: false,
    );

    // 3. 목적지 바스켓의 예약 상태 해제
    // 4. UI 색상 변경: 연한 노랑 → 진한 노랑
}
```

### 2. MOVE 명령어 중복 방지

```dart
if (message.toUpperCase().startsWith('MOVE_')) {
    if (_commandQueue.contains(message)) {
        return false;  // 중복이므로 추가하지 않음
    }
}
```

### 3. 오버쿡 시 MOVE 억제

1번 바스켓이 오버쿡 한계에 도달하면:
- 기존 MOVE 명령어 모두 제거
- 새로운 MOVE 명령어 추가 안 함

```dart
if (isOvercook) {
    _tcpService.removeAllMoveCommands();
    // MOVE 관련 상태 초기화
    _basketStates[0] = _basketStates[0].copyWith(clearPendingMoveTo: true);
}
```

### 4. 운영 모드에 따른 동작 차이

| 모드 | E_OUTPUT 자동 생성 | 설명 |
|------|-------------------|------|
| 생산량 위주 | O | 오버쿡 한계 도달 시 자동 꺼내기 |
| 조리시간 준수 | X | 오버쿡 되어도 자동 꺼내기 안 함 |

---

## 큐 상태 확인 API

```dart
// 큐 길이
int get queueLength => _commandQueue.length;

// 큐 내용 (읽기 전용)
List<String> get queueCommands => List.unmodifiable(_commandQueue);

// RUNNING 상태
bool get isRunning => _isRunning;
```

---

## 디버그 로그 형식

```
═══════════════════════════════════════════════════════
[HH:MM:SS] 📋 [큐 대기열 디버그] {액션}
  명령어: {명령어}
  ┌─ 큐 상태 ──────────────────────────────────────
  │ 큐 길이: N개
  │ 큐 내용 (순서대로):
  │   [1] COMMAND_1
  │        └─ 우선순위: X, Pending: 예/아니오
  ├─ 시스템 상태 ──────────────────────────────────
  │ RUNNING 상태: true/false
  │ 처리 중: true/false 
  ├─ Pending 명령어 ───────────────────────────────
  │ Pending 개수: N개
  └────────────────────────────────────────────────
═══════════════════════════════════════════════════════
```
