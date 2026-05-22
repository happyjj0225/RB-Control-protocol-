import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'tcp_io.dart';
import '../config/tcp_config.dart';
import '../services/config_service.dart';
import '../services/log_service.dart';
import '../services/bridge_service.dart';
import '../models/robot_feedback_data.dart';

class TcpService {
  // 싱글톤 인스턴스
  static TcpService? _instance;
  static TcpService get instance {
    _instance ??= TcpService._internal();
    return _instance!;
  }

  TcpService._internal();

  Socket? _commandSocket;
  Socket? _motionSocket;
  Socket? _feedbackSocket;
  Socket? _serverSocket; // 6601 포트로 메시지를 보내는 소켓
  ServerSocket? _serverListener; // 서버로 메시지를 받는 리스너
  Socket? _pythonParserSocket; // Python numpy 파서 서버 소켓
  Process? _pythonServerProcess; // Python 서버 프로세스

  final StreamController<String> _commandController =
      StreamController<String>.broadcast();
  final StreamController<String> _feedbackController =
      StreamController<String>.broadcast();
  final StreamController<RobotFeedbackData> _robotFeedbackDataController =
      StreamController<RobotFeedbackData>.broadcast(); // 파싱된 로봇 피드백 데이터
  final StreamController<String> _serverController =
      StreamController<String>.broadcast();
  // OUT_1_OFF / OUT_2_OFF 전용 스트림 (빈번하게 들어와 일반 명령 처리와 분리)
  final StreamController<String> _outOffController =
      StreamController<String>.broadcast();
  final StreamController<int> _queueUpdateController =
      StreamController<int>.broadcast();
  final StreamController<String> _commandSentController =
      StreamController<String>.broadcast(); // 명령어 전송 이벤트
  final StreamController<String> _serverListenerController =
      StreamController<String>.broadcast(); // 서버 리스너로 받은 메시지
  final StreamController<bool> _robotConnectionController =
      StreamController<bool>.broadcast(); // 로봇 연결 상태 변경
  final StreamController<bool> _robotFeedbackConnectionController =
      StreamController<bool>.broadcast(); // 로봇 피드백 연결 상태 변경
  final StreamController<bool> _serverConnectionController =
      StreamController<bool>.broadcast(); // 6601 서버 연결 상태 변경
  final StreamController<void> _resetBasket1UnavailableController =
      StreamController<void>.broadcast(); // 1번 바스켓 사용불가 해제 이벤트
  final StreamController<void> _emergencyStopController =
      StreamController<void>.broadcast(); // 비상정지/충돌 감지 이벤트
  final StreamController<bool> _runningStateController =
      StreamController<bool>.broadcast(); // RUNNING 상태 변경 이벤트
  final StreamController<void> _collisionClearedController =
      StreamController<void>.broadcast(); // 충돌/비상정지 복구 완료 이벤트
  final StreamController<void> _gripErrorController =
      StreamController<void>.broadcast(); // 그리퍼 에러 감지 이벤트

  bool _isConnected = false;
  bool _isRobotConnected = false; // 로봇 명령어 포트 연결 상태
  bool _isRobotFeedbackConnected = false; // 로봇 피드백 포트 연결 상태
  bool _isServerConnected = false; // 6601 서버 연결 상태
  bool _isConnectingToServer = false; // 서버 연결 시도 중 플래그 (동시 연결 방지)
  bool _isRunning = false; // RUNNING 상태 여부
  int _errorStatus = 0; // 경보 상태 (0=없음, >0=있음)

  // 출력 중인 바스켓 추적 (OUTPUT_START 수신 시 추가, END 수신 시 제거)
  final Set<int> _outputtingBaskets = {};

  // 피드백 데이터 버퍼링
  List<int> _feedbackBuffer = [];
  String? _currentRobotMode; // 현재 로봇 모드 (중복 방지)
  bool _isScriptRunning = false; // 스크립트 실행 상태 (6601 재연결 제어용)
  bool _isRobotEnabled = false; // 로봇 활성화 상태 (robotMode == 5 또는 7)
  bool _usePythonParser =
      false; // Python numpy 파서 서버 사용 여부 (Unknown 오류 방지를 위해 Dart 파서 사용)
  static const int _pythonServerPort = 8888; // Python 서버 포트

  // 명령어 큐
  static const Duration _gripperCommandDelay = Duration(milliseconds: 100);
  static const Duration _recoveryCommandDelay = Duration(seconds: 1);

  final Queue<String> _commandQueue = Queue<String>();
  String? _lastExecutedCommand; // 마지막 실행된 명령어 추적
  String? _lastWorkCommand; // 마지막 실행된 작업 명령어 (OUTPUT, MOVE, INPUT 등 - 에러 복구용)
  String?
  _lastWorkCommandBeforeCollision; // 충돌 발생 시점의 작업 명령어 (재수행 시 원래 명령어 보존용)
  bool _lastCommandMotionEndReceived = false; // 마지막 명령어의 motion_end 수신 여부
  String? _reexecutionCommand; // 재수행할 명령어 (별도 슬롯, 큐에 넣지 않음 - 최우선 처리)
  bool _isProcessingQueue = false;
  bool _isQueuePaused = false; // 비상정지 시 큐 처리 일시정지 (명령어는 계속 쌓임)
  String? _lastSentMessage; // 마지막으로 전송한 메시지 (소켓 종료 디버깅용)
  VoidCallback? _onTrayInitCallback; // 복구 완료 시 완료 트레이 INIT 전송 콜백
  bool _waitingForInitOkay = false; // INIT_OKAY 대기 중 (큐 처리 보류)
  String? _lastReceivedMessage; // 마지막으로 수신한 메시지 (소켓 종료 디버깅용)
  bool _robotPortOccupied = false; // 로봇 29999 포트가 다른 클라이언트에 의해 점유 중
  Timer? _portOccupiedRetryTimer; // 포트 점유 시 자동 재시도 타이머
  bool _connectSuccessReceived = false; // Connect_Success 메시지 수신 여부
  Timer? _connectSuccessTimeoutTimer; // Connect_Success 타임아웃 타이머

  // 바스켓 오버쿡 상태 (명령 재수행 시 실시간 판단용)
  // home_page에서 매초 업데이트됨
  final List<bool> _basketOvercookStates = List.filled(6, false);
  final List<bool> _basketNeedsShaping = List.filled(6, false); // 성형 필요 여부
  final List<bool> _basketShapingCompleted = List.filled(6, false); // 성형 완료 여부
  bool _isBasket1Occupied = false; // 1번 바스켓 점유 상태 (성형 억제용)

  // 재전송을 위한 변수들 (파이썬 프로젝트와 동일)
  final Map<String, Map<String, dynamic>> _pendingCommands =
      {}; // {command: {'time': DateTime, 'retry_count': int}}
  Timer? _retryTimer; // 재전송 체크 타이머

  // 연결 상태 모니터링 타이머
  Timer? _robotConnectionTimer;
  Timer? _robotFeedbackConnectionTimer;
  Timer? _serverConnectionTimer; // 6601 서버 연결 모니터링 타이머
  Timer? _robotModeTimer; // RobotMode() 주기적 조회 타이머
  Timer? _scriptStatusTimer; // (비활성화됨) 스크립트 상태 조회 타이머
  bool _isScriptOn = false; // 스크립트 실행 상태 (6601 응답 기반)
  bool _manualScriptStopRequested = false;
  DateTime? _lastManualScriptStopAt;
  DateTime? _lastScriptOnTime; // 마지막 SCRIPT_ON 수신 시간 (폴링 비활성화 상태에서도 타임아웃/상태용)
  final StreamController<bool> _scriptStatusController =
      StreamController<bool>.broadcast(); // 스크립트 상태 스트림

  // 명령어 포트로 연결
  Future<bool> connectToRobot() async {
    // 웹 플랫폼에서는 TCP 소켓을 사용할 수 없음
    if (kIsWeb) {
      debugPrint('❌ 웹 플랫폼에서는 TCP 소켓 연결을 지원하지 않습니다.');
      debugPrint('   Android/iOS 디바이스에서 실행해주세요.');
      return false;
    }

    try {
      // 기존 연결이 있으면 먼저 종료
      await _commandSocket?.close();
      await _motionSocket?.close();
      _commandSocket = null;
      _motionSocket = null;
      _isRobotConnected = false;
      _robotPortOccupied = false; // 재연결 시 점유 플래그 리셋
      _portOccupiedRetryTimer?.cancel(); // 재시도 타이머 정리

      // 캐시 초기화 후 다시 로드 (최신 설정 보장)
      TcpConfig.clearCache();
      ConfigService.clearCache();

      // ConfigService를 직접 호출하여 강제 리로드
      final config = await ConfigService.loadTcpConfig(forceReload: true);
      debugPrint('═══════════════════════════════════════════════════════');
      debugPrint('로봇 연결 시도');
      debugPrint('  호스트: ${config.robotHost}');
      debugPrint('  포트: ${config.robotPort}');
      debugPrint('═══════════════════════════════════════════════════════');

      if (config.robotHost == '0.0.0.0' || config.robotHost.isEmpty) {
        debugPrint('❌ 잘못된 로봇 호스트 주소: ${config.robotHost}');
        debugPrint('   tcp_config.json 파일을 확인하세요.');
        debugPrint('   JSON 파일에서 robot.host가 192.168.5.1로 설정되어 있는지 확인하세요.');
        return false;
      }

      _commandSocket = await Socket.connect(
        config.robotHost,
        config.robotPort,
      ).timeout(const Duration(seconds: 3));

      _motionSocket = await Socket.connect(
        config.robotHost,
        config.robotMotionPort,
      ).timeout(const Duration(seconds: 3));

      _motionSocket!.listen(
        (data) {
          final message = utf8.decode(data);
          debugPrint('로봇 모션 포트로부터 수신: $message');
          _commandController.add(message);
        },
        onError: (error) {
          debugPrint('Motion socket error: $error');
          try {
            _motionSocket?.close();
          } catch (_) {}
          _motionSocket = null;
        },
        onDone: () {
          debugPrint('Motion socket closed');
          _motionSocket = null;
        },
      );

      _commandSocket!.listen(
        (data) {
          final message = utf8.decode(data);
          // "occupied" 응답: 이미 다른 연결이 점유 중 → 자동 재시도
          if (message.contains('occupied') ||
              message.contains('Connection refused')) {
            debugPrint('⚠️  로봇 29999 포트가 이미 점유 중 → 30초 후 자동 재시도');
            LogService.instance.system(
              '로봇 명령어 포트 점유 중',
              details: '30초 후 자동 재시도',
            );
            _robotPortOccupied = true;
            _isRobotConnected = false;
            if (!_robotConnectionController.isClosed) {
              _robotConnectionController.add(false);
            }
            // 점유된 소켓 즉시 정리
            try {
              _commandSocket?.close();
            } catch (e) {
              // ignore
            }
            _commandSocket = null;
            // 30초 후 자동 재시도 (로봇이 이전 연결 타임아웃할 때까지)
            _startPortOccupiedRetry();
            return;
          }
          // RobotMode() 로그는 출력하지 않음 (스팸 방지)
          if (!message.contains('RobotMode()')) {
            debugPrint('로봇 명령어 포트로부터 수신: $message');
          }
          _commandController.add(message);
        },
        onError: (error) {
          debugPrint('Command socket error: $error');
          _isRobotConnected = false;
          if (!_robotConnectionController.isClosed) {
            _robotConnectionController.add(false);
          }
          // 소켓 정리 (명시적으로 닫기)
          try {
            _commandSocket?.close();
          } catch (e) {
            // 이미 닫혔을 수 있음
          }
          _commandSocket = null;
        },
        onDone: () {
          debugPrint('Command socket closed');
          _isRobotConnected = false;
          if (!_robotConnectionController.isClosed) {
            _robotConnectionController.add(false);
          }
          // 소켓 정리 (명시적으로 닫기 - CLOSE_WAIT 방지)
          try {
            _commandSocket?.close();
          } catch (e) {
            // 이미 닫혔을 수 있음
          }
          _commandSocket = null;
        },
      );

      _isRobotConnected = true;
      if (!_robotConnectionController.isClosed) {
        _robotConnectionController.add(true);
      }
      debugPrint('✅ 로봇 명령어 포트 연결 성공: ${config.robotHost}:${config.robotPort}');
      LogService.instance.system(
        '로봇 명령어 포트 연결 성공',
        details: '${config.robotHost}:${config.robotPort}',
      );

      // 연결 상태 모니터링 시작
      _startRobotConnectionMonitoring();
      // RobotMode() 주기적 조회 시작
      _startRobotModePolling();

      return true;
    } catch (e) {
      debugPrint('❌ 로봇 연결 실패: $e');
      LogService.instance.error('로봇 연결 실패', details: '$e');
      _isRobotConnected = false;
      if (!_robotConnectionController.isClosed) {
        _robotConnectionController.add(false);
      }
      return false;
    }
  }

  // 피드백 포트로 연결
  Future<bool> connectToFeedback() async {
    // 웹 플랫폼에서는 TCP 소켓을 사용할 수 없음
    if (kIsWeb) {
      debugPrint('❌ 웹 플랫폼에서는 TCP 소켓 연결을 지원하지 않습니다.');
      debugPrint('   Android/iOS 디바이스에서 실행해주세요.');
      return false;
    }

    try {
      // 기존 연결이 있으면 먼저 종료
      await _feedbackSocket?.close();
      _feedbackSocket = null;
      _isRobotFeedbackConnected = false;

      // 캐시 초기화 후 다시 로드 (최신 설정 보장)
      TcpConfig.clearCache();
      ConfigService.clearCache();

      // ConfigService를 직접 호출하여 강제 리로드
      final config = await ConfigService.loadTcpConfig(forceReload: true);
      debugPrint('═══════════════════════════════════════════════════════');
      debugPrint('로봇 피드백 연결 시도');
      debugPrint('  호스트: ${config.robotHost}');
      debugPrint('  포트: ${config.robotFeedbackPort}');
      debugPrint('═══════════════════════════════════════════════════════');

      if (config.robotHost == '0.0.0.0' || config.robotHost.isEmpty) {
        debugPrint('❌ 잘못된 로봇 호스트 주소: ${config.robotHost}');
        debugPrint('   tcp_config.json 파일을 확인하세요.');
        debugPrint('   JSON 파일에서 robot.host가 192.168.5.1로 설정되어 있는지 확인하세요.');
        return false;
      }

      _feedbackSocket = await Socket.connect(
        config.robotHost,
        config.robotFeedbackPort,
      ).timeout(const Duration(seconds: 3));

      _feedbackSocket!.listen(
        (data) {
          // 피드백 데이터 버퍼에 추가
          _feedbackBuffer.addAll(data);

          // 1440 바이트 이상이면 파싱 시도
          while (_feedbackBuffer.length >= 1440) {
            final packet = _feedbackBuffer.sublist(0, 1440);
            _feedbackBuffer = _feedbackBuffer.sublist(1440);

            // 바이너리 데이터 파싱 (Python numpy 사용)
            if (_usePythonParser) {
              // Python numpy 파서 사용 (Windows/Android)
              _parseWithPython(packet);
            } else {
              // Dart 파서 사용 (폴백)
              final feedbackData = RobotFeedbackData.fromBytes(packet);
              if (feedbackData != null) {
                // 스크립트 실행 상태 확인 (ProgramState 기반, 파이썬 프로젝트와 동일)
                // ProgramState: 1.0 = Running, 0.0 = Not running
                // RobotMode can briefly report 5 while the script is still alive.
                // Treat either RobotMode 7 or ProgramState 1.0 as script running.
                _isScriptRunning = feedbackData.robotMode == 7;
                _handleParsedFeedbackData(feedbackData);
              }
            }
          }
        },
        onError: (error) {
          debugPrint('Feedback socket error: $error');
          _isRobotFeedbackConnected = false;
          if (!_robotFeedbackConnectionController.isClosed) {
            _robotFeedbackConnectionController.add(false);
          }
          // 소켓 정리 (명시적으로 닫기)
          try {
            _feedbackSocket?.close();
          } catch (e) {
            // 이미 닫혔을 수 있음
          }
          _feedbackSocket = null;
        },
        onDone: () {
          debugPrint('Feedback socket closed');
          _isRobotFeedbackConnected = false;
          if (!_robotFeedbackConnectionController.isClosed) {
            _robotFeedbackConnectionController.add(false);
          }
          // 소켓 정리 (명시적으로 닫기 - CLOSE_WAIT 방지)
          try {
            _feedbackSocket?.close();
          } catch (e) {
            // 이미 닫혔을 수 있음
          }
          _feedbackSocket = null;
        },
      );

      _isRobotFeedbackConnected = true;
      if (!_robotFeedbackConnectionController.isClosed) {
        _robotFeedbackConnectionController.add(true);
      }
      debugPrint(
        '✅ 로봇 피드백 포트 연결 성공: ${config.robotHost}:${config.robotFeedbackPort}',
      );
      LogService.instance.system(
        '로봇 피드백 포트 연결 성공',
        details: '${config.robotHost}:${config.robotFeedbackPort}',
      );

      // 연결 상태 모니터링 시작
      _startRobotFeedbackConnectionMonitoring();

      return true;
    } catch (e) {
      debugPrint('❌ 로봇 피드백 연결 실패: $e');
      LogService.instance.error('로봇 피드백 연결 실패', details: '$e');
      _isRobotFeedbackConnected = false;
      if (!_robotFeedbackConnectionController.isClosed) {
        _robotFeedbackConnectionController.add(false);
      }
      return false;
    }
  }

  // 명령어 포트 연결 (래퍼)
  Future<bool> connectToRobotFeedback() async {
    return await connectToFeedback();
  }

  // 명령어 포트 연결 해제
  Future<void> disconnectRobot() async {
    debugPrint('🔌 로봇 명령어 포트 연결 해제');
    _robotModeTimer?.cancel();
    _robotModeTimer = null;
    _robotConnectionTimer?.cancel();
    _robotConnectionTimer = null;
    try {
      await _commandSocket?.close();
      await _motionSocket?.close();
    } catch (e) {
      debugPrint('  연결 해제 중 오류: $e');
    }
    _commandSocket = null;
    _motionSocket = null;
    _isRobotConnected = false;
    if (!_robotConnectionController.isClosed) {
      _robotConnectionController.add(false);
    }
  }

  // 피드백 포트 연결 해제
  Future<void> disconnectRobotFeedback() async {
    debugPrint('🔌 로봇 피드백 포트 연결 해제');
    _robotFeedbackConnectionTimer?.cancel();
    _robotFeedbackConnectionTimer = null;
    try {
      await _feedbackSocket?.close();
    } catch (e) {
      debugPrint('  연결 해제 중 오류: $e');
    }
    _feedbackSocket = null;
    _isRobotFeedbackConnected = false;
    if (!_robotFeedbackConnectionController.isClosed) {
      _robotFeedbackConnectionController.add(false);
    }
  }

