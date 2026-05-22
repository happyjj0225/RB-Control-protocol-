import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../models/detection_summary.dart';
import 'config_service.dart';
import 'local_db_service.dart';

/// Bridge 중계서버와 HTTP 통신하는 서비스.
/// 모든 이벤트/생산 기록은 먼저 로컬 SQLite에 저장(source of truth)하고,
/// 중계서버에 동기화한다. 서버가 꺼져 있어도 데이터 손실 없음.
class BridgeService {
  static final BridgeService _instance = BridgeService._internal();
  static BridgeService get instance => _instance;
  BridgeService._internal();

  String _bridgeUrl = 'http://192.168.5.100:9000';
  String _storeId = 'default';
  String _storeName = 'KS타워';
  bool _enabled = true;
  final HttpClient _httpClient = HttpClient();
  Timer? _retryTimer;
  Timer? _heartbeatTimer;
  int _retryCount = 0;

  // 연결 상태
  bool _isConnected = false;
  bool _wasConnected = false; // 이전 연결 상태 (재연결 감지용)
  final StreamController<bool> _connectionController =
      StreamController<bool>.broadcast();
  bool get isConnected => _isConnected;
  Stream<bool> get connectionStream => _connectionController.stream;

  // 설정 폴링
  Timer? _configTimer;

  // 비전 감지 결과
  Timer? _detectionTimer;
  DetectionSummary _latestDetection = const DetectionSummary();
  final StreamController<DetectionSummary> _detectionController =
      StreamController<DetectionSummary>.broadcast();
  DetectionSummary get latestDetection => _latestDetection;
  Stream<DetectionSummary> get detectionStream => _detectionController.stream;

  // 로컬 DB
  final LocalDbService _localDb = LocalDbService.instance;

  String get storeId => _storeId;
  String get storeName => _storeName;

  // 매장 정보 변경 스트림 (헤더 위젯 등에서 구독)
  final StreamController<String> _storeNameController =
      StreamController<String>.broadcast();
  Stream<String> get storeNameStream => _storeNameController.stream;

  /// 초기화 - Bridge 서버 URL 및 매장 ID 설정
  void configure({
    required String bridgeUrl,
    String storeId = 'default',
    bool enabled = true,
  }) {
    _bridgeUrl = bridgeUrl.endsWith('/')
        ? bridgeUrl.substring(0, bridgeUrl.length - 1)
        : bridgeUrl;
    _storeId = storeId;
    _enabled = enabled;
    if (_enabled) {
      _startSyncTimer();
      _startHeartbeat();
      _startDetectionPolling();
      _startConfigPolling();
      // 시작 시 즉시 동기화 시도
      _syncToServer();
      fetchStoreInfo();
      // 30일 이상 된 전송완료 데이터 정리
      _localDb.cleanup();
    }
  }

  /// 매장 정보는 로컬 기본값(_storeName) 사용 — 서버에서 가져오지 않음
  Future<void> fetchStoreInfo() async {
    // 로컬 기본값 사용 (서버 덮어쓰기 비활성화)
  }

  // ══════════════════════════════════════════════════════════════════════════
  // DATA SEND: 로컬 DB 저장 → 즉시 서버 전송 시도
  // ══════════════════════════════════════════════════════════════════════════

  /// 조리 이벤트 전송 (INPUT_START, OUTPUT_END 등)
  Future<void> sendEvent({
    required String eventId,
    required String timestamp,
    required String eventType,
    int? basketIndex,
    String? menuName,
    Map<String, dynamic>? details,
  }) async {
    if (!_enabled) return;

    final event = {
      'event_id': eventId,
      'timestamp': timestamp,
      'event_type': eventType,
      'basket_index': basketIndex,
      'menu_name': menuName,
      'details': details != null ? jsonEncode(details) : null,
    };

    // 1. 로컬 DB에 무조건 저장 (source of truth)
    await _localDb.insertEvent(event);

    // 2. 서버에 즉시 전송 시도
    if (_isConnected) {
      final success = await _postEvents([event]);
      if (success) {
        await _localDb.markEventsSynced([eventId]);
      }
    }
  }

