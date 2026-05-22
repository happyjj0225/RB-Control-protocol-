# K1 Tablet - Web Dashboard API Structure

## Overview

K1 tablet does not communicate with the web dashboard directly.
It sends data to the Bridge server, and the web dashboard reads or subscribes to
that Bridge server.

```text
K1 Tablet App
  |
  | HTTP / WebSocket
  v
Bridge Server :9000
  |
  | DB / API / WebSocket broadcast
  v
Web Dashboard
```

Robot control is separate from dashboard communication.

```text
Robot control:
K1 -> Robot / Script Server
  - TCP 29999: robot dashboard command
  - TCP 30004: robot feedback
  - TCP 6601 : script command/status

Dashboard / monitoring:
K1 -> Bridge Server
  - HTTP 9000
  - WebSocket 9000
```

## Bridge URL

Configured in `lib/main.dart`.

```text
Windows: http://localhost:9000
Android: http://192.168.5.100:9000
```

Store ID:

```text
K1-DT-001
```

## Main Components

| Component | File | Role |
|---|---|---|
| Bridge HTTP client | `lib/services/bridge_service.dart` | Sends status, events, production, logs, heartbeat |
| Local sync DB | `lib/services/local_db_service.dart` | Stores events/production before server sync |
| Screen streaming | `lib/services/screen_capture_service.dart` | Sends K1 screen frames by WebSocket |
| App update | `lib/services/auto_update_service.dart` | Checks and downloads APK from Bridge |
| Runtime status source | `lib/pages/home_page.dart` | Builds basket/fryer/tray status payload |
| Robot command logs | `lib/services/tcp_service.dart` | Adds TCP TX/RX logs for dashboard |

## Control System Tech Stack

The control system is split into tablet, Bridge server, dashboard frontend,
vision backend, and robot/script communication.

| Area | Tech Stack | Role |
|---|---|---|
| K1 Tablet App | Flutter, Dart | Tablet UI, robot command control, recovery flow, local sync client |
| Android Native Layer | Kotlin, Android MethodChannel/EventChannel | Screen capture plugin for K1 screen streaming |
| Robot Command Port | TCP socket, Dobot Dashboard protocol | Sends robot commands such as `RunScript`, `Stop`, `ClearError`, `EnableRobot` |
| Robot Feedback Port | TCP socket, binary feedback packet | Reads robot mode, collision/error state, current robot feedback |
| Script Server Port | TCP socket, ASCII command protocol | Sends/receives production commands such as `INPUT`, `MOVE`, `OUTPUT`, `*_START`, `*_END` |
| Local Tablet DB | SQLite, `sqflite` | Offline storage for events and production records |
| Bridge API Server | Python, FastAPI, Uvicorn | Receives K1 status/events/production, exposes dashboard APIs, handles WebSocket relay |
| Bridge DB | SQLite | Stores events, production records, store config, dashboard data |
| Dashboard Frontend | React, Vite, TypeScript/JavaScript | Web UI for monitoring K1, production status, vision data, config |
| Realtime Dashboard Channel | WebSocket | Broadcasts live status/screen/vision updates to browser dashboard |
| Vision Backend | Python, FastAPI, OpenCV, YOLO/ONNX/TFLite | Camera capture and overcook detection |
| App Update | HTTP APK download, Android package installer | K1 checks version and downloads APK from Bridge |

Port summary:

| Port | Protocol | Owner | Purpose |
|---:|---|---|---|
| 29999 | TCP | Robot | Robot dashboard command port |
| 30004 | TCP | Robot | Robot binary feedback port |
| 6601 | TCP | Script server | Production command/status channel |
| 8080 | HTTP/WS | Vision backend | Vision API and frame/detection relay |
| 9000 | HTTP/WS | Bridge server | K1 API, dashboard API, WebSocket relay |
| 5173 | HTTP | Dashboard frontend | Vite development dashboard |

Simple role map:

```text
Flutter Tablet
  - controls robot
  - keeps local offline data
  - sends status/events to Bridge

Bridge Server
  - receives K1 data
  - stores data in SQLite
  - serves dashboard APIs
  - relays WebSocket streams

React Dashboard
  - reads Bridge data
  - subscribes to live WebSocket updates
  - displays K1/vision/production state

Vision Backend
  - captures camera frames
  - runs AI detection
  - sends detection result to Bridge
```

## Data Flow

### 1. Heartbeat

K1 sends heartbeat every 10 seconds.

```text
K1 -> Bridge
POST /api/ping
```

Request:

```json
{
  "source": "k1",
  "store_id": "K1-DT-001"
}
```

Purpose:

- Dashboard can determine whether K1 is online.
- Bridge can request K1 resync by returning `resync: true`.

Response example:

```json
{
  "resync": false
}
```

## K1 -> Bridge APIs

### POST `/api/k1/status`

Sends current real-time tablet state.

Frequency:

```text
About every 3 seconds
```

Used for:

- Basket status
- Manual fryer status
- Side fryer status
- Complete tray status
- Command queue
- Pending command list
- Operating mode

Example:

```json
{
  "store_id": "K1-DT-001",
  "baskets": [
    {
      "basket_index": 0,
      "menu_name": "Honey Combo",
      "is_cooking": true,
      "remaining_sec": 120,
      "is_overcooking": false,
      "overcook_sec": 0
    }
  ],
  "fryers": [
    {
      "type": "manual",
      "menu_name": "Original",
      "is_pre_frying": true,
      "is_cooking": true,
      "pre_fry_remaining_sec": 60,
      "cook_remaining_sec": 300,
      "is_overcooking": false,
      "overcook_sec": 0,
      "is_empty": false
    }
  ],
  "trays": [
    {
      "tray_index": 0,
      "menu_name": "Honey Combo",
      "sauce": "honey",
      "is_outputting": false,
      "is_empty": false
    }
  ],
  "queue": ["INPUT_0", "MOVE_1_2"],
  "pending": ["OUTPUT_1"],
  "operating_mode": "production"
}
```

Notes:

- This is best-effort real-time data.
- It is not stored in K1 local DB.
- If Bridge is disconnected, K1 skips sending this status.

### POST `/api/k1/events`

Sends operational events.

Frequency:

```text
Immediately when an event happens, or later by batch sync
```

Used for:

- Emergency stop
- Collision
- Input/output events
- Other operation events

Example:

```json
{
  "store_id": "K1-DT-001",
  "events": [
    {
      "event_id": "1714450000000_EMERGENCY_STOP",
      "timestamp": "2026-04-30T10:20:00.000",
      "event_type": "EMERGENCY_STOP",
      "basket_index": 0,
      "menu_name": "Honey Combo",
      "details": "{\"reason\":\"manual_button\"}"
    }
  ]
}
```

Sync behavior:

1. K1 always saves the event to local SQLite first.
2. If Bridge is connected, K1 immediately tries to upload it.
3. If upload succeeds, K1 marks it as `synced = 1`.
4. If upload fails, K1 retries later in batch sync.

### POST `/api/k1/production`

Sends production records.

Frequency:

```text
When production/output record is created, or later by batch sync
```

Example:

```json
{
  "store_id": "K1-DT-001",
  "records": [
    {
      "record_id": "prod_1714450000000",
      "timestamp": "2026-04-30T10:25:00.000",
      "menu_name": "Honey Combo",
      "cook_time_sec": 720,
      "overcook_time_sec": 15,
      "basket_index": 1
    }
  ]
}
```

Sync behavior is the same as events:

```text
Local SQLite -> Bridge upload -> mark synced
```

### POST `/api/k1/command-log`

Sends robot/script command logs.

Used for:

- TCP 6601 TX/RX command history
- Dashboard troubleshooting

Example:

```json
{
  "store_id": "K1-DT-001",
  "logs": [
    {
      "ts": "2026-04-30T10:30:00.000",
      "dir": "TX",
      "msg": "INPUT_0"
    },
    {
      "ts": "2026-04-30T10:30:01.000",
      "dir": "RX",
      "msg": "INPUT_START_0"
    }
  ]
}
```

