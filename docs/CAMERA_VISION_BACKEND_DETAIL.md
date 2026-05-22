# Camera / Vision Backend Detail

이 문서는 K1 시스템에서 카메라 영상이 오버쿡 감지와 대시보드 관제로 이어지는 흐름을 정리한다.

관련 구성은 두 가지로 나뉜다.

| 구분 | 위치 | 역할 |
|---|---|---|
| K1 Tablet 내장 Vision AI | `KYOCHON_K1_TABLET` | 태블릿 앱에서 카메라 프레임을 직접 분석하고 오버쿡 상태를 UI/조리 상태에 반영 |
| Vision Backend | `AI_Vision_Project/backend` | 별도 Python 서버가 카메라를 캡처하고 YOLO 감지 결과와 프레임을 Bridge/Dashboard로 전달 |

## 1. 전체 구조

```text
Camera
  |
  | frame
  v
Vision Runtime
  - K1 Tablet: Flutter camera / MediaProjection + ONNX/TFLite
  - Vision Backend: Python FastAPI + OpenCV/DepthAI + YOLO/ONNX
  |
  | detection result
  v
Bridge Server :9000
  - stores latest detection
  - broadcasts live frame/status to dashboard
  |
  | HTTP polling / WebSocket
  v
K1 Tablet / Web Dashboard
```

로봇 제어 포트(`29999`, `30004`, `6601`)와 카메라/관제 포트(`8080`, `9000`)는 역할이 분리되어 있다. Bridge나 Vision Backend가 끊겨도 로봇 TCP 제어 자체는 별도 경로로 계속 동작할 수 있다.

## 2. Camera Input 방식

### 2.1 K1 Tablet 내부 카메라 분석

K1 앱에는 `VisionAiWidget`과 `VisionAiService`가 있다.

| 파일 | 역할 |
|---|---|
| `lib/widgets/vision_ai_widget.dart` | 카메라 목록 조회, 프리뷰, 실시간 프레임 스트림, 바운딩 박스 UI |
| `lib/services/vision_ai_service.dart` | YOLO 모델 로딩, ONNX/TFLite 추론, 후처리, 오버쿡 결과 생성 |

카메라 위젯의 기본 흐름:

```text
availableCameras()
  -> CameraController 초기화
  -> startImageStream()
  -> CameraImage 변환
  -> JPEG bytes
  -> VisionAiService.analyzeImage()
  -> OvercookAnalysisResult
  -> UI 결과/바운딩 박스 표시
```

지원하는 프레임 포맷:

| 포맷 | 사용 플랫폼/상황 | 처리 |
|---|---|---|
| `bgra8888` | Windows/iOS 계열 카메라 스트림 | `img.Image.fromBytes(..., ChannelOrder.bgra)` |
| `yuv420` | Android 카메라 스트림 | YUV -> RGB 직접 변환 |
| `nv21` | Android 일부 카메라 스트림 | NV21 -> RGB 직접 변환 |

JPEG 인코딩은 `compute()`로 별도 isolate에서 실행한다. UI 스레드가 프레임 변환 때문에 막히는 것을 줄이기 위한 처리다.

### 2.2 MediaProjection 기반 입력

운영 환경에서는 조리기 상단 IP 카메라 화면을 태블릿이 이미 표시하는 경우가 있다. 이 경우 별도 카메라 SDK를 붙이지 않고 Android `MediaProjection`으로 화면 프레임을 캡처하는 방식도 사용한다.

```text
Android MediaProjection permission
  -> VirtualDisplay
  -> ImageReader
  -> Bitmap/JPEG/Base64
  -> Flutter EventChannel
  -> VisionAiService.analyzeImage()
```

이 방식의 장점:

| 장점 | 설명 |
|---|---|
| SDK 의존성 감소 | IP 카메라/제조사 SDK를 앱에 직접 붙이지 않아도 됨 |
| 기존 화면 재사용 | 이미 태블릿에 표시 중인 카메라 화면을 그대로 분석 가능 |
| 배포 단순화 | 카메라 스트림 주소/인증/코덱 차이를 앱 로직에서 덜 다룸 |

주의할 점:

- Android 화면 캡처 권한이 필요하다.
- 캡처 대상 화면이 실제 카메라 영상이어야 한다.
- 화면 해상도, 회전, letterbox 여부가 바운딩 박스 좌표 보정에 영향을 준다.

## 3. Vision AI 추론 엔진

K1 앱은 플랫폼에 따라 추론 엔진을 분리한다.

| 플랫폼 | 엔진 | 모델 | 입력 레이아웃 |
|---|---|---|---|
| Windows / Linux / macOS | ONNX Runtime | `assets/models/overcook_yolo.onnx` | BCHW `[1, 3, 640, 640]` |
| Android / Mobile | TFLite | `assets/models/overcook_yolo.tflite` | BHWC `[1, 640, 640, 3]` |