  // 6601 포트로 서버에 연결 (기본 전송 포트)
  Future<bool> connectToServer({String? host}) async {
    if (kIsWeb) {
      debugPrint('TCP sockets are not supported on web builds.');
      return false;
    }

    // 이미 연결 시도 중이면 대기
    if (_isConnectingToServer) {
      final timestamp = DateTime.now().toString().substring(11, 19);
      debugPrint('[$timestamp] ⚠️  서버 연결 시도 중... 대기');
      // 최대 2초 대기
      int waitCount = 0;
      while (_isConnectingToServer && waitCount < 20) {
        await Future.delayed(const Duration(milliseconds: 100));
        waitCount++;
      }
      if (_isConnectingToServer) {
        debugPrint('[$timestamp] ⚠️  서버 연결 시도 대기 시간 초과');
        return false;
      }
      // 연결이 완료되었으면 성공 반환
      if (_serverSocket != null && _isConnected) {
        return true;
      }
    }

    TcpConfigData? config;
    String? serverHost;
    int? serverPort;

    try {
      _isConnectingToServer = true;

      // 기존 연결이 있으면 먼저 확실히 종료 (FIN_WAIT_2, TIME_WAIT 상태 방지)
      if (_serverSocket != null) {
        final timestamp = DateTime.now().toString().substring(11, 19);
        debugPrint('[$timestamp] 🔌 기존 서버 연결 종료 중...');

        // 서버 연결 모니터링 중지
        _serverConnectionTimer?.cancel();
        _serverConnectionTimer = null;

        // 스크립트 상태 조회 중지
        _scriptStatusTimer?.cancel();
        _scriptStatusTimer = null;

        try {
          // 소켓을 닫기 전에 짧은 대기 (전송 중인 데이터 완료 대기)
          await Future.delayed(const Duration(milliseconds: 50));
          await _serverSocket!.close();
          debugPrint('[$timestamp] ✅ 기존 서버 소켓 닫기 완료');
        } catch (e) {
          debugPrint('[$timestamp] ⚠️  기존 서버 소켓 닫기 중 오류 (무시): $e');
        }
        _serverSocket = null;
        _isConnected = false;
        _isServerConnected = false;
        if (!_serverConnectionController.isClosed) {
          _serverConnectionController.add(false);
        }
        // FIN_WAIT_2, TIME_WAIT 상태가 정리되도록 충분히 대기 (1초)
        await Future.delayed(const Duration(milliseconds: 1000));
        debugPrint('[$timestamp] ✅ 기존 연결 정리 완료');
      }

      config = await TcpConfig.loadConfig();
      serverHost = host ?? config.serverHost;
      serverPort = config.serverPort;

      // 타임아웃 설정하여 빠른 실패 (메인 스레드 블로킹 방지)
      _serverSocket = await Socket.connect(
        serverHost,
        serverPort,
      ).timeout(const Duration(seconds: 3));
      _isConnected = true;

      _serverSocket!.listen(
        (data) {
          final message = utf8.decode(data);
          _lastReceivedMessage = message;

          // 원본 데이터 로그 (정규식 파싱 전에 순수하게 무엇이 왔는지 확인)
          final timestamp = DateTime.now().toString().substring(11, 19);
          final hexString = data
              .map((b) => b.toRadixString(16).padLeft(2, '0'))
              .join(' ');
          debugPrint(
            '[$timestamp] 📥 [원본 수신] 길이=${data.length} bytes, hex=[$hexString]',
          );
          debugPrint('[$timestamp] 📥 [원본 수신] UTF-8 문자열: "$message"');
          LogService.instance.system(
            '원본 수신: "$message" (${data.length} bytes)',
          );

          // 스크립트 상태는 RobotMode 피드백(30029)으로만 판단
          // 6601에서는 상태를 변경하지 않음
          // 원본 메시지를 그대로 사용 (파싱/정규화 없이)
          final upper = message.toUpperCase();

          if (upper.contains('OUT_1_OFF') || upper.contains('OUT_2_OFF')) {
            // OUT_OFF는 별도 스트림으로 전달 (원본 메시지 그대로)
            if (!_outOffController.isClosed) _outOffController.add(message);
          } else {
            // 원본 메시지를 그대로 전달
            if (!_serverController.isClosed) _serverController.add(message);
          }

          // 중요 응답 메시지 로그 기록 (START, END, MOTION_END)
          final shouldLog =
              message.contains('_START') ||
              message.contains('_END') ||
              message.contains('MOTION_END');
          if (shouldLog) {
            LogService.instance.response('서버 응답: $message');
            BridgeService.instance.addCommandLog('RX', message.trim());
          }

          // GRIP_ERROR 수신 → 그리퍼 에러 감지 (스크립트 자동 종료됨)
          if (upper.contains('GRIP_ERROR')) {
            debugPrint('[$timestamp] 🚨 GRIP_ERROR 수신: 그리퍼 에러 감지');
            debugPrint('  - 수행 중이던 명령어: $_lastWorkCommand');
            LogService.instance.error('그리퍼 에러 감지 (GRIP_ERROR)');
            // 수행 중이던 명령어 보존 (스크립트가 꺼지므로 재수행 슬롯에 저장)
            if (_lastWorkCommand != null &&
                _lastWorkCommand!.isNotEmpty &&
                !_lastCommandMotionEndReceived) {
              _reexecutionCommand = _lastWorkCommand;
              _pendingCommands.clear();
              setRunningState(false);
              debugPrint(
                '[$timestamp] 🔄 GRIP_ERROR: 수행 중이던 명령어 보존 → 재수행 슬롯: $_reexecutionCommand',
              );
            }
            if (!_gripErrorController.isClosed) {
              _gripErrorController.add(null);
            }
          }

          // INIT_OKAY 수신 → 대기 중이면 큐 처리 시작
          if (_waitingForInitOkay &&
              upper.contains('INIT_OUT') &&
              upper.contains('OKAY')) {
            _waitingForInitOkay = false;
            debugPrint('[$timestamp] ✅ INIT_OKAY 수신 → 큐 처리 시작');
            if (_commandQueue.isNotEmpty || _reexecutionCommand != null) {
              _processQueue();
            }
          }

          // Connect_Success 메시지 수신 확인
          if (message.contains('Connect_Success') ||
              message.contains('CONNECT_SUCCESS')) {
            final timestamp = DateTime.now().toString().substring(11, 19);
            _connectSuccessReceived = true;
            _connectSuccessTimeoutTimer?.cancel();
            _connectSuccessTimeoutTimer = null;
            debugPrint('[$timestamp] ✅ Connect_Success 메시지 수신 확인');
            LogService.instance.system('서버 연결 성공 (Connect_Success 수신)');

            // 재연결 시 pending_commands 클리어
            // (명령어는 큐에 아직 남아있으므로 _processQueue가 자연스럽게 재전송)
            if (_pendingCommands.isNotEmpty) {
              debugPrint(
                '[$timestamp] 🧹 재연결: pending_commands ${_pendingCommands.length}개 클리어',
              );
              debugPrint('  - 클리어 대상: ${_pendingCommands.keys.toList()}');
              debugPrint('  - 큐에 남은 명령어: ${_commandQueue.length}개 (재전송 대기)');
              _pendingCommands.clear();
            }
            // RUNNING 해제 (재연결 후 큐 처리 재개)
            if (_isRunning) {
              debugPrint('[$timestamp] 🔄 재연결: RUNNING 상태 해제 → 큐 처리 재개');
              setRunningState(false);
            }
            // 큐 처리 중 상태 해제 (이전 연결 실패로 stuck된 경우 복구)
            if (_isProcessingQueue) {
              debugPrint('[$timestamp] 🔄 재연결: _isProcessingQueue 강제 해제');
              _isProcessingQueue = false;
            }

            // Connect_Success 직후 완료 트레이 INIT 전송 (명령어보다 먼저)
            if (_onTrayInitCallback != null) {
              debugPrint(
                '[$timestamp] 📤 Connect_Success → 완료트레이 INIT 즉시 전송 (INIT_OKAY 대기 후 큐 처리)',
              );
              _waitingForInitOkay = true;
              _onTrayInitCallback!();
              // INIT_OKAY 타임아웃 (3초 후 큐 처리 강제 시작)
              Future.delayed(const Duration(seconds: 3), () {
                if (_waitingForInitOkay) {
                  final ts = DateTime.now().toString().substring(11, 19);
                  debugPrint('[$ts] ⚠️  INIT_OKAY 타임아웃 (3초) → 큐 처리 강제 시작');
                  _waitingForInitOkay = false;
                  if (_commandQueue.isNotEmpty || _reexecutionCommand != null) {
                    _processQueue();
                  }
                }
              });
            } else {
              // INIT 콜백 없으면 즉시 큐 처리
              if (_commandQueue.isNotEmpty || _reexecutionCommand != null) {
                debugPrint(
                  '[$timestamp] ▶️  재연결: 큐 처리 시작 (${_commandQueue.length}개 + 재수행: $_reexecutionCommand)',
                );
                _processQueue();
              }
            }
          }

          // SCRIPT_ON은 6601에서 수신되지만 스크립트 상태는 RobotMode(30029)로만 판단
        },
        onError: (error) {
          final timestamp = DateTime.now().toString().substring(11, 19);
          debugPrint('[$timestamp] ⚠️  Server socket error: $error');
          _isConnected = false;
          _isServerConnected = false;
          if (!_serverConnectionController.isClosed) {
            _serverConnectionController.add(false);
          }
          // 소켓 정리 (명시적으로 닫기 - FIN_WAIT_2, TIME_WAIT 방지)
          if (_serverSocket != null) {
            final socketToClose = _serverSocket;
            _serverSocket = null;
            // 비동기로 소켓 닫기 (await 사용 불가)
            Future.delayed(const Duration(milliseconds: 50), () async {
              try {
                await socketToClose?.close();
                debugPrint('[$timestamp] ✅ 서버 소켓 닫기 완료 (onError)');
              } catch (e) {
                debugPrint('[$timestamp] ⚠️  서버 소켓 닫기 중 오류 (무시): $e');
              }
            });
          }
          // 모니터링이 재연결을 시도함
        },
        onDone: () {
          final timestamp = DateTime.now().toString().substring(11, 19);
          debugPrint('[$timestamp] 🔌 Server socket closed (6601 포트 연결 종료)');
          debugPrint('  - 서버 측에서 연결을 끊었거나 네트워크 문제로 연결이 종료됨');
          if (_lastSentMessage != null) {
            debugPrint('  - 마지막 전송한 명령어: $_lastSentMessage');
          }
          if (_lastReceivedMessage != null) {
            debugPrint('  - 마지막 수신한 메시지: $_lastReceivedMessage');
          }
          debugPrint('  - 자동 재연결 모니터링이 재연결을 시도합니다');
          _isConnected = false;
          _isServerConnected = false;
          if (!_serverConnectionController.isClosed) {
            _serverConnectionController.add(false);
          }

          // 6601 연결 끊김 시 수행 중이던 명령어를 재수행 슬롯에 보존
          if (_lastWorkCommand != null &&
              _lastWorkCommand!.isNotEmpty &&
              !_lastCommandMotionEndReceived) {
            _reexecutionCommand = _lastWorkCommand;
            _pendingCommands.clear();
            setRunningState(false);
            debugPrint(
              '[$timestamp] 🔄 6601 연결 끊김: 수행 중이던 명령어 보존 → 재수행 슬롯: $_reexecutionCommand',
            );
          }

          // 소켓 정리 (명시적으로 닫기 - FIN_WAIT_2, CLOSE_WAIT, TIME_WAIT 방지)
          if (_serverSocket != null) {
            final socketToClose = _serverSocket;
            _serverSocket = null;
            // 비동기로 소켓 닫기 (await 사용 불가)
            Future.delayed(const Duration(milliseconds: 50), () async {
              try {
                await socketToClose?.close();
                debugPrint('[$timestamp] ✅ 서버 소켓 닫기 완료 (onDone)');
              } catch (e) {
                debugPrint('[$timestamp] ⚠️  서버 소켓 닫기 중 오류 (무시): $e');
              }
            });
          }
          // 모니터링이 재연결을 시도함
        },
      );

      // Connect_Success 메시지 대기 (타임아웃: 5초)
      _connectSuccessReceived = false;
      _connectSuccessTimeoutTimer?.cancel();
      final reconnectHost = host ?? serverHost; // 재연결 시 사용할 호스트 저장
      _connectSuccessTimeoutTimer = Timer(const Duration(seconds: 5), () {
        if (!_connectSuccessReceived) {
          final timestamp = DateTime.now().toString().substring(11, 19);
          debugPrint('[$timestamp] ⚠️  Connect_Success 메시지 타임아웃 (5초)');
          debugPrint('  - 서버 연결은 되었지만 Connect_Success를 받지 못함');
          debugPrint('  - 재연결 시도 중...');
          // 재연결 시도
          Future.delayed(const Duration(milliseconds: 500), () async {
            if (_isScriptRunning && !_connectSuccessReceived) {
              try {
                await disconnectServer();
                await Future.delayed(const Duration(milliseconds: 500));
                await connectToServer(host: reconnectHost);
              } catch (e) {
                debugPrint('[$timestamp] ❌ 재연결 시도 실패: $e');
              }
            }
          });
        }
      });

      _isServerConnected = true;
      if (!_serverConnectionController.isClosed) {
        _serverConnectionController.add(true);
      }
      // 서버 연결 모니터링 시작
      _startServerConnectionMonitoring();
      // 스크립트 상태 조회(GET_SCRIPT_STATUS) 폴링은 비활성화
      debugPrint('✅ 서버 연결 성공: $serverHost:$serverPort');
      _isConnectingToServer = false;
      return true;
    } catch (e) {
      config ??= await TcpConfig.loadConfig();
      serverHost ??= host ?? config.serverHost;
      serverPort ??= config.serverPort;

      // 연결 실패 시 기존 소켓도 확실히 정리
      if (_serverSocket != null) {
        try {
          await _serverSocket!.close();
        } catch (_) {
          // 이미 닫혔을 수 있음
        }
        _serverSocket = null;
      }

      // 연결 실패 로그 간소화
      debugPrint(
        '❌ 서버 연결 실패: $serverHost:$serverPort - ${e.toString().split('\n').first}',
      );
      _isConnected = false;
      _isServerConnected = false;
      _isConnectingToServer = false;
      if (!_serverConnectionController.isClosed) {
        _serverConnectionController.add(false);
      }
      return false;
    }
  }

  // 6601 서버 연결 끊기
  Future<void> disconnectServer() async {
    // Connect_Success 타임아웃 타이머 취소
    _connectSuccessTimeoutTimer?.cancel();
    _connectSuccessTimeoutTimer = null;
    _connectSuccessReceived = false;
    final timestamp = DateTime.now().toString().substring(11, 19);
    debugPrint('[$timestamp] 🔌 6601 서버 연결 끊기 시도...');

    // 서버 연결 모니터링 중지
    _serverConnectionTimer?.cancel();
    _serverConnectionTimer = null;

    // 스크립트 상태 조회 중지
    _scriptStatusTimer?.cancel();
    _scriptStatusTimer = null;

    try {
      if (_serverSocket != null) {
        // 소켓을 닫기 전에 짧은 대기 (전송 중인 데이터 완료 대기)
        await Future.delayed(const Duration(milliseconds: 50));
        await _serverSocket!.close();
        debugPrint('[$timestamp] ✅ 서버 소켓 닫기 완료');
      }
      _serverSocket = null;
      _isConnected = false;
      _isServerConnected = false;
      if (!_serverConnectionController.isClosed) {
        _serverConnectionController.add(false);
      }
      // FIN_WAIT_2, TIME_WAIT 상태가 정리되도록 대기
      await Future.delayed(const Duration(milliseconds: 500));
      debugPrint('[$timestamp] ✅ 6601 서버 연결 끊기 완료');
    } catch (e) {
      debugPrint('[$timestamp] ⚠️  6601 서버 연결 끊기 중 오류 (무시): $e');
      // 오류가 발생해도 상태는 정리
      _serverSocket = null;
      _isConnected = false;
      _isServerConnected = false;
      if (!_serverConnectionController.isClosed) {
        _serverConnectionController.add(false);
      }
    }
  }

  // 서버 소켓 시작 (K1 시스템에서 메시지 수신 또는 시뮬레이터용)
  Future<bool> startServerListener() async {
    if (kIsWeb) {
      debugPrint('TCP server sockets are not supported on web builds.');
      return false;
    }

    try {
      // 이미 리스너가 실행 중이면 리턴
      if (_serverListener != null) {
        debugPrint('⚠️  서버 리스너가 이미 실행 중입니다.');
        return true;
      }

      final config = await TcpConfig.loadConfig();
      _serverListener = await ServerSocket.bind(
        InternetAddress.anyIPv4,
        config.serverPort,
      );
      _serverListener!.listen(
        (Socket socket) {
          debugPrint(
            '✅ 클라이언트 연결됨: ${socket.remoteAddress}:${socket.remotePort}',
          );
          socket.listen(
            (data) {
              final message = utf8.decode(data);
              debugPrint('📥 서버 리스너로 명령어 수신: $message');
              // 서버 리스너 전용 스트림에 추가 (시뮬레이터가 처리)
              if (!_serverListenerController.isClosed) {
                _serverListenerController.add(message);
              }
            },
            onError: (error) {
              debugPrint('Server listener socket error: $error');
            },
            onDone: () {
              debugPrint('클라이언트 연결 종료');
              socket.destroy();
            },
          );
        },
        onError: (error) {
          debugPrint('Server listener error: $error');
        },
      );
      debugPrint('✅ 서버 리스너 시작됨: 포트 ${config.serverPort}');
      return true;
    } catch (e) {
      debugPrint('❌ 서버 리스너 시작 실패: $e');
      return false;
    }
  }

  // 큐 상태 출력 헬퍼 함수
  void _printQueueStatus(String action, String? message) {
    final timestamp = DateTime.now().toString().substring(11, 19);
    debugPrint('═══════════════════════════════════════════════════════');
    debugPrint('[$timestamp] 📋 [큐 대기열 디버그] $action');
    if (message != null) {
      debugPrint('  명령어: $message');
    }
    debugPrint('  ┌─ 큐 상태 ──────────────────────────────────────');
    debugPrint('  │ 큐 길이: ${_commandQueue.length}개');
    if (_commandQueue.isNotEmpty) {
      debugPrint('  │ 큐 내용 (순서대로):');
      int index = 1;
      for (var cmd in _commandQueue) {
        final priority = _getCommandPriority(cmd);
        final isPending = _pendingCommands.containsKey(cmd);
        debugPrint('  │   [$index] $cmd');
        debugPrint(
          '  │        └─ 우선순위: $priority, Pending: ${isPending ? "예" : "아니오"}',
        );
        index++;
      }
    } else {
      debugPrint('  │ 큐 내용: (비어있음)');
    }
    debugPrint('  ├─ 시스템 상태 ──────────────────────────────────');
    debugPrint('  │ RUNNING 상태: $_isRunning');
    debugPrint('  │ 처리 중: $_isProcessingQueue');
    debugPrint('  ├─ Pending 명령어 ───────────────────────────────');
    debugPrint('  │ Pending 개수: ${_pendingCommands.length}개');
    if (_pendingCommands.isNotEmpty) {
      debugPrint('  │ Pending 내용:');
      for (var entry in _pendingCommands.entries) {
        final retryCount = entry.value['retry_count'] as int;
        final time = entry.value['time'] as DateTime;
        final elapsed = DateTime.now().difference(time).inSeconds;
        debugPrint('  │   - ${entry.key}');
        debugPrint('  │     └─ 재시도: $retryCount회, 경과시간: ${elapsed}초');
      }
    }
    debugPrint('  └────────────────────────────────────────────────');
    debugPrint('═══════════════════════════════════════════════════════');
  }

  // 6601 포트로 메시지 전송 (큐에 추가)
  // 명령어 추가는 언제든지 가능, 실제 전송은 RUNNING 상태가 false일 때만
  Future<bool> sendMessage(String message) async {
    final timestamp = DateTime.now().toString().substring(11, 19);
    final upperMessage = message.toUpperCase();

    // 모든 명령어에 대해 동일한 명령어 중복 체크 (큐 + pending + 현재 실행중)
    // MOVE, OUTPUT, SHAPING, SHAKE, CLEAN 등 모든 명령어에 적용
    if (_commandQueue.contains(message) ||
        _pendingCommands.containsKey(message) ||
        currentExecutingCommand == message) {
      final commandType = upperMessage.split('_')[0];
      final location = _commandQueue.contains(message)
          ? '큐'
          : (_pendingCommands.containsKey(message) ? 'pending' : '실행중');
      debugPrint(
        '[$timestamp] ⚠️  명령어 중복 방지: $location에 이미 "$message" 명령어가 있음',
      );
      debugPrint('  - 명령어 타입: $commandType');
      debugPrint('  - 큐 내용: $_commandQueue');
      debugPrint('  - 명령어 추가 취소');
      return false; // 중복이므로 추가하지 않음
    }

    // MOVE는 한 번에 하나만 허용 (큐 + pending + 실행중에 어떤 MOVE든 있으면 차단)
    if (upperMessage.startsWith('MOVE_')) {
      final hasAnyMove =
          _commandQueue.any((cmd) => cmd.toUpperCase().startsWith('MOVE_')) ||
          _pendingCommands.keys.any(
            (cmd) => cmd.toUpperCase().startsWith('MOVE_'),
          ) ||
          (currentExecutingCommand?.toUpperCase().startsWith('MOVE_') ?? false);
      if (hasAnyMove) {
        debugPrint(
          '[$timestamp] ⚠️  MOVE 명령어 추가 차단: 이미 다른 MOVE가 큐/pending/실행중에 있음',
        );
        debugPrint('  - 추가하려던 명령어: $message');
        debugPrint('  - 큐 내용: $_commandQueue');
        return false;
      }
    }

    // SHAPING이 추가될 때 같은 바스켓의 SHAPING/SHAPING2가 큐에 있으면 추가하지 않음
    if ((upperMessage.startsWith('SHAPING_') ||
            upperMessage.startsWith('SHAPING2_')) &&
        !upperMessage.contains('OUTPUT')) {
      final idxMatch = RegExp(r'_(\d+)$').firstMatch(upperMessage);
      final idx = idxMatch != null ? int.tryParse(idxMatch.group(1)!) : null;
      if (idx != null) {
        final hasShaping = _commandQueue.any((cmd) {
          final u = cmd.toUpperCase();
          return (u.startsWith('SHAPING_') || u.startsWith('SHAPING2_')) &&
              !u.contains('OUTPUT') &&
              u.endsWith('_$idx');
        });
        if (hasShaping) {
          debugPrint(
            '[$timestamp] ⚠️  SHAPING 명령어 추가 차단: 같은 바스켓의 SHAPING이 큐에 있음',
          );
          debugPrint('  - 추가하려던 명령어: $message');
          return false;
        }
      }
    }

    // OUTPUT이 추가될 때 같은 바스켓의 E_OUTPUT이 큐에 있으면 추가하지 않음
    if (upperMessage.startsWith('OUTPUT_')) {
      final idxMatch = RegExp(r'_(\d+)$').firstMatch(upperMessage);
      final idx = idxMatch != null ? int.tryParse(idxMatch.group(1)!) : null;
      if (idx != null) {
        final eOutputCmd = 'E_OUTPUT_$idx';
        if (_commandQueue.contains(eOutputCmd)) {
          debugPrint(
            '[$timestamp] ⚠️  OUTPUT 명령어 추가 차단: 같은 바스켓의 E_OUTPUT이 큐에 있음',
          );
          debugPrint('  - 추가하려던 명령어: $message');
          debugPrint('  - 명령어 추가 취소 (E_OUTPUT이 우선)');
          return false;
        }
        if (_pendingCommands.containsKey(eOutputCmd)) {
          debugPrint(
            '[$timestamp] ⚠️  OUTPUT 명령어 추가 차단: 같은 바스켓의 E_OUTPUT이 pending에 있음',
          );
          debugPrint('  - 추가하려던 명령어: $message');
          debugPrint('  - 명령어 추가 취소 (E_OUTPUT이 우선)');
          return false;
        }
      }
    }

    // AI 모드에서는 OUTPUT_0 추가 시 MOVE 명령어 제거하지 않음

    // 우선순위에 따라 명령어를 큐에 삽입
    _insertCommandByPriority(message);

    final operatingMode = ConfigService.getOperatingMode();
    final priority = _getCommandPriority(message);

    if (_isRunning) {
      debugPrint('[$timestamp] 📋 명령어 큐에 추가 (RUNNING 상태이지만 큐에 추가): $message');
      debugPrint('  - 운영 모드: $operatingMode');
      debugPrint('  - 우선순위: $priority');
      debugPrint('  ⏸️  실제 전송은 RUNNING 상태가 해제된 후 진행됩니다.');
    } else {
      debugPrint('[$timestamp] 📋 명령어 큐에 추가: $message');
      debugPrint('  - 운영 모드: $operatingMode');
      debugPrint('  - 우선순위: $priority');
    }
    _printQueueStatus('명령어 추가', message);

    // 큐 업데이트 알림 (안전하게)
    if (!_queueUpdateController.isClosed) {
      _queueUpdateController.add(_commandQueue.length);
    }

    // 큐 처리 시작 (RUNNING 상태가 아니면)
    if (!_isRunning) {
      _processQueue();
    } else {
      debugPrint('[$timestamp] ⏸️  RUNNING 상태: 큐 처리는 END 메시지 수신 후 재개됩니다.');
    }

    // 큐에 추가 완료
    return true;
  }

