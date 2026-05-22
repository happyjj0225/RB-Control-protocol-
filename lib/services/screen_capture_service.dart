import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// K1 화면을 캡처하여 Bridge 서버에 WebSocket 스트리밍하는 서비스.
/// Android: 네이티브 MediaProjection API (ScreenCapturePlugin)
/// Windows: RenderRepaintBoundary 캡처 (Flutter 위젯 트리)
class ScreenCaptureService {
  static final ScreenCaptureService _instance = ScreenCaptureService._internal();
  static ScreenCaptureService get instance => _instance;
  ScreenCaptureService._internal();

  static const _methodChannel = MethodChannel('com.kyochon.k1/screen_capture');
  static const _eventChannel = EventChannel('com.kyochon.k1/screen_capture_frames');

  String _bridgeUrl = '';
  bool _streaming = false;
  WebSocket? _ws;
  StreamSubscription? _frameSubscription;
  Timer? _reconnectTimer;

  // Windows fallback
  GlobalKey? _boundaryKey;
  Timer? _captureTimer;
  int _captureIntervalMs = 200; // Windows: 5fps

  int _frameCount = 0;
  DateTime _fpsStart = DateTime.now();
  double _currentFps = 0;
  double get currentFps => _currentFps;

  /// 초기화 및 캡처 시작
  Future<void> configure({
    required String bridgeUrl,
    GlobalKey? boundaryKey,
    bool enabled = true,
    int intervalMs = 100,
    int quality = 65,
    double scale = 0.5,
  }) async {
    _bridgeUrl = bridgeUrl.endsWith('/')
        ? bridgeUrl.substring(0, bridgeUrl.length - 1)
        : bridgeUrl;
    _boundaryKey = boundaryKey;

    if (!enabled) return;

    if (Platform.isAndroid) {
      // Android: MediaProjection
      try {
        await _methodChannel.invokeMethod('startCapture', {
          'intervalMs': intervalMs,
          'quality': quality,
          'scale': scale,
        });
        await _connectWebSocket();
        _listenFrames();
      } catch (e) {
        debugPrint('ScreenCapture: Android 시작 실패: $e');
      }
    } else if (Platform.isWindows && boundaryKey != null) {
      // Windows: RenderRepaintBoundary 폴백
      _captureIntervalMs = 200; // 5fps
      debugPrint('ScreenCapture: Windows RenderRepaintBoundary 모드 (${1000 ~/ _captureIntervalMs}fps)');
      await _connectWebSocket();
      _startWindowsCapture();
    } else {
      debugPrint('ScreenCapture: 이 플랫폼에서는 미지원');
    }
  }

  /// Bridge 서버 WebSocket에 연결
  Future<void> _connectWebSocket() async {
    _ws?.close();
    _reconnectTimer?.cancel();

    try {
      final wsUrl = _bridgeUrl
          .replaceFirst('http://', 'ws://')
          .replaceFirst('https://', 'wss://');
      _ws = await WebSocket.connect('$wsUrl/ws/k1-screen')
          .timeout(const Duration(seconds: 5));
      _streaming = true;
      debugPrint('ScreenCapture: WebSocket 연결됨');

      _ws!.listen(
        (_) {},
        onDone: () {
          debugPrint('ScreenCapture: WebSocket 끊김, 재연결 예약');
          _streaming = false;
          _scheduleReconnect();
        },
        onError: (e) {
          debugPrint('ScreenCapture: WebSocket 에러: $e');
          _streaming = false;
          _scheduleReconnect();
        },
      );
    } catch (e) {
      // WebSocket 연결 실패 반복 로그 생략
      _streaming = false;
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 3), () {
      _connectWebSocket();
    });
  }

  // ── Android: MediaProjection EventChannel ──

  void _listenFrames() {
    _frameSubscription?.cancel();
    _frameSubscription = _eventChannel
        .receiveBroadcastStream()
        .listen((dynamic data) {
      if (!_streaming || _ws == null) return;

      try {
        final frame = data as Map<dynamic, dynamic>;
        final message = jsonEncode({
          'type': 'k1_frame',
          'image': frame['image'],
          'width': frame['width'],
          'height': frame['height'],
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'size': frame['size'],
        });
        _ws!.add(message);
        _updateFps();
      } catch (e) {
        debugPrint('ScreenCapture: 프레임 전송 실패: $e');
      }
    }, onError: (e) {
      debugPrint('ScreenCapture: EventChannel 에러: $e');
    });
  }

  // ── Windows: RenderRepaintBoundary 캡처 ──

  void _startWindowsCapture() {
    _captureTimer?.cancel();
    _captureTimer = Timer.periodic(
      Duration(milliseconds: _captureIntervalMs),
      (_) => _captureWindowsFrame(),
    );
  }

  Future<void> _captureWindowsFrame() async {
    if (!_streaming || _ws == null || _boundaryKey == null) return;

    try {
      final boundary = _boundaryKey!.currentContext?.findRenderObject()
          as RenderRepaintBoundary?;
      if (boundary == null || !boundary.hasSize) return;

      final image = await boundary.toImage(pixelRatio: 0.5);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      if (byteData == null) return;

      final base64Image = base64Encode(byteData.buffer.asUint8List());
      final message = jsonEncode({
        'type': 'k1_frame',
        'image': base64Image,
        'width': image.width,
        'height': image.height,
        'timestamp': DateTime.now().toUtc().toIso8601String(),
        'size': byteData.lengthInBytes,
      });
      _ws!.add(message);
      _updateFps();
    } catch (e) {
      // 캡처 실패 무시 (창 최소화 등)
    }
  }

  void _updateFps() {
    _frameCount++;
    final now = DateTime.now();
    final elapsed = now.difference(_fpsStart).inMilliseconds;
    if (elapsed >= 1000) {
      _currentFps = _frameCount * 1000 / elapsed;
      _frameCount = 0;
      _fpsStart = now;
    }
  }

  void stop() {
    _frameSubscription?.cancel();
    _frameSubscription = null;
    _captureTimer?.cancel();
    _captureTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _ws?.close();
    _ws = null;
    _streaming = false;

    if (Platform.isAndroid) {
      _methodChannel.invokeMethod('stopCapture').catchError((_) {});
    }
  }

  void dispose() {
    stop();
  }
}