초기화 흐름:

```text
VisionAiService.initialize()
  -> desktop이면 _initializeOnnx()
  -> mobile이면 _initializeTfLite()
  -> assets/models/* 를 app document directory로 복사
  -> labels.txt 로드
```

모델 출력은 YOLOv8 기준 `[1, 7, 8400]` 형태로 처리한다.

```text
channel 0-3: cx, cy, w, h
channel 4-6: normal / warning / overcook class probability
```

주요 설정:

| 항목 | 값 |
|---|---:|
| 입력 크기 | `640 x 640` |
| confidence threshold | `0.5` |
| IoU threshold | `0.4` |
| class | `normal`, `warning`, `overcook` |

## 4. 후처리와 오탐 방지

YOLO가 분류는 잘하지만 바운딩 박스를 크게 잡는 경우가 있어, K1 앱은 색상 기반 치킨 영역 검출을 함께 사용한다.

```text
YOLO inference
  -> 가장 높은 class/confidence 선택
  -> 색상 기반 치킨 영역 탐색
  -> 색상 영역이 있으면 해당 박스에 YOLO class 적용
  -> 색상 영역이 없으면 유효한 YOLO box만 사용
  -> box가 전체 이미지의 85~90%를 넘으면 제외
```

색상 기반 영역 검출:

1. 이미지를 `40 x 40` 그리드로 나눈다.
2. 각 셀에서 `3 x 3` 샘플 픽셀을 읽는다.
3. RGB/채도 조건으로 치킨 색상인지 판정한다.
4. 가장자리 1셀은 제외해 프레임/테두리 오탐을 줄인다.
5. BFS connected component labeling으로 붙어 있는 치킨 영역을 묶는다.
6. 전체 그리드의 3% 미만 컴포넌트는 노이즈로 제외한다.
7. 큰 박스 순으로 최대 5개까지 반환한다.

오탐 방지 조건:

| 필터 | 목적 |
|---|---|
| 너무 어두운 픽셀 제외 | 그림자/검은 배경 제거 |
| 너무 밝은 픽셀 제외 | 조명 반사 제거 |
| 낮은 채도 회색 제외 | 메탈 프라이어 제거 |
| 파란색 계열 제외 | UI/배경/비치킨 영역 제거 |
| 가장자리 마진 제외 | 카메라 프레임/테두리 오탐 방지 |
| 최소 컴포넌트 크기 | 작은 노이즈 제거 |
| 최대 박스 면적 제한 | 전체 화면 박스 방지 |

## 5. 실시간 처리 주기

K1 `VisionAiWidget`은 매 프레임을 모두 분석하지 않는다.

| 항목 | 값 |
|---|---:|
| 실시간 스트림 처리 간격 | 약 `800ms` |
| 목표 처리 속도 | 약 `1.2 FPS` |
| 타이머 fallback | `1000ms` 간격 |
| JPEG 품질 | `75` |

이유:

- 태블릿 발열과 배터리 소모를 줄인다.
- UI 프레임 드랍을 줄인다.
- 오버쿡 판별은 초고속 프레임 단위 반응보다 안정적인 주기 감지가 더 중요하다.

## 6. Vision Backend 구조

관제 시스템의 별도 Vision Backend는 Python 서버로 동작한다.

| 항목 | 내용 |
|---|---|
| Runtime | Python, FastAPI, Uvicorn |
| 영상 처리 | OpenCV |
| 카메라 | DepthAI SDK / Luxonis OAK-D Lite |
| 모델 | YOLOv8, ONNX |
| 기본 포트 | `8080` |
| Bridge 연동 | HTTP + WebSocket |

대표 파일 구조:

```text
AI_Vision_Project/backend/
  main.py              FastAPI entrypoint, WebSocket, status/frame API
  camera.py            camera open/grab_frame
  detector.py          YOLO/ONNX inference
  bridge_client.py     Bridge heartbeat, detection POST, frame relay
  recorder.py          circular recording buffer
  fire_detector.py     HSV fire detection
  models/
    frying_yolov8.onnx
```

Vision Backend 처리 흐름:

```text
Camera.open(width=1920, height=1080, fps=30)
  -> grab_frame()
  -> detector.detect(frame)
  -> detection list + inference_time_ms
  -> latest frame cache
  -> WebSocket /ws frame stream
  -> Bridge POST /api/vision/detections
  -> Bridge WS /ws/vision-feed relay
```

## 7. Vision Backend API / WebSocket

Vision Backend 쪽 대표 엔드포인트:

| API | 역할 |
|---|---|
| `GET /api/status` | 카메라, 모델, Bridge 연결 상태 조회 |
| `GET /api/frame/latest` | 최신 프레임을 base64 JPEG로 조회 |
| `WS /ws` | 실시간 프레임 + 추론 결과 스트리밍 |

Bridge 쪽 비전 연동:

| 방향 | API | 역할 |
|---|---|---|
| Vision -> Bridge | `POST /api/vision/detections` | 감지 결과 저장/갱신 |
| Vision -> Bridge | `WS /ws/vision-feed` | 비전 프레임 릴레이 |
| Browser -> Bridge | `WS /ws/live` | 대시보드 실시간 구독 |
| K1 -> Bridge | `GET /api/vision/detections/latest` | 최신 비전 요약 polling |

WebSocket frame 메시지 예:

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
        "class_id": 1,
        "class_name": "overcooked",
        "class_name_ko": "오버쿡",
        "confidence": 0.94,
        "bbox": {"x": 100, "y": 200, "width": 240, "height": 180},
        "zone_id": "basket_1"
      }
    ],
    "inference_time_ms": 45.0
  },
  "stats": {
    "fps": 15.0,
    "total_frames": 1000
  }
}
```

## 8. Bridge / Dashboard 반영

Bridge는 비전 결과를 저장하고 대시보드에 브로드캐스트한다.

```text
Vision Backend
  -> POST /api/vision/detections
  -> Bridge SQLite vision_detections
  -> WSManager.broadcast(type=vision_frame / detection update)
  -> Web Dashboard MonitorTab / CameraView
```

K1 앱은 Bridge의 최신 비전 요약을 3초마다 조회한다.

```text
BridgeService._startDetectionPolling()
  -> every 3 sec
  -> GET /api/vision/detections/latest
  -> DetectionSummary.fromJson()
  -> detectionStream broadcast
```

이 데이터는 대시보드/헤더/상태 표시용이다. 조리 타이머 기반 오버쿡 시간과 생산 기록은 K1 앱 내부 상태와 `ProductionDataService`가 별도로 관리한다.

## 9. 장애 처리

| 장애 | 처리 |
|---|---|
| 카메라 없음 | K1 UI에 "연결된 카메라가 없습니다" 표시, 재시도 버튼 제공 |
| 카메라 스트림 실패 | 타이머 기반 `takePicture()` 분석으로 fallback |
| 모델 파일 없음 | `unknown` 결과 반환, "모델 미로드" 표시 |
| ONNX/TFLite 추론 실패 | 오류 메시지와 `unknown` 상태 반환 |
| Bridge 단절 | 비전 polling/관제 업데이트만 중단, 로봇 제어는 별도 TCP 경로 유지 |
| Vision Backend 단절 | 대시보드 비전 프레임/감지 갱신 중단, K1 조리 상태는 자체 타이머로 계속 진행 |

## 10. 운영 체크리스트

카메라/비전 이상 시 순서대로 확인한다.

1. 카메라 전원/USB/네트워크 연결 확인
2. K1 앱에서 카메라 목록이 잡히는지 확인
3. 모델 파일 존재 확인
   - `assets/models/overcook_yolo.onnx`
   - `assets/models/overcook_yolo.tflite`
   - `assets/models/labels.txt`
4. Android 화면 캡처 방식이면 MediaProjection 권한 확인
5. Bridge 연결 확인
   - `http://192.168.5.100:9000/api/vision/detections/latest`
6. Vision Backend 사용 시 8080 상태 확인
   - `GET /api/status`
   - `GET /api/frame/latest`
7. Dashboard WebSocket 수신 확인
   - Bridge `WS /ws/live`
   - Vision relay `WS /ws/vision-feed`

## 11. 면접/문서용 요약

| Component | Tech Stack | Role |
|---|---|---|
| Realtime Dashboard Channel | WebSocket | Broadcasts live status, K1 screen, camera frame, and vision detection updates to the browser dashboard |
| Vision Backend | Python, FastAPI, OpenCV, DepthAI, YOLOv8/ONNX | Captures camera frames, runs overcook detection, and relays frame/detection data to Bridge |
| K1 Local Vision AI | Flutter, camera plugin, ONNX Runtime, TFLite, image package | Runs local overcook inference from tablet camera/screen frames and displays detection results |

핵심 설명:

```text
카메라 영상은 K1 태블릿 내부 분석 또는 별도 Vision Backend 분석 두 경로로 처리된다.
K1 내부 분석은 ONNX/TFLite 듀얼 런타임으로 플랫폼별 추론을 수행하고,
Vision Backend는 Python FastAPI 서버가 카메라 프레임을 캡처해 YOLO 감지 결과를 Bridge로 보낸다.
Bridge는 최신 감지 결과를 저장하고 WebSocket으로 대시보드에 실시간 브로드캐스트한다.
```