  /// 이머전시 명령어를 큐에 추가 (E_OUTPUT은 최우선, E_OUTPUT들 사이에서는 먼저 추가된 것이 먼저 처리)
  Future<bool> sendEmergencyMessage(String message) async {
    final timestamp = DateTime.now().toString().substring(11, 19);
    final upperMessage = message.toUpperCase();

    // 모든 명령어에 대해 동일한 명령어 중복 체크 (큐 + pending + 현재 실행중)
    if (_commandQueue.contains(message) ||
        _pendingCommands.containsKey(message) ||
        currentExecutingCommand == message) {
      final location = _commandQueue.contains(message)
          ? '큐'
          : (_pendingCommands.containsKey(message) ? 'pending' : '실행중');
      debugPrint(
        '[$timestamp] ⚠️  이머전시 명령어 중복 방지: $location에 이미 "$message" 명령어가 있음',
      );
      debugPrint('  - 큐 내용: $_commandQueue');
      debugPrint('  - 명령어 추가 취소');
      return false; // 중복이므로 추가하지 않음
    }

    // E_OUTPUT_0 또는 E_SHAPING_OUTPUT_0일 때 모든 MOVE 명령어 제거
    if (upperMessage == 'E_OUTPUT_0' || upperMessage == 'E_SHAPING_OUTPUT_0') {
      removeAllMoveCommands();
      debugPrint('[$timestamp] 🗑️  $upperMessage 추가로 인한 모든 MOVE 명령어 제거');
    }

    // 같은 바스켓의 일반 OUTPUT가 이미 큐(또는 pending)에 있으면 제거
    final idxMatch = RegExp(r'_(\d+)$').firstMatch(upperMessage);
    final idx = idxMatch != null ? int.tryParse(idxMatch.group(1)!) : null;
    if (idx != null) {
      // 큐에서 OUTPUT/E_OUTPUT/SHAPING_OUTPUT/E_SHAPING_OUTPUT 모두 제거
      removeOutputCommand(idx);

      // pending(재전송 대기)에서도 제거
      final outputCmd = 'OUTPUT_$idx';
      final eOutputCmd = 'E_OUTPUT_$idx';
      final shapingOutputCmd = 'SHAPING_OUTPUT_$idx';
      final eShapingOutputCmd = 'E_SHAPING_OUTPUT_$idx';
      _pendingCommands.remove(outputCmd);
      _pendingCommands.remove(eOutputCmd);
      _pendingCommands.remove(shapingOutputCmd);
      _pendingCommands.remove(eShapingOutputCmd);
    }

    // E_OUTPUT 명령어는 최우선순위로 추가
    _insertCommandByPriority(message);

    final priority = _getCommandPriority(message);
    debugPrint('[$timestamp] 🚨 이머전시 명령어 큐에 추가: $message');
    debugPrint('  - 우선순위: $priority (최우선)');
    debugPrint('  - E_OUTPUT들 사이에서는 먼저 추가된 것이 먼저 처리됨');

    _printQueueStatus('이머전시 명령어 추가', message);

    // 큐 업데이트 알림 (안전하게)
    if (!_queueUpdateController.isClosed) {
      _queueUpdateController.add(_commandQueue.length);
    }

    // 큐 처리 시작 (RUNNING 상태가 아니면)
    if (!_isRunning) {
      _processQueue();
    } else {
      debugPrint('[$timestamp] ⏸️  RUNNING 상태: 큐 처리는 END 메시지 수신 후 재개됩니다.');
    }

    return true;
  }

  /// 실제 작업 명령어인지 확인 (에러 복구 명령어 제외)
  /// 작업 명령어: OUTPUT, MOVE, INPUT, SHAPING, SHAKE, CLEAN, E_OUTPUT 등
  /// 에러 복구 명령어: ClearError, EnableRobot, Gripper, RunScript, Script 등은 제외
  bool _isWorkCommand(String upperCommand) {
    // 실제 로봇 작업 명령어 패턴들
    if (upperCommand.startsWith('OUTPUT_') ||
        upperCommand.startsWith('E_OUTPUT_') ||
        upperCommand.startsWith('SHAPING_OUTPUT_') ||
        upperCommand.startsWith('E_SHAPING_OUTPUT_') ||
        upperCommand.startsWith('MOVE_') ||
        upperCommand.startsWith('INPUT_') ||
        upperCommand.startsWith('SHAPING2_') ||
        upperCommand.startsWith('SHAPING_') ||
        upperCommand.startsWith('SHAKE_') ||
        upperCommand.startsWith('CLEAN_')) {
      return true;
    }
    return false;
  }

  /// 명령어 우선순위 계산 (menu_config.json의 commandPriority에서 로드)
  /// 기본값: E_OUTPUT(0) > OUTPUT(1) > INPUT(2) > SHAPING(3) > MOVE(4) > SHAKE/CLEAN(5)
  int _getCommandPriority(String command) {
    final upperCmd = command.toUpperCase();

    if (upperCmd.startsWith('E_SHAPING_OUTPUT_'))
      return ConfigService.getCommandPriority('E_SHAPING_OUTPUT');
    if (upperCmd.startsWith('E_OUTPUT_'))
      return ConfigService.getCommandPriority('E_OUTPUT');
    if (upperCmd.startsWith('SHAPING_OUTPUT_'))
      return ConfigService.getCommandPriority('SHAPING_OUTPUT');
    if (upperCmd.startsWith('OUTPUT_'))
      return ConfigService.getCommandPriority('OUTPUT');
    if (upperCmd.startsWith('INPUT_'))
      return ConfigService.getCommandPriority('INPUT');
    if (upperCmd.startsWith('SHAPING2_'))
      return ConfigService.getCommandPriority('SHAPING');
    if (upperCmd.startsWith('SHAPING_'))
      return ConfigService.getCommandPriority('SHAPING');
    if (upperCmd.startsWith('MOVE_'))
      return ConfigService.getCommandPriority('MOVE');
    if (upperCmd.startsWith('SHAKE_'))
      return ConfigService.getCommandPriority('SHAKE');
    if (upperCmd.startsWith('CLEAN_'))
      return ConfigService.getCommandPriority('CLEAN');

    // 알 수 없는 명령어는 낮은 우선순위
    return 99;
  }

  /// 우선순위에 따라 명령어를 큐에 삽입
  void _insertCommandByPriority(String message) {
    final messagePriority = _getCommandPriority(message);
    final timestamp = DateTime.now().toString().substring(11, 19);

    // 큐가 비어있으면 그냥 추가
    if (_commandQueue.isEmpty) {
      _commandQueue.add(message);
      debugPrint(
        '[$timestamp] ➕ 큐에 명령어 추가 (큐가 비어있음): $message (우선순위: $messagePriority)',
      );
      return;
    }

    // 우선순위에 따라 적절한 위치 찾기
    int insertIndex = _commandQueue.length;

    for (int i = 0; i < _commandQueue.length; i++) {
      final cmd = _commandQueue.elementAt(i);
      final cmdPriority = _getCommandPriority(cmd);

      // 더 높은 우선순위 명령어 앞에 삽입
      // 같은 우선순위면 먼저 추가된 것이 앞에 (FIFO) - 맨 뒤에 추가
      if (messagePriority < cmdPriority) {
        insertIndex = i;
        break;
      }
    }

    // 적절한 위치에 삽입
    if (insertIndex == _commandQueue.length) {
      _commandQueue.add(message);
      debugPrint(
        '[$timestamp] ➕ 큐에 명령어 추가 (맨 뒤): $message (우선순위: $messagePriority)',
      );
    } else {
      final tempList = _commandQueue.toList();
      tempList.insert(insertIndex, message);
      _commandQueue.clear();
      _commandQueue.addAll(tempList);
      debugPrint(
        '[$timestamp] ➕ 큐에 명령어 추가 (위치 $insertIndex): $message (우선순위: $messagePriority)',
      );
    }

    // 큐 전체 내용 출력
    debugPrint('[$timestamp] 📋 현재 큐 상태 (총 ${_commandQueue.length}개):');
    int index = 1;
    for (var cmd in _commandQueue) {
      final priority = _getCommandPriority(cmd);
      debugPrint('  [$index] $cmd (우선순위: $priority)');
      index++;
    }
  }

  // 명령어 큐 처리 (한 번에 하나만 처리)
  Future<void> _processQueue() async {
    // 이미 처리 중이면 리턴
    // 큐가 비어있어도 재수행 슬롯에 명령어가 있으면 처리해야 함
    if (_isProcessingQueue) return;
    if (_commandQueue.isEmpty && _reexecutionCommand == null) {
      final timestamp = DateTime.now().toString().substring(11, 19);
      debugPrint('[$timestamp] ℹ️  큐 처리 시도: 큐가 비어있고 재수행 슬롯도 없음');
      return;
    }

    // 큐 일시정지 상태면 처리하지 않음 (비상정지 중)
    if (_isQueuePaused) {
      final timestamp = DateTime.now().toString().substring(11, 19);
      debugPrint(
        '[$timestamp] ⏸️  큐 일시정지 중 (비상정지): 명령어 ${_commandQueue.length}개 대기 중',
      );
      return;
    }

    // RUNNING 상태가 아니면 처리 시작
    // 단, 재수행 슬롯에 명령어가 있으면 RUNNING 상태여도 진행 (에러 복구 후 재수행)
    if (_isRunning && _reexecutionCommand == null) {
      final timestamp = DateTime.now().toString().substring(11, 19);
      debugPrint('[$timestamp] ⏸️  RUNNING 상태: 큐 처리 대기 중');
      return;
    }

    // 비상정지/충돌 복구 중에는 큐 처리 차단 (수동 명령 진행 버튼으로만 재개)
    // 단, 재수행 슬롯에 명령어가 있으면 차단하지 않음 (복구 후 재수행 진행)
    if (_lastWorkCommandBeforeCollision != null &&
        _reexecutionCommand == null) {
      final timestamp = DateTime.now().toString().substring(11, 19);
      debugPrint(
        '[$timestamp] ⏸️  비상정지 복구 대기 중: 큐 처리 차단 (중단된 명령: $_lastWorkCommandBeforeCollision)',
      );
      return;
    }

    _isProcessingQueue = true;
    _printQueueStatus('큐 처리 시작 (명령어 1개만 처리)', null);

    try {
      // 한 번에 하나의 명령어만 처리
      if (_commandQueue.isNotEmpty || _reexecutionCommand != null) {
        // RUNNING 상태가 되면 큐 처리 중단 (재수행 슬롯은 예외)
        if (_isRunning && _reexecutionCommand == null) {
          final timestamp = DateTime.now().toString().substring(11, 19);
          debugPrint('[$timestamp] ⚠️  RUNNING 상태 감지: 명령어 큐 처리 중단');
          _printQueueStatus('큐 처리 중단 (RUNNING 상태)', null);
          _isProcessingQueue = false;
          return;
        }

        // 우선순위: 재수행 명령어(별도 슬롯) > 이머전시 OUTPUT > 일반 명령어
        String? message;
        final timestamp = DateTime.now().toString().substring(11, 19);
        bool isFromReexecutionSlot = false;

        if (_reexecutionCommand != null) {
          // 1. 재수행 슬롯에 명령어가 있으면 큐보다 무조건 먼저 처리
          // (에러 복구 후 중단된 작업을 먼저 완료해야 함)
          message = _reexecutionCommand!;
          isFromReexecutionSlot = true;
          debugPrint('[$timestamp] [재수행] $message 최우선 처리 (별도 슬롯, 큐와 독립)');
        } else if (_commandQueue.isNotEmpty) {
          // 2. 재수행 슬롯이 비어있으면 일반 큐 처리
          final emergencyCommands = _commandQueue.where((cmd) {
            final upperCmd = cmd.toUpperCase();
            return upperCmd.startsWith('E_OUTPUT_') ||
                upperCmd.startsWith('E_SHAPING_OUTPUT_');
          }).toList();

          if (emergencyCommands.isNotEmpty) {
            // 2-1. 이머전시 아웃풋 처리
            message = emergencyCommands.first;
            debugPrint('[$timestamp] [이머전시] $message (최우선순위)');
          } else {
            // 2-2. 일반 큐에서 첫 번째 명령어 가져오기
            message = _commandQueue.first;
          }
        }

        // 재수행 슬롯이 비어있고 큐도 비어있으면 종료
        if (message == null) {
          _isProcessingQueue = false;
          return;
        }

        // 1번 바스켓에 치킨이 있으면 순수 SHAPING/SHAPING2 명령어 실행 보류 (생산량/AI 모드만)
        // 레시피 준수 모드에서는 성형 억제 없음
        // (SHAPING_OUTPUT, E_SHAPING_OUTPUT 등 배출 명령은 허용)
        // (재수행 슬롯 명령어는 보류하지 않음 - 복구 명령은 무조건 실행)
        if (!isFromReexecutionSlot &&
            _isBasket1Occupied &&
            ConfigService.isProductionMode()) {
          final upperMsg = message.toUpperCase();
          final isPureShaping =
              (upperMsg.startsWith('SHAPING_') ||
                  upperMsg.startsWith('SHAPING2_')) &&
              !upperMsg.contains('OUTPUT');
          if (isPureShaping) {
            // 큐에서 SHAPING/SHAPING2이 아닌 다른 명령어 찾기
            final nonShaping = _commandQueue.where((cmd) {
              final u = cmd.toUpperCase();
              return !((u.startsWith('SHAPING_') ||
                      u.startsWith('SHAPING2_')) &&
                  !u.contains('OUTPUT'));
            }).toList();
            if (nonShaping.isNotEmpty) {
              message = nonShaping.first;
              debugPrint(
                '[$timestamp] ⏸️  1번 바스켓 점유 중 → SHAPING 보류, 대체 명령어: $message',
              );
            } else {
              // SHAPING/SHAPING2만 남았으면 큐 처리 보류
              debugPrint(
                '[$timestamp] ⏸️  1번 바스켓 점유 중 → 모든 명령어가 SHAPING이므로 큐 처리 보류',
              );
              _isProcessingQueue = false;
              return;
            }
          }
        }

        // 파이썬 프로젝트와 동일: 재전송 대기 중인 명령어는 전송하지 않음 (재전송 체크에서 처리)
        // (재수행 슬롯 명령어는 예외 - pending에 있더라도 재수행 시도)
        if (!isFromReexecutionSlot && _pendingCommands.containsKey(message)) {
          final timestamp = DateTime.now().toString().substring(11, 19);
          debugPrint(
            '[$timestamp] [handle_next_action] $message는 재전송 대기 중이므로 전송 안 함 (재전송 체크에서 처리)',
          );
          LogService.instance.warning(
            '전송 보류(pending): $message',
            details:
                'running=$_isRunning, queue=${_commandQueue.length}, pending=${_pendingCommands.length}',
          );
          _isProcessingQueue = false;
          return;
        }

        // 큐에서 제거하지 않음 (START 메시지를 받을 때 제거)
        final config = await TcpConfig.loadConfig();

        debugPrint('═══════════════════════════════════════════════════════');
        debugPrint('[$timestamp] 📤 일반 명령어 전송 시도 (큐 기반)');
        debugPrint('  - 목적지 포트: ${config.serverPort} (서버, 일반 명령어용)');
        debugPrint('  - 목적지 호스트: ${config.serverHost}');
        debugPrint('  - 전송 명령어: $message');
        debugPrint('  - 큐에서 제거 안 함: ✅ (START 메시지를 받을 때 제거)');
        debugPrint('═══════════════════════════════════════════════════════');
        // "실제로 무엇을 전송하려고 했는지"를 프로그램 로그에 고정 기록
        LogService.instance.command(
          '6601 전송 시도: $message',
          details:
              'running=$_isRunning, queue=${_commandQueue.length}, pending=${_pendingCommands.length}',
        );

        // pending_commands에 추가 (재전송을 위해)
        if (!_pendingCommands.containsKey(message)) {
          _pendingCommands[message] = {
            'time': DateTime.now(),
            'retry_count': 0,
          };
        }

        // 재전송 타이머 시작 (아직 시작되지 않았으면)
        if (_retryTimer == null || !_retryTimer!.isActive) {
          _startRetryTimer();
        }

        if (_serverSocket == null || !_isConnected) {
          // 연결이 안 되어 있으면 자동으로 연결 시도
          debugPrint('[$timestamp] ⚠️  서버 연결되지 않음, 연결 시도 중...');

          final connected = await connectToServer();
          if (!connected) {
            debugPrint('[$timestamp] ❌ 명령어 전송 실패: 서버 연결 불가');

            if (isFromReexecutionSlot) {
              // 재수행 슬롯 명령어는 슬롯에 복원 (큐에 넣지 않음)
              _reexecutionCommand = message;
              debugPrint('[$timestamp] ⚠️  재수행 슬롯 명령어 복원: $message');
            } else {
              // 명령어는 큐에서 제거되지 않았으므로 다시 추가하지 않음 (중복 방지)
              debugPrint('[$timestamp] ⚠️  서버 연결 불가 - 명령어는 큐에 유지됨: $message');
            }
            _pendingCommands.remove(message);

            _isProcessingQueue = false;
            return;
          }
        }

        // Connect_Success 수신 대기 (소켓 연결 후 서버 확인 완료까지)
        if (!_connectSuccessReceived) {
          debugPrint('[$timestamp] ⏳ Connect_Success 대기 중... (명령어: $message)');
          // 최대 5초 대기
          for (int i = 0; i < 50; i++) {
            await Future.delayed(const Duration(milliseconds: 100));
            if (_connectSuccessReceived) break;
          }
          if (!_connectSuccessReceived) {
            if (isFromReexecutionSlot) {
              _reexecutionCommand = message;
              debugPrint(
                '[$timestamp] ⚠️  Connect_Success 미수신 - 재수행 슬롯 명령어 복원: $message',
              );
            } else {
              // 명령어는 큐에서 제거되지 않았으므로 다시 추가하지 않음 (중복 방지)
              debugPrint(
                '[$timestamp] ⚠️  Connect_Success 미수신 - 명령어는 큐에 유지됨: $message',
              );
            }
            _pendingCommands.remove(message);
            _isProcessingQueue = false;
            return;
          }
          debugPrint('[$timestamp] ✅ Connect_Success 확인 → 명령어 전송 진행: $message');
        }

        try {
          _serverSocket!.add(utf8.encode(message));
          _lastSentMessage = message; // 마지막 전송 메시지 저장
          debugPrint('[$timestamp] ✅ 명령어 전송 성공: $message');
          debugPrint('  → ${config.serverHost}:${config.serverPort}로 전송됨');
          // "실제로 소켓으로 나간 명령어"를 프로그램 로그에 고정 기록
          LogService.instance.command(
            '6601 전송 완료: $message',
            details:
                '${config.serverHost}:${config.serverPort} | running=$_isRunning, queue=${_commandQueue.length}, pending=${_pendingCommands.length}',
          );
          debugPrint(
            '  큐 상태: 명령어가 전송됨 (큐에 남은 명령어: ${_commandQueue.length}개, pending: ${_pendingCommands.length}개)',
          );

          // 명령어 전송 직후 RUNNING 상태 활성화 (START 수신 대기)
          // START를 수신하지 못하면 재전송 로직에서 처리
          final upperMessage = message.toUpperCase();
          if (_isWorkCommand(upperMessage)) {
            setRunningState(true);
            debugPrint(
              '[$timestamp] ▶️  RUNNING 상태 활성화 (명령어 전송 직후, START 대기): ${_isRunning}',
            );
          }

          // 마지막 실행된 명령어 업데이트
          _lastExecutedCommand = message;

          // 실제 작업 명령어인 경우 _lastWorkCommand도 업데이트
          // (에러 복구 시 재수행할 명령어로 사용)
          if (_isWorkCommand(upperMessage)) {
            _lastWorkCommand = message;
            _lastCommandMotionEndReceived =
                false; // 새 명령어 전송 시 motion_end 수신 여부 리셋
            debugPrint('  - 작업 명령어 저장: $_lastWorkCommand');
            debugPrint('  - motion_end 수신 여부 리셋: false');
          }

          // 재수행 슬롯 명령어 전송 완료 시 슬롯 클리어
          if (isFromReexecutionSlot) {
            _reexecutionCommand = null;
            debugPrint('  - 재수행 슬롯 클리어 (재수행 명령어 전송 완료)');
          }

          // 명령어 전송 이벤트 발생 (시뮬레이터가 응답 생성할 수 있도록)
          if (!_commandSentController.isClosed) {
            _commandSentController.add(message);
          }

          // TX 로그를 Bridge로 전송
          BridgeService.instance.addCommandLog('TX', message.trim());

          // MOVE 명령어인 경우 전송 후 즉시 처리 중 상태 해제
          // (MOVE_START를 받으면 명령어 처리가 시작된 것이므로)
          if (message.toUpperCase().startsWith('MOVE_')) {
            _isProcessingQueue = false;
            debugPrint('[$timestamp] 🔄 MOVE 명령어 전송 완료: 처리 중 상태 해제');
            debugPrint('  - MOVE_START 수신 대기 중...');
          }

          // 명령어 전송 후 약간의 대기 시간 (서버 처리 시간 고려)
          await Future.delayed(const Duration(milliseconds: 100));
        } catch (e) {
          debugPrint('[$timestamp] ❌ 명령어 전송 실패: $e');
          debugPrint('  명령어: $message');
          // 전송 실패 시 pending_commands에서 제거 (재전송하지 않음)
          _pendingCommands.remove(message);
          // 재수행 슬롯 명령어였으면 슬롯에 복원
          if (isFromReexecutionSlot) {
            _reexecutionCommand = message;
            debugPrint('[$timestamp] ⚠️  재수행 슬롯 명령어 복원: $message');
          }
          _isConnected = false;
          _isProcessingQueue = false;
          return;
        }
      }

      _isProcessingQueue = false;
      _printQueueStatus('명령어 1개 처리 완료', null);

      // 큐 업데이트 알림 (안전하게)
      if (!_queueUpdateController.isClosed) {
        _queueUpdateController.add(_commandQueue.length);
      }

      // 큐 또는 재수행 슬롯에 명령어가 있으면 다음 처리
      if (_commandQueue.isNotEmpty || _reexecutionCommand != null) {
        // 재전송이 필요한 명령어가 있으면 먼저 처리 (파이썬 프로젝트와 동일)
        final hasRetry = await _checkPendingCommands(forceCheck: false);
        if (hasRetry) {
          final timestamp = DateTime.now().toString().substring(11, 19);
          debugPrint('[$timestamp] ⚠️  재전송 발생 - 다음 명령어 대기');
          return; // 재전송 후에는 다음 명령어를 가져오지 않음
        }

        final timestamp = DateTime.now().toString().substring(11, 19);
        debugPrint(
          '[$timestamp] ℹ️  큐에 ${_commandQueue.length}개 명령어 대기 중 (다음 RUNNING 해제 시 처리)',
        );
      }
    } catch (e) {
      final timestamp = DateTime.now().toString().substring(11, 19);
      debugPrint('[$timestamp] ❌ _processQueue 예외 발생: $e');
      _isProcessingQueue = false;
    }
  }