  /// 생산 기록 전송
  Future<void> sendProduction({
    required String recordId,
    required String timestamp,
    required String menuName,
    required int cookTimeSec,
    int overcookTimeSec = 0,
    int? basketIndex,
  }) async {
    if (!_enabled) return;

    final record = {
      'record_id': recordId,
      'timestamp': timestamp,
      'menu_name': menuName,
      'cook_time_sec': cookTimeSec,
      'overcook_time_sec': overcookTimeSec,
      'basket_index': basketIndex,
    };

    // 1. 로컬 DB에 무조건 저장
    await _localDb.insertProduction(record);

    // 2. 서버에 즉시 전송 시도
    if (_isConnected) {
      final success = await _postProduction([record]);
      if (success) {
        await _localDb.markProductionSynced([recordId]);
      }
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // SYNC: 로컬 DB에서 미전송 데이터를 배치로 중계서버에 동기화
  // ══════════════════════════════════════════════════════════════════════════

  /// 미전송 데이터를 중계서버에 배치 전송
  Future<void> _syncToServer() async {
    if (!_isConnected) return;

    // 이벤트 동기화 (100건씩)
    while (true) {
      final unsyncedEvents = await _localDb.getUnsyncedEvents(limit: 100);
      if (unsyncedEvents.isEmpty) break;

      final batch = unsyncedEvents
          .map(
            (e) => {
              'event_id': e['event_id'],
              'timestamp': e['timestamp'],
              'event_type': e['event_type'],
              'basket_index': e['basket_index'],
              'menu_name': e['menu_name'],
              'details': e['details'],
            },
          )
          .toList();

      final success = await _postEvents(batch);
      if (success) {
        final ids = unsyncedEvents.map((e) => e['event_id'] as String).toList();
        await _localDb.markEventsSynced(ids);
        debugPrint('[BridgeService] Synced ${ids.length} events');
      } else {
        break; // 서버 연결 끊김 - 다음 주기에 재시도
      }
    }

    // 생산 기록 동기화 (100건씩)
    while (true) {
      final unsyncedProd = await _localDb.getUnsyncedProduction(limit: 100);
      if (unsyncedProd.isEmpty) break;

      final batch = unsyncedProd
          .map(
            (r) => {
              'record_id': r['record_id'],
              'timestamp': r['timestamp'],
              'menu_name': r['menu_name'],
              'cook_time_sec': r['cook_time_sec'],
              'overcook_time_sec': r['overcook_time_sec'],
              'basket_index': r['basket_index'],
            },
          )
          .toList();

      final success = await _postProduction(batch);
      if (success) {
        final ids = unsyncedProd.map((r) => r['record_id'] as String).toList();
        await _localDb.markProductionSynced(ids);
        debugPrint('[BridgeService] Synced ${ids.length} production records');
      } else {
        break;
      }
    }
  }

  // ── HTTP POST ──

  Future<bool> _postEvents(List<Map<String, dynamic>> events) async {
    return _post('/api/k1/events', {'store_id': _storeId, 'events': events});
  }

  Future<bool> _postProduction(List<Map<String, dynamic>> records) async {
    return _post('/api/k1/production', {
      'store_id': _storeId,
      'records': records,
    });
  }

  Future<bool> _post(String path, Map<String, dynamic> body) async {
    try {
      final uri = Uri.parse('$_bridgeUrl$path');
      final request = await _httpClient.postUrl(uri);
      request.headers.set('Content-Type', 'application/json; charset=utf-8');
      request.add(utf8.encode(jsonEncode(body)));
      final response = await request.close().timeout(
        const Duration(seconds: 5),
      );
      final statusCode = response.statusCode;
      if (statusCode >= 200 && statusCode < 300) {
        await response.drain<void>();
        _retryCount = 0;
        return true;
      }
      // 실패 시 응답 body 출력
      final respBody = await response.transform(utf8.decoder).join();
      debugPrint('[BridgeService] POST $path → HTTP $statusCode: $respBody');
      return false;
    } catch (e) {
      debugPrint('[BridgeService] POST $path exception: $e');
      _retryCount++;
      return false;
    }
  }

  // ── Sync Timer (30초마다 미전송 데이터 동기화) ──

  void _startSyncTimer() {
    _retryTimer?.cancel();
    _retryTimer = Timer.periodic(const Duration(seconds: 30), (_) async {
      if (_isConnected) {
        await _syncToServer();
      }
    });
  }

  // ── Detection Polling ──

  void _startDetectionPolling() {
    _detectionTimer?.cancel();
    _detectionTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      _fetchDetections();
    });
    _fetchDetections();
  }