Behavior:

- Logs are buffered in memory.
- K1 flushes them when the buffer grows or during status updates.

## K1 <- Bridge APIs

### GET `/api/stores/{store_id}/config`

K1 reads central store configuration from Bridge.

Frequency:

```text
At app start and every 15 seconds
```

Example:

```text
GET /api/stores/K1-DT-001/config
```

Expected response:

```json
{
  "config": {
    "menuConfig": {},
    "sideConfig": {},
    "globalSettings": {},
    "commandPriority": {},
    "aiScheduler": {}
  }
}
```

K1 applies the response through:

```text
ConfigService.applyRemoteConfig(config)
```

### GET `/api/k1/sync-check`

K1 checks whether Bridge DB was reset.

Frequency:

```text
When Bridge reconnects
```

Example response:

```json
{
  "production_count": 120,
  "event_count": 450
}
```

If Bridge count is `0` but K1 local DB has synced records, K1 assumes Bridge DB
was reset and changes local synced records back to unsynced so they can be
uploaded again.

### GET `/api/vision/detections/latest`

K1 polls latest vision detection summary.

Frequency:

```text
Every 3 seconds
```

Used for:

- Header detection display
- Vision status display

### GET `/api/app/version`

K1 checks latest APK version.

Used only on Android.

### GET `/api/app/download`

K1 downloads APK update.

Used only on Android when a newer version is available.

## WebSocket APIs

### `/ws/k1-screen`

K1 streams tablet screen frames to Bridge.

```text
K1 -> Bridge
ws://192.168.5.100:9000/ws/k1-screen
```

Message:

```json
{
  "type": "k1_frame",
  "image": "base64...",
  "width": 1280,
  "height": 800,
  "timestamp": "2026-04-30T10:35:00.000Z",
  "size": 123456
}
```

Platform behavior:

- Android: captures screen using MediaProjection native plugin.
- Windows: captures Flutter widget tree using `RenderRepaintBoundary`.

## Local DB Sync Model

K1 keeps important records locally first.

Stored locally:

- Events
- Production records

Not stored locally:

- Real-time status
- Command logs
- Screen frames
- Vision polling result

Local tables:

```text
events
production
```

Sync flag:

```text
synced = 0  not uploaded yet
synced = 1  uploaded successfully
```

Batch sync:

```text
Every 30 seconds when Bridge is connected
```

Batch size:

```text
100 records per request
```

## Failure Behavior

If Bridge server is down:

- Robot control continues.
- Real-time status is skipped.
- Events and production records are saved locally.
- Pending local records are uploaded when Bridge reconnects.

If Bridge DB is reset:

- K1 detects it through `/api/k1/sync-check`.
- K1 resets local `synced` flags.
- K1 uploads historical event/production records again.

## API Summary

| Direction | API | Frequency | Purpose |
|---|---|---:|---|
| K1 -> Bridge | `POST /api/ping` | 10 sec | Online heartbeat, resync request check |
| K1 -> Bridge | `POST /api/k1/status` | ~3 sec | Current basket/fryer/tray/queue state |
| K1 -> Bridge | `POST /api/k1/events` | Event/batch | Operation and error events |
| K1 -> Bridge | `POST /api/k1/production` | Record/batch | Production history |
| K1 -> Bridge | `POST /api/k1/command-log` | Buffered | TCP TX/RX logs |
| K1 <- Bridge | `GET /api/stores/{store_id}/config` | 15 sec | Central config |
| K1 <- Bridge | `GET /api/k1/sync-check` | Reconnect | Bridge DB reset detection |
| K1 <- Bridge | `GET /api/vision/detections/latest` | 3 sec | Latest vision summary |
| K1 <- Bridge | `GET /api/app/version` | Manual/startup | APK version check |
| K1 <- Bridge | `GET /api/app/download` | Update | APK download |
| K1 -> Bridge | `WS /ws/k1-screen` | Streaming | K1 screen mirroring |