  // RUNNING 상태 설정
  void setRunningState(bool isRunning) {
    final timestamp = DateTime.now().toString().substring(11, 19);
    final oldState = _isRunning;
    _isRunning = isRunning;

    if (oldState != isRunning) {
      debugPrint('[$timestamp] 🔄 RUNNING 상태 변경: $oldState → $isRunning');
      _printQueueStatus('RUNNING 상태 변경', null);
      // 프로그램 로그에도 RUNNING 상태를 항상 남겨서 추적할 수 있게 함
      LogService.instance.system(
        'RUNNING 상태 변경: $oldState → $isRunning',
        details:
            'queue=${_commandQueue.length}, pending=${_pendingCommands.length}',
      );
      // UI 업데이트를 위해 스트림 알림
      if (!_runningStateController.isClosed) {
        _runningStateController.add(isRunning);
      }
    }
  }

  // 처리 중 상태 설정 (외부에서 호출 가능)
  void setProcessingState(bool isProcessing) {
    final timestamp = DateTime.now().toString().substring(11, 19);
    final oldState = _isProcessingQueue;
    _isProcessingQueue = isProcessing;

    if (oldState != isProcessing) {
      debugPrint('[$timestamp] 🔄 처리 중 상태 변경: $oldState → $isProcessing');
      _printQueueStatus('처리 중 상태 변경', null);
    }
  }

  // 그립테스트 상태
  bool _isGripTesting = false;
  bool get isGripTesting => _isGripTesting;
  void setGripTesting(bool value) {
    _isGripTesting = value;
  }

  // RUNNING 상태 확인
  bool get isRunning => _isRunning;
  // 큐 처리 중 상태 확인
  bool get isProcessingQueue => _isProcessingQueue;

  // 출력 중인 바스켓 인덱스 목록 가져오기 (읽기 전용)
  Set<int> get outputtingBaskets => Set.unmodifiable(_outputtingBaskets);

  // 특정 바스켓이 출력 중인지 확인
  bool isBasketOutputting(int basketIndex) =>
      _outputtingBaskets.contains(basketIndex);

  // 바스켓 오버쿡 상태 업데이트 (home_page 타이머에서 매초 호출)
  void updateBasketOvercookState(
    int index, {
    required bool isOvercooking,
    required bool needsShaping,
    required bool hasShapingCompleted,
  }) {
    if (index < 0 || index >= 6) return;
    _basketOvercookStates[index] = isOvercooking;
    _basketNeedsShaping[index] = needsShaping;
    _basketShapingCompleted[index] = hasShapingCompleted;
  }

  // 1번 바스켓 점유 상태 업데이트 (home_page 타이머에서 매초 호출)
  void setBasket1Occupied(bool occupied) {
    final wasOccupied = _isBasket1Occupied;
    _isBasket1Occupied = occupied;
    // 점유 → 비점유 전환 시: 보류 중이던 SHAPING 명령어 처리 재개
    if (wasOccupied && !occupied && _commandQueue.isNotEmpty) {
      _processQueue();
    }
  }

  // 1번 바스켓 점유 상태 확인
  bool get isBasket1Occupied => _isBasket1Occupied;

  // 바스켓 오버쿡 상태 확인
  bool isBasketOvercooking(int index) =>
      index >= 0 && index < 6 && _basketOvercookStates[index];

  // 바스켓의 이머전시 출력 명령어 결정 (오버쿡 시)
  // 성형 필요하지만 미완료인 경우 E_SHAPING_OUTPUT, 그 외 E_OUTPUT
  String getEmergencyOutputCommand(int index) {
    if (_basketNeedsShaping[index] && !_basketShapingCompleted[index]) {
      return 'E_SHAPING_OUTPUT_$index';
    }
    return 'E_OUTPUT_$index';
  }

  // 바스켓을 출력 중 상태로 설정 (OUTPUT_START 수신 시 호출)
  void setBasketOutputting(int basketIndex) {
    _outputtingBaskets.add(basketIndex);
    final timestamp = DateTime.now().toString().substring(11, 19);
    debugPrint('[$timestamp] 🚨 [출력 추적] 바스켓 ${basketIndex + 1} 출력 시작 추적');
    debugPrint(
      '  - 현재 출력 중인 바스켓: ${_outputtingBaskets.map((i) => i + 1).toList()}',
    );
  }

  // 바스켓 출력 중 상태 해제 (END 수신 시 호출)
  void clearBasketOutputting(int basketIndex) {
    _outputtingBaskets.remove(basketIndex);
    final timestamp = DateTime.now().toString().substring(11, 19);
    debugPrint('[$timestamp] ✅ [출력 추적] 바스켓 ${basketIndex + 1} 출력 완료');
    debugPrint(
      '  - 현재 출력 중인 바스켓: ${_outputtingBaskets.isEmpty ? '(없음)' : _outputtingBaskets.map((i) => i + 1).toList()}',
    );
  }

  // 모든 바스켓 출력 중 상태 해제 (END 또는 초기화 시 호출)
  void clearAllBasketOutputting() {
    if (_outputtingBaskets.isNotEmpty) {
      final timestamp = DateTime.now().toString().substring(11, 19);
      debugPrint('[$timestamp] ✅ [출력 추적] 모든 바스켓 출력 상태 해제');
      debugPrint(
        '  - 해제된 바스켓: ${_outputtingBaskets.map((i) => i + 1).toList()}',
      );
      _outputtingBaskets.clear();
    }
  }

  // 큐에 있는 명령어 개수 확인 (재수행 슬롯 포함)
  int get queueLength =>
      _commandQueue.length + (_reexecutionCommand != null ? 1 : 0);

  // 큐에 있는 명령어 목록 가져오기 (읽기 전용)
  List<String> get queueCommands => List.unmodifiable(_commandQueue);

  // pending 명령어 목록 (재전송 대기 중)
  List<String> get pendingCommandList =>
      List.unmodifiable(_pendingCommands.keys.toList());
  int get pendingCommandCount => _pendingCommands.length;

  // 재수행 슬롯 명령어 (별도 슬롯, null이면 없음)
  String? get reexecutionCommand => _reexecutionCommand;

  // 현재 실행 중인 명령어 (RUNNING 상태일 때 마지막으로 전송된 작업 명령어)
  String? get currentExecutingCommand => _isRunning ? _lastWorkCommand : null;

  // 로봇 29999 포트가 점유 중인지 확인
  bool get isRobotPortOccupied => _robotPortOccupied;

  /// 포트 점유 시 30초 간격 자동 재시도
  void _startPortOccupiedRetry() {
    _portOccupiedRetryTimer?.cancel();
    _portOccupiedRetryTimer = Timer(const Duration(seconds: 30), () {
      if (_robotPortOccupied && !_isRobotConnected) {
        debugPrint('🔄 로봇 29999 포트 점유 해제 재시도...');
        LogService.instance.system('로봇 포트 점유 재시도');
        _robotPortOccupied = false; // 리셋 후 재시도
        connectToRobot();
      }
    });
  }

  // MOVE 명령어가 로봇에 전송된 상태인지 확인 (pending 또는 실행 중)
  // 큐에만 있는 건 아직 전송 전이므로 포함하지 않음
  bool get isMoveSentToRobot {
    // pending에 MOVE가 있는지 (전송됨, 응답 대기 중)
    if (_pendingCommands.keys.any((cmd) => cmd.toUpperCase().contains('MOVE')))
      return true;
    // 현재 실행 중인 명령어가 MOVE인지
    if (_isRunning &&
        _lastWorkCommand != null &&
        _lastWorkCommand!.toUpperCase().contains('MOVE'))
      return true;
    return false;
  }

  // Pending 명령어 목록 가져오기 (읽기 전용)
  List<String> get pendingCommandsList => _pendingCommands.keys.toList();

  // 큐 일시정지 (비상정지 시 호출 - 명령어는 계속 쌓이지만 전송 안 함)
  void pauseQueue() {
    _isQueuePaused = true;
    final timestamp = DateTime.now().toString().substring(11, 19);
    debugPrint(
      '[$timestamp] ⏸️  큐 일시정지 (비상정지): 대기 중 명령어 ${_commandQueue.length}개',
    );
  }

  // 큐 일시정지 해제 (비상정지 복구 시 호출 - 쌓인 명령어 전송 시작)
  void resumeQueue() {
    _isQueuePaused = false;
    final timestamp = DateTime.now().toString().substring(11, 19);
    debugPrint(
      '[$timestamp] ▶️  큐 재개 (비상정지 복구): 대기 중 명령어 ${_commandQueue.length}개, 재수행 슬롯: $_reexecutionCommand',
    );
    if ((_commandQueue.isNotEmpty || _reexecutionCommand != null) &&
        !_isRunning) {
      _processQueue();
    }
  }

  // 큐 일시정지 상태 확인
  bool get isQueuePaused => _isQueuePaused;

  // 큐 처리 재개 (외부에서 호출 가능)
  void processQueue() {
    final timestamp = DateTime.now().toString().substring(11, 19);
    debugPrint('[$timestamp] 🔄 큐 처리 재개 요청');
    _printQueueStatus('큐 처리 재개', null);
    _processQueue();
  }

  // 큐에서 특정 MOVE 명령어 제거 (MOVE_START 수신 시 호출)
  void removeMoveCommand(int targetBasketIndex) {
    final moveCommand = 'MOVE_$targetBasketIndex';
    final timestamp = DateTime.now().toString().substring(11, 19);
    debugPrint('[$timestamp] 🔍 [큐 디버그] MOVE 명령어 제거 시도: $moveCommand');
    debugPrint('  - 제거 전 큐 상태: ${_commandQueue.length}개');
    if (_commandQueue.isNotEmpty) {
      debugPrint('  - 제거 전 큐 내용: ${_commandQueue.toList()}');
    }
    _clearPendingCommand(moveCommand);
    final removed = _commandQueue.remove(moveCommand);

    if (removed) {
      debugPrint('  - 제거 성공: ✅');
      debugPrint('  - 제거 후 큐 상태: ${_commandQueue.length}개');
      if (_commandQueue.isNotEmpty) {
        debugPrint('  - 제거 후 큐 내용: ${_commandQueue.toList()}');
      }
      debugPrint('[$timestamp] 🗑️  MOVE 명령어 큐에서 제거: $moveCommand');
      _printQueueStatus('MOVE 명령어 제거', moveCommand);

      // 큐 업데이트 알림
      if (!_queueUpdateController.isClosed) {
        _queueUpdateController.add(_commandQueue.length);
      }
    }
  }

  // 큐에서 특정 OUTPUT 명령어 제거 (OUTPUT_START 수신 시 호출)
  // OUTPUT, E_OUTPUT, SHAPING_OUTPUT, E_SHAPING_OUTPUT 모두 제거
  void removeOutputCommand(int basketIndex) {
    final outputCommand = 'OUTPUT_$basketIndex';
    final eOutputCommand = 'E_OUTPUT_$basketIndex';
    final shapingOutputCommand = 'SHAPING_OUTPUT_$basketIndex';
    final eShapingOutputCommand = 'E_SHAPING_OUTPUT_$basketIndex';
    final timestamp = DateTime.now().toString().substring(11, 19);
    debugPrint(
      '[$timestamp] 🔍 [큐 디버그] OUTPUT 명령어 제거 시도: $outputCommand, $eOutputCommand, $shapingOutputCommand, $eShapingOutputCommand',
    );
    debugPrint('  - 제거 전 큐 상태: ${_commandQueue.length}개');
    if (_commandQueue.isNotEmpty) {
      debugPrint('  - 제거 전 큐 내용: ${_commandQueue.toList()}');
    }
    _clearPendingCommand(outputCommand);
    _clearPendingCommand(eOutputCommand);
    _clearPendingCommand(shapingOutputCommand);
    _clearPendingCommand(eShapingOutputCommand);

    final removed = _commandQueue.remove(outputCommand);
    final eRemoved = _commandQueue.remove(eOutputCommand);
    final sRemoved = _commandQueue.remove(shapingOutputCommand);
    final esRemoved = _commandQueue.remove(eShapingOutputCommand);

    if (removed || eRemoved || sRemoved || esRemoved) {
      debugPrint(
        '  - 제거 성공: ✅ (OUTPUT: $removed, E_OUTPUT: $eRemoved, SHAPING_OUTPUT: $sRemoved, E_SHAPING_OUTPUT: $esRemoved)',
      );
      debugPrint('  - 제거 후 큐 상태: ${_commandQueue.length}개');
      if (_commandQueue.isNotEmpty) {
        debugPrint('  - 제거 후 큐 내용: ${_commandQueue.toList()}');
      }
      debugPrint('[$timestamp] 🗑️  OUTPUT 관련 명령어 큐에서 제거');
      _printQueueStatus('OUTPUT 명령어 제거', outputCommand);

      // 큐 업데이트 알림
      if (!_queueUpdateController.isClosed) {
        _queueUpdateController.add(_commandQueue.length);
      }
    }
  }

  // E_OUTPUT 명령어만 제거 (E_OUTPUT_START 수신 시 호출)
  void removeEOutputCommand(int basketIndex) {
    final eOutputCommand = 'E_OUTPUT_$basketIndex';
    final timestamp = DateTime.now().toString().substring(11, 19);
    debugPrint('[$timestamp] 🔍 [큐 디버그] E_OUTPUT 명령어 제거 시도: $eOutputCommand');
    debugPrint('  - 제거 전 큐 상태: ${_commandQueue.length}개');
    if (_commandQueue.isNotEmpty) {
      debugPrint('  - 제거 전 큐 내용: ${_commandQueue.toList()}');
    }
    debugPrint('  - 제거 전 pending_commands: ${_pendingCommands.keys.toList()}');
    _clearPendingCommand(eOutputCommand);
    debugPrint('  - 제거 후 pending_commands: ${_pendingCommands.keys.toList()}');

    final removed = _commandQueue.remove(eOutputCommand);

    if (removed) {
      debugPrint('  - 제거 성공: ✅');
      debugPrint('  - 제거 후 큐 상태: ${_commandQueue.length}개');
      if (_commandQueue.isNotEmpty) {
        debugPrint('  - 제거 후 큐 내용: ${_commandQueue.toList()}');
      }
      debugPrint('[$timestamp] 🗑️  E_OUTPUT 명령어 큐에서 제거: $eOutputCommand');
      _printQueueStatus('E_OUTPUT 명령어 제거', eOutputCommand);

      // 큐 업데이트 알림
      if (!_queueUpdateController.isClosed) {
        _queueUpdateController.add(_commandQueue.length);
      }
    } else {
      debugPrint('  - 제거 실패: ⚠️  큐에 해당 명령어가 없음');
    }
  }

  /// 특정 바스켓 인덱스를 가진 모든 명령어를 큐/pending에서 제거.
  /// "메뉴 비우기" 등으로 바스켓을 통째로 비울 때, 해당 바스켓 관련 잔여 명령어
  /// (OUTPUT, E_OUTPUT, SHAPING, SHAPING2, SHAPING_OUTPUT, E_SHAPING_OUTPUT,
  ///  SHAKE, INPUT, MOVE, CLEAN 등 *_basketIndex 형태로 끝나는 모든 명령어)를
  /// 한꺼번에 정리한다.
  void removeAllCommandsForBasket(int basketIndex) {
    final timestamp = DateTime.now().toString().substring(11, 19);
    final suffix = '_$basketIndex';
    debugPrint('[$timestamp] 🔍 [큐 디버그] 바스켓 $basketIndex 관련 모든 명령어 제거 시작');
    debugPrint('  - 제거 전 큐 상태: ${_commandQueue.length}개');
    if (_commandQueue.isNotEmpty) {
      debugPrint('  - 제거 전 큐 내용: ${_commandQueue.toList()}');
    }
    debugPrint('  - 제거 전 pending_commands: ${_pendingCommands.keys.toList()}');

    // 큐에서 해당 바스켓 인덱스로 끝나는 모든 명령어 제거
    final toRemove = _commandQueue
        .where((cmd) => cmd.toUpperCase().endsWith(suffix))
        .toList();
    for (final cmd in toRemove) {
      _commandQueue.remove(cmd);
      _clearPendingCommand(cmd);
    }

    // pending_commands에 남아있는 것도 정리
    final pendingToRemove = _pendingCommands.keys
        .where((cmd) => cmd.toUpperCase().endsWith(suffix))
        .toList();
    for (final cmd in pendingToRemove) {
      _clearPendingCommand(cmd);
    }

    if (toRemove.isNotEmpty || pendingToRemove.isNotEmpty) {
      debugPrint('  - 제거된 큐 명령어: $toRemove');
      debugPrint('  - 제거된 pending 명령어: $pendingToRemove');
      debugPrint('  - 제거 후 큐 상태: ${_commandQueue.length}개');
      if (_commandQueue.isNotEmpty) {
        debugPrint('  - 제거 후 큐 내용: ${_commandQueue.toList()}');
      }
      debugPrint(
        '[$timestamp] 🗑️  바스켓 $basketIndex 관련 명령어 ${toRemove.length + pendingToRemove.length}개 제거 완료',
      );
      _printQueueStatus('바스켓 $basketIndex 전체 명령어 제거', '_$basketIndex');

      // 큐 업데이트 알림
      if (!_queueUpdateController.isClosed) {
        _queueUpdateController.add(_commandQueue.length);
      }
    } else {
      debugPrint('  - 제거 대상 없음');
    }
  }

  // INPUT 명령어 제거 (INPUT_START 수신 시 호출)
  void removeInputCommand(int basketIndex) {
    final inputCommand = 'INPUT_$basketIndex';
    final timestamp = DateTime.now().toString().substring(11, 19);
    debugPrint('[$timestamp] 🔍 [큐 디버그] INPUT 명령어 제거 시도: $inputCommand');
    debugPrint('  - 제거 전 큐 상태: ${_commandQueue.length}개');
    if (_commandQueue.isNotEmpty) {
      debugPrint('  - 제거 전 큐 내용: ${_commandQueue.toList()}');
    }
    _clearPendingCommand(inputCommand);
    final removed = _commandQueue.remove(inputCommand);

    if (removed) {
      debugPrint('  - 제거 성공: ✅');
      debugPrint('  - 제거 후 큐 상태: ${_commandQueue.length}개');
      if (_commandQueue.isNotEmpty) {
        debugPrint('  - 제거 후 큐 내용: ${_commandQueue.toList()}');
      }
      debugPrint('[$timestamp] 🗑️  INPUT 명령어 큐에서 제거: $inputCommand');
      _printQueueStatus('INPUT 명령어 제거', inputCommand);

      // 큐 업데이트 알림
      if (!_queueUpdateController.isClosed) {
        _queueUpdateController.add(_commandQueue.length);
      }
    }
  }

  // OUTPUT 명령어만 제거 (OUTPUT_START 수신 시 호출)
  void removeOutputOnlyCommand(int basketIndex) {
    final outputCommand = 'OUTPUT_$basketIndex';
    final timestamp = DateTime.now().toString().substring(11, 19);
    debugPrint('[$timestamp] 🔍 [큐 디버그] OUTPUT 명령어만 제거 시도: $outputCommand');
    debugPrint('  - 제거 전 큐 상태: ${_commandQueue.length}개');
    if (_commandQueue.isNotEmpty) {
      debugPrint('  - 제거 전 큐 내용: ${_commandQueue.toList()}');
    }
    debugPrint('  - 제거 전 pending_commands: ${_pendingCommands.keys.toList()}');
    _clearPendingCommand(outputCommand);
    debugPrint('  - 제거 후 pending_commands: ${_pendingCommands.keys.toList()}');

    final removed = _commandQueue.remove(outputCommand);

    if (removed) {
      debugPrint('  - 제거 성공: ✅');
      debugPrint('  - 제거 후 큐 상태: ${_commandQueue.length}개');
      if (_commandQueue.isNotEmpty) {
        debugPrint('  - 제거 후 큐 내용: ${_commandQueue.toList()}');
      }
      debugPrint('[$timestamp] 🗑️  OUTPUT 명령어 큐에서 제거: $outputCommand');
      _printQueueStatus('OUTPUT 명령어 제거', outputCommand);

      // 큐 업데이트 알림
      if (!_queueUpdateController.isClosed) {
        _queueUpdateController.add(_commandQueue.length);
      }
    } else {
      debugPrint('  - 제거 실패: ⚠️  큐에 해당 명령어가 없음');
    }
  }