  Future<void> _fetchDetections() async {
    try {
      final uri = Uri.parse('$_bridgeUrl/api/vision/detections/latest');
      final request = await _httpClient.getUrl(uri);
      final response = await request.close().timeout(
        const Duration(seconds: 3),
      );
      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        final json = jsonDecode(body) as Map<String, dynamic>;
        _latestDetection = DetectionSummary.fromJson(json);
        _detectionController.add(_latestDetection);
      }
    } catch (_) {
      // Silently ignore - detection polling is best-effort
    }
  }

  // ── Config Polling (read-only, central server manages config) ──

  void _startConfigPolling() {
    _configTimer?.cancel();
    fetchConfig();
    // Poll every 15s as backup; primary updates come via WebSocket config_updated
    _configTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      fetchConfig();
    });
  }

  /// Bridge 서버에서 매장 설정 가져오기 → ConfigService에 적용 (read-only)
  Future<bool> fetchConfig() async {
    try {
      final uri = Uri.parse('$_bridgeUrl/api/stores/$_storeId/config');
      final request = await _httpClient.getUrl(uri);
      final response = await request.close().timeout(
        const Duration(seconds: 5),
      );
      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        final json = jsonDecode(body) as Map<String, dynamic>;
        final config = json['config'] as Map<String, dynamic>?;
        if (config != null) {
          ConfigService.applyRemoteConfig(config);
          debugPrint(
            '[BridgeService] Server config applied (store: $_storeId)',
          );
          return true;
        }
      }
    } catch (e) {
      // Config fetch 실패 반복 로그 생략
    }
    return false;
  }

  // ── Heartbeat ──

  void _startHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      _sendPing();
    });
    _sendPing();
  }

  Future<void> _sendPing() async {
    try {
      final uri = Uri.parse('$_bridgeUrl/api/ping');
      final request = await _httpClient.postUrl(uri);
      request.headers.set('Content-Type', 'application/json; charset=utf-8');
      request.add(
        utf8.encode(jsonEncode({'source': 'k1', 'store_id': _storeId})),
      );
      final response = await request.close().timeout(
        const Duration(seconds: 5),
      );
      final ok = response.statusCode >= 200 && response.statusCode < 300;

      // 응답 body에서 resync 플래그 확인
      if (ok) {
        try {
          final body = await response.transform(utf8.decoder).join();
          final json = jsonDecode(body) as Map<String, dynamic>;
          final resync = json['resync'] as bool? ?? false;
          if (resync) {
            debugPrint('[BridgeService] Server requested resync!');
            await _checkAndResync();
            _syncToServer();
          }
        } catch (parseErr) {
          debugPrint('[BridgeService] Ping response parse error: $parseErr');
        }
      } else {
        await response.drain<void>();
        debugPrint('[BridgeService] Ping failed: HTTP ${response.statusCode}');
      }

      if (ok != _isConnected) {
        _wasConnected = _isConnected;
        _isConnected = ok;
        _connectionController.add(_isConnected);
        debugPrint(
          '[BridgeService] Connection changed: $_isConnected (url=$_bridgeUrl)',
        );

        // 재연결 감지 → Bridge DB 리셋 여부 확인 후 동기화
        if (_isConnected && !_wasConnected) {
          debugPrint('[BridgeService] Reconnected! Checking sync state...');
          await _checkAndResync();
          _syncToServer();
        }
      }
    } catch (e) {
      // Ping 실패는 최초 1회만 로그
      if (_isConnected) {
        _wasConnected = true;
        _isConnected = false;
        _connectionController.add(false);
      }
    }
  }

  /// Bridge DB가 리셋되었는지 확인하고, 필요하면 K1 로컬 DB의 synced 플래그를 초기화
  Future<void> _checkAndResync() async {
    try {
      final uri = Uri.parse('$_bridgeUrl/api/k1/sync-check');
      final request = await _httpClient.getUrl(uri);
      final response = await request.close().timeout(
        const Duration(seconds: 5),
      );
      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        final json = jsonDecode(body) as Map<String, dynamic>;
        final bridgeProdCount = json['production_count'] as int? ?? 0;
        final bridgeEventCount = json['event_count'] as int? ?? 0;

        final localSyncedProd = await _localDb.syncedProductionCount();
        final localSyncedEvents = await _localDb.syncedEventCount();

        // Bridge DB에 데이터가 없는데 K1에는 전송완료 데이터가 있으면 → DB 리셋됨
        if (bridgeProdCount == 0 && localSyncedProd > 0) {
          debugPrint(
            '[BridgeService] Bridge production DB reset detected! '
            'Resetting $localSyncedProd synced production records...',
          );
          await _localDb.resetProductionSync();
        }
        if (bridgeEventCount == 0 && localSyncedEvents > 0) {
          debugPrint(
            '[BridgeService] Bridge events DB reset detected! '
            'Resetting $localSyncedEvents synced event records...',
          );
          await _localDb.resetEventSync();
        }
      }
    } catch (e) {
      debugPrint('[BridgeService] Sync check failed: $e');
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // K1 STATUS: 실시간 바스켓 상태 전송
  // ══════════════════════════════════════════════════════════════════════════

  /// 바스켓 상태 전송 (3초마다 호출)
  Future<void> sendStatus(Map<String, dynamic> status) async {
    if (!_enabled || !_isConnected) {
      // 미연결 시 반복 로그 생략
      return;
    }
    try {
      final ok = await _post('/api/k1/status', status);
      if (!ok) debugPrint('[BridgeService] sendStatus POST failed');
    } catch (e) {
      debugPrint('[BridgeService] sendStatus error: $e');
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // COMMAND LOG: 명령어 송수신 로그 전송
  // ══════════════════════════════════════════════════════════════════════════

  final List<Map<String, String>> _commandLogBuffer = [];

  /// 명령 로그 추가 (TX: 전송, RX: 수신)
  void addCommandLog(String direction, String message) {
    if (!_enabled) return;
    _commandLogBuffer.add({
      'ts': DateTime.now().toIso8601String(),
      'dir': direction,
      'msg': message,
    });
    // 버퍼가 20개 이상이면 즉시 전송
    if (_commandLogBuffer.length >= 20) {
      flushCommandLogs();
    }
  }

  /// 버퍼에 쌓인 명령 로그 전송
  Future<void> flushCommandLogs() async {
    if (!_isConnected || _commandLogBuffer.isEmpty) return;
    final logs = List<Map<String, String>>.from(_commandLogBuffer);
    _commandLogBuffer.clear();
    try {
      await _post('/api/k1/command-log', {'store_id': _storeId, 'logs': logs});
    } catch (_) {}
  }

  void dispose() {
    _retryTimer?.cancel();
    _heartbeatTimer?.cancel();
    _detectionTimer?.cancel();
    _configTimer?.cancel();
    _connectionController.close();
    _detectionController.close();
    _storeNameController.close();
    _httpClient.close();
  }

  /// 미전송 건수 (로컬 DB 기반)
  Future<int> get pendingEventCount async =>
      (await _localDb.pendingCounts())['events'] ?? 0;
  Future<int> get pendingProductionCount async =>
      (await _localDb.pendingCounts())['production'] ?? 0;
}
