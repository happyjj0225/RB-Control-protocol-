import 'dart:async';
import 'package:flutter/foundation.dart';
import 'tcp_service.dart';

/// 내부 시뮬레이터 서비스
/// 외부 시뮬레이터 없이 앱 내부에서 명령에 대한 응답을 생성
class SimulatorService {
  static SimulatorService? _instance;
  static SimulatorService get instance {
    _instance ??= SimulatorService._internal();
    return _instance!;
  }

  SimulatorService._internal();

  final TcpService _tcpService = TcpService.instance;
  StreamSubscription<String>? _serverListenerSubscription;
  bool _isActive = false;

  // 시뮬레이터 활성화
  Future<void> start() async {
    if (_isActive) {
      debugPrint('⚠️  시뮬레이터가 이미 실행 중입니다.');
      return;
    }

    try {
      _isActive = true;
      debugPrint('═══════════════════════════════════════════════════════');
      debugPrint('🎮 내부 TCP 통신 모드 시작');
      debugPrint('  - 서버 리스너 시작 (6601 포트)');
      debugPrint('  - 클라이언트로 localhost 연결');
      debugPrint('  - 실제 TCP 통신으로 2대의 컴퓨터처럼 동작');
      debugPrint('═══════════════════════════════════════════════════════');

      // 1. TCP 서버 리스너 시작 (6601 포트에서 명령어 수신)
      final serverStarted = await _tcpService.startServerListener();
      if (!serverStarted) {
        debugPrint('⚠️  서버 리스너 시작 실패');
        _isActive = false;
        return;
      }

      // 2. 서버 리스너로 받은 명령어 처리
      _serverListenerSubscription = _tcpService.serverListenerStream.listen(
        (command) {
          try {
            // TCP로 받은 명령어를 처리하고 응답 생성
            _handleReceivedCommand(command.trim());
          } catch (e) {
            debugPrint('⚠️  시뮬레이터 명령 처리 중 오류: $e');
          }
        },
        onError: (error) {
          debugPrint('⚠️  시뮬레이터 서버 리스너 스트림 오류: $error');
        },
      );

      // 3. 클라이언트로 localhost에 연결 (백그라운드에서 처리)
      Future.delayed(const Duration(milliseconds: 200), () async {
        try {
          await _tcpService.connectToServer(host: '127.0.0.1');
          debugPrint('✅ 클라이언트 연결 완료: localhost:6601');
        } catch (e) {
          debugPrint('⚠️  클라이언트 연결 실패: $e');
        }
      });

      debugPrint('✅ 내부 TCP 통신 모드 시작 완료');
    } catch (e) {
      _isActive = false;
      debugPrint('❌ 시뮬레이터 시작 실패: $e');
      rethrow;
    }
  }

  // 시뮬레이터 비활성화
  Future<void> stop() async {
    if (!_isActive) {
      return;
    }

    _isActive = false;
    _serverListenerSubscription?.cancel();
    _serverListenerSubscription = null;
    
    // 서버 리스너만 중지 (클라이언트 연결은 유지)
    await _tcpService.stopServerListener();
    
    debugPrint('🛑 내부 TCP 통신 모드 중지');
  }

  // TCP로 받은 명령어 처리
  void _handleReceivedCommand(String command) {
    if (!_isActive) return;
    if (command.isEmpty) return;

    try {
      final upperCommand = command.toUpperCase();
      debugPrint('🎮 시뮬레이터: TCP로 명령어 수신: $command');

      // 이미 처리 중인 명령어는 무시 (RUNNING 상태면 응답하지 않음)
      if (_tcpService.isRunning) {
        debugPrint('⚠️  시뮬레이터: RUNNING 상태이므로 응답 생성 안 함: $command');
        return;
      }

      // 명령어에 따라 응답 생성
      if (upperCommand.startsWith('INPUT_')) {
        _handleInputCommand(command);
      } else if (upperCommand.startsWith('MOVE_')) {
        _handleMoveCommand(command);
      } else if (upperCommand.startsWith('OUTPUT_') ||
          upperCommand.startsWith('E_OUTPUT_')) {
        _handleOutputCommand(command);
      } else {
        debugPrint('⚠️  시뮬레이터: 알 수 없는 명령어: $command');
      }
    } catch (e) {
      debugPrint('⚠️  받은 명령어 처리 중 오류: $e');
    }
  }