  // SHAPING/SHAPING2 명령어 제거 (SHAPING_START/SHAPING2_START 수신 시 호출)
  void removeShapingCommand(int basketIndex) {
    final shapingCommand = 'SHAPING_$basketIndex';
    final shaping2Command = 'SHAPING2_$basketIndex';
    final timestamp = DateTime.now().toString().substring(11, 19);
    debugPrint(
      '[$timestamp] 🔍 [큐 디버그] SHAPING 명령어 제거 시도: $shapingCommand, $shaping2Command',
    );
    debugPrint('  - 제거 전 큐 상태: ${_commandQueue.length}개');
    if (_commandQueue.isNotEmpty) {
      debugPrint('  - 제거 전 큐 내용: ${_commandQueue.toList()}');
    }
    _clearPendingCommand(shapingCommand);
    _clearPendingCommand(shaping2Command);
    final removed = _commandQueue.remove(shapingCommand);
    final removed2 = _commandQueue.remove(shaping2Command);

    if (removed || removed2) {
      final removedCmd = removed ? shapingCommand : shaping2Command;
      debugPrint('  - 제거 성공: ✅');
      debugPrint('  - 제거 후 큐 상태: ${_commandQueue.length}개');
      if (_commandQueue.isNotEmpty) {
        debugPrint('  - 제거 후 큐 내용: ${_commandQueue.toList()}');
      }
      debugPrint('[$timestamp] 🗑️  SHAPING 명령어 큐에서 제거: $removedCmd');
      _printQueueStatus('SHAPING 명령어 제거', removedCmd);

      // 큐 업데이트 알림
      if (!_queueUpdateController.isClosed) {
        _queueUpdateController.add(_commandQueue.length);
      }
    }
  }

  // CLEAN 명령어 제거
  void removeCleanCommand(int basketIndex) {
    final cleanCommand = 'CLEAN_$basketIndex';
    final timestamp = DateTime.now().toString().substring(11, 19);
    _clearPendingCommand(cleanCommand);
    final removed = _commandQueue.remove(cleanCommand);

    if (removed) {
      debugPrint('[$timestamp] 🗑️  CLEAN 명령어 큐에서 제거: $cleanCommand');
      _printQueueStatus('CLEAN 명령어 제거', cleanCommand);

      // 큐 업데이트 알림
      if (!_queueUpdateController.isClosed) {
        _queueUpdateController.add(_commandQueue.length);
      }
    }
  }

  // CLEAN_UP 명령어 제거 (CLEAN_UP_START 수신 시 호출)
  void removeCleanUpCommand(int basketIndex) {
    final cleanUpCommand = 'CLEAN_UP_$basketIndex';
    final timestamp = DateTime.now().toString().substring(11, 19);
    _clearPendingCommand(cleanUpCommand);
    final removed = _commandQueue.remove(cleanUpCommand);

    if (removed) {
      debugPrint('[$timestamp] 🗑️  CLEAN_UP 명령어 큐에서 제거: $cleanUpCommand');
      _printQueueStatus('CLEAN_UP 명령어 제거', cleanUpCommand);

      // 큐 업데이트 알림
      if (!_queueUpdateController.isClosed) {
        _queueUpdateController.add(_commandQueue.length);
      }
    }
  }

  // CLEAN_DOWN 명령어 제거 (CLEAN_DOWN_START 수신 시 호출)
  void removeCleanDownCommand(int basketIndex) {
    final cleanDownCommand = 'CLEAN_DOWN_$basketIndex';
    final timestamp = DateTime.now().toString().substring(11, 19);
    _clearPendingCommand(cleanDownCommand);
    final removed = _commandQueue.remove(cleanDownCommand);

    if (removed) {
      debugPrint('[$timestamp] 🗑️  CLEAN_DOWN 명령어 큐에서 제거: $cleanDownCommand');
      _printQueueStatus('CLEAN_DOWN 명령어 제거', cleanDownCommand);

      // 큐 업데이트 알림
      if (!_queueUpdateController.isClosed) {
        _queueUpdateController.add(_commandQueue.length);
      }
    }
  }

  // SHAKE 명령어 제거
  void removeShakeCommand(int basketIndex) {
    final shakeCommand = 'SHAKE_$basketIndex';
    final timestamp = DateTime.now().toString().substring(11, 19);
    _clearPendingCommand(shakeCommand);
    final removed = _commandQueue.remove(shakeCommand);

    if (removed) {
      debugPrint('[$timestamp] 🗑️  SHAKE 명령어 큐에서 제거: $shakeCommand');
      _printQueueStatus('SHAKE 명령어 제거', shakeCommand);

      // 큐 업데이트 알림
      if (!_queueUpdateController.isClosed) {
        _queueUpdateController.add(_commandQueue.length);
      }
    }
  }

  // 재전송 대기 중인 명령어 제거 (파이썬 프로젝트의 clear_pending_command와 동일)
  void _clearPendingCommand(String command) {
    final timestamp = DateTime.now().toString().substring(11, 19);
    debugPrint('[$timestamp] 🔍 [재전송 디버그] _clearPendingCommand 호출: $command');
    debugPrint('  - 제거 전 pending_commands: ${_pendingCommands.keys.toList()}');

    // 대소문자 구분 없이 비교 (명령어는 대문자로 저장될 수 있음)
    String? foundKey;
    for (var key in _pendingCommands.keys) {
      if (key.toUpperCase() == command.toUpperCase()) {
        foundKey = key;
        break;
      }
    }

    if (foundKey != null) {
      final info = _pendingCommands[foundKey]!;
      final retryCount = info['retry_count'] as int;
      _pendingCommands.remove(foundKey);

      debugPrint('  - 제거 성공: ✅ (실제 키: $foundKey)');
      debugPrint(
        '  - 제거 후 pending_commands: ${_pendingCommands.keys.toList()}',
      );
      if (retryCount > 0) {
        debugPrint('[$timestamp] ✅ 명령어 완료 (재전송 $retryCount회 후): $foundKey');
      } else {
        debugPrint('[$timestamp] ✅ 명령어 완료: $foundKey');
      }
    } else {
      debugPrint('  - 제거 실패: ⚠️  pending_commands에 "$command"가 없음');
      debugPrint('  - 현재 pending_commands: ${_pendingCommands.keys.toList()}');
      debugPrint('  - 대소문자 무시 비교도 실패');
    }
  }

  // 재전송 타이머 시작
  void _startRetryTimer() {
    _retryTimer?.cancel();
    _retryTimer = Timer.periodic(const Duration(seconds: 3), (timer) {
      _checkPendingCommands();
    });
  }

  // 대기 중인 명령어들의 재전송 처리 (파이썬 프로젝트의 check_pending_commands와 동일)
  Future<bool> _checkPendingCommands({bool forceCheck = false}) async {
    if (_pendingCommands.isEmpty) {
      return false; // 재전송할 명령어 없음
    }

    // 서버 연결이 안 되어 있으면 재전송하지 않음
    if (_serverSocket == null || !_isConnected) {
      return false;
    }

    final currentTime = DateTime.now();
    bool hasRetry = false;

    final commandsToRetry = <String>[];
    final commandsToRemove = <String>[]; // 최대 재시도 횟수 초과한 명령어

    // 최대 재시도 횟수 (5회)
    const maxRetryCount = 10;

    // 큐에 있는 이머전시 명령어 확인 (같은 바스켓의 일반 명령어는 재전송하지 않음)
    final emergencyCommandsInQueue = _commandQueue.where((cmd) {
      final upperCmd = cmd.toUpperCase();
      return upperCmd.startsWith('E_OUTPUT_');
    }).toList();

    // 이머전시 명령어가 큐에 있으면, 같은 바스켓의 일반 OUTPUT는 재전송하지 않음
    final blockedBaskets = <int>{};
    for (final emergencyCmd in emergencyCommandsInQueue) {
      final idxMatch = RegExp(
        r'_(\d+)$',
      ).firstMatch(emergencyCmd.toUpperCase());
      if (idxMatch != null) {
        final idx = int.tryParse(idxMatch.group(1)!);
        if (idx != null) {
          blockedBaskets.add(idx);
        }
      }
    }

    // RUNNING 상태일 때는 재전송하지 않음 (로봇이 이미 명령어를 실행 중)
    if (_isRunning && !forceCheck) {
      return false;
    }

    for (final entry in _pendingCommands.entries) {
      final command = entry.key;
      final info = entry.value;
      final sendTime = info['time'] as DateTime;
      final elapsed = currentTime.difference(sendTime);
      final retryCount = info['retry_count'] as int;

      // 최대 재시도 횟수 초과 시 제거
      if (retryCount >= maxRetryCount) {
        commandsToRemove.add(command);
        continue;
      }

      // 같은 바스켓의 이머전시 명령어가 큐에 있으면 재전송하지 않음
      final upperCmd = command.toUpperCase();
      if (upperCmd.startsWith('OUTPUT_')) {
        final idxMatch = RegExp(r'_(\d+)$').firstMatch(upperCmd);
        if (idxMatch != null) {
          final idx = int.tryParse(idxMatch.group(1)!);
          if (idx != null && blockedBaskets.contains(idx)) {
            final timestamp = DateTime.now().toString().substring(11, 19);
            debugPrint(
              '[$timestamp] ⏸️  재전송 보류: $command (같은 바스켓의 이머전시 명령어가 큐에 있음)',
            );
            LogService.instance.warning(
              '재전송 보류: $command',
              details: '같은 바스켓의 이머전시 명령어가 큐에 있어 재전송하지 않음',
            );
            continue;
          }
        }
      }

      // forceCheck가 true이면 즉시 재전송, 아니면 3초 후 재전송 (와이파이 환경 고려)
      final retryThreshold = forceCheck ? 0 : 3;

      if (elapsed.inSeconds > retryThreshold) {
        commandsToRetry.add(command);
      }
    }

    // 최대 재시도 횟수 초과한 명령어 제거
    for (final command in commandsToRemove) {
      _pendingCommands.remove(command);
      // 큐에서도 제거 (START를 못 받았으므로 큐에 남아있음)
      _commandQueue.remove(command);
      final timestamp = DateTime.now().toString().substring(11, 19);
      debugPrint('[$timestamp] ❌ 명령어 재전송 실패 (최대 재시도 횟수 초과): $command');
      debugPrint('  - 큐에서도 제거됨');
      LogService.instance.warning(
        '명령어 포기: $command',
        details: '최대 재시도 $maxRetryCount회 초과, 큐+pending 모두 제거',
      );
    }
    // 포기한 명령어가 있고 RUNNING 상태면 해제 (START 못 받은 상태)
    if (commandsToRemove.isNotEmpty && _isRunning && _commandQueue.isEmpty) {
      setRunningState(false);
      final timestamp = DateTime.now().toString().substring(11, 19);
      debugPrint('[$timestamp] 🔄 재전송 포기 후 RUNNING 상태 해제');
    }

    // 재전송 실행
    for (final command in commandsToRetry) {
      final info = _pendingCommands[command]!;
      info['retry_count'] = (info['retry_count'] as int) + 1;
      info['time'] = DateTime.now();

      final retryCount = info['retry_count'] as int;
      final timestamp = DateTime.now().toString().substring(11, 19);

      // 재전송 시에는 큐에서 제거하지 않음 (START 메시지를 받을 때 제거)
      if (_serverSocket != null && _isConnected) {
        try {
          // 서버 연결 상태 확인 (더 자세한 로그)
          debugPrint(
            '[$timestamp] 🔄 재전송 시도 ($retryCount/$maxRetryCount): $command',
          );
          debugPrint('  - 서버 소켓 상태: ${_serverSocket != null ? "연결됨" : "null"}');
          debugPrint('  - 연결 상태 플래그: $_isConnected');
          debugPrint('  - 서버 연결 상태: $_isServerConnected');

          _serverSocket!.add(utf8.encode(command));
          hasRetry = true;
          debugPrint('[$timestamp] ✅ 재전송 전송 완료: $command');
          debugPrint('  - START 메시지 수신 대기 중...');

          // 재전송 로그는 첫 번째와 마지막 재시도만 출력 (기존 로그는 위에서 출력)
          if (retryCount != 1 && retryCount != maxRetryCount) {
            debugPrint(
              '[$timestamp] ⚠️  명령어 재전송 ($retryCount/$maxRetryCount): $command',
            );
          }
        } catch (e) {
          debugPrint('[$timestamp] ❌ 재전송 실패: $e');
          debugPrint('  - 서버 소켓: ${_serverSocket != null ? "존재" : "null"}');
          debugPrint('  - 연결 상태: $_isConnected');
          // 재전송 실패 시 pending에서 제거하지 않음 (재연결 후 재시도 가능)
          // _pendingCommands.remove(command); // 제거하지 않음
        }
      } else {
        // 서버 연결이 끊어진 경우
        debugPrint('[$timestamp] ⚠️  서버 연결 끊김 - 재전송 대기: $command');
        debugPrint('  - 서버 소켓: ${_serverSocket != null ? "존재" : "null"}');
        debugPrint('  - 연결 상태 플래그: $_isConnected');
        debugPrint('  - 서버 연결 상태: $_isServerConnected');
        // pending_commands에서 제거하지 않음 (재연결 시 재시도 가능)
      }
    }

    return hasRetry; // 재전송이 발생했으면 True
  }

  // 큐에서 모든 SHAPING/SHAPING2 명령어 제거 (성형 억제 시 사용)
  void removeAllShapingCommands() {
    final removedCommands = <String>[];
    final tempList = _commandQueue.toList();
    _commandQueue.clear();

    for (final command in tempList) {
      final upperCmd = command.toUpperCase();
      // SHAPING_N, SHAPING2_N 제거 (OUTPUT 포함 제외)
      if ((upperCmd.startsWith('SHAPING_') ||
              upperCmd.startsWith('SHAPING2_')) &&
          !upperCmd.contains('OUTPUT')) {
        removedCommands.add(command);
      } else {
        _commandQueue.add(command);
      }
    }

    if (removedCommands.isNotEmpty) {
      final timestamp = DateTime.now().toString().substring(11, 19);
      debugPrint('[$timestamp] 🗑️  모든 SHAPING 명령어 큐에서 제거: $removedCommands');
      _printQueueStatus('SHAPING 명령어 제거', removedCommands.join(', '));

      // 큐 업데이트 알림
      if (!_queueUpdateController.isClosed) {
        _queueUpdateController.add(_commandQueue.length);
      }
    }
  }

  // 큐에서 모든 MOVE 명령어 제거 (1번 바스켓 오버쿡 시 사용)
  void removeAllMoveCommands() {
    final removedCommands = <String>[];
    final tempList = _commandQueue.toList();
    _commandQueue.clear();

    for (final command in tempList) {
      final upperCmd = command.toUpperCase();
      if (upperCmd.startsWith('MOVE_')) {
        removedCommands.add(command);
      } else {
        _commandQueue.add(command);
      }
    }

    if (removedCommands.isNotEmpty) {
      final timestamp = DateTime.now().toString().substring(11, 19);
      debugPrint('[$timestamp] 🗑️  모든 MOVE 명령어 큐에서 제거: $removedCommands');
      _printQueueStatus('MOVE 명령어 제거', removedCommands.join(', '));

      // 큐 업데이트 알림
      if (!_queueUpdateController.isClosed) {
        _queueUpdateController.add(_commandQueue.length);
      }
    }
  }

  // 큐를 운영모드에 맞게 재정렬
  void reorderQueueByOperatingMode() {
    if (_commandQueue.isEmpty) {
      return;
    }

    final timestamp = DateTime.now().toString().substring(11, 19);
    debugPrint('[$timestamp] 🔄 운영모드 변경으로 인한 큐 재정렬 시작');
    debugPrint('  - 현재 큐 크기: ${_commandQueue.length}');
    _printQueueStatus('재정렬 전', null);

    // 큐를 리스트로 변환
    final tempList = _commandQueue.toList();
    _commandQueue.clear();

    // 새로운 우선순위에 따라 재정렬하여 큐에 다시 추가
    for (final command in tempList) {
      _insertCommandByPriority(command);
    }

    debugPrint('[$timestamp] ✅ 큐 재정렬 완료');
    _printQueueStatus('재정렬 후', null);

    // 큐 업데이트 알림
    if (!_queueUpdateController.isClosed) {
      _queueUpdateController.add(_commandQueue.length);
    }
  }

  // 큐 초기화
  void clearQueue() {
    final timestamp = DateTime.now().toString().substring(11, 19);
    debugPrint('[$timestamp] 🗑️  명령어 큐 초기화 요청');
    _commandQueue.clear();
    _isProcessingQueue = false;
    if (!_queueUpdateController.isClosed) {
      _queueUpdateController.add(0);
    }
    _printQueueStatus('큐 초기화 완료', null);
  }

  bool _isMotionCommand(String command) {
    final match = RegExp(r'^\s*([A-Za-z0-9_]+)\s*\(').firstMatch(command);
    final name = match?.group(1)?.toUpperCase();
    if (name == null) return false;
    const motionCommands = {
      'MOVJ',
      'MOVL',
      'MOVLIO',
      'MOVJIO',
      'JOINTMOVJ',
      'MOVJEXT',
      'MOVLEXT',
      'JUMPT',
      'ARC',
      'CIRCLE',
      'SERVOJ',
      'SERVOP',
      'RELJOINTMOVJ',
      'RELMOVJ',
      'RELMOVL',
      'RELMOVJTOOL',
      'RELMOVLTOOL',
      'SYNC',
    };
    return motionCommands.contains(name);
  }

  // 명령어 전송 (Dashboard 29999 / Motion 30003 자동 분기)
  Future<void> sendCommand(String command) async {
    final config = await TcpConfig.loadConfig();
    final timestamp = DateTime.now().toString().substring(11, 19);
    final useMotionPort = _isMotionCommand(command);
    final port = useMotionPort ? config.robotMotionPort : config.robotPort;
    final portName = useMotionPort ? 'motion' : 'dashboard';
    final socket = useMotionPort ? _motionSocket : _commandSocket;

    debugPrint('═══════════════════════════════════════════════════════');
    debugPrint('[$timestamp] 📤 로봇 명령어 전송 시도');
    debugPrint('  포트: $port ($portName)');
    debugPrint('  호스트: ${config.robotHost}');
    debugPrint('  명령어: $command');
    debugPrint('═══════════════════════════════════════════════════════');

    if (socket != null) {
      try {
        socket.add(utf8.encode(command));
        await socket.flush();
        LogService.instance.command(
          'TCP 로봇 명령 flush 완료',
          details: '${config.robotHost}:$port | $command',
        );
        debugPrint('[$timestamp] ✅ 로봇 명령어 전송 성공: $command');
        debugPrint('  → ${config.robotHost}:$port로 전송됨');
      } catch (e) {
        debugPrint('[$timestamp] ❌ 로봇 명령어 전송 실패: $e');
        debugPrint('  명령어: $command');
      }
    } else {
      debugPrint('[$timestamp] ⚠️  로봇 소켓이 연결되지 않음');
      debugPrint('  명령어: $command (전송되지 않음)');
      // 연결이 안 되어 있으면 자동으로 연결 시도
      final connected = await connectToRobot();
      if (connected) {
        try {
          final retrySocket = useMotionPort ? _motionSocket : _commandSocket;
          if (retrySocket == null) {
            debugPrint('[$timestamp] ❌ 재연결 후에도 $portName 소켓이 없음');
            return;
          }
          retrySocket.add(utf8.encode(command));
          await retrySocket.flush();
          LogService.instance.command(
            'TCP 로봇 명령 flush 완료',
            details: 'reconnected | ${config.robotHost}:$port | $command',
          );
          debugPrint('[$timestamp] ✅ 로봇 명령어 전송 성공 (재연결 후): $command');
        } catch (e) {
          debugPrint('[$timestamp] ❌ 로봇 명령어 전송 실패: $e');
        }
      }
    }
  }

  // 로봇 명령어 전송 (JSON에서 명령어 가져와서 전송)
  Future<void> sendRobotCommand(String category, String command) async {
    final commandString = await ConfigService.getRobotCommand(
      category,
      command,
    );
    if (commandString.isEmpty) {
      debugPrint('⚠️  로봇 명령어를 찾을 수 없음: $category.$command');
      return;
    }
    await sendCommand(commandString);
  }

  Future<void> _sendRobotCommandWithRecoveryDelay(
    String category,
    String command,
  ) async {
    await sendRobotCommand(category, command);
    await Future.delayed(_recoveryCommandDelay);
  }

  // 로봇 활성화
  Future<void> enableRobot() async {
    await _sendRobotCommandWithRecoveryDelay('ROBOT_CONTROL', 'enable');
  }

  // 로봇 비활성화
  Future<void> disableRobot() async {
    await _sendRobotCommandWithRecoveryDelay('ROBOT_CONTROL', 'disable');
  }

  // RequestControl (TCP 모드로 제어 모드 변경)
  Future<void> requestControl() async {
    await _sendRobotCommandWithRecoveryDelay(
      'ROBOT_CONTROL',
      'request_control',
    );
  }

  // Dashboard 연결 해제 (다른 클라이언트 연결 끊기)
  Future<void> closeDashboard() async {
    debugPrint('🔌 Dashboard 연결 해제 명령어 전송: close()');
    await _sendRobotCommandWithRecoveryDelay('DASHBOARD', 'close');
  }

  // TCP ON
  Future<void> tcpOn() async {
    await _sendRobotCommandWithRecoveryDelay('ROBOT_CONTROL', 'tcp_on');
  }

  // 비상정지
  Future<void> emergencyStop() async {
    await _sendRobotCommandWithRecoveryDelay('EMERGENCY', 'stop');
  }

  // 비상정지 해제
  Future<void> emergencyRelease() async {
    await _sendRobotCommandWithRecoveryDelay('EMERGENCY', 'release');
  }

  // 스크립트 실행 (로봇 29999로 전송 + 6601 연결 시도)
  /// Continue() 전송 - 일시정지(robotMode 10) 해제
  Future<void> continueScript() async {
    try {
      await _sendRobotCommandWithRecoveryDelay('SCRIPT', 'continue');
      debugPrint('📤 [29999] Continue() 전송 - 일시정지 해제');
      LogService.instance.command('Continue() 전송 - 일시정지 해제');
    } catch (e) {
      debugPrint('❌ Continue() 전송 실패: $e');
    }
  }

  Future<void> runScript({String? scriptName}) async {
    try {
      // 1. 로봇 포트(29999)로 스크립트 실행 명령 전송
      await _sendRobotCommandWithRecoveryDelay('SCRIPT', 'run');
      debugPrint('📤 [29999] 스크립트 실행 명령 전송');

      // 2. 스크립트 시작 후 6601 서버 연결 시도
      _manualScriptStopRequested = false;
      _lastManualScriptStopAt = null;
      _isScriptRunning = true;
      unawaited(_connectToServerAfterRunScript());
      Future.delayed(const Duration(seconds: 2), () async {
        if (_isScriptRunning) {
          if (_serverSocket != null && _isConnected) return;
          debugPrint('🔌 스크립트 시작됨 - 6601 서버 연결 시도...');
          final connected = await connectToServer();
          if (connected) {
            debugPrint('✅ 6601 서버 연결 성공');
            // GET_SCRIPT_STATUS 자동 전송은 비활성화
          } else {
            debugPrint('⚠️ 6601 서버 연결 실패 - 자동 재연결 시도 중');
          }
        }
      });
    } catch (e) {
      debugPrint('❌ 스크립트 실행 명령 전송 실패: $e');
    }
  }

  Future<void> _connectToServerAfterRunScript() async {
    var retryCount = 0;

    while (_isScriptRunning) {
      if (!_isScriptRunning) return;
      if (_serverSocket != null && _isConnected) return;

      retryCount++;
      final timestamp = DateTime.now().toString().substring(11, 19);
      debugPrint('[$timestamp] 6601 연결 시도 (RunScript 직후, $retryCount회)');

      final connected = await connectToServer();

      if (connected) {
        debugPrint('[$timestamp] 6601 연결 성공 (RunScript 직후)');
        return;
      }

      await Future.delayed(const Duration(seconds: 1));
    }
  }

  // 복구 완료 시 완료 트레이 INIT 전송 콜백 등록
  void setTrayInitCallback(VoidCallback callback) {
    _onTrayInitCallback = callback;
  }

  // 완료 트레이 상태를 로봇에 전송 (비상정지 복구 후 스크립트 초기화 시 동기화)
  // tray1Filled: 1번 완료트레이에 메뉴 있음, tray2Filled: 2번 완료트레이에 메뉴 있음
  Future<void> sendTrayStatus({
    required bool tray1Filled,
    required bool tray2Filled,
  }) async {
    final timestamp = DateTime.now().toString().substring(11, 19);
    String initCmd;
    if (tray1Filled && tray2Filled) {
      initCmd = 'INIT_OUT_BOTH_ON';
    } else if (tray1Filled) {
      initCmd = 'INIT_OUT_1_ON';
    } else if (tray2Filled) {
      initCmd = 'INIT_OUT_2_ON';
    } else {
      initCmd = 'INIT_OUT_BOTH_OFF';
    }
    // 6601 소켓으로 직접 전송 (큐에 쌓지 않음)
    if (_serverSocket != null && _isConnected) {
      _serverSocket!.add(utf8.encode(initCmd));
      // INIT 에코(OUT_X_ON)는 home_page에서 _lastOutputMenu null 체크로 무해하게 처리됨
      debugPrint('[$timestamp] 📤 완료트레이 INIT 직접 전송 (6601): $initCmd');
      LogService.instance.command('완료트레이 INIT 전송: $initCmd');
    } else {
      debugPrint('[$timestamp] ⚠️  6601 소켓 미연결 - INIT 전송 불가: $initCmd');
    }
  }

  // 완료 트레이 수동 비우기 명령 전송 (6601 서버 포트로 직접 전송)
  // 물리 매핑: UI 1번 트레이 = OUT_2, UI 2번 트레이 = OUT_1
  Future<void> sendManualTrayOff(int trayIndex) async {
    final timestamp = DateTime.now().toString().substring(11, 19);
    // 물리 매핑 적용
    final physicalNum = trayIndex == 0 ? 2 : 1;
    final cmd = 'MANUAL_OUT_${physicalNum}_OFF';
    if (_serverSocket != null && _isConnected) {
      _serverSocket!.add(utf8.encode(cmd));
      debugPrint('[$timestamp] 📤 완료트레이 수동 비우기 전송 (6601): $cmd');
      LogService.instance.command('완료트레이 수동 비우기: $cmd');
    } else {
      debugPrint('[$timestamp] ⚠️  6601 소켓 미연결 - 수동 비우기 전송 불가: $cmd');
    }
  }

  // 스크립트 정지 (로봇 29999 포트로 전송)
  Future<void> stopScript({bool suppressRecoveryDialog = false}) async {
    // 스크립트 상태 조회 타이머 중지
    _scriptStatusTimer?.cancel();
    _scriptStatusTimer = null;

    if (suppressRecoveryDialog) {
      _manualScriptStopRequested = true;
      _lastManualScriptStopAt = DateTime.now();
    }

    // 스크립트 상태를 OFF로 설정
    _isScriptOn = false;
    _isScriptRunning = false;
    _lastScriptOnTime = null;
    if (!_scriptStatusController.isClosed) {
      _scriptStatusController.add(false);
    }

    try {
      // 1. 로봇 포트(29999)로 스크립트 정지 명령 전송
      await _sendRobotCommandWithRecoveryDelay('SCRIPT', 'stop');
      debugPrint('📤 [29999] 스크립트 정지 명령 전송');

      // 2. 6601 포트로 스크립트 정지 명령 전송 (연결된 경우에만)
      if (_serverSocket != null && _isConnected) {
        final stopCmd = await ConfigService.getServerCommand('SCRIPT', 'stop');
        _serverSocket!.add(utf8.encode(stopCmd));
        debugPrint('📤 [6601] 스크립트 정지 명령 전송: $stopCmd');

        // 3. 스크립트 정지 후 6601 연결 해제 (스크립트가 꺼지면 6601도 닫힘)
        await Future.delayed(const Duration(milliseconds: 500));
        await disconnectServer();
        debugPrint('🔌 6601 서버 연결 해제 (스크립트 정지)');
      }
    } catch (e) {
      debugPrint('❌ 스크립트 정지 명령 전송 실패: $e');
    }
  }

  // 일시정지
  Future<void> pause() async {
    await _sendRobotCommandWithRecoveryDelay('PAUSE', 'pause');
  }

  // 재개
  Future<void> resume() async {
    await _sendRobotCommandWithRecoveryDelay('PAUSE', 'continue');
  }

  // 에러 클리어
  Future<void> clearError() async {
    await _sendRobotCommandWithRecoveryDelay('ERROR', 'clear');
  }

  // 홈 포즈로 이동
  Future<void> moveToHomePose() async {
    await _sendRobotCommandWithRecoveryDelay('MOVEMENT', 'home_pose');
  }

  // 청소 포즈로 이동
  Future<void> moveToCleanPose() async {
    await _sendRobotCommandWithRecoveryDelay('MOVEMENT', 'clean_pose');
  }

  // 직접교시 모드 시작
  Future<void> startDirectTeach() async {
    await _sendRobotCommandWithRecoveryDelay('DIRECT_TEACH', 'start');
  }

  // 직접교시 모드 정지
  Future<void> stopDirectTeach() async {
    await _sendRobotCommandWithRecoveryDelay('DIRECT_TEACH', 'stop');
  }

  // 그리퍼 제어
  Future<void> controlGripper(String action) async {
    // action: 'idle_1', 'idle_2', 'open_1', 'open_2', 'close_1', 'close_2'
    // OPEN: idle_1 → idle_2 → open_1 → open_2 (연속 전송, 겹치지 않게)
    // CLOSE: idle_1 → idle_2 → close_1 → close_2 (연속 전송, 겹치지 않게)
    debugPrint('🔧 그리퍼 제어 시작: action=$action');
    debugPrint('  - 로봇 소켓 연결 상태: ${_commandSocket != null}');
    Future<void> sendGripperStep(String step) async {
      await sendRobotCommand('GRIPPER', step);
      await Future.delayed(_gripperCommandDelay);
    }

    if (action == 'open_1') {
      debugPrint('  - GRIPPER OPEN 시퀀스 시작');
      await sendGripperStep('idle_1'); // ToolDO(1, 1)
      debugPrint('  - idle_1 전송 완료');
      await sendGripperStep('idle_2'); // ToolDO(2, 1)
      debugPrint('  - idle_2 전송 완료');
      await sendGripperStep('open_1'); // ToolDO(1, 0)
      debugPrint('  - open_1 전송 완료');
      await sendGripperStep('open_2'); // ToolDO(2, 1)
      debugPrint('  - open_2 전송 완료');
      debugPrint('✅ 그리퍼 OPEN 시퀀스 완료');
    } else if (action == 'close_1') {
      await sendGripperStep('idle_1'); // ToolDO(1, 1)
      await sendGripperStep('idle_2'); // ToolDO(2, 1)
      await sendGripperStep('close_1'); // ToolDO(1, 1)
      await sendGripperStep('close_2'); // ToolDO(2, 0)
    } else {
      // idle 또는 기타 명령은 그대로 전송
      await sendGripperStep(action);
    }
    await Future.delayed(_recoveryCommandDelay);
  }

  // 마지막 실행된 명령어 가져오기
  String? getLastCommand() {
    return _lastExecutedCommand;
  }

  // 마지막 실행된 작업 명령어 가져오기 (OUTPUT, MOVE, INPUT 등 - 에러 복구용)
  // 우선순위: 충돌 시 보존된 명령 > 재수행 슬롯 > 마지막 전송된 명령
  String? getLastWorkCommand() {
    return _lastWorkCommandBeforeCollision ??
        _reexecutionCommand ??
        _lastWorkCommand;
  }

  // 마지막 명령어의 motion_end 수신 여부 가져오기
  bool get lastCommandMotionEndReceived => _lastCommandMotionEndReceived;

  // 충돌/비상정지 발생 시 보존된 원래 명령어
  String? get lastWorkCommandBeforeCollision => _lastWorkCommandBeforeCollision;

  // 바스켓 조작 명령어였는지 확인 (MOVE, OUTPUT, SHAPING, SHAKE, INPUT 등)
  // 재수행 슬롯도 포함하여 확인
  bool get wasBasketManipulationCommand {
    final cmd =
        (_lastWorkCommandBeforeCollision ??
                _reexecutionCommand ??
                _lastWorkCommand)
            ?.toUpperCase() ??
        '';
    return cmd.contains('MOVE') ||
        cmd.contains('OUTPUT') ||
        cmd.contains('SHAPING') ||
        cmd.contains('SHAKE') ||
        cmd.contains('INPUT');
  }

  // 충돌/비상정지 시점의 작업 명령어 정보 (사람이 읽을 수 있는 형태)
  // 재수행 슬롯도 포함하여 확인
  String? get basketManipulationInfo {
    final cmd =
        (_lastWorkCommandBeforeCollision ??
                _reexecutionCommand ??
                _lastWorkCommand)
            ?.toUpperCase() ??
        '';
    return commandToReadable(cmd);
  }

  // 큐의 다음 명령어 정보 (사람이 읽을 수 있는 형태)
  String? get nextQueueCommandInfo {
    if (_commandQueue.isEmpty) return null;
    return commandToReadable(_commandQueue.first.toUpperCase());
  }

  // 명령어를 사람이 읽을 수 있는 형태로 변환
  String? commandToReadable(String cmd) {
    if (cmd.isEmpty) return null;

    // 바스켓 번호 추출
    final numMatch = RegExp(r'(\d+)').firstMatch(cmd);
    final basketNum = numMatch != null
        ? int.tryParse(numMatch.group(1)!)
        : null;

    if (cmd.contains('MOVE_START') ||
        cmd.contains('MOVE START') ||
        cmd.contains('MOVE_')) {
      return basketNum != null ? '1번 → ${basketNum + 1}번 이동' : '바스켓 이동';
    } else if (cmd.contains('E_OUTPUT') || cmd.contains('E_SHAPING_OUTPUT')) {
      return basketNum != null ? '${basketNum + 1}번 바스켓 긴급 꺼내기' : '긴급 꺼내기';
    } else if (cmd.contains('OUTPUT')) {
      return basketNum != null ? '${basketNum + 1}번 바스켓 꺼내기' : '바스켓 꺼내기';
    } else if (cmd.contains('SHAPING')) {
      return basketNum != null ? '${basketNum + 1}번 바스켓 성형' : '성형';
    } else if (cmd.contains('SHAKE')) {
      return basketNum != null ? '${basketNum + 1}번 바스켓 흔들기' : '흔들기';
    } else if (cmd.contains('INPUT')) {
      return '투입';
    } else if (cmd.contains('INIT')) {
      return '초기화';
    }
    return null;
  }

  // motion_end 수신 처리 (마지막 명령어의 motion_end 수신 여부를 true로 설정)
  void setLastCommandMotionEndReceived() {
    _lastCommandMotionEndReceived = true;
    final timestamp = DateTime.now().toString().substring(11, 19);
    debugPrint('[$timestamp] ✅ 마지막 명령어의 motion_end 수신 확인: $_lastWorkCommand');
    // 비상정지 중단 명령이 있었으면 클리어 (MOTION_END가 왔으므로 물리적 동작 완료)
    if (_lastWorkCommandBeforeCollision != null) {
      debugPrint(
        '[$timestamp] 🧹 MOTION_END 수신 → 중단된 명령 클리어: $_lastWorkCommandBeforeCollision',
      );
      _lastWorkCommandBeforeCollision = null;
    }
  }

  // 재전송 대기 중인 명령어 목록 가져오기
  List<String> getPendingCommands() {
    return _pendingCommands.keys.toList();
  }

  /// pending_commands에서 특정 prefix를 가진 명령어들을 모두 제거한다.
  /// - START/END가 누락되는 네트워크 환경에서 "END는 받았는데 다음 명령이 안 나가는" 현상이
  ///   pending에 남은 이전 명령어 때문에 발생할 수 있어, END 수신 시점에 정리 용도로 사용한다.
  void clearPendingByPrefix(String prefix) {
    final upperPrefix = prefix.toUpperCase();
    final toRemove = _pendingCommands.keys
        .where((k) => k.toUpperCase().startsWith(upperPrefix))
        .toList();
    if (toRemove.isEmpty) return;

    final timestamp = DateTime.now().toString().substring(11, 19);
    debugPrint('[$timestamp] 🧹 pending_commands prefix 제거: "$upperPrefix"');
    debugPrint('  - 제거 대상: $toRemove');
    for (final k in toRemove) {
      _pendingCommands.remove(k);
    }
    debugPrint('  - 제거 후 pending_commands: ${_pendingCommands.keys.toList()}');
  }

  // 수행 중이던 명령어 재수행 (pending_commands의 첫 번째 명령어 또는 마지막 작업 명령어)
  Future<bool> reexecutePendingCommand() async {
    final timestamp = DateTime.now().toString().substring(11, 19);

    // ★ motion_end를 이미 받은 상태면 재수행하지 않고 다음 명령으로 진행
    if (_lastCommandMotionEndReceived) {
      debugPrint('[$timestamp] ✅ motion_end 이미 수신됨 → 재수행 불필요, 다음 명령 진행');
      debugPrint('  - 완료된 명령어: $_lastWorkCommand');
      debugPrint('  - 큐 대기 명령어: ${_commandQueue.length}개');
      // pending 정리
      if (_lastWorkCommand != null) {
        _pendingCommands.remove(_lastWorkCommand);
      }
      _lastWorkCommandBeforeCollision = null;
      _reexecutionCommand = null;
      // 복구 완료 알림 (MOVE 재체크 등)
      if (!_collisionClearedController.isClosed) {
        _collisionClearedController.add(null);
      }
      // RUNNING 해제 후 다음 명령 진행
      setRunningState(false);
      if (_commandQueue.isNotEmpty) {
        _processQueue();
      }
      return true;
    }

    // 0. 충돌 발생 시 보존된 원래 명령어가 있으면 재수행
    //    단, MOVE 명령어인 경우 복구 중 1번 바스켓 오버쿡이 발생했으면 E_OUTPUT으로 교체
    if (_lastWorkCommandBeforeCollision != null &&
        _lastWorkCommandBeforeCollision!.isNotEmpty) {
      final preservedUpper = _lastWorkCommandBeforeCollision!.toUpperCase();
      final isMoveCommand =
          preservedUpper.contains('MOVE_START') ||
          preservedUpper.contains('MOVE START');

      // MOVE 명령어일 때: 1번 바스켓(인덱스 0)이 현재 오버쿡 상태면 E_OUTPUT으로 교체
      String commandToReexecute = _lastWorkCommandBeforeCollision!;
      if (isMoveCommand && isBasketOvercooking(0)) {
        final emergencyCmd = getEmergencyOutputCommand(0);
        debugPrint('[$timestamp] 🚨 MOVE 명령어 → 오버쿡 이머전시 명령어로 교체');
        debugPrint('  - 원래 MOVE 명령어: $_lastWorkCommandBeforeCollision');
        debugPrint('  - 교체 명령어: $emergencyCmd');
        debugPrint('  - 사유: 1번 바스켓(인덱스 0) 현재 오버쿡 상태');
        // 큐에 동일한 이머전시 명령어가 있으면 제거 (중복 방지)
        _commandQueue.remove(emergencyCmd);
        commandToReexecute = emergencyCmd;
      }

      debugPrint('[$timestamp] 🔄 충돌 발생 시 보존된 원래 명령어 재수행: $commandToReexecute');
      debugPrint('  - 충돌 전 원래 명령어: $_lastWorkCommandBeforeCollision');
      debugPrint('  - 현재 마지막 명령어: $_lastWorkCommand');
      debugPrint('  - 재수행 명령어를 별도 슬롯에 저장 (큐와 독립)');

      // 큐에서 동일 명령어/동일 바스켓 중복 제거 (비상정지 중 타이머가 추가한 것 포함)
      _commandQueue.removeWhere((cmd) => cmd == commandToReexecute);
      final reexecUpper = commandToReexecute.toUpperCase();
      if (reexecUpper.contains('OUTPUT')) {
        final numMatch = RegExp(r'(\d+)').firstMatch(reexecUpper);
        if (numMatch != null) {
          final basketIdx = numMatch.group(1);
          _commandQueue.removeWhere((cmd) {
            final u = cmd.toUpperCase();
            return u.contains('OUTPUT') && u.contains('_$basketIdx');
          });
        }
      }
      if (reexecUpper.contains('SHAPING') && !reexecUpper.contains('OUTPUT')) {
        final numMatch = RegExp(r'(\d+)').firstMatch(reexecUpper);
        if (numMatch != null) {
          final basketIdx = numMatch.group(1);
          _commandQueue.removeWhere((cmd) {
            final u = cmd.toUpperCase();
            return u.contains('SHAPING') &&
                u.contains('_$basketIdx') &&
                !u.contains('OUTPUT');
          });
        }
      }

      // 별도 슬롯에 저장 (큐에 넣지 않음 → _processQueue에서 최우선 처리)
      _reexecutionCommand = commandToReexecute;
      debugPrint('[$timestamp] 🚨 재수행 슬롯 설정: $_reexecutionCommand');
      debugPrint('  - 큐와 독립된 별도 슬롯 → 이머전시/일반 명령어보다 항상 먼저 처리');

      // pending_commands에서도 제거 (재수행 중이므로)
      _pendingCommands.remove(commandToReexecute);

      // 보존된 명령어 리셋 (재수행 슬롯에 넣었으므로)
      _lastWorkCommandBeforeCollision = null;
      // 복구 완료 알림 (MOVE 재체크 등)
      if (!_collisionClearedController.isClosed) {
        _collisionClearedController.add(null);
      }

      debugPrint('[$timestamp] ✅ 재수행 명령어를 별도 슬롯에 저장: $commandToReexecute');
      _printQueueStatus('재수행 슬롯 설정', commandToReexecute);

      // 큐 업데이트 알림
      if (!_queueUpdateController.isClosed) {
        _queueUpdateController.add(_commandQueue.length);
      }

      // RUNNING 상태 해제 후 큐 처리 시작 (재수행은 새로운 명령 전송이므로)
      setRunningState(false);
      _processQueue();

      return true;
    }

    // 1. pending_commands에 실제 작업 명령어가 있으면 첫 번째 것을 재수행
    if (_pendingCommands.isNotEmpty) {
      // 실제 작업 명령어만 필터링
      final workCommands = _pendingCommands.keys
          .where((cmd) => _isWorkCommand(cmd.toUpperCase()))
          .toList();

      if (workCommands.isNotEmpty) {
        final firstWorkCommand = workCommands.first;
        debugPrint('[$timestamp] 🔄 수행 중이던 작업 명령어 재수행: $firstWorkCommand');
        debugPrint('  - pending_commands: ${_pendingCommands.keys.toList()}');
        debugPrint('  - 재수행 명령어를 별도 슬롯에 저장 (큐와 독립)');

        // pending_commands에서 제거
        _pendingCommands.remove(firstWorkCommand);

        // 큐에 이미 같은 명령어가 있으면 제거 (중복 방지)
        _commandQueue.remove(firstWorkCommand);

        // 별도 슬롯에 저장 (큐에 넣지 않음)
        _reexecutionCommand = firstWorkCommand;

        debugPrint('[$timestamp] ✅ 재수행 명령어를 별도 슬롯에 저장: $firstWorkCommand');
        _printQueueStatus('재수행 슬롯 설정', firstWorkCommand);

        // 큐 업데이트 알림
        if (!_queueUpdateController.isClosed) {
          _queueUpdateController.add(_commandQueue.length);
        }

        // RUNNING 상태 해제 후 큐 처리 시작 (재수행은 새로운 명령 전송이므로)
        setRunningState(false);
        _processQueue();

        return true;
      }
    }

    // 2. pending_commands에 없으면 마지막 작업 명령어 재수행
    if (_lastWorkCommand != null && _lastWorkCommand!.isNotEmpty) {
      debugPrint('[$timestamp] 🔄 마지막 작업 명령어 재수행: $_lastWorkCommand');
      debugPrint('  - 참고: _lastExecutedCommand: $_lastExecutedCommand');
      debugPrint('  - 재수행 명령어를 별도 슬롯에 저장 (큐와 독립)');

      // 큐에서 동일 바스켓의 중복 명령어 제거
      _commandQueue.removeWhere((cmd) => cmd == _lastWorkCommand!);
      final lwcUpper = _lastWorkCommand!.toUpperCase();
      if (lwcUpper.contains('OUTPUT')) {
        final numMatch = RegExp(r'(\d+)').firstMatch(lwcUpper);
        if (numMatch != null) {
          final basketIdx = numMatch.group(1);
          _commandQueue.removeWhere((cmd) {
            final u = cmd.toUpperCase();
            return u.contains('OUTPUT') && u.contains('_$basketIdx');
          });
        }
      }
      if (lwcUpper.contains('SHAPING')) {
        final numMatch = RegExp(r'(\d+)').firstMatch(lwcUpper);
        if (numMatch != null) {
          final basketIdx = numMatch.group(1);
          _commandQueue.removeWhere((cmd) {
            final u = cmd.toUpperCase();
            return u.contains('SHAPING') &&
                u.contains('_$basketIdx') &&
                !u.contains('OUTPUT');
          });
        }
      }

      // 별도 슬롯에 저장 (큐에 넣지 않음)
      _reexecutionCommand = _lastWorkCommand;
      debugPrint('[$timestamp] 🚨 재수행 슬롯 설정: $_reexecutionCommand');
      debugPrint('  - 큐와 독립된 별도 슬롯 → 이머전시/일반 명령어보다 항상 먼저 처리');

      debugPrint('[$timestamp] ✅ 재수행 명령어를 별도 슬롯에 저장: $_lastWorkCommand');
      _printQueueStatus('재수행 슬롯 설정', _lastWorkCommand!);

      // 큐 업데이트 알림
      if (!_queueUpdateController.isClosed) {
        _queueUpdateController.add(_commandQueue.length);
      }

      // RUNNING 상태 해제 후 큐 처리 시작 (재수행은 새로운 명령 전송이므로)
      setRunningState(false);
      _processQueue();

      return true;
    }

    debugPrint('[$timestamp] ⚠️  재수행할 작업 명령어 없음');
    debugPrint('  - pending_commands: ${_pendingCommands.keys.toList()}');
    debugPrint('  - _lastWorkCommand: $_lastWorkCommand');
    debugPrint(
      '  - _lastWorkCommandBeforeCollision: $_lastWorkCommandBeforeCollision',
    );
    debugPrint('  - _lastExecutedCommand: $_lastExecutedCommand');

    return false; // 재수행할 명령어 없음
  }