  // INPUT 명령어 처리
  void _handleInputCommand(String command) {
    final timestamp = DateTime.now().toString().substring(11, 19);
    debugPrint('[$timestamp] 🎮 시뮬레이터: INPUT 명령어 처리 시작: $command');

    // INPUT_START 응답
    Future.delayed(const Duration(milliseconds: 100), () {
      _sendSimulatorResponse('INPUT_START_0');
    });

    // INPUT_END 응답 (2초 후)
    Future.delayed(const Duration(seconds: 2), () {
      _sendSimulatorResponse('INPUT_END_0');
    });
  }

  // MOVE 명령어 처리
  void _handleMoveCommand(String command) {
    final timestamp = DateTime.now().toString().substring(11, 19);
    debugPrint('[$timestamp] 🎮 시뮬레이터: MOVE 명령어 처리 시작: $command');

    // 바스켓 번호 추출 (MOVE_0, MOVE_1, ...)
    final match = RegExp(r'MOVE_(\d+)', caseSensitive: false)
        .firstMatch(command.toUpperCase());
    if (match == null) {
      debugPrint('⚠️  MOVE 명령어 파싱 실패: $command');
      return;
    }

    final basketIndex = match.group(1) ?? '0';

    // MOVE_START 응답
    Future.delayed(const Duration(milliseconds: 100), () {
      _sendSimulatorResponse('MOVE_START_$basketIndex');
    });

    // MOVE_MOTION_START 응답 (1초 후)
    Future.delayed(const Duration(seconds: 1), () {
      _sendSimulatorResponse('MOVE_MOTION_START');
    });

    // MOVE_MOTION_END 응답 (3초 후)
    Future.delayed(const Duration(seconds: 3), () {
      _sendSimulatorResponse('MOVE_MOTION_END');
    });

    // MOVE_END 응답 (4초 후)
    Future.delayed(const Duration(seconds: 4), () {
      _sendSimulatorResponse('MOVE_END');
    });
  }

  // OUTPUT 명령어 처리
  void _handleOutputCommand(String command) {
    final timestamp = DateTime.now().toString().substring(11, 19);
    debugPrint('[$timestamp] 🎮 시뮬레이터: OUTPUT 명령어 처리 시작: $command');

    // 바스켓 번호 추출 (OUTPUT_0, OUTPUT_1, ... 또는 E_OUTPUT_0, ...)
    final match = RegExp(r'(?:E_)?OUTPUT_(\d+)', caseSensitive: false)
        .firstMatch(command.toUpperCase());
    if (match == null) {
      debugPrint('⚠️  OUTPUT 명령어 파싱 실패: $command');
      return;
    }

    final basketIndex = match.group(1) ?? '0';

    // OUTPUT_START 응답
    Future.delayed(const Duration(milliseconds: 100), () {
      _sendSimulatorResponse('OUTPUT_START_$basketIndex');
    });

    // OUTPUT_MOTION_END 응답 (2초 후)
    Future.delayed(const Duration(seconds: 2), () {
      _sendSimulatorResponse('OUTPUT_MOTION_END_$basketIndex');
    });

    // OUTPUT_END 응답 (3초 후)
    Future.delayed(const Duration(seconds: 3), () {
      _sendSimulatorResponse('OUTPUT_END_$basketIndex');
    });
  }

  // 시뮬레이터 응답을 서버 스트림으로 전송
  void _sendSimulatorResponse(String response) {
    if (!_isActive) return;

    final timestamp = DateTime.now().toString().substring(11, 19);
    debugPrint('[$timestamp] 🎮 시뮬레이터 응답: $response');

    // TcpService의 서버 스트림에 직접 메시지 전송
    // 내부적으로 서버 스트림 컨트롤러에 메시지 추가
    _tcpService.simulateServerMessage(response);
  }

  bool get isActive => _isActive;
}