  // Python numpy 파서로 바이너리 데이터 파싱
  // Python numpy 파서 서버 시작
  Future<bool> _startPythonParserServer() async {
    if (kIsWeb) {
      return false;
    }

    if (_pythonServerProcess != null) {
      // 이미 실행 중이면 확인만
      try {
        _pythonServerProcess!.exitCode;
        return true;
      } catch (e) {
        // 프로세스가 종료되었으면 재시작
        _pythonServerProcess = null;
      }
    }

    try {
      final currentDir = Directory.current.path;
      final scriptPath = '$currentDir/scripts/robot_feedback_server.py';

      debugPrint('🚀 Python numpy 파서 서버 시작 중...');
      _pythonServerProcess = await Process.start(
        'python',
        [scriptPath, _pythonServerPort.toString()],
        runInShell: true,
        workingDirectory: currentDir,
      );

      // 서버 시작 대기 (1초)
      await Future.delayed(const Duration(seconds: 1));

      // 서버 연결 시도
      return await _connectToPythonParserServer();
    } catch (e) {
      debugPrint('❌ Python 서버 시작 실패: $e');
      _pythonServerProcess?.kill();
      _pythonServerProcess = null;
      return false;
    }
  }

  // Python 파서 서버에 연결
  Future<bool> _connectToPythonParserServer() async {
    if (kIsWeb) {
      return false;
    }

    if (_pythonParserSocket != null) {
      try {
        // 이미 연결되어 있는지 확인
        return true;
      } catch (e) {
        _pythonParserSocket = null;
      }
    }

    try {
      _pythonParserSocket = await Socket.connect(
        'localhost',
        _pythonServerPort,
      ).timeout(const Duration(seconds: 2));

      // 소켓 리스너 설정 (응답 수신)
      _pythonResponseBuffer.clear();
      _pythonParserSocket!.listen(
        (data) {
          _pythonResponseBuffer.addAll(data);
          _processPythonResponse();
        },
        onError: (error) {
          debugPrint('⚠️  Python 파서 서버 소켓 오류: $error');
          _pythonParserSocket = null;
          if (_pythonResponseCompleter != null &&
              !_pythonResponseCompleter!.isCompleted) {
            _pythonResponseCompleter!.completeError(error);
            _pythonResponseCompleter = null;
          }
        },
        onDone: () {
          debugPrint('⚠️  Python 파서 서버 연결 종료');
          _pythonParserSocket = null;
          if (_pythonResponseCompleter != null &&
              !_pythonResponseCompleter!.isCompleted) {
            _pythonResponseCompleter!.completeError(Exception('서버 연결 종료'));
            _pythonResponseCompleter = null;
          }
        },
      );

      debugPrint('✅ Python numpy 파서 서버 연결 성공: localhost:$_pythonServerPort');
      return true;
    } catch (e) {
      // debugPrint('❌ Python 파서 서버 연결 실패: $e'); // 로그 제거 (반복 출력 방지)
      _pythonParserSocket = null;
      return false;
    }
  }

  // Python 서버 응답 처리
  void _processPythonResponse() {
    if (_pythonResponseCompleter == null ||
        _pythonResponseCompleter!.isCompleted) {
      return;
    }

    // 최소 4바이트 필요 (길이 정보)
    if (_pythonResponseBuffer.length < 4) {
      return;
    }

    // 길이 정보 읽기
    final lengthData = ByteData.view(
      Uint8List.fromList(_pythonResponseBuffer.sublist(0, 4)).buffer,
    );
    final responseLength = lengthData.getUint32(0, Endian.big);

    // 전체 응답이 도착했는지 확인
    if (_pythonResponseBuffer.length < 4 + responseLength) {
      return;
    }

    // JSON 데이터 추출
    final jsonBytes = _pythonResponseBuffer.sublist(4, 4 + responseLength);
    _pythonResponseBuffer.removeRange(0, 4 + responseLength);

    try {
      final jsonString = utf8.decode(jsonBytes);
      final jsonData = jsonDecode(jsonString) as Map<String, dynamic>;
      _pythonResponseCompleter!.complete(jsonData);
      _pythonResponseCompleter = null;
    } catch (e) {
      _pythonResponseCompleter!.completeError(e);
      _pythonResponseCompleter = null;
    }
  }

  // Python 파서 서버 응답 버퍼
  final List<int> _pythonResponseBuffer = [];
  Completer<Map<String, dynamic>>? _pythonResponseCompleter;

  Future<void> _parseWithPython(List<int> packet) async {
    // Python 서버가 없으면 시작
    if (_pythonParserSocket == null && _pythonServerProcess == null) {
      final started = await _startPythonParserServer();
      if (!started) {
        // 서버 시작 실패 시 Dart 파서로 폴백
        final feedbackData = RobotFeedbackData.fromBytes(packet);
        if (feedbackData != null) {
          _handleParsedFeedbackData(feedbackData);
        }
        return;
      }
    }

    // 연결이 끊어진 경우 재연결 시도
    if (_pythonParserSocket == null) {
      final connected = await _connectToPythonParserServer();
      if (!connected) {
        final feedbackData = RobotFeedbackData.fromBytes(packet);
        if (feedbackData != null) {
          _handleParsedFeedbackData(feedbackData);
        }
        return;
      }
    }

    try {
      // 응답 대기 Completer 생성
      final completer = Completer<Map<String, dynamic>>();
      _pythonResponseCompleter = completer;

      // 데이터 길이 전송 (4바이트)
      final lengthBytes = Uint8List(4);
      final lengthData = ByteData.view(lengthBytes.buffer);
      lengthData.setUint32(0, packet.length, Endian.big);
      _pythonParserSocket!.add(lengthBytes);

      // 실제 데이터 전송
      _pythonParserSocket!.add(packet);

      // 응답 대기 (타임아웃 500ms)
      final jsonData = await completer.future.timeout(
        const Duration(milliseconds: 500),
      );

      if (jsonData.containsKey('error')) {
        debugPrint('⚠️  Python 파서 오류: ${jsonData['error']}');
        // 오류 발생 시 Dart 파서로 폴백
        final feedbackData = RobotFeedbackData.fromBytes(packet);
        if (feedbackData != null) {
          _handleParsedFeedbackData(feedbackData);
        }
        return;
      }

      // 파싱된 데이터를 RobotFeedbackData로 변환 (LED 표시에 필요한 robotMode와 ProgramState, RunTime, ErrorStatus)
      final robotMode = (jsonData['robotMode'] as num?)?.toInt() ?? 0;
      final robotModeText = jsonData['robotModeText'] as String? ?? '';
      final programState =
          (jsonData['programState'] as num?)?.toDouble() ?? 0.0;
      final runTime = (jsonData['runTime'] as num?)?.toInt() ?? 0;
      final errorStatus = (jsonData['errorStatus'] as num?)?.toInt() ?? 0;

      // robotMode가 유효하지 않거나 Unknown이 포함된 경우 Dart 파서로 폴백
      if (robotMode < 1 ||
          robotMode > 11 ||
          robotModeText.contains('Unknown') ||
          robotModeText.contains('unknown')) {
        // Python 파서가 잘못된 값을 반환했으므로 Dart 파서로 폴백
        final feedbackData = RobotFeedbackData.fromBytes(packet);
        if (feedbackData != null) {
          _handleParsedFeedbackData(feedbackData);
        }
        return;
      }

      // LED 표시에 필요한 최소한의 데이터만 포함 (성능 최적화)
      final feedbackData = RobotFeedbackData(
        len: 0,
        reserve: [],
        digitalInputs: 0,
        digitalOutputs: 0,
        robotMode: robotMode, // LED 표시에 필요한 필드
        timeStamp: 0,
        runTime: runTime, // RunTime 파싱된 값 사용
        testValue: 0,
        reserve2: [],
        speedScaling: 0.0,
        reserve3: [],
        vRobot: 0.0,
        iRobot: 0.0,
        programState: programState, // ProgramState 파싱된 값 사용
        safetyOIn: 0,
        safetyOOut: 0,
        reserve4: [],
        qTarget: [],
        qDTarget: [],
        qDDTarget: [],
        iTarget: [],
        mTarget: [],
        qActual: [],
        qDActual: [],
        iActual: [],
        actualTCPForce: [],
        toolVectorActual: [],
        tcpSpeedActual: [],
        tcpForce: [],
        toolVectorTarget: [],
        tcpSpeedTarget: [],
        motorTemperatures: [],
        jointModes: [],
        vActual: [],
        handType: [],
        user: 0,
        tool: 0,
        runQueuedCmd: 0,
        pauseCmdFlag: 0,
        velocityRatio: 0,
        accelerationRatio: 0,
        reserve5: 0,
        xyzVelocityRatio: 0,
        rVelocityRatio: 0,
        xyzAccelerationRatio: 0,
        rAccelerationRatio: 0,
        reserve6: [],
        brakeStatus: 0,
        enableStatus: 0,
        dragStatus: 0,
        runningStatus: 0,
        errorStatus: errorStatus, // ErrorStatus 파싱된 값 사용
        jogStatusCR: 0,
        crRobotType: 0,
        dragButtonSignal: 0,
        enableButtonSignal: 0,
        recordButtonSignal: 0,
        reappearButtonSignal: 0,
        jawButtonSignal: 0,
        sixForceOnline: 0,
        collisionState: 0,
        armApproachState: 0,
        j4ApproachState: 0,
        j5ApproachState: 0,
        j6ApproachState: 0,
        reserve7: [],
        vibrationDisZ: 0.0,
        currentCommandId: 0,
        mActual: [],
        load: 0.0,
        centerX: 0.0,
        centerY: 0.0,
        centerZ: 0.0,
        userValue: [],
        toolValue: [],
        reserve8: [],
        sixForceValue: [],
        targetQuaternion: [],
        actualQuaternion: [],
        autoManualMode: 0,
        exportStatus: 0,
        safetyState: 0,
        reserve9: [],
      );

      // robotModeText를 직접 설정하기 위해 별도 처리
      _handleParsedFeedbackData(feedbackData, customModeText: robotModeText);
    } catch (e) {
      // debugPrint('⚠️  Python 파서 서버 통신 오류: $e'); // 로그 제거 (반복 출력 방지)
      // 오류 발생 시 Dart 파서로 폴백
      _pythonParserSocket = null; // 연결 재시도
      final feedbackData = RobotFeedbackData.fromBytes(packet);
      if (feedbackData != null) {
        _handleParsedFeedbackData(feedbackData);
      }
    }
  }

  // 파싱된 피드백 데이터 처리
  void _handleParsedFeedbackData(
    RobotFeedbackData feedbackData, {
    String? customModeText,
  }) {
    // 파싱된 데이터를 스트림으로 전달
    if (!_robotFeedbackDataController.isClosed) {
      _robotFeedbackDataController.add(feedbackData);
    }

    // 로봇 모드가 변경되었을 때만 로그 출력 (Python과 동일한 동작)
    final modeText = customModeText ?? feedbackData.robotModeText;
    final robotMode = feedbackData.robotMode;
    final wasCollision =
        _currentRobotMode == "충돌 감지" ||
        (_currentRobotMode != null && _currentRobotMode!.contains("충돌"));
    final isCollision = robotMode == 11 || modeText == "충돌 감지";
    final wasEmergency =
        _currentRobotMode == "에러 감지" ||
        (_currentRobotMode != null && _currentRobotMode!.contains("에러"));
    final isEmergency = robotMode == 9 || modeText == "에러 감지";

    if (_currentRobotMode != modeText) {
      if (robotMode >= 1 && robotMode <= 11) {
        // debugPrint('로봇 피드백 RobotMode: $modeText'); // 로그 제거
        _currentRobotMode = modeText;
      } else {
        // debugPrint('⚠️  로봇 피드백 RobotMode: $modeText'); // 로그 제거
        _currentRobotMode = modeText;
      }
    }

    // 충돌 또는 비상정지 감지 시 현재 작업 명령어를 보존 (재수행 시 원래 명령어 사용)
    // 단, MOVE 명령어인 경우 복구 중 오버쿡 발생 시 E_OUTPUT으로 교체됨
    if (isCollision && !wasCollision || isEmergency && !wasEmergency) {
      // 현재 작업 명령어 보존 (재수행 시 원래 명령어 사용)
      // MOTION_END를 이미 받았으면 물리적 동작 완료 → 보존 불필요
      final eventType = isCollision ? '충돌' : '비상정지';
      final timestamp = DateTime.now().toString().substring(11, 19);
      if (_lastCommandMotionEndReceived) {
        debugPrint(
          '[$timestamp] ✅ $eventType 감지: MOTION_END 이미 수신됨 → 명령 보존 안 함 ($_lastWorkCommand)',
        );
      } else if (_lastWorkCommandBeforeCollision == null) {
        // 우선순위: 마지막 전송된 작업 명령 > 재수행 슬롯 대기 명령
        if (_lastWorkCommand != null && _lastWorkCommand!.isNotEmpty) {
          _lastWorkCommandBeforeCollision = _lastWorkCommand;
          debugPrint(
            '[$timestamp] 🚨 $eventType 감지: 작업 명령어 보존 - $_lastWorkCommandBeforeCollision',
          );
        } else if (_reexecutionCommand != null &&
            _reexecutionCommand!.isNotEmpty) {
          _lastWorkCommandBeforeCollision = _reexecutionCommand;
          _reexecutionCommand = null;
          debugPrint(
            '[$timestamp] 🚨 $eventType 감지: 재수행 슬롯 명령어 보존 - $_lastWorkCommandBeforeCollision',
          );
        }
      }
      // UI에 중단 상태 표시 이벤트 발송
      _emergencyStopController.add(null);
    }

    // 충돌/비상정지 해제 시 보존된 명령어는 리셋하지 않음
    // → reexecutePendingCommand()에서 재수행 후 리셋됨
    // (복구 절차 중 해제가 먼저 일어나서 명령어가 사라지는 문제 방지)
    if ((!isCollision && wasCollision) || (!isEmergency && wasEmergency)) {
      final timestamp = DateTime.now().toString().substring(11, 19);
      debugPrint(
        '[$timestamp] ✅ 충돌/비상정지 해제 감지 (보존된 명령어 유지: $_lastWorkCommandBeforeCollision)',
      );
    }

    // robotMode가 유효 범위(1~11)일 때만 상태 업데이트
    // (파싱 오류로 0이 들어오면 이전 상태 유지)
    if (robotMode >= 1 && robotMode <= 11) {
      // 로봇 활성화 상태 업데이트 (robotMode 5=활성화, 7=실행 모드)
      _isRobotEnabled = (robotMode == 5 || robotMode == 7);

      // 스크립트 실행 상태 확인 (RobotMode 기반)
      // RobotMode가 "실행 모드" (7)일 때만 스크립트 실행 중
      // RobotMode can briefly report 5 while ProgramState still indicates
      // the script is running, so use both signals.
      final isScriptRunning = robotMode == 7;

      // RobotMode 피드백으로 스크립트 ON이면 _lastScriptOnTime도 갱신
      // (6601 타임아웃 로직이 RobotMode 기반 상태를 덮어쓰지 않도록)
      if (isScriptRunning) {
        _lastScriptOnTime = DateTime.now();
      }

      if (_isScriptOn != isScriptRunning) {
        final wasOff = !_isScriptOn;
        _isScriptOn = isScriptRunning;
        if (!_scriptStatusController.isClosed) {
          _scriptStatusController.add(_isScriptOn);
        }
        // 스크립트가 OFF → ON으로 바뀌면
        if (wasOff && _isScriptOn) {
          // _isScriptRunning이 false면 (앱 시작 시 이미 스크립트 실행 중인 경우)
          // 6601 자동 연결을 위해 _isScriptRunning도 true로 설정
          if (!_isScriptRunning) {
            _isScriptRunning = true;
            final ts = DateTime.now().toString().substring(11, 19);
            debugPrint(
              '[$ts] 🔌 RobotMode 7 감지 → _isScriptRunning = true, 6601 연결 시도...',
            );
            // 6601 서버 연결 시도
            connectToServer().then((connected) {
              final ts2 = DateTime.now().toString().substring(11, 19);
              if (connected) {
                debugPrint('[$ts2] ✅ 6601 서버 연결 성공 (RobotMode 감지)');
              } else {
                debugPrint(
                  '[$ts2] ⚠️ 6601 서버 연결 실패 (RobotMode 감지) - 자동 재연결 시도 중',
                );
              }
            });
          }
          // 대기 중인 큐 처리 시작
          if (_commandQueue.isNotEmpty) {
            final ts = DateTime.now().toString().substring(11, 19);
            debugPrint(
              '[$ts] ▶️  스크립트 ON 감지 → 대기 중인 큐 처리 시작 (${_commandQueue.length}개)',
            );
            _processQueue();
          }
        }
        // 스크립트가 ON → OFF로 바뀌면 _isScriptRunning도 false로
        if (!wasOff && !_isScriptOn && _isScriptRunning) {
          _isScriptRunning = false;
          final ts = DateTime.now().toString().substring(11, 19);
          debugPrint(
            '[$ts] 🔌 RobotMode 변경 → 스크립트 OFF, _isScriptRunning = false',
          );

          // 스크립트 OFF 시 수행 중이던 명령어를 재수행 슬롯에 보존
          if (_lastWorkCommand != null &&
              _lastWorkCommand!.isNotEmpty &&
              !_lastCommandMotionEndReceived) {
            _reexecutionCommand = _lastWorkCommand;
            _pendingCommands.clear();
            setRunningState(false);
            debugPrint(
              '[$ts] 🔄 스크립트 OFF: 수행 중이던 명령어 보존 → 재수행 슬롯: $_reexecutionCommand',
            );
          }
        }
      }
    }

    // 경보 상태 업데이트
    _errorStatus = feedbackData.errorStatus;
  }

  // 연결 상태 확인
  bool get isConnected => _isConnected;
  bool get isRobotConnected => _isRobotConnected;
  bool get isRobotFeedbackConnected => _isRobotFeedbackConnected;
  bool get isServerConnected => _isServerConnected; // 6601 서버 연결 상태
  int get errorStatus => _errorStatus; // 경보 상태

  // 제어설정 문제 상태 확인 (연결 끊김 또는 경보 상태)
  bool get hasControlSettingsProblem =>
      !_isRobotConnected || !_isRobotFeedbackConnected || _errorStatus > 0;

  // 스트림 구독
  Stream<String> get commandStream => _commandController.stream;
  Stream<String> get feedbackStream => _feedbackController.stream;
  Stream<String> get serverStream => _serverController.stream;
  Stream<String> get outOffStream => _outOffController.stream;
  Stream<int> get queueUpdateStream => _queueUpdateController.stream;
  Stream<String> get commandSentStream =>
      _commandSentController.stream; // 명령어 전송 스트림
  Stream<String> get serverListenerStream =>
      _serverListenerController.stream; // 서버 리스너로 받은 메시지
  Stream<bool> get robotConnectionStream =>
      _robotConnectionController.stream; // 로봇 연결 상태 스트림
  Stream<bool> get robotFeedbackConnectionStream =>
      _robotFeedbackConnectionController.stream; // 로봇 피드백 연결 상태 스트림
  Stream<bool> get serverConnectionStream =>
      _serverConnectionController.stream; // 6601 서버 연결 상태 스트림
  Stream<RobotFeedbackData> get robotFeedbackDataStream =>
      _robotFeedbackDataController.stream; // 파싱된 로봇 피드백 데이터 스트림
  Stream<void> get resetBasket1UnavailableStream =>
      _resetBasket1UnavailableController.stream; // 1번 바스켓 사용불가 해제 이벤트 스트림
  Stream<void> get emergencyStopStream =>
      _emergencyStopController.stream; // 비상정지/충돌 감지 스트림
  Stream<bool> get runningStateStream =>
      _runningStateController.stream; // RUNNING 상태 변경 스트림
  Stream<void> get collisionClearedStream =>
      _collisionClearedController.stream; // 충돌/비상정지 복구 완료 스트림
  Stream<void> get gripErrorStream =>
      _gripErrorController.stream; // 그리퍼 에러 감지 스트림
  Stream<bool> get scriptStatusStream =>
      _scriptStatusController.stream; // 스크립트 상태 스트림
  bool get isScriptOn => _isScriptOn; // 스크립트 실행 상태
  bool get isRobotEnabled => _isRobotEnabled; // 로봇 활성화 상태 (robotMode == 5 또는 7)

  bool consumeManualScriptStopRequest() {
    final recentManualStop =
        _lastManualScriptStopAt != null &&
        DateTime.now().difference(_lastManualScriptStopAt!) <
            const Duration(seconds: 5);
    final requested = _manualScriptStopRequested;
    _manualScriptStopRequested = false;
    if (!recentManualStop && !requested) {
      _lastManualScriptStopAt = null;
    }
    return requested || recentManualStop;
  }

  /// 스크립트 상태를 false로 설정 (에러 복구 등에서 사용)
  void setScriptOff() {
    if (_isScriptOn) {
      _isScriptOn = false;
      if (!_scriptStatusController.isClosed) {
        _scriptStatusController.add(false);
      }
      final timestamp = DateTime.now().toString().substring(11, 19);
      debugPrint('[$timestamp] 🔴 스크립트 상태 수동 OFF 설정 (에러 복구)');
    }
  }

  // 1번 바스켓 사용불가 해제 이벤트 발생 (MOVE_MOTION_END 후 충돌 발생 시 다음 명령어 수행할 때 호출)
  void resetBasket1Unavailable() {
    if (!_resetBasket1UnavailableController.isClosed) {
      _resetBasket1UnavailableController.add(null);
      final timestamp = DateTime.now().toString().substring(11, 19);
      debugPrint('[$timestamp] 🔄 1번 바스켓 사용불가 해제 이벤트 발생');
    }
  }

  // 복구 완료 시 충돌/비상정지 관련 상태 초기화
  // clearReexecution: true면 재수행 슬롯도 클리어 (건너뛰기 시), false면 보존 (재수행 시)
  void clearCollisionState({
    bool sendTrayInit = true,
    bool clearReexecution = false,
  }) {
    final timestamp = DateTime.now().toString().substring(11, 19);
    if (_lastWorkCommandBeforeCollision != null) {
      debugPrint(
        '[$timestamp] 🧹 충돌 상태 초기화: $_lastWorkCommandBeforeCollision → null',
      );
    }
    _lastWorkCommandBeforeCollision = null;
    if (clearReexecution) {
      _reexecutionCommand = null;
      debugPrint('[$timestamp] 🧹 재수행 슬롯 초기화 (건너뛰기)');
    } else {
      debugPrint('[$timestamp] ✅ 재수행 슬롯 보존: $_reexecutionCommand');
    }
    // 복구 완료 알림 (MOVE 재체크 등)
    if (!_collisionClearedController.isClosed) {
      _collisionClearedController.add(null);
    }
    // Recovery can leave queued commands paused; wake queue dispatch here too.
    resumeQueue();
    // 완료 트레이 INIT은 Connect_Success에서 이미 전송됨 → 여기서 중복 전송하지 않음
    if (sendTrayInit) {
      debugPrint('[$timestamp] ⏭️ 복구 완료 → INIT 스킵 (Connect_Success에서 이미 전송됨)');
    }
  }

  // 로봇 연결 상태 모니터링 시작
  void _startRobotConnectionMonitoring() {
    _robotConnectionTimer?.cancel();
    _robotConnectionTimer = Timer.periodic(const Duration(seconds: 3), (timer) {
      _checkRobotConnection();
    });
  }

  // 로봇 피드백 연결 상태 모니터링 시작
  void _startRobotFeedbackConnectionMonitoring() {
    _robotFeedbackConnectionTimer?.cancel();
    _robotFeedbackConnectionTimer = Timer.periodic(const Duration(seconds: 3), (
      timer,
    ) {
      _checkRobotFeedbackConnection();
    });
  }

  // 로봇 연결 상태 확인
  Future<void> _checkRobotConnection() async {
    if (_commandSocket == null || _motionSocket == null) {
      if (_isRobotConnected) {
        _isRobotConnected = false;
        if (!_robotConnectionController.isClosed) {
          _robotConnectionController.add(false);
        }
      }
      // 포트가 점유 중이면 재연결 시도하지 않음
      if (_robotPortOccupied) {
        return;
      }
      // 자동 재연결 시도
      try {
        await connectToRobot();
      } catch (e) {
        // 재연결 실패는 조용히 처리 (로그 스팸 방지)
      }
      return;
    }

    try {
      // 소켓이 살아있는지 확인 (간단한 heartbeat)
      _commandSocket!.add(utf8.encode(''));
      if (!_isRobotConnected) {
        _isRobotConnected = true;
        if (!_robotConnectionController.isClosed) {
          _robotConnectionController.add(true);
        }
      }
    } catch (e) {
      // 소켓이 닫혔거나 오류가 발생한 경우
      debugPrint('로봇 연결 상태 확인 실패: $e');

      // 소켓 정리
      try {
        await _commandSocket?.close();
      } catch (_) {
        // 이미 닫혔을 수 있음
      }
      _commandSocket = null;

      if (_isRobotConnected) {
        _isRobotConnected = false;
        if (!_robotConnectionController.isClosed) {
          _robotConnectionController.add(false);
        }
      }

      // 자동 재연결 시도 (너무 빈번한 재연결 방지)
      try {
        await connectToRobot();
      } catch (e) {
        // 재연결 실패는 조용히 처리 (로그 스팸 방지)
      }
    }
  }

  // 서버 연결 상태 모니터링 시작
  void _startServerConnectionMonitoring() {
    _serverConnectionTimer?.cancel();
    _serverConnectionTimer = Timer.periodic(const Duration(seconds: 3), (
      timer,
    ) {
      _checkServerConnection();
    });
  }

  // RobotMode() 주기적 조회 시작 (1초마다)
  void _startRobotModePolling() {
    _robotModeTimer?.cancel();
    _robotModeTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      _queryRobotMode();
    });
  }

  // RobotMode() 조회 (로봇 상태 LED 업데이트용)
  Future<void> _queryRobotMode() async {
    if (_commandSocket == null || !_isRobotConnected) {
      return; // 연결 안 되어 있으면 조회 안 함
    }
    try {
      _commandSocket!.add(utf8.encode('RobotMode()'));
    } catch (e) {
      // 조회 실패는 조용히 처리
    }
  }

  // 스크립트 상태 조회(GET_SCRIPT_STATUS) 폴링은 비활성화됨.

  // 서버 연결 상태 확인 및 자동 재연결
  Future<void> _checkServerConnection() async {
    if (_serverSocket == null) {
      if (_isServerConnected) {
        _isServerConnected = false;
        _isConnected = false; // 연결 상태 플래그도 업데이트
        if (!_serverConnectionController.isClosed) {
          _serverConnectionController.add(false);
        }
      }
      // 스크립트가 실행 중일 때만 자동 재연결 시도
      // (스크립트가 실행되어야 6601 포트가 생성됨)
      if (!_isScriptRunning) {
        return; // 스크립트 정지 상태면 재연결 시도 안 함
      }
      // 자동 재연결 시도 (너무 빈번한 재연결 방지)
      try {
        final timestamp = DateTime.now().toString().substring(11, 19);
        debugPrint('[$timestamp] 🔄 서버 자동 재연결 시도 중...');
        await connectToServer();
      } catch (e) {
        // 재연결 실패는 조용히 처리 (로그 스팸 방지)
      }
      return;
    }

    try {
      // 소켓이 살아있는지 확인 (간단한 heartbeat)
      _serverSocket!.add(utf8.encode(''));
      if (!_isServerConnected) {
        _isServerConnected = true;
        _isConnected = true; // 연결 상태 플래그도 업데이트
        if (!_serverConnectionController.isClosed) {
          _serverConnectionController.add(true);
        }
      } else if (!_isConnected) {
        // _isServerConnected는 true인데 _isConnected가 false인 경우 동기화
        _isConnected = true;
      }
    } catch (e) {
      // 소켓이 닫혔거나 오류가 발생한 경우
      final timestamp = DateTime.now().toString().substring(11, 19);
      debugPrint('[$timestamp] ⚠️  서버 연결 상태 확인 실패: $e');

      // 소켓 정리 (확실히 닫기)
      if (_serverSocket != null) {
        try {
          await _serverSocket!.close();
          debugPrint('[$timestamp] ✅ 서버 소켓 닫기 완료 (연결 상태 확인 실패)');
        } catch (closeError) {
          debugPrint('[$timestamp] ⚠️  서버 소켓 닫기 중 오류 (무시): $closeError');
        }
        _serverSocket = null;
      }

      if (_isServerConnected || _isConnected) {
        _isServerConnected = false;
        _isConnected = false; // 연결 상태 플래그도 업데이트
        if (!_serverConnectionController.isClosed) {
          _serverConnectionController.add(false);
        }
        debugPrint(
          '[$timestamp] 🔌 서버 연결 상태 플래그 업데이트: _isConnected=false, _isServerConnected=false',
        );
      }

      // 스크립트가 실행 중일 때만 자동 재연결 시도
      if (!_isScriptRunning) {
        return; // 스크립트 정지 상태면 재연결 시도 안 함
      }
      // 자동 재연결 시도 (너무 빈번한 재연결 방지)
      try {
        final timestamp = DateTime.now().toString().substring(11, 19);
        debugPrint('[$timestamp] 🔄 서버 자동 재연결 시도 중...');
        await connectToServer();
      } catch (e) {
        // 재연결 실패는 조용히 처리 (로그 스팸 방지)
      }
    }
  }

  // 로봇 피드백 연결 상태 확인
  Future<void> _checkRobotFeedbackConnection() async {
    if (_feedbackSocket == null) {
      if (_isRobotFeedbackConnected) {
        _isRobotFeedbackConnected = false;
        if (!_robotFeedbackConnectionController.isClosed) {
          _robotFeedbackConnectionController.add(false);
        }
      }
      // 자동 재연결 시도 (너무 빈번한 재연결 방지)
      try {
        await connectToFeedback();
      } catch (e) {
        // 재연결 실패는 조용히 처리 (로그 스팸 방지)
      }
      return;
    }

    try {
      // 소켓이 살아있는지 확인 (피드백 소켓은 읽기 전용이므로 쓰기 시도하지 않음)
      // 대신 소켓이 null이 아니고 연결되어 있다고 가정
      if (!_isRobotFeedbackConnected) {
        _isRobotFeedbackConnected = true;
        if (!_robotFeedbackConnectionController.isClosed) {
          _robotFeedbackConnectionController.add(true);
        }
      }
    } catch (e) {
      // 소켓이 닫혔거나 오류가 발생한 경우
      debugPrint('로봇 피드백 연결 상태 확인 실패: $e');

      // 소켓 정리
      try {
        await _feedbackSocket?.close();
      } catch (_) {
        // 이미 닫혔을 수 있음
      }
      _feedbackSocket = null;

      if (_isRobotFeedbackConnected) {
        _isRobotFeedbackConnected = false;
        if (!_robotFeedbackConnectionController.isClosed) {
          _robotFeedbackConnectionController.add(false);
        }
      }

      // 자동 재연결 시도 (너무 빈번한 재연결 방지)
      try {
        await connectToFeedback();
      } catch (e) {
        // 재연결 실패는 조용히 처리 (로그 스팸 방지)
      }
    }
  }

  // 내부 시뮬레이터에서 서버 메시지를 시뮬레이션하기 위한 메서드 (public)
  void simulateServerMessage(String message) {
    if (!_serverController.isClosed) {
      _serverController.add(message);
    }
  }

  // 서버 리스너만 중지 (내부 TCP 통신 모드 해제 시)
  Future<void> stopServerListener() async {
    await _serverListener?.close();
    _serverListener = null;
    debugPrint('✅ 서버 리스너 중지됨');
  }

  // 명령어 포트만 연결 종료 (피드백/서버 포트 유지)
  Future<void> disconnectCommandOnly() async {
    debugPrint('🔌 명령어 포트만 연결 해제...');
    _robotConnectionTimer?.cancel();
    await _commandSocket?.close();
    await _motionSocket?.close();
    _commandSocket = null;
    _motionSocket = null;
    _isRobotConnected = false;
    if (!_robotConnectionController.isClosed) {
      _robotConnectionController.add(false);
    }
  }

  Future<void> disconnectFeedback() async {
    debugPrint('🔌 피드백 포트만 연결 해제...');
    _robotFeedbackConnectionTimer?.cancel();
    await _feedbackSocket?.close();
    _feedbackSocket = null;
    _isRobotFeedbackConnected = false;
    if (!_robotFeedbackConnectionController.isClosed) {
      _robotFeedbackConnectionController.add(false);
    }
  }

  // 연결 종료 (모든 포트)
  Future<void> disconnect() async {
    _robotConnectionTimer?.cancel();
    _robotFeedbackConnectionTimer?.cancel();
    _serverConnectionTimer?.cancel();
    _robotModeTimer?.cancel();
    _scriptStatusTimer?.cancel();
    await _commandSocket?.close();
    await _motionSocket?.close();
    await _feedbackSocket?.close();
    await _serverSocket?.close();
    await _serverListener?.close();
    await _pythonParserSocket?.close();
    _commandSocket = null;
    _motionSocket = null;
    _feedbackSocket = null;
    _serverSocket = null;
    _serverListener = null;
    _pythonParserSocket = null;
    _pythonServerProcess?.kill();
    _pythonServerProcess = null;
    _isConnected = false;
    _isRobotConnected = false;
    _isRobotFeedbackConnected = false;
  }

  void dispose() {
    _robotConnectionTimer?.cancel();
    _robotFeedbackConnectionTimer?.cancel();
    _serverConnectionTimer?.cancel();
    _robotModeTimer?.cancel();
    _scriptStatusTimer?.cancel();
    _retryTimer?.cancel();
    clearQueue();
    _pendingCommands.clear();
    disconnect();
    _commandController.close();
    _feedbackController.close();
    _robotFeedbackDataController.close();
    _serverController.close();
    _outOffController.close();
    _queueUpdateController.close();
    _commandSentController.close();
    _serverListenerController.close();
    _robotConnectionController.close();
    _robotFeedbackConnectionController.close();
    _serverConnectionController.close();
    _scriptStatusController.close();
  }

  /// 6601 서버 수신 메시지를 명령어 단위로 분리한다.
  /// 서버가 줄바꿈 없이 여러 명령을 붙여서 보내는 경우가 있어도 안전하게 토큰화한다.
  /// (현재는 원본 메시지를 그대로 사용하므로 비활성화됨)
  /*
  List<String> _splitServerMessageToTokens(String message) {
    final tokens = <String>[];

    // 1) 줄바꿈 단위로 먼저 쪼갠다(있으면).
    final lines = message.split(RegExp(r'[\r\n]+'));

    // 2) 각 라인에서 "알려진 명령어 패턴"을 모두 찾고, 위치 순으로 정렬해서 토큰으로 뽑는다.
    final patterns = <RegExp>[
      // OUT
      RegExp(r'OUT[_\s]?[12][_\s]?OFF', caseSensitive: false),
      RegExp(r'OUT[_\s]?[12][_\s]?ON', caseSensitive: false),

      // MOVE
      RegExp(r'MOVE_START[_\s]?\d+', caseSensitive: false),
      RegExp(r'MOVE_MOTION_START[_\s]?\d*', caseSensitive: false),
      RegExp(r'MOVE_MOTION_END[_\s]?\d*', caseSensitive: false),
      RegExp(r'MOVE_END[_\s]?\d*', caseSensitive: false),

      // INPUT/OUTPUT
      // E_SHAPING_OUTPUT_*는 가장 먼저 매칭 (가장 긴 접두사)
      RegExp(r'E_SHAPING_OUTPUT_START[_\s]?\d+', caseSensitive: false),
      RegExp(r'E_SHAPING_OUTPUT_END[_\s]?\d+', caseSensitive: false),
      RegExp(r'E_SHAPING_OUTPUT_MOTION_START[_\s]?\d+', caseSensitive: false),
      RegExp(r'E_SHAPING_OUTPUT_MOTION_END[_\s]?\d+', caseSensitive: false),
      // SHAPING_OUTPUT_*는 E_OUTPUT_*보다 먼저 매칭
      RegExp(r'SHAPING_OUTPUT_START[_\s]?\d+', caseSensitive: false),
      RegExp(r'SHAPING_OUTPUT_END[_\s]?\d+', caseSensitive: false),
      RegExp(r'SHAPING_OUTPUT_MOTION_START[_\s]?\d+', caseSensitive: false),
      RegExp(r'SHAPING_OUTPUT_MOTION_END[_\s]?\d+', caseSensitive: false),
      // E_OUTPUT_*는 OUTPUT_*보다 먼저 매칭되어야 E가 빠지지 않는다.
      RegExp(r'E_OUTPUT_START[_\s]?\d+', caseSensitive: false),
      RegExp(r'E_OUTPUT_END[_\s]?\d+', caseSensitive: false),
      RegExp(r'INPUT_START[_\s]?\d+', caseSensitive: false),
      RegExp(r'INPUT_END[_\s]?\d+', caseSensitive: false),
      RegExp(r'OUTPUT_START[_\s]?\d+', caseSensitive: false),
      RegExp(r'OUTPUT_END[_\s]?\d+', caseSensitive: false),

      // OUTPUT MOTION (일반/이머전시)
      RegExp(r'OUTPUT_MOTION_START[_\s]?\d+', caseSensitive: false),
      RegExp(r'OUTPUT_MOTION_END[_\s]?\d+', caseSensitive: false),
      RegExp(r'E_OUTPUT_MOTION_START[_\s]?\d+', caseSensitive: false),
      RegExp(r'E_OUTPUT_MOTION_END[_\s]?\d+', caseSensitive: false),

      // SHAPING2 (후라이드/양념 전용 성형)
      RegExp(r'SHAPING2_START[_\s]?\d+', caseSensitive: false),
      RegExp(r'SHAPING2_END[_\s]?\d+', caseSensitive: false),
      RegExp(r'SHAPING2_MOTION_START[_\s]?\d+', caseSensitive: false),
      RegExp(r'SHAPING2_MOTION_END[_\s]?\d+', caseSensitive: false),
      // SHAPING
      RegExp(r'SHAPING_START[_\s]?\d+', caseSensitive: false),
      RegExp(r'SHAPING_END[_\s]?\d+', caseSensitive: false),
      RegExp(r'SHAPING_MOTION_START[_\s]?\d+', caseSensitive: false),
      RegExp(r'SHAPING_MOTION_END[_\s]?\d+', caseSensitive: false),
    ];

    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) continue;

      final matches = <Match>[];
      for (final p in patterns) {
        matches.addAll(p.allMatches(line));
      }
      if (matches.isEmpty) {
        // 패턴이 없으면 그대로 전달(디버그/호환 목적)
        tokens.add(line);
        continue;
      }

      matches.sort((a, b) => a.start.compareTo(b.start));

      for (final m in matches) {
        final token = line.substring(m.start, m.end).trim();
        if (token.isEmpty) continue;

        // 표준 표기 통일 (공백 → _)
        var normalized = token.replaceAll(' ', '_');

        // OUT 토큰은 수신 포맷이 OUT2_OFF / OUT 2 OFF / OUT_2_OFF 등으로 흔들릴 수 있어
        // 항상 OUT_2_OFF / OUT_1_ON 형태로 정규화한다.
        final outMatch =
            RegExp(r'^OUT_?([12])_?(ON|OFF)$', caseSensitive: false)
                .firstMatch(normalized);
        if (outMatch != null) {
          final idx = outMatch.group(1)!;
          final state = outMatch.group(2)!.toUpperCase();
          normalized = 'OUT_${idx}_$state';
        }

        tokens.add(normalized);
      }
    }

    return tokens;
  }
  */
}
