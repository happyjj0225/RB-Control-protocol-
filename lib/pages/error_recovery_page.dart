import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/tcp_service.dart';
import '../models/robot_feedback_data.dart';
import 'home_page.dart';

class ErrorRecoveryPage extends StatefulWidget {
  final double scale;

  const ErrorRecoveryPage({super.key, required this.scale});

  @override
  State<ErrorRecoveryPage> createState() => _ErrorRecoveryPageState();
}

enum ErrorRecoveryMode {
  normal, // 일반 충돌
  emergency, // 비상정지 해제
}

class _ErrorRecoveryPageState extends State<ErrorRecoveryPage>
    with TickerProviderStateMixin {
  final TcpService _tcpService = TcpService.instance;
  final List<bool> _stepCompletedNormal = List.generate(
    7,
    (_) => false,
  ); // 일반 충돌: 7단계
  final List<bool> _stepCompletedEmergency = List.generate(
    8,
    (_) => false,
  ); // 비상정지 해제: 8단계
  bool _isWaitingForGripperNormal = false;
  bool _isWaitingForGripperEmergency = false;
  late AnimationController _gripperProgressController;
  late Animation<double> _gripperProgressAnimation;
  double? _cardWidth; // 동적 카드 너비 (일반충돌용)
  double? _emergencyCardWidth; // 비상정지 카드 너비

  // 충돌 상태 관리
  bool _isCollisionDetected = false;
  bool _hasCollisionOccurred = false; // 실제 충돌 발생 여부 (스크립트 실행 중 충돌 발생 시에만 true)
  bool _isServerDisconnected = false; // 서버 연결 끊김 상태
  bool _isEmergencyStopDetected = false; // 비상정지 상태 감지
  bool _isNormalCollisionActive = false; // 일반 충돌 활성화 플래그
  bool _isScriptRunning = false; // 스크립트 실행 중 여부 (robotMode == 7)
  DateTime? _emergencyRecoveryCompletedAt; // 비상정지 복구 완료 시점 (일반 충돌 감지 무시용)
  DateTime?
  _normalCollisionRecoveryCompletedAt; // 일반 충돌 복구 완료 시점 (일반 충돌 감지 무시용)
  StreamSubscription<RobotFeedbackData>? _robotFeedbackSubscription;
  StreamSubscription<String>? _robotCommandSubscription; // 로봇 명령어 응답 구독
  StreamSubscription<bool>? _serverConnectionSubscription; // 서버 연결 상태 구독
  StreamSubscription<int>? _queueUpdateSubscription; // 큐 업데이트 구독

  @override
  void initState() {
    super.initState();
    // 그리퍼 대기 프로그레스바 애니메이션 초기화
    _gripperProgressController = AnimationController(
      duration: const Duration(seconds: 5), // 5초 대기
      vsync: this,
    );
    _gripperProgressAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _gripperProgressController, curve: Curves.linear),
    );

    // 로봇 피드백 구독하여 충돌 상태 확인
    _subscribeToRobotFeedback();

    // 로봇 명령어 응답 구독하여 비상정지 감지
    _subscribeToRobotCommand();

    // 서버 연결 상태 구독하여 연결 끊김 감지
    _subscribeToServerConnection();

    // 큐 업데이트 구독하여 UI 갱신 (명령 대기 → 다음 명령 수행 전환)
    _subscribeToQueueUpdate();

    // 초기 서버 연결 상태 확인
    _isServerDisconnected = !_tcpService.isServerConnected;
    if (_isServerDisconnected) {
      debugPrint('⚠️  초기 상태: 서버 연결 끊김 감지');
    }

    // 피드백 포트 연결 확인 및 연결 시도
    _checkAndConnectFeedback();
  }

  // 피드백 포트 연결 확인 및 연결
  Future<void> _checkAndConnectFeedback() async {
    if (!_tcpService.isRobotFeedbackConnected) {
      debugPrint('⚠️  피드백 포트가 연결되지 않음, 연결 시도 중...');
      final connected = await _tcpService.connectToFeedback();
      if (connected) {
        debugPrint('✅ 피드백 포트 연결 성공');
      } else {
        debugPrint('❌ 피드백 포트 연결 실패');
      }
    }
  }

  void _subscribeToRobotFeedback() {
    _robotFeedbackSubscription = _tcpService.robotFeedbackDataStream.listen((
      feedbackData,
    ) {
      if (mounted) {
        final isCollision =
            feedbackData.robotMode == 11 ||
            feedbackData.robotModeText == "충돌 감지";
        final isScriptRunning =
            feedbackData.robotMode == 7; // 스크립트 실행 중 (실행 모드)

        // 스크립트 실행 상태 업데이트
        if (_isScriptRunning != isScriptRunning) {
          setState(() {
            _isScriptRunning = isScriptRunning;
          });
          _updateNormalCollisionActive();
        }

        // 비상정지 복구 중인지 확인 (비상정지가 감지되었거나 복구 단계가 진행 중인 경우)
        final isEmergencyRecoveryInProgress =
            _isEmergencyStopDetected ||
            _stepCompletedEmergency.any((completed) => completed);

        // 비상정지 복구 완료 직후 일정 시간 동안 일반 충돌 감지 무시 (3초)
        final isEmergencyRecoveryJustCompleted =
            _emergencyRecoveryCompletedAt != null &&
            DateTime.now()
                    .difference(_emergencyRecoveryCompletedAt!)
                    .inSeconds <
                3;

        // 일반 충돌 복구 완료 직후 일정 시간 동안 일반 충돌 감지 무시 (3초)
        final isNormalCollisionRecoveryJustCompleted =
            _normalCollisionRecoveryCompletedAt != null &&
            DateTime.now()
                    .difference(_normalCollisionRecoveryCompletedAt!)
                    .inSeconds <
                3;

        // 충돌 감지: 스크립트 실행 여부와 관계없이 robotMode == 11 또는 "충돌 감지" 상태면 충돌로 인식
        // (충돌 발생 시 스크립트가 먼저 정지되고 그 다음에 충돌 감지 상태가 되기 때문)
        // 단, 비상정지 복구 중이거나 복구 완료 직후, 또는 일반 충돌 복구 완료 직후일 때는 일반 충돌을 활성화하지 않음
        if (!_isCollisionDetected &&
            isCollision &&
            !isEmergencyRecoveryInProgress &&
            !isEmergencyRecoveryJustCompleted &&
            !isNormalCollisionRecoveryJustCompleted) {
          // 충돌 발생: false -> true (비상정지 복구 중이 아닐 때만)
          _hasCollisionOccurred = true;
          debugPrint(
            '🚨 충돌 발생! robotMode=${feedbackData.robotMode}, text="${feedbackData.robotModeText}"',
          );
          debugPrint('  - 충돌 감지: 에러복구 절차 활성화 (스크립트 실행 여부와 무관)');
          // 충돌 감지 시 즉시 RUNNING 상태 해제 (명령어 전송 중단)
          _tcpService.setRunningState(false);
          debugPrint('  - RUNNING 상태 해제 (충돌 감지)');
          setState(() {
            _isCollisionDetected = true;
          });
          _updateNormalCollisionActive();
        } else if (!_isCollisionDetected &&
            isCollision &&
            isEmergencyRecoveryInProgress) {
          // 비상정지 복구 중 충돌 감지 시 무시
          debugPrint('⚠️  비상정지 복구 중 충돌 감지 - 일반 충돌 활성화 방지');
          debugPrint(
            '  - robotMode=${feedbackData.robotMode}, text="${feedbackData.robotModeText}"',
          );
        } else if (_isCollisionDetected && !isCollision) {
          // 충돌 해제: true -> false
          // 단, 복구 단계가 진행 중이면 충돌 상태 유지
          final allStepsCompleted = _stepCompletedNormal.every(
            (completed) => completed,
          );
          if (allStepsCompleted) {
            // 모든 복구 단계가 완료되었을 때만 충돌 상태 해제
            debugPrint(
              '✅ 충돌 해제됨! robotMode=${feedbackData.robotMode}, text="${feedbackData.robotModeText}"',
            );
            debugPrint('✅ 에러 복구 절차 완료 - 단계 상태 리셋');
            setState(() {
              // 모든 단계 완료 상태 리셋
              for (int i = 0; i < _stepCompletedNormal.length; i++) {
                _stepCompletedNormal[i] = false;
              }
              // 비상정지 해제 단계도 리셋
              for (int i = 0; i < _stepCompletedEmergency.length; i++) {
                _stepCompletedEmergency[i] = false;
              }
              _hasCollisionOccurred = false; // 충돌 발생 플래그 리셋
              _isCollisionDetected = false;
            });
          } else {
            // 복구 단계가 진행 중이면 충돌 상태 유지 (로그 제거 - 반복 출력 방지)
          }
        } else if (!_hasCollisionOccurred &&
            _isCollisionDetected &&
            !isCollision) {
          // 초기 상태에서 충돌 모드로 시작하는 경우 방지 (충돌이 해제되면 상태도 해제)
          debugPrint('⚠️  초기 충돌 상태 해제됨');
          debugPrint(
            '  - robotMode=${feedbackData.robotMode}, text="${feedbackData.robotModeText}"',
          );
          setState(() {
            _isCollisionDetected = false;
          });
        } else if (_hasCollisionOccurred && !isCollision) {
          // 충돌이 발생했었고 현재 해제된 경우
          // 단, 복구 단계가 진행 중이면 충돌 상태 유지
          final allStepsCompleted = _stepCompletedNormal.every(
            (completed) => completed,
          );
          if (allStepsCompleted) {
            // 모든 복구 단계가 완료되었을 때만 충돌 상태 해제
            debugPrint('✅ 충돌 해제됨 (스크립트 미실행 중)');
            debugPrint('✅ 에러 복구 절차 완료 - 단계 상태 리셋');
            setState(() {
              // 모든 단계 완료 상태 리셋
              for (int i = 0; i < _stepCompletedNormal.length; i++) {
                _stepCompletedNormal[i] = false;
              }
              // 비상정지 해제 단계도 리셋
              for (int i = 0; i < _stepCompletedEmergency.length; i++) {
                _stepCompletedEmergency[i] = false;
              }
              _hasCollisionOccurred = false; // 충돌 발생 플래그 리셋
              _isCollisionDetected = false;
            });
            _updateNormalCollisionActive();
          } else {
            // 복구 단계가 진행 중이면 충돌 상태 유지 (로그 제거 - 반복 출력 방지)
          }
        }
      }

      // 일반 충돌 활성화 플래그 업데이트 (피드백 데이터가 변경될 때마다)
      _updateNormalCollisionActive();

      // 비상정지 상태 감지 (robotMode == 9: 에러 감지)
      final isEmergencyStop =
          feedbackData.robotMode == 9 || feedbackData.robotModeText == "에러 감지";

      // 비상정지 상태가 감지되면 항상 true로 설정
      if (isEmergencyStop) {
        if (!_isEmergencyStopDetected) {
          setState(() {
            _isEmergencyStopDetected = true;
          });
          // 비상정지 시 IS_RUNNING을 FALSE로 설정
          _tcpService.setRunningState(false);
          _updateNormalCollisionActive();
          debugPrint(
            '🚨 비상정지 감지! robotMode=${feedbackData.robotMode}, text="${feedbackData.robotModeText}"',
          );
          debugPrint('  - IS_RUNNING 상태를 FALSE로 설정');
        }
      } else {
        // 비상정지가 해제되었을 때: 복구 단계가 모두 완료되었을 때만 false로 변경
        final allStepsCompleted = _stepCompletedEmergency.every(
          (completed) => completed,
        );
        if (_isEmergencyStopDetected && allStepsCompleted) {
          // 모든 복구 단계가 완료되었을 때만 비상정지 상태 해제
          setState(() {
            _isEmergencyStopDetected = false;
            // 복구 단계 리셋
            for (int i = 0; i < _stepCompletedEmergency.length; i++) {
              _stepCompletedEmergency[i] = false;
            }
          });
          _updateNormalCollisionActive();
          debugPrint('✅ 비상정지 복구 프로세스 완료! 비상정지 상태 해제');
        } else if (_isEmergencyStopDetected && !allStepsCompleted) {
          // 복구 단계가 진행 중이면 비상정지 상태 유지 (로그 제거 - 반복 출력 방지)
        }
      }
    });
  }

  // 로봇 명령어 응답 구독하여 비상정지 감지
  void _subscribeToRobotCommand() {
    _robotCommandSubscription = _tcpService.commandStream.listen((response) {
      if (mounted) {
        // EmergencyStop(1) 응답 수신 시 비상정지 상태 감지
        if (response.contains('EmergencyStop(1)')) {
          if (!_isEmergencyStopDetected) {
            setState(() {
              _isEmergencyStopDetected = true;
            });
            // 비상정지 시 IS_RUNNING을 FALSE로 설정
            _tcpService.setRunningState(false);
            _updateNormalCollisionActive();
            debugPrint('🚨 비상정지 감지! (명령어 응답: EmergencyStop(1))');
            debugPrint('  - IS_RUNNING 상태를 FALSE로 설정');
          }
        }

        // RobotMode() 응답 파싱하여 robotMode가 9인지 확인
        // 형식: "0,{9},RobotMode();"
        final robotModeMatch = RegExp(
          r'\{(\d+)\},RobotMode\(\)',
        ).firstMatch(response);
        if (robotModeMatch != null) {
          final modeNumber = int.tryParse(robotModeMatch.group(1) ?? '');
          if (modeNumber != null && modeNumber == 9) {
            // robotMode가 9이면 비상정지 상태 감지
            if (!_isEmergencyStopDetected) {
              setState(() {
                _isEmergencyStopDetected = true;
              });
              // 비상정지 시 IS_RUNNING을 FALSE로 설정
              _tcpService.setRunningState(false);
              _updateNormalCollisionActive();
              debugPrint('🚨 비상정지 감지! (명령어 응답: RobotMode=9)');
              debugPrint('  - IS_RUNNING 상태를 FALSE로 설정');
            }
          }
        }

        // EmergencyStop(0) 응답 수신 시 비상정지 해제는 복구 프로세스 완료 시에만 처리
      }
    });
  }

  // 서버 연결 상태 구독하여 연결 끊김 감지
  void _subscribeToServerConnection() {
    _serverConnectionSubscription = _tcpService.serverConnectionStream.listen((
      isConnected,
    ) {
      if (mounted) {
        final wasDisconnected = _isServerDisconnected;
        final isDisconnected = !isConnected;

        if (wasDisconnected != isDisconnected) {
          if (isDisconnected) {
            debugPrint('🚨 서버 연결 끊김 감지! 에러복구 절차 활성화');
          } else {
            debugPrint('✅ 서버 연결 복구됨! 에러복구 절차 비활성화');
            // 연결이 복구되고 모든 단계가 완료되어 있으면 리셋
            final allStepsCompleted = _stepCompletedNormal.every(
              (completed) => completed,
            );
            if (allStepsCompleted) {
              debugPrint('✅ 에러 복구 절차 완료 - 단계 상태 리셋');
              setState(() {
                // 모든 단계 완료 상태 리셋
                for (int i = 0; i < _stepCompletedNormal.length; i++) {
                  _stepCompletedNormal[i] = false;
                }
                // 비상정지 해제 단계도 리셋
                for (int i = 0; i < _stepCompletedEmergency.length; i++) {
                  _stepCompletedEmergency[i] = false;
                }
              });
            }
          }
          setState(() {
            _isServerDisconnected = isDisconnected;
          });
        }
      }
    });
  }

  // 큐 업데이트 구독하여 UI 갱신 (명령 대기 → 다음 명령 수행 전환)
  void _subscribeToQueueUpdate() {
    _queueUpdateSubscription = _tcpService.queueUpdateStream.listen((
      queueLength,
    ) {
      if (mounted) {
        // 큐 변경 시 UI 갱신 (명령 처리 카드 상태 업데이트)
        setState(() {
          // setState만 호출하면 build()가 다시 호출되어 UI가 갱신됨
        });
      }
    });
  }

  @override
  void dispose() {
    _gripperProgressController.dispose();
    _robotFeedbackSubscription?.cancel();
    _robotCommandSubscription?.cancel();
    _serverConnectionSubscription?.cancel();
    _queueUpdateSubscription?.cancel();
    super.dispose();
  }

  void _completeStep(int stepIndex, ErrorRecoveryMode mode) {
    setState(() {
      if (mode == ErrorRecoveryMode.normal) {
        _stepCompletedNormal[stepIndex] = true;
        _checkNormalCollisionRecoveryCompletion();
      } else if (mode == ErrorRecoveryMode.emergency) {
        _stepCompletedEmergency[stepIndex] = true;
        _checkEmergencyRecoveryCompletion();
      }
    });
  }

  // 로봇 명령어 응답 대기 (타임아웃 포함)
  Future<bool> _waitForRobotResponse(String command, Duration timeout) async {
    final completer = Completer<bool>();
    StreamSubscription<String>? subscription;
    Timer? timeoutTimer;

    debugPrint('⏳ 로봇 응답 대기 시작: $command (타임아웃: ${timeout.inSeconds}초)');

    subscription = _tcpService.commandStream.listen((response) {
      final upperResponse = response.toUpperCase().trim();
      final upperCommand = command.toUpperCase().trim();

      debugPrint('📥 로봇 응답 수신: "$response" (대문자: "$upperResponse")');
      debugPrint('   명령어: "$command" (대문자: "$upperCommand")');

      // 응답이 명령어와 관련이 있는지 확인 (예: ClearError 응답, EnableRobot 응답 등)
      // 또는 일반적인 성공 응답 (OK, SUCCESS, DONE 등)
      if (upperResponse.contains(upperCommand) ||
          upperResponse.contains('OK') ||
          upperResponse.contains('SUCCESS') ||
          upperResponse.contains('DONE') ||
          upperResponse.contains('COMPLETE') ||
          upperResponse.contains('READY')) {
        debugPrint('✅ 로봇 응답 확인됨: $command');
        if (!completer.isCompleted) {
          completer.complete(true);
          subscription?.cancel();
          timeoutTimer?.cancel();
        }
      } else {
        debugPrint('⚠️  로봇 응답이 명령어와 관련 없음: "$response"');
      }
    });

    // 타임아웃 설정
    timeoutTimer = Timer(timeout, () {
      if (!completer.isCompleted) {
        debugPrint('⏰ 로봇 응답 타임아웃: $command (${timeout.inSeconds}초 경과)');
        completer.complete(false);
        subscription?.cancel();
      }
    });

    try {
      final result = await completer.future;
      debugPrint('${result ? "✅" : "❌"} 로봇 응답 대기 완료: $command (결과: $result)');
      return result;
    } finally {
      subscription?.cancel();
      timeoutTimer?.cancel();
    }
  }

  // 로봇 명령어 응답 대기 및 재전송 (타임아웃 포함)
  Future<bool> _waitForRobotResponseWithRetry(
    String command,
    Duration timeout,
    Future<void> Function() sendCommand,
    String responsePattern, { // 예: "EmergencyStop(0)", "Gripper", "RunScript" 등
    int maxRetries = 3,
  }) async {
    int retryCount = 0;

    while (retryCount < maxRetries) {
      // 응답 대기 리스너를 먼저 등록한 뒤 명령어를 전송한다.
      final completer = Completer<bool>();
      StreamSubscription<String>? subscription;
      Timer? timeoutTimer;

      debugPrint(
        '⏳ 로봇 응답 대기 시작: $command (시도 ${retryCount + 1}/$maxRetries, 타임아웃: ${timeout.inSeconds}초)',
      );

      subscription = _tcpService.commandStream.listen((response) {
        debugPrint('📥 로봇 명령어 포트로부터 수신: $response');

        // 응답 패턴 확인
        if (response.contains(responsePattern) ||
            response.toUpperCase().contains(command.toUpperCase()) ||
            response.contains('OK') ||
            response.contains('SUCCESS') ||
            response.contains('DONE') ||
            response.contains('COMPLETE') ||
            response.contains('READY')) {
          debugPrint('✅ 로봇 응답 확인됨: $command');
          if (!completer.isCompleted) {
            completer.complete(true);
            subscription?.cancel();
            timeoutTimer?.cancel();
          }
        }
      });

      // 타임아웃 설정
      timeoutTimer = Timer(timeout, () {
        if (!completer.isCompleted) {
          debugPrint('⏰ 로봇 응답 타임아웃: $command (${timeout.inSeconds}초 경과)');
          completer.complete(false);
          subscription?.cancel();
        }
      });

      try {
        await sendCommand();
        final result = await completer.future;
        subscription?.cancel();
        timeoutTimer?.cancel();

        if (result) {
          debugPrint('✅ 로봇 응답 수신 성공: $command');
          return true;
        } else {
          retryCount++;
          if (retryCount < maxRetries) {
            debugPrint('⚠️  응답 미수신, 재전송 시도 ($retryCount/$maxRetries)...');
            await Future.delayed(const Duration(seconds: 1));
          } else {
            debugPrint('❌ 최대 재시도 횟수 초과: $command');
            return false;
          }
        }
      } catch (e) {
        subscription?.cancel();
        timeoutTimer?.cancel();
        retryCount++;
        if (retryCount < maxRetries) {
          debugPrint('⚠️  오류 발생, 재전송 시도 ($retryCount/$maxRetries): $e');
          await Future.delayed(const Duration(seconds: 1));
        } else {
          debugPrint('❌ 최대 재시도 횟수 초과: $command');
          return false;
        }
      }
    }

    return false;
  }

  // 연결 응답 대기 (연결 성공 확인)
  Future<bool> _waitForConnectionResponse(Duration timeout) async {
    final completer = Completer<bool>();
    StreamSubscription<String>? subscription;
    Timer? timeoutTimer;

    debugPrint('⏳ 연결 응답 대기 시작 (타임아웃: ${timeout.inSeconds}초)');

    subscription = _tcpService.commandStream.listen((response) {
      final upperResponse = response.toUpperCase().trim();

      debugPrint('📥 연결 응답 수신: "$response"');

      // 연결 성공 응답 확인 (일반적으로 연결 후 초기 메시지가 오거나, 특정 형식의 응답)
      // 연결 성공 시 보통 특정 형식의 응답이 옴
      if (upperResponse.contains('OK') ||
          upperResponse.contains('SUCCESS') ||
          upperResponse.contains('CONNECTED') ||
          upperResponse.contains('READY') ||
          response.contains('0,{}')) {
        debugPrint('✅ 연결 응답 확인됨');
        if (!completer.isCompleted) {
          completer.complete(true);
          subscription?.cancel();
          timeoutTimer?.cancel();
        }
      }
    });

    // 타임아웃 설정
    timeoutTimer = Timer(timeout, () {
      if (!completer.isCompleted) {
        debugPrint('⏰ 연결 응답 타임아웃 (${timeout.inSeconds}초 경과)');
        completer.complete(false);
        subscription?.cancel();
      }
    });

    try {
      final result = await completer.future;
      debugPrint('${result ? "✅" : "❌"} 연결 응답 대기 완료 (결과: $result)');
      return result;
    } finally {
      subscription?.cancel();
      timeoutTimer?.cancel();
    }
  }

  Future<void> _handleAlarmClearAndEnableRobot(ErrorRecoveryMode mode) async {
    try {
      // 0. 피드백 포트 연결 확인 및 연결
      await _checkAndConnectFeedback();

      // 0-1. 기존 Dashboard 연결 끊기 시도
      debugPrint('🔌 Dashboard 연결 해제 시도...');

      // 먼저 연결해서 close() 명령어 전송 시도
      final tempConnected = await _tcpService.connectToRobot();
      if (tempConnected) {
        await _tcpService.closeDashboard(); // close() 명령어 전송
        await Future.delayed(const Duration(milliseconds: 500));
      }

      // 명령어 포트만 끊기 (피드백 포트는 유지)
      await _tcpService.disconnectCommandOnly();
      await Future.delayed(const Duration(seconds: 2)); // 로봇 측에서 포트 해제될 시간 대기

      // 1. 소켓 연결 (최대 3회 재시도)
      bool connected = false;
      int retryCount = 0;
      const maxRetries = 3;

      while (!connected && retryCount < maxRetries) {
        retryCount++;
        debugPrint('🔄 로봇 연결 시도 ($retryCount/$maxRetries)...');

        // SnackBar 제거 (하단 네비게이션 바 가림 방지)

        connected = await _tcpService.connectToRobot();

        if (!connected && retryCount < maxRetries) {
          debugPrint('⚠️  연결 실패, ${2}초 후 재시도...');
          await Future.delayed(const Duration(seconds: 2));
        }
      }

      if (!connected) {
        if (mounted) {
          // SnackBar 제거 (하단 네비게이션 바 가림 방지)
        }
        return;
      }

      debugPrint('✅ 로봇 명령어 포트 연결 성공');

      // 연결 응답 대기 (최대 3초) - "Connection refused" 감지
      bool connectionOk = false;
      final connectionCompleter = Completer<bool>();
      StreamSubscription<String>? connectionSub;

      connectionSub = _tcpService.commandStream.listen((response) {
        if (response.contains('Connection refused') ||
            response.contains('occupied')) {
          debugPrint('❌ 로봇 포트 점유 중: $response');
          if (!connectionCompleter.isCompleted) {
            connectionCompleter.complete(false);
          }
        } else if (response.contains('0,{}') ||
            response.contains('OK') ||
            response.contains('READY')) {
          debugPrint('✅ 연결 응답 확인: $response');
          if (!connectionCompleter.isCompleted) {
            connectionCompleter.complete(true);
          }
        }
      });

      // 타임아웃 처리
      Future.delayed(const Duration(seconds: 3), () {
        if (!connectionCompleter.isCompleted) {
          connectionCompleter.complete(true); // 타임아웃 시 일단 진행
        }
      });

      connectionOk = await connectionCompleter.future;
      connectionSub.cancel();

      if (!connectionOk) {
        if (mounted) {
          // SnackBar 제거 (하단 네비게이션 바 가림 방지)
        }
        return;
      }

      // 1초 대기
      await Future.delayed(const Duration(seconds: 1));

      // 2. 경보 유무와 상관없이 ClearError()를 항상 전송
      debugPrint('⚠️ 비상정지 해제 후 ClearError() 강제 전송');
      final clearErrorFuture = _waitForRobotResponse(
        'ClearError',
        const Duration(seconds: 5),
      );
      await _tcpService.clearError();
      if (mounted) {
        // SnackBar 제거 (하단 네비게이션 바 가림 방지)
      }

      // 로봇 응답 대기 (최대 5초)
      final clearErrorResponse = await clearErrorFuture;

      // 알람 클리어 응답을 받아야 완료 처리
      if (clearErrorResponse) {
        setState(() {
          if (mode == ErrorRecoveryMode.normal) {
            _stepCompletedNormal[0] = true;
            debugPrint('✅ 알람 클리어 완료 처리: _stepCompletedNormal[0] = true');
          }
        });
        _updateNormalCollisionActive(); // 복구 진행 중 상태 유지
        _checkNormalCollisionRecoveryCompletion();
      } else {
        debugPrint('⚠️  ClearError 응답 타임아웃 또는 실패 - 알람 클리어 단계 미완료');
        return; // 응답을 받지 못하면 중단
      }

      // 1초 대기
      await Future.delayed(const Duration(seconds: 1));

      // 3. 로봇 활성화 명령어 전송 및 응답 대기
      final enableRobotFuture = _waitForRobotResponse(
        'EnableRobot',
        const Duration(seconds: 5),
      );
      await _tcpService.enableRobot();
      if (mounted) {
        // SnackBar 제거 (하단 네비게이션 바 가림 방지)
      }

      // 로봇 응답 대기 (최대 5초)
      final enableRobotResponse = await enableRobotFuture;

      // 로봇 활성화 응답을 받아야 완료 처리 및 그리퍼 OPEN 활성화
      if (enableRobotResponse) {
        setState(() {
          if (mode == ErrorRecoveryMode.normal) {
            _stepCompletedNormal[1] = true;
            debugPrint('✅ 로봇 활성화 완료 처리: _stepCompletedNormal[1] = true');
            debugPrint(
              '✅ 1단계 완료 상태: step1Complete = ${_stepCompletedNormal[0] && _stepCompletedNormal[1]}',
            );
            debugPrint('✅ 그리퍼 OPEN 활성화됨 (로봇 활성화 응답 수신)');
          }
        });
        _updateNormalCollisionActive(); // 복구 진행 중 상태 유지
        _checkNormalCollisionRecoveryCompletion();
        if (mounted) {
          // SnackBar 제거 (하단 네비게이션 바 가림 방지)
        }
      } else {
        if (mounted) {
          // SnackBar 제거 (하단 네비게이션 바 가림 방지)
        }
        return; // 응답을 받지 못하면 중단
      }
    } catch (e) {
      if (mounted) {
        // SnackBar 제거 (하단 네비게이션 바 가림 방지)
      }
    }
  }

  Future<void> _handleGripperOpen(ErrorRecoveryMode mode) async {
    setState(() {
      if (mode == ErrorRecoveryMode.normal) {
        _isWaitingForGripperNormal = true;
      } else if (mode == ErrorRecoveryMode.emergency) {
        _isWaitingForGripperEmergency = true;
      }
    });

    // 프로그레스바 애니메이션 시작
    _gripperProgressController.forward();

    // 5초 대기 (그리퍼 동작 시간) 후 그리퍼 명령 전송
    await Future.delayed(const Duration(seconds: 5));
    await _tcpService.controlGripper('open_1');

    setState(() {
      if (mode == ErrorRecoveryMode.normal) {
        _isWaitingForGripperNormal = false;
        _stepCompletedNormal[2] = true;
        _checkNormalCollisionRecoveryCompletion();
      } else if (mode == ErrorRecoveryMode.emergency) {
        _isWaitingForGripperEmergency = false;
        _stepCompletedEmergency[3] = true; // 4단계 완료
        _checkEmergencyRecoveryCompletion();
      }
    });

    // 프로그레스바 애니메이션 리셋
    _gripperProgressController.reset();
    if (mounted) {
      // SnackBar 제거 (하단 네비게이션 바 가림 방지)
    }
  }

  Future<void> _handleStopScript(ErrorRecoveryMode mode) async {
    await _tcpService.stopScript();
    await Future.delayed(const Duration(milliseconds: 500));

    if (!mounted) return;
    setState(() {
      if (mode == ErrorRecoveryMode.emergency) {
        _stepCompletedEmergency[2] = true; // 3단계 완료
        _checkEmergencyRecoveryCompletion();
      }
    });
  }

  Future<void> _handleRunScript(ErrorRecoveryMode mode) async {
    // IS_RUNNING 상태를 FALSE로 설정 (에러 복구 후 새로 시작하기 위함)
    _tcpService.setRunningState(false);
    debugPrint('🔄 IS_RUNNING 상태를 FALSE로 설정');

    // 스크립트 실행 명령 전송 및 응답 확인 (재전송 포함)
    final success = await _waitForRobotResponseWithRetry(
      'RunScript',
      const Duration(seconds: 5),
      () => _tcpService.runScript(),
      'RunScript',
      maxRetries: 3,
    );

    if (success) {
      // 완료 트레이 상태를 로봇에 전송 (스크립트 실행 후 로봇이 초기화되므로)
      final homePageState = HomePage.instance;
      debugPrint(
        '[복구] 완료트레이 INIT 전송 시도: homePageState=${homePageState != null ? "OK" : "NULL"}',
      );
      homePageState?.sendTrayStatusToRobot();

      setState(() {
        if (mode == ErrorRecoveryMode.normal) {
          _stepCompletedNormal[5] = true; // 5단계 완료 (스크립트 실행)
          _checkNormalCollisionRecoveryCompletion();
        } else if (mode == ErrorRecoveryMode.emergency) {
          _stepCompletedEmergency[6] = true; // 7단계 완료 (스크립트 실행)
          _checkEmergencyRecoveryCompletion();
        }
      });
    } else {
      debugPrint('❌ 스크립트 실행 명령 응답 미수신');
    }

    if (mounted) {
      // SnackBar 제거 (하단 네비게이션 바 가림 방지)
    }
  }

  // 일반 충돌 활성화 플래그 업데이트
  void _updateNormalCollisionActive() {
    // 비상정지 복구 완료 직후 일정 시간 동안 일반 충돌 감지 무시 (3초)
    final isEmergencyRecoveryJustCompleted =
        _emergencyRecoveryCompletedAt != null &&
        DateTime.now().difference(_emergencyRecoveryCompletedAt!).inSeconds < 3;

    // 일반 충돌 복구 완료 직후 일정 시간 동안 일반 충돌 감지 무시 (3초)
    final isNormalCollisionRecoveryJustCompleted =
        _normalCollisionRecoveryCompletedAt != null &&
        DateTime.now()
                .difference(_normalCollisionRecoveryCompletedAt!)
                .inSeconds <
            3;

    // 비상정지 복구 중인지 확인
    final isEmergencyRecoveryInProgress =
        _isEmergencyStopDetected ||
        _stepCompletedEmergency.any((completed) => completed);

    // 일반 충돌 복구 프로세스 진행 중인지 확인
    final isNormalCollisionRecoveryInProgress = _stepCompletedNormal.any(
      (completed) => completed,
    );

    // 일반 충돌 활성화 조건:
    // 1. 충돌이 감지되었거나 일반 충돌 복구 프로세스 진행 중
    // 2. 비상정지가 감지되지 않음
    // 3. 비상정지 복구 중이 아님
    // 4. 비상정지 복구 완료 직후가 아님
    // 5. 일반 충돌 복구 완료 직후가 아님
    //
    // NOTE: 서버 연결 끊김(_isServerDisconnected)은 "일반 충돌"과 의미가 달라서 여기 포함하지 않음.
    // (앱 시작 직후 서버가 아직 연결되기 전에도 일반 충돌이 활성화되어 보이는 문제 방지)
    final newValue =
        (_isCollisionDetected || isNormalCollisionRecoveryInProgress) &&
        !_isEmergencyStopDetected &&
        !isEmergencyRecoveryInProgress &&
        !isEmergencyRecoveryJustCompleted &&
        !isNormalCollisionRecoveryJustCompleted;

    if (_isNormalCollisionActive != newValue) {
      debugPrint('🔄 일반 충돌 활성화 상태 변경: $_isNormalCollisionActive -> $newValue');
      debugPrint('  - _isCollisionDetected: $_isCollisionDetected');
      debugPrint('  - _isServerDisconnected: $_isServerDisconnected');
      debugPrint(
        '  - isNormalCollisionRecoveryInProgress: $isNormalCollisionRecoveryInProgress',
      );
      debugPrint('  - _isEmergencyStopDetected: $_isEmergencyStopDetected');
      debugPrint(
        '  - isEmergencyRecoveryInProgress: $isEmergencyRecoveryInProgress',
      );
      debugPrint(
        '  - isEmergencyRecoveryJustCompleted: $isEmergencyRecoveryJustCompleted',
      );
      debugPrint(
        '  - isNormalCollisionRecoveryJustCompleted: $isNormalCollisionRecoveryJustCompleted',
      );
      setState(() {
        _isNormalCollisionActive = newValue;
      });
    }
  }

  // 비상정지 복구 단계 완료 체크 및 상태 업데이트
  void _checkEmergencyRecoveryCompletion() {
    final allStepsCompleted = _stepCompletedEmergency.every(
      (completed) => completed,
    );
    if (allStepsCompleted && _isEmergencyStopDetected) {
      // 모든 복구 단계가 완료되었을 때 비상정지 상태 해제
      setState(() {
        _isEmergencyStopDetected = false;
        // 비상정지 복구 완료 시 일반 충돌 플래그/단계가 남아있으면 UI가 다시 활성화될 수 있으므로 함께 리셋
        _isCollisionDetected = false;
        _hasCollisionOccurred = false;
        for (int i = 0; i < _stepCompletedNormal.length; i++) {
          _stepCompletedNormal[i] = false;
        }
        // 복구 단계 리셋
        for (int i = 0; i < _stepCompletedEmergency.length; i++) {
          _stepCompletedEmergency[i] = false;
        }
        // 비상정지 복구 완료 시점 기록 (일반 충돌 감지 무시용, 3초 동안)
        _emergencyRecoveryCompletedAt = DateTime.now();
      });
      _updateNormalCollisionActive();
      // 바스켓의 물리 액션 플래그 강제 해제 (*_END 미수신으로 고착 방지)
      HomePage.instance?.resetTransientActionsForRecovery();
      debugPrint('✅ 비상정지 복구 프로세스 완료! 비상정지 상태 해제');
    }
  }

  // 일반 충돌 복구 단계 완료 체크 및 상태 업데이트
  void _checkNormalCollisionRecoveryCompletion() {
    final allStepsCompleted = _stepCompletedNormal.every(
      (completed) => completed,
    );
    if (allStepsCompleted && _isCollisionDetected) {
      // 모든 복구 단계가 완료되었을 때 충돌 상태 해제
      setState(() {
        _isCollisionDetected = false;
        _hasCollisionOccurred = false;
        // 복구 단계 리셋
        for (int i = 0; i < _stepCompletedNormal.length; i++) {
          _stepCompletedNormal[i] = false;
        }
        // 비상정지 해제 단계도 리셋
        for (int i = 0; i < _stepCompletedEmergency.length; i++) {
          _stepCompletedEmergency[i] = false;
        }
        // 일반 충돌 복구 완료 시점 기록 (일반 충돌 감지 무시용, 3초 동안)
        _normalCollisionRecoveryCompletedAt = DateTime.now();
      });
      _updateNormalCollisionActive();
      // 바스켓의 물리 액션 플래그 강제 해제 (*_END 미수신으로 고착 방지)
      HomePage.instance?.resetTransientActionsForRecovery();
      debugPrint('✅ 일반 충돌 복구 프로세스 완료! 충돌 상태 해제');
    }
  }

  // 비상정지 해제 버튼 핸들러 (수동 작업 - 1단계)
  Future<void> _handleEmergencyRelease() async {
    try {
      if (mounted) {
        // SnackBar 제거 (하단 네비게이션 바 가림 방지)
      }

      // 비상정지 해제 명령 전송 및 응답 확인 (재전송 포함)
      final success = await _waitForRobotResponseWithRetry(
        'EmergencyStop',
        const Duration(seconds: 5),
        () => _tcpService.emergencyRelease(),
        'EmergencyStop(0)',
        maxRetries: 3,
      );

      if (success) {
        setState(() {
          _stepCompletedEmergency[0] = true; // 1단계 완료
        });
        _checkEmergencyRecoveryCompletion();
      } else {
        debugPrint('❌ 비상정지 해제 명령 응답 미수신');
      }

      if (mounted) {
        // SnackBar 제거 (하단 네비게이션 바 가림 방지)
      }
    } catch (e) {
      debugPrint('❌ 비상정지 해제 오류: $e');
      if (mounted) {
        // SnackBar 제거 (하단 네비게이션 바 가림 방지)
      }
    }
  }

  // 비상정지 해제용 알람 클리어 & 로봇 활성화 핸들러
  Future<void> _handleEmergencyAlarmClearAndEnableRobot() async {
    try {
      // 0. 피드백 포트 연결 확인 및 연결
      await _checkAndConnectFeedback();

      // 0-1. 기존 Dashboard 연결 끊기 시도
      debugPrint('🔌 Dashboard 연결 해제 시도...');

      // 먼저 연결해서 close() 명령어 전송 시도
      final tempConnected = await _tcpService.connectToRobot();
      if (tempConnected) {
        await _tcpService.closeDashboard(); // close() 명령어 전송
        await Future.delayed(const Duration(milliseconds: 500));
      }

      // 명령어 포트만 끊기 (피드백 포트는 유지)
      await _tcpService.disconnectCommandOnly();
      await Future.delayed(const Duration(seconds: 2)); // 로봇 측에서 포트 해제될 시간 대기

      // 1. 소켓 연결 (최대 3회 재시도)
      bool connected = false;
      int retryCount = 0;
      const maxRetries = 3;

      while (!connected && retryCount < maxRetries) {
        retryCount++;
        debugPrint('🔄 로봇 연결 시도 ($retryCount/$maxRetries)...');

        // SnackBar 제거 (하단 네비게이션 바 가림 방지)

        connected = await _tcpService.connectToRobot();

        if (!connected && retryCount < maxRetries) {
          debugPrint('⚠️  연결 실패, ${2}초 후 재시도...');
          await Future.delayed(const Duration(seconds: 2));
        }
      }

      if (!connected) {
        if (mounted) {
          // SnackBar 제거 (하단 네비게이션 바 가림 방지)
        }
        return;
      }

      debugPrint('✅ 로봇 명령어 포트 연결 성공');

      // 1초 대기
      await Future.delayed(const Duration(seconds: 1));

      // 2. GetErrorID()로 경보 상태 확인
      await _tcpService.sendCommand('GetErrorID()');
      bool hasAlarm = false;
      final getErrorIdCompleter = Completer<bool>();
      StreamSubscription<String>? getErrorIdSub;
      Timer? getErrorIdTimer;

      getErrorIdSub = _tcpService.commandStream.listen((response) {
        debugPrint('📥 GetErrorID 응답 수신: $response');

        // 빈 배열이면 경보 없음: 0,{[[],[],[],[],[],[],[]]},GetErrorID();
        // 경보가 있으면 배열에 값이 있음
        if (response.contains('GetErrorID')) {
          // 빈 배열 패턴 확인: [[],[],[],[],[],[],[]]
          final isEmptyArray = RegExp(
            r'\[\[\],\[\],\[\],\[\],\[\],\[\],\[\]\]',
          ).hasMatch(response);

          if (isEmptyArray) {
            debugPrint('✅ 경보 없음 확인: GetErrorID 응답이 빈 배열');
            hasAlarm = false;
          } else {
            debugPrint('⚠️  경보 있음 확인: GetErrorID 응답에 경보 정보 포함');
            hasAlarm = true;
          }

          if (!getErrorIdCompleter.isCompleted) {
            getErrorIdCompleter.complete(true);
            getErrorIdSub?.cancel();
            getErrorIdTimer?.cancel();
          }
        }
      });

      getErrorIdTimer = Timer(const Duration(seconds: 3), () {
        if (!getErrorIdCompleter.isCompleted) {
          debugPrint('⏰ GetErrorID 응답 타임아웃, 경보가 있다고 가정하고 ClearError 진행');
          hasAlarm = true; // 타임아웃 시 경보가 있다고 가정
          getErrorIdCompleter.complete(false);
          getErrorIdSub?.cancel();
        }
      });

      await getErrorIdCompleter.future;
      getErrorIdSub?.cancel();
      getErrorIdTimer?.cancel();
      hasAlarm = true;

      // 경보가 없으면 ClearError()를 보내지 않고 로봇 활성화로 진행
      if (!hasAlarm) {
        debugPrint('✅ 경보 없음 - ClearError() 생략하고 로봇 활성화로 진행');
      } else {
        // 경보가 있으면 ClearError() 전송 및 응답 대기
        debugPrint('⚠️  경보 있음 - ClearError() 전송');
        final clearErrorFuture = _waitForRobotResponse(
          'ClearError',
          const Duration(seconds: 5),
        );
        await _tcpService.clearError();
        if (mounted) {
          // SnackBar 제거 (하단 네비게이션 바 가림 방지)
        }

        // 로봇 응답 대기 (최대 5초)
        final clearErrorResponse = await clearErrorFuture;

        if (!clearErrorResponse) {
          if (mounted) {
            // SnackBar 제거 (하단 네비게이션 바 가림 방지)
          }
          return;
        }
      }

      // SnackBar 제거 (하단 네비게이션 바 가림 방지)

      // 1초 대기
      await Future.delayed(const Duration(seconds: 1));

      // SnackBar 제거 (하단 네비게이션 바 가림 방지)

      // 1초 대기
      await Future.delayed(const Duration(seconds: 1));

      // 3. 로봇 활성화 명령어 전송 및 응답 대기
      final enableRobotFuture = _waitForRobotResponse(
        'EnableRobot',
        const Duration(seconds: 5),
      );
      await _tcpService.enableRobot();
      if (mounted) {
        // SnackBar 제거 (하단 네비게이션 바 가림 방지)
      }

      // 로봇 응답 대기 (최대 5초)
      final enableRobotResponse = await enableRobotFuture;

      if (enableRobotResponse) {
        setState(() {
          _stepCompletedEmergency[1] = true; // 2단계 완료
          debugPrint('✅ 비상정지 해제 - 알람 클리어 & 로봇 활성화 완료');
        });
        _checkEmergencyRecoveryCompletion();
        if (mounted) {
          // SnackBar 제거 (하단 네비게이션 바 가림 방지)
        }
      } else {
        if (mounted) {
          // SnackBar 제거 (하단 네비게이션 바 가림 방지)
        }
      }
    } catch (e) {
      if (mounted) {
        // SnackBar 제거 (하단 네비게이션 바 가림 방지)
      }
    }
  }

  // 에러 복구 절차 완료 후 초기화
  void _resetRecoverySteps() {
    debugPrint('🔄 에러 복구 절차 완료 - 3초 후 단계 상태 초기화');
    Future.delayed(const Duration(seconds: 3), () {
      if (mounted) {
        setState(() {
          // 일반 충돌 단계 초기화
          for (int i = 0; i < _stepCompletedNormal.length; i++) {
            _stepCompletedNormal[i] = false;
          }
          // 비상정지 해제 단계 초기화
          for (int i = 0; i < _stepCompletedEmergency.length; i++) {
            _stepCompletedEmergency[i] = false;
          }
        });
        debugPrint('✅ 에러 복구 단계 상태 초기화 완료');
      }
    });
  }

  // 명령어 재수행 (motion_end를 받지 않은 경우)
  Future<void> _handleReexecuteCommand(ErrorRecoveryMode mode) async {
    // MOVE_MOTION_END 이후 충돌로 MOVE_END를 못 받은 경우 1번 바스켓 사용불가 해제
    _tcpService.resetBasket1Unavailable();
    final success = await _tcpService.reexecutePendingCommand();
    if (success) {
      setState(() {
        if (mode == ErrorRecoveryMode.normal) {
          _stepCompletedNormal[6] = true; // 6단계 완료 (명령 처리)
          _checkNormalCollisionRecoveryCompletion();
        } else if (mode == ErrorRecoveryMode.emergency) {
          _stepCompletedEmergency[7] = true; // 8단계 완료 (명령 처리)
          _checkEmergencyRecoveryCompletion();
        }
      });
      if (mounted) {
        // SnackBar 제거 (하단 네비게이션 바 가림 방지)
      }
      // 에러 복구 절차 완료 후 초기화
      _resetRecoverySteps();
    } else {
      if (mounted) {
        // SnackBar 제거 (하단 네비게이션 바 가림 방지)
      }
    }
  }

  // 다음 명령어 수행 (motion_end를 받은 경우 - 건너뛰기)
  Future<void> _handleNextCommand(ErrorRecoveryMode mode) async {
    _tcpService.resetBasket1Unavailable();
    _tcpService.clearCollisionState(clearReexecution: true);

    // 큐의 다음 명령어 처리
    _tcpService.processQueue();
    setState(() {
      if (mode == ErrorRecoveryMode.normal) {
        _stepCompletedNormal[6] = true; // 6단계 완료 (명령 처리)
        _checkNormalCollisionRecoveryCompletion();
      } else if (mode == ErrorRecoveryMode.emergency) {
        _stepCompletedEmergency[7] = true; // 8단계 완료 (명령 처리)
        _checkEmergencyRecoveryCompletion();
      }
    });
    if (mounted) {
      // SnackBar 제거 (하단 네비게이션 바 가림 방지)
    }
    // 에러 복구 절차 완료 후 초기화
    _resetRecoverySteps();
  }

  Widget _buildStepCard({
    required int stepNumber,
    required String title,
    required String description,
    required Color titleColor,
    required bool isManual,
    required bool isCompleted,
    required bool isPreviousStepCompleted, // 이전 단계 완료 여부
    VoidCallback? onButtonPressed,
    bool isLoading = false,
    Animation<double>? progressAnimation,
  }) {
    // 일반 충돌 활성화 플래그 사용

    // 박스 배경색 결정: 완료 > 대기 중(이전 단계 완료) > 비활성화
    Color boxColor;
    Color borderColor;
    if (isCompleted) {
      boxColor = const Color(0xFFE8F5E9); // 완료: 연한 초록색 배경
      borderColor = const Color(0xFF4CAF50); // 완료: 초록색 테두리
    } else if (_isNormalCollisionActive && isPreviousStepCompleted) {
      boxColor = const Color(0xFFFFFFFF); // 활성화: 흰색 배경
      borderColor = const Color(0xFFFF9800); // 활성화: 주황색 테두리
    } else {
      boxColor = const Color(0xFFF5F5F5).withValues(alpha: 0.5); // 비활성화: 회색 배경
      borderColor = const Color(0xFFBDBDBD); // 비활성화: 회색 테두리
    }

    return Container(
      width: _cardWidth ?? 420 * widget.scale, // 동적 너비 사용
      height: 500 * widget.scale,
      padding: EdgeInsets.all(25 * widget.scale),
      decoration: BoxDecoration(
        color: boxColor,
        borderRadius: BorderRadius.circular(26 * widget.scale),
        border: Border.all(color: borderColor, width: isCompleted ? 4 : 2),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.max,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 단계 번호와 제목
          Row(
            children: [
              Container(
                width: 50 * widget.scale,
                height: 50 * widget.scale,
                decoration: BoxDecoration(
                  color: isCompleted
                      ? const Color(0xFF4CAF50) // 완료: 초록색
                      : (_isNormalCollisionActive && isPreviousStepCompleted
                            ? const Color(0xFFFF9800) // 활성화: 주황색
                            : const Color(0xFFBDBDBD)), // 비활성화: 회색
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: isCompleted
                      ? Icon(
                          Icons.check,
                          color: Colors.white,
                          size: 30 * widget.scale,
                        )
                      : Text(
                          '$stepNumber',
                          style: TextStyle(
                            fontSize: 30 * widget.scale,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                ),
              ),
              SizedBox(width: 12 * widget.scale),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 40 * widget.scale,
                    fontWeight: FontWeight.bold,
                    color: isCompleted
                        ? const Color(0xFF4CAF50) // 완료: 초록색
                        : (_isNormalCollisionActive && isPreviousStepCompleted
                              ? const Color(0xFFFF9800) // 활성화: 주황색
                              : const Color(0xFF9E9E9E)), // 비활성화: 회색
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: 15 * widget.scale),
          // 설명
          Text(
            description,
            style: TextStyle(
              fontSize: 32 * widget.scale,
              color: !_isNormalCollisionActive
                  ? const Color(0xFF9E9E9E) // 비충돌 시: 회색
                  : const Color(0xFF333333),
            ),
          ),
          SizedBox(height: 15 * widget.scale),
          // Spacer로 하단 정렬
          const Spacer(),
          // 버튼 또는 완료 표시
          if (isManual)
            // 수동 작업 (빨간색) - 완료 버튼 포함
            Column(
              children: [
                if (!isCompleted)
                  Container(
                    width: double.infinity,
                    padding: EdgeInsets.all(15 * widget.scale),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFEBEE),
                      borderRadius: BorderRadius.circular(18 * widget.scale),
                      border: Border.all(
                        color: const Color(0xFFF44336),
                        width: 2,
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.warning,
                          color: const Color(0xFFF44336),
                          size: 30 * widget.scale,
                        ),
                        SizedBox(width: 10 * widget.scale),
                        Text(
                          '수동 작업 필요',
                          style: TextStyle(
                            fontSize: 26 * widget.scale,
                            fontWeight: FontWeight.bold,
                            color: const Color(0xFFF44336),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (!isCompleted) SizedBox(height: 12 * widget.scale),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    // 완료된 단계는 비활성화하되, 이전 단계가 완료되면 다음 단계는 활성화
                    // onButtonPressed가 null이면 비활성화 (충돌 감지 안됨)
                    // 수동 작업 단계는 이전 단계 완료 여부만 확인 (충돌 감지 조건 제거)
                    onPressed:
                        (isCompleted ||
                            !isPreviousStepCompleted ||
                            onButtonPressed == null)
                        ? null
                        : onButtonPressed,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: isCompleted
                          ? const Color(0xFF4CAF50) // 완료: 초록색
                          : (isPreviousStepCompleted && onButtonPressed != null
                                ? const Color(0xFFFF9800) // 활성화: 주황색
                                : const Color(0xFFBDBDBD)), // 비활성화: 회색
                      disabledBackgroundColor: isCompleted
                          ? const Color(0xFF4CAF50) // 완료된 상태: 초록색 유지
                          : const Color(0xFFBDBDBD), // 일반 비활성화: 회색
                      padding: EdgeInsets.symmetric(
                        vertical: 15 * widget.scale,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18 * widget.scale),
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (isCompleted) ...[
                          Icon(
                            Icons.check_circle,
                            color: Colors.white,
                            size: 28 * widget.scale,
                          ),
                          SizedBox(width: 8 * widget.scale),
                        ],
                        Text(
                          isCompleted ? '완료됨' : '완료',
                          style: TextStyle(
                            fontSize: 30 * widget.scale,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            )
          else
            // UI 버튼 (파란색 또는 초록색)
            Column(
              children: [
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    // 완료된 단계는 비활성화하되, 이전 단계가 완료되면 다음 단계는 활성화
                    // onButtonPressed가 null이면 비활성화 (충돌 감지 안됨)
                    // 일반 단계는 이전 단계 완료 여부만 확인 (충돌 감지 조건 제거)
                    onPressed:
                        (isCompleted ||
                            isLoading ||
                            !isPreviousStepCompleted ||
                            onButtonPressed == null)
                        ? null
                        : onButtonPressed,
                    style: ElevatedButton.styleFrom(
                      // 완료: 초록색, 활성화: 원래 색상, 비활성화: 회색
                      backgroundColor: isCompleted
                          ? const Color(0xFF4CAF50) // 완료: 초록색
                          : (isPreviousStepCompleted && onButtonPressed != null
                                ? const Color(0xFFFF9800) // 활성화: 주황색
                                : const Color(0xFFBDBDBD)), // 비활성화: 회색
                      disabledBackgroundColor: isCompleted
                          ? const Color(0xFF4CAF50) // 완료된 상태에서 비활성화: 초록색 유지
                          : const Color(0xFFBDBDBD), // 일반 비활성화: 회색
                      padding: EdgeInsets.symmetric(
                        vertical: 16 * widget.scale,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18 * widget.scale),
                      ),
                    ),
                    child: isLoading
                        ? SizedBox(
                            width: 26 * widget.scale,
                            height: 26 * widget.scale,
                            child: const CircularProgressIndicator(
                              strokeWidth: 2.5,
                              valueColor: AlwaysStoppedAnimation<Color>(
                                Colors.white,
                              ),
                            ),
                          )
                        : Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              if (isCompleted) ...[
                                Icon(
                                  Icons.check_circle,
                                  color: Colors.white,
                                  size: 28 * widget.scale,
                                ),
                                SizedBox(width: 8 * widget.scale),
                              ],
                              Text(
                                isCompleted ? '완료됨' : '실행',
                                style: TextStyle(
                                  fontSize: 32 * widget.scale,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ),
                  ),
                ),
                // 프로그레스바 (그리퍼 대기 중일 때만 표시)
                if (isLoading && progressAnimation != null)
                  Padding(
                    padding: EdgeInsets.only(top: 12 * widget.scale),
                    child: AnimatedBuilder(
                      animation: progressAnimation,
                      builder: (context, child) {
                        return Column(
                          children: [
                            LinearProgressIndicator(
                              value: progressAnimation.value,
                              backgroundColor: const Color(0xFFE0E0E0),
                              valueColor: const AlwaysStoppedAnimation<Color>(
                                Color(0xFFFF9800),
                              ),
                              minHeight: 6 * widget.scale, // 약간 작게
                            ),
                            SizedBox(height: 6 * widget.scale),
                            Text(
                              '${(progressAnimation.value * 5).toStringAsFixed(1)}초 / 5초',
                              style: TextStyle(
                                fontSize: 32 * widget.scale, // 약간 작게
                                fontWeight: FontWeight.w500,
                                color: const Color(0xFF666666),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  // 건너뛰기 (수행할 명령어가 없는 경우)
  void _handleSkipStep(ErrorRecoveryMode mode) {
    _tcpService.resetBasket1Unavailable();
    _tcpService.clearCollisionState(clearReexecution: true);
    setState(() {
      if (mode == ErrorRecoveryMode.normal) {
        _stepCompletedNormal[6] = true; // 6단계 완료 (명령 처리)
        _checkNormalCollisionRecoveryCompletion();
      } else if (mode == ErrorRecoveryMode.emergency) {
        _stepCompletedEmergency[7] = true; // 8단계 완료 (명령 처리)
      }
    });
    if (mounted) {
      // SnackBar 제거 (하단 네비게이션 바 가림 방지)
    }
    // 에러 복구 절차 완료 후 초기화
    _resetRecoverySteps();
  }

  // 대기 완료 (motion_end를 받았지만 큐가 비어있는 경우)
  void _handleWaitComplete(ErrorRecoveryMode mode) {
    _tcpService.resetBasket1Unavailable();
    _tcpService.clearCollisionState(clearReexecution: true);
    setState(() {
      if (mode == ErrorRecoveryMode.normal) {
        _stepCompletedNormal[6] = true; // 6단계 완료 (명령 처리)
        _checkNormalCollisionRecoveryCompletion();
      } else if (mode == ErrorRecoveryMode.emergency) {
        _stepCompletedEmergency[7] = true; // 8단계 완료 (명령 처리)
      }
    });
    if (mounted) {
      // SnackBar 제거 (하단 네비게이션 바 가림 방지)
    }
    // 에러 복구 절차 완료 후 초기화
    _resetRecoverySteps();
  }

  // 두 개의 버튼이 있는 단계 카드 (명령 재수행 / 다음 명령어 수행)
  Widget _buildDualButtonStepCard({
    required int stepNumber,
    required String title,
    required String description,
    required Color titleColor,
    required bool isCompleted,
    required bool isPreviousStepCompleted,
    required bool motionEndReceived,
    required bool hasWorkCommand, // 수행할 작업 명령어가 있는지 여부
    required bool hasNextQueueCommand, // 큐에 다음 명령어가 있는지 여부
    required VoidCallback onReexecutePressed,
    required VoidCallback onNextCommandPressed,
    required VoidCallback onSkipPressed, // 건너뛰기 콜백
    required VoidCallback onWaitCompletePressed, // 대기 완료 콜백
  }) {
    // 일반 충돌 활성화 플래그 사용

    // 박스 배경색 결정
    Color boxColor;
    Color borderColor;
    if (isCompleted) {
      boxColor = const Color(0xFFE8F5E9); // 완료: 연한 초록색 배경
      borderColor = const Color(0xFF4CAF50); // 완료: 초록색 테두리
    } else if (_isNormalCollisionActive && isPreviousStepCompleted) {
      boxColor = const Color(0xFFFFFFFF); // 활성화: 흰색 배경
      borderColor = const Color(0xFFFF9800); // 활성화: 주황색 테두리
    } else {
      boxColor = const Color(0xFFF5F5F5).withValues(alpha: 0.5); // 비활성화: 회색 배경
      borderColor = const Color(0xFFBDBDBD); // 비활성화: 회색 테두리
    }

    // 버튼 표시 로직:
    // 1. hasWorkCommand && !motionEndReceived → "명령 재수행" (motion_end 전 충돌)
    // 2. hasNextQueueCommand → "다음 명령어 실행" (큐에 명령어 있음)
    // 3. 그 외 → "다음 명령 대기" (작업 명령어 없음 또는 큐 비어있음)

    return Container(
      width: _cardWidth ?? 420 * widget.scale, // 동적 너비 사용
      height: 500 * widget.scale,
      padding: EdgeInsets.all(25 * widget.scale),
      decoration: BoxDecoration(
        color: boxColor,
        borderRadius: BorderRadius.circular(26 * widget.scale),
        border: Border.all(color: borderColor, width: isCompleted ? 4 : 2),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.max,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 단계 번호와 제목
          Row(
            children: [
              Container(
                width: 50 * widget.scale,
                height: 50 * widget.scale,
                decoration: BoxDecoration(
                  color: isCompleted
                      ? const Color(0xFF4CAF50) // 완료: 초록색
                      : (_isNormalCollisionActive && isPreviousStepCompleted
                            ? const Color(0xFFFF9800) // 활성화: 주황색
                            : const Color(0xFFBDBDBD)), // 비활성화: 회색
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: isCompleted
                      ? Icon(
                          Icons.check,
                          color: Colors.white,
                          size: 30 * widget.scale,
                        )
                      : Text(
                          '$stepNumber',
                          style: TextStyle(
                            fontSize: 30 * widget.scale,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                ),
              ),
              SizedBox(width: 12 * widget.scale),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 40 * widget.scale,
                    fontWeight: FontWeight.bold,
                    color: isCompleted
                        ? const Color(0xFF4CAF50) // 완료: 초록색
                        : (_isNormalCollisionActive && isPreviousStepCompleted
                              ? const Color(0xFFFF9800) // 활성화: 주황색
                              : const Color(0xFF9E9E9E)), // 비활성화: 회색
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: 15 * widget.scale),
          // 설명
          Text(
            description,
            style: TextStyle(
              fontSize: 32 * widget.scale,
              color: !_isNormalCollisionActive
                  ? const Color(0xFF9E9E9E) // 비충돌 시: 회색
                  : const Color(0xFF333333),
            ),
          ),
          SizedBox(height: 15 * widget.scale),
          const Spacer(),
          // 중단된 명령 정보 표시
          if (hasWorkCommand) ...[
            Container(
              width: double.infinity,
              padding: EdgeInsets.symmetric(
                horizontal: 12 * widget.scale,
                vertical: 8 * widget.scale,
              ),
              decoration: BoxDecoration(
                color: const Color(0xFFFFF7ED),
                borderRadius: BorderRadius.circular(10 * widget.scale),
                border: Border.all(
                  color: const Color(0xFFE65100).withValues(alpha: 0.3),
                ),
              ),
              child: Text(
                '중단된 명령: ${_tcpService.basketManipulationInfo ?? "알 수 없음"}',
                style: TextStyle(
                  fontSize: 26 * widget.scale,
                  fontWeight: FontWeight.w700,
                  color: const Color(0xFFE65100),
                ),
              ),
            ),
            SizedBox(height: 10 * widget.scale),
          ],
          // 버튼 영역 - 상황에 따라 1개 버튼 라벨 변경
          if (!isCompleted)
            Builder(
              builder: (context) {
                // 상황에 따라 버튼 라벨, 색상, 동작 결정
                final String buttonLabel;
                final Color buttonColor;
                final IconData buttonIcon;
                final VoidCallback? buttonAction;

                if (hasWorkCommand && !motionEndReceived) {
                  // MOTION_END 미수신 → 재수행 필요
                  buttonLabel = '중단된 명령 재수행';
                  buttonColor = const Color(0xFFFF5722);
                  buttonIcon = Icons.replay;
                  buttonAction = isPreviousStepCompleted
                      ? onReexecutePressed
                      : null;
                } else if (hasNextQueueCommand) {
                  // MOTION_END 수신 + 큐에 명령 있음 → 다음 명령 수행
                  buttonLabel = '다음 명령 수행';
                  buttonColor = const Color(0xFF22C55E);
                  buttonIcon = Icons.skip_next;
                  buttonAction = isPreviousStepCompleted
                      ? onNextCommandPressed
                      : null;
                } else {
                  // MOTION_END 수신 + 큐 비어있음 → 다음 명령 대기
                  buttonLabel = '다음 명령 대기';
                  buttonColor = const Color(0xFF3B82F6);
                  buttonIcon = Icons.pause_circle_outline;
                  buttonAction = isPreviousStepCompleted
                      ? onWaitCompletePressed
                      : null;
                }

                return SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: buttonAction,
                    icon: Icon(buttonIcon, size: 28 * widget.scale),
                    label: Text(
                      buttonLabel,
                      style: TextStyle(
                        fontSize: 32 * widget.scale,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: isPreviousStepCompleted
                          ? buttonColor
                          : const Color(0xFFBDBDBD),
                      foregroundColor: Colors.white,
                      disabledBackgroundColor: const Color(0xFFBDBDBD),
                      disabledForegroundColor: Colors.white70,
                      padding: EdgeInsets.symmetric(
                        vertical: 15 * widget.scale,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18 * widget.scale),
                      ),
                    ),
                  ),
                );
              },
            )
          else
            // 완료 표시
            Container(
              width: double.infinity,
              padding: EdgeInsets.all(15 * widget.scale),
              decoration: BoxDecoration(
                color: const Color(0xFF4CAF50),
                borderRadius: BorderRadius.circular(18 * widget.scale),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.check_circle,
                    color: Colors.white,
                    size: 28 * widget.scale,
                  ),
                  SizedBox(width: 8 * widget.scale),
                  Text(
                    '완료',
                    style: TextStyle(
                      fontSize: 32 * widget.scale,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  // 동작 미완료 → 재수행 카드
  Widget _buildCommandReexecuteCard({
    required int stepNumber,
    required String title,
    required String description,
    required Color titleColor,
    required bool isCompleted,
    required bool isPreviousStepCompleted,
    VoidCallback? onButtonPressed,
  }) {
    // 박스 배경색 결정
    Color boxColor;
    Color borderColor;
    if (isCompleted) {
      boxColor = const Color(0xFFE8F5E9); // 완료: 연한 초록색 배경
      borderColor = const Color(0xFF4CAF50); // 완료: 초록색 테두리
    } else if (_isNormalCollisionActive && isPreviousStepCompleted) {
      boxColor = const Color(0xFFFFFFFF); // 활성화: 흰색 배경
      borderColor = const Color(0xFFFF9800); // 활성화: 주황색 테두리
    } else {
      boxColor = const Color(0xFFF5F5F5).withValues(alpha: 0.5); // 비활성화: 회색 배경
      borderColor = const Color(0xFFBDBDBD); // 비활성화: 회색 테두리
    }

    return Container(
      width: _cardWidth ?? 420 * widget.scale, // 동적 너비 사용
      height: 500 * widget.scale,
      padding: EdgeInsets.all(25 * widget.scale),
      decoration: BoxDecoration(
        color: boxColor,
        borderRadius: BorderRadius.circular(26 * widget.scale),
        border: Border.all(color: borderColor, width: isCompleted ? 4 : 2),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.max,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 단계 번호와 제목
          Row(
            children: [
              Container(
                width: 50 * widget.scale,
                height: 50 * widget.scale,
                decoration: BoxDecoration(
                  color: isCompleted
                      ? const Color(0xFF4CAF50) // 완료: 초록색
                      : (_isNormalCollisionActive && isPreviousStepCompleted
                            ? const Color(0xFFFF9800) // 활성화: 주황색
                            : const Color(0xFFBDBDBD)), // 비활성화: 회색
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: isCompleted
                      ? Icon(
                          Icons.check,
                          color: Colors.white,
                          size: 30 * widget.scale,
                        )
                      : Text(
                          '$stepNumber',
                          style: TextStyle(
                            fontSize: 30 * widget.scale,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                ),
              ),
              SizedBox(width: 12 * widget.scale),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 40 * widget.scale,
                    fontWeight: FontWeight.bold,
                    color: isCompleted
                        ? const Color(0xFF4CAF50) // 완료: 초록색
                        : (_isNormalCollisionActive && isPreviousStepCompleted
                              ? const Color(0xFFFF9800) // 활성화: 주황색
                              : const Color(0xFF9E9E9E)), // 비활성화: 회색
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: 15 * widget.scale),
          // 설명
          Text(
            description,
            style: TextStyle(
              fontSize: 32 * widget.scale,
              color: !_isNormalCollisionActive
                  ? const Color(0xFF9E9E9E) // 비충돌 시: 회색
                  : const Color(0xFF333333),
            ),
          ),
          const Spacer(),
          // 버튼
          if (!isCompleted)
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed:
                    (isCompleted ||
                        !isPreviousStepCompleted ||
                        onButtonPressed == null)
                    ? null
                    : onButtonPressed,
                style: ElevatedButton.styleFrom(
                  backgroundColor: isCompleted
                      ? const Color(0xFF4CAF50) // 완료: 초록색
                      : (isPreviousStepCompleted && onButtonPressed != null
                            ? const Color(0xFFFF9800) // 활성화: 주황색
                            : const Color(0xFFBDBDBD)), // 비활성화: 회색
                  disabledBackgroundColor: const Color(0xFFBDBDBD),
                  padding: EdgeInsets.symmetric(vertical: 15 * widget.scale),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18 * widget.scale),
                  ),
                ),
                child: Text(
                  '명령 재수행',
                  style: TextStyle(
                    fontSize: 32 * widget.scale,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
              ),
            )
          else
            // 완료 표시
            Container(
              width: double.infinity,
              padding: EdgeInsets.all(15 * widget.scale),
              decoration: BoxDecoration(
                color: const Color(0xFF4CAF50),
                borderRadius: BorderRadius.circular(18 * widget.scale),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.check_circle,
                    color: Colors.white,
                    size: 28 * widget.scale,
                  ),
                  SizedBox(width: 8 * widget.scale),
                  Text(
                    '완료됨',
                    style: TextStyle(
                      fontSize: 32 * widget.scale,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  // 동작 완료 → 다음 명령 수행 카드
  Widget _buildCommandNextCard({
    required int stepNumber,
    required String title,
    required String description,
    required Color titleColor,
    required bool isCompleted,
    required bool isPreviousStepCompleted,
    required bool hasNextQueueCommand,
    required VoidCallback onNextCommandPressed,
    required VoidCallback onWaitCompletePressed,
  }) {
    // hasNextQueueCommand에 따라 제목과 설명 동적 변경
    final displayTitle = hasNextQueueCommand ? title : '명령 대기';
    final displayDescription = hasNextQueueCommand ? description : '다음 명령 대기';

    // 박스 배경색 결정
    Color boxColor;
    Color borderColor;
    if (isCompleted) {
      boxColor = const Color(0xFFE8F5E9); // 완료: 연한 초록색 배경
      borderColor = const Color(0xFF4CAF50); // 완료: 초록색 테두리
    } else if (_isNormalCollisionActive && isPreviousStepCompleted) {
      boxColor = const Color(0xFFFFFFFF); // 활성화: 흰색 배경
      borderColor = const Color(0xFFFF9800); // 활성화: 주황색 테두리
    } else {
      boxColor = const Color(0xFFF5F5F5).withValues(alpha: 0.5); // 비활성화: 회색 배경
      borderColor = const Color(0xFFBDBDBD); // 비활성화: 회색 테두리
    }

    return Container(
      width: _cardWidth ?? 420 * widget.scale, // 동적 너비 사용
      height: 500 * widget.scale,
      padding: EdgeInsets.all(25 * widget.scale),
      decoration: BoxDecoration(
        color: boxColor,
        borderRadius: BorderRadius.circular(26 * widget.scale),
        border: Border.all(color: borderColor, width: isCompleted ? 4 : 2),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.max,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 단계 번호와 제목
          Row(
            children: [
              Container(
                width: 50 * widget.scale,
                height: 50 * widget.scale,
                decoration: BoxDecoration(
                  color: isCompleted
                      ? const Color(0xFF4CAF50) // 완료: 초록색
                      : (_isNormalCollisionActive && isPreviousStepCompleted
                            ? const Color(0xFFFF9800) // 활성화: 주황색
                            : const Color(0xFFBDBDBD)), // 비활성화: 회색
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: isCompleted
                      ? Icon(
                          Icons.check,
                          color: Colors.white,
                          size: 30 * widget.scale,
                        )
                      : Text(
                          '$stepNumber',
                          style: TextStyle(
                            fontSize: 30 * widget.scale,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                ),
              ),
              SizedBox(width: 12 * widget.scale),
              Expanded(
                child: Text(
                  displayTitle,
                  style: TextStyle(
                    fontSize: 40 * widget.scale,
                    fontWeight: FontWeight.bold,
                    color: isCompleted
                        ? const Color(0xFF4CAF50) // 완료: 초록색
                        : (_isNormalCollisionActive && isPreviousStepCompleted
                              ? const Color(0xFFFF9800) // 활성화: 주황색
                              : const Color(0xFF9E9E9E)), // 비활성화: 회색
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: 15 * widget.scale),
          // 설명
          Text(
            displayDescription,
            style: TextStyle(
              fontSize: 32 * widget.scale,
              color: !_isNormalCollisionActive
                  ? const Color(0xFF9E9E9E) // 비충돌 시: 회색
                  : const Color(0xFF333333),
            ),
          ),
          const Spacer(),
          // 버튼
          if (!isCompleted)
            hasNextQueueCommand
                // 큐에 다음 명령어 있음: 다음 명령어 실행 버튼
                ? SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: (isCompleted || !isPreviousStepCompleted)
                          ? null
                          : onNextCommandPressed,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: isPreviousStepCompleted
                            ? const Color(0xFF4CAF50) // 활성화: 초록색
                            : const Color(0xFFBDBDBD), // 비활성화: 회색
                        disabledBackgroundColor: const Color(0xFFBDBDBD),
                        padding: EdgeInsets.symmetric(
                          vertical: 15 * widget.scale,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            18 * widget.scale,
                          ),
                        ),
                      ),
                      child: Text(
                        '다음 명령어 실행',
                        style: TextStyle(
                          fontSize: 32 * widget.scale,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  )
                // 그 외 (큐 비어있음): 다음 명령 대기 버튼
                : SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: (isCompleted || !isPreviousStepCompleted)
                          ? null
                          : onWaitCompletePressed,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: isPreviousStepCompleted
                            ? const Color(0xFFFF9800) // 활성화: 주황색
                            : const Color(0xFFBDBDBD), // 비활성화: 회색
                        disabledBackgroundColor: const Color(0xFFBDBDBD),
                        padding: EdgeInsets.symmetric(
                          vertical: 15 * widget.scale,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            18 * widget.scale,
                          ),
                        ),
                      ),
                      child: Text(
                        '다음 명령 대기',
                        style: TextStyle(
                          fontSize: 32 * widget.scale,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  )
          else
            // 완료 표시
            Container(
              width: double.infinity,
              padding: EdgeInsets.all(15 * widget.scale),
              decoration: BoxDecoration(
                color: const Color(0xFF4CAF50),
                borderRadius: BorderRadius.circular(18 * widget.scale),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.check_circle,
                    color: Colors.white,
                    size: 28 * widget.scale,
                  ),
                  SizedBox(width: 8 * widget.scale),
                  Text(
                    '완료됨',
                    style: TextStyle(
                      fontSize: 32 * widget.scale,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 화면 크기 가져오기
    final mediaQuery = MediaQuery.of(context);
    final screenWidth = mediaQuery.size.width;
    final screenHeight = mediaQuery.size.height;

    // 가로 모드 강제: 세로가 더 길면 가로/세로를 교체
    final isPortrait = screenHeight > screenWidth;
    final effectiveWidth = isPortrait ? screenHeight : screenWidth;

    // 카드 너비 계산: 화면 너비에 맞게 동적으로 조정
    // 화면 패딩: 30 * scale * 2, 내부 패딩: 20 * scale * 2
    final availableWidth =
        effectiveWidth - (30 * widget.scale * 2) - (20 * widget.scale * 2);

    // 일반충돌 카드 너비: 390으로 줄임
    final normalCardWidth = 390 * widget.scale;
    _cardWidth = normalCardWidth;

    // 비상정지 카드 너비: 0.135로 조정 (짤리지 않게)
    final emergencyCardWidth = (availableWidth * 0.135).clamp(
      320 * widget.scale,
      380 * widget.scale,
    );
    _emergencyCardWidth = emergencyCardWidth;

    return Container(
      color: const Color(0xFFF5F5F5),
      padding: EdgeInsets.all(30 * widget.scale),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 일반 충돌 박스 (비상정지 상태가 아닐 때만 활성화)
          Expanded(
            flex: 1,
            child: Container(
              decoration: BoxDecoration(
                color: (_isCollisionDetected && !_isEmergencyStopDetected)
                    ? const Color(0xFFFFF8E1) // 충돌 시: 노란색 배경 (활성화)
                    : const Color(
                        0xFFF5F5F5,
                      ).withValues(alpha: 0.5), // 비충돌 시: 회색 배경 (비활성화)
                borderRadius: BorderRadius.circular(20 * widget.scale),
                border: Border.all(
                  color: (_isCollisionDetected && !_isEmergencyStopDetected)
                      ? const Color(0xFFFFC107) // 충돌 시: 진한 노란색 테두리
                      : const Color(0xFFBDBDBD), // 비충돌 시: 회색 테두리
                  width: (_isCollisionDetected && !_isEmergencyStopDetected)
                      ? 4 * widget.scale
                      : 2 * widget.scale,
                ),
              ),
              padding: EdgeInsets.all(20 * widget.scale),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 일반 충돌 제목
                  Row(
                    children: [
                      Container(
                        padding: EdgeInsets.symmetric(
                          horizontal: 15 * widget.scale,
                          vertical: 8 * widget.scale,
                        ),
                        decoration: BoxDecoration(
                          color:
                              (_isCollisionDetected &&
                                  !_isEmergencyStopDetected)
                              ? const Color(0xFFFFC107) // 충돌 시: 진한 노란색
                              : const Color(0xFFBDBDBD), // 비충돌 시: 회색
                          borderRadius: BorderRadius.circular(
                            10 * widget.scale,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '일반 충돌',
                              style: TextStyle(
                                fontSize: 32 * widget.scale,
                                fontWeight: FontWeight.bold,
                                color:
                                    (_isCollisionDetected &&
                                        !_isEmergencyStopDetected)
                                    ? const Color(
                                        0xFF333333,
                                      ) // 충돌 시: 검은색 (가독성 향상)
                                    : Colors.white, // 비충돌 시: 흰색
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: 15 * widget.scale),
                  // 단계별 카드 (가로 스크롤)
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center, // 가운데 정렬
                        crossAxisAlignment:
                            CrossAxisAlignment.center, // 세로 중앙 정렬
                        children: _buildNormalCollisionSteps(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          SizedBox(height: 20 * widget.scale),
          // 비상정지 해제 섹션
          Expanded(
            flex: 1,
            child: Container(
              decoration: BoxDecoration(
                color: _isEmergencyStopDetected
                    ? const Color(0xFFFFEBEE) // 비상정지 시: 연한 빨간색 배경 (활성화)
                    : const Color(
                        0xFFF5F5F5,
                      ).withValues(alpha: 0.5), // 비활성화: 회색 배경
                borderRadius: BorderRadius.circular(20 * widget.scale),
                border: Border.all(
                  color: _isEmergencyStopDetected
                      ? const Color(0xFFF44336) // 비상정지 시: 빨간색 테두리
                      : const Color(0xFFBDBDBD), // 비활성화: 회색 테두리
                  width: _isEmergencyStopDetected
                      ? 4 * widget.scale
                      : 2 * widget.scale,
                ),
              ),
              padding: EdgeInsets.all(20 * widget.scale),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 비상 정지 및 에러 상태 제목
                  Row(
                    children: [
                      Container(
                        padding: EdgeInsets.symmetric(
                          horizontal: 15 * widget.scale,
                          vertical: 8 * widget.scale,
                        ),
                        decoration: BoxDecoration(
                          color: _isEmergencyStopDetected
                              ? const Color(0xFFF44336) // 비상정지 시: 빨간색
                              : const Color(0xFFBDBDBD), // 비활성화: 회색
                          borderRadius: BorderRadius.circular(
                            10 * widget.scale,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '비상 정지 및 에러 상태',
                              style: TextStyle(
                                fontSize: 32 * widget.scale,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: 15 * widget.scale),
                  // 비상정지 해제 절차 카드
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: _buildEmergencyReleaseSteps(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // 가로로 긴 화살표 위젯 (단계 간 연결)
  Widget _buildArrow({bool isCompleted = false}) {
    // 일반 충돌 활성화 플래그 사용
    final arrowColor = !_isNormalCollisionActive
        ? const Color(0xFFBDBDBD) // 비활성화: 회색
        : (isCompleted
              ? const Color(0xFF4CAF50)
              : const Color(0xFFFFC107)); // 완료: 초록, 미완료: 진한 노란색

    return Align(
      alignment: Alignment.center,
      child: SizedBox(
        width: 120 * widget.scale, // 가로로 길게
        height: 60 * widget.scale,
        child: CustomPaint(
          painter: _ArrowPainter(
            color: arrowColor,
            strokeWidth: 4 * widget.scale,
          ),
          size: Size(120 * widget.scale, 60 * widget.scale),
        ),
      ),
    );
  }

  List<Widget> _buildNormalCollisionSteps() {
    final step1Complete = _stepCompletedNormal[0] && _stepCompletedNormal[1];
    final step2Complete = _stepCompletedNormal[2];
    final step3Complete = _stepCompletedNormal[3]; // 바스켓 위치 확인
    final step4Complete = _stepCompletedNormal[4]; // 기본위치 이동
    final step5Complete = _stepCompletedNormal[5]; // 스크립트 실행
    final step6Complete = _stepCompletedNormal[6]; // 명령 처리

    final basketInfo = _tcpService.basketManipulationInfo;
    final basketDesc = basketInfo != null
        ? '바스켓이 제자리에 있는지 확인해 주세요.\n($basketInfo)'
        : '바스켓이 제자리에 있는지 확인해 주세요.';

    return [
      // 1단계: 알람 클리어 & 로봇 활성화 (통합)
      _buildStepCard(
        stepNumber: 1,
        title: '초기화',
        description: '통신 연결 → 경보 해제 → 로봇 활성화',
        titleColor: const Color(0xFF2196F3), // 파란색
        isManual: false,
        isCompleted: step1Complete,
        isPreviousStepCompleted: true, // 1단계는 이전 단계 없음
        onButtonPressed: _isNormalCollisionActive
            ? () => _handleAlarmClearAndEnableRobot(ErrorRecoveryMode.normal)
            : null, // 충돌이 아닐 때는 비활성화
      ),
      SizedBox(width: 10 * widget.scale),
      _buildArrow(isCompleted: step1Complete),
      SizedBox(width: 10 * widget.scale),
      // 2단계: 그리퍼 OPEN
      _buildStepCard(
        stepNumber: 2,
        title: '그리퍼 열기',
        description: '그리퍼 열기 명령을 전송하고 5초간 대기합니다.',
        titleColor: const Color(0xFF2196F3), // 파란색
        isManual: false,
        isCompleted: step2Complete,
        isPreviousStepCompleted: step1Complete,
        onButtonPressed: _isNormalCollisionActive
            ? () => _handleGripperOpen(ErrorRecoveryMode.normal)
            : null, // 충돌이 아닐 때는 비활성화
        isLoading: _isWaitingForGripperNormal,
        progressAnimation: _isWaitingForGripperNormal
            ? _gripperProgressAnimation
            : null,
      ),
      SizedBox(width: 10 * widget.scale),
      _buildArrow(isCompleted: step2Complete),
      SizedBox(width: 10 * widget.scale),
      // 3단계: 바스켓 위치 확인
      _buildStepCard(
        stepNumber: 3,
        title: '바스켓 확인',
        description: basketDesc,
        titleColor: const Color(0xFFFF9800), // 주황색
        isManual: true,
        isCompleted: step3Complete,
        isPreviousStepCompleted: step2Complete,
        onButtonPressed: () => _completeStep(3, ErrorRecoveryMode.normal),
      ),
      SizedBox(width: 10 * widget.scale),
      _buildArrow(isCompleted: step3Complete),
      SizedBox(width: 10 * widget.scale),
      // 4단계: HOME 위치 이동
      _buildStepCard(
        stepNumber: 4,
        title: '기본위치 이동',
        description: '수동으로 로봇을 초기 위치로 이동해 주세요.',
        titleColor: const Color(0xFFF44336), // 빨간색
        isManual: true,
        isCompleted: step4Complete,
        isPreviousStepCompleted: step3Complete,
        onButtonPressed: () => _completeStep(4, ErrorRecoveryMode.normal),
      ),
      SizedBox(width: 10 * widget.scale),
      _buildArrow(isCompleted: step4Complete),
      SizedBox(width: 10 * widget.scale),
      // 5단계: 스크립트 실행
      _buildStepCard(
        stepNumber: 5,
        title: '스크립트 실행',
        description: '스크립트 시작',
        titleColor: const Color(0xFF2196F3), // 파란색
        isManual: false,
        isCompleted: step5Complete,
        isPreviousStepCompleted: step4Complete,
        onButtonPressed: () => _handleRunScript(ErrorRecoveryMode.normal),
      ),
      SizedBox(width: 10 * widget.scale),
      _buildArrow(isCompleted: step5Complete),
      SizedBox(width: 10 * widget.scale),
      // 6단계: 명령 처리 (두 개의 카드로 분리)
      // motion_end 미수신일 때: 동작 미완료 → 재수행 카드
      if (_isNormalCollisionActive &&
          step5Complete &&
          !step6Complete &&
          _tcpService.getLastWorkCommand() != null &&
          _tcpService.getLastWorkCommand()!.isNotEmpty &&
          !_tcpService.lastCommandMotionEndReceived) ...[
        _buildCommandReexecuteCard(
          stepNumber: 6,
          title: '동작 미완료',
          description: _tcpService.basketManipulationInfo != null
              ? '중단된 명령:\n${_tcpService.basketManipulationInfo}'
              : '동작 재수행',
          titleColor: const Color(0xFFFF9800), // 주황색
          isCompleted: step6Complete,
          isPreviousStepCompleted: step5Complete,
          onButtonPressed: () =>
              _handleReexecuteCommand(ErrorRecoveryMode.normal),
        ),
      ]
      // motion_end 수신일 때: 동작 완료 → 다음 명령 수행 카드
      else if (_isNormalCollisionActive &&
          step5Complete &&
          !step6Complete &&
          _tcpService.lastCommandMotionEndReceived) ...[
        _buildCommandNextCard(
          stepNumber: 6,
          title: '동작 완료',
          description: _tcpService.nextQueueCommandInfo != null
              ? '다음 명령: ${_tcpService.nextQueueCommandInfo}'
              : '대기 중인 명령 없음',
          titleColor: const Color(0xFF4CAF50), // 초록색
          isCompleted: step6Complete,
          isPreviousStepCompleted: step5Complete,
          hasNextQueueCommand: _tcpService.queueLength > 0,
          onNextCommandPressed: () =>
              _handleNextCommand(ErrorRecoveryMode.normal),
          onWaitCompletePressed: () =>
              _handleWaitComplete(ErrorRecoveryMode.normal),
        ),
      ]
      // 비활성화일 때: 기존 카드 유지
      else
        _buildDualButtonStepCard(
          stepNumber: 6,
          title: '명령 처리',
          description: '이전 명령 상태에 따라 재수행하거나 다음 명령을 실행합니다.',
          titleColor: const Color(0xFF4CAF50), // 초록색
          isCompleted: step6Complete,
          isPreviousStepCompleted: step5Complete,
          motionEndReceived: _tcpService.lastCommandMotionEndReceived,
          hasWorkCommand:
              _tcpService.getLastWorkCommand() != null &&
              _tcpService.getLastWorkCommand()!.isNotEmpty,
          hasNextQueueCommand: _tcpService.queueLength > 0,
          onReexecutePressed: () =>
              _handleReexecuteCommand(ErrorRecoveryMode.normal),
          onNextCommandPressed: () =>
              _handleNextCommand(ErrorRecoveryMode.normal),
          onSkipPressed: () => _handleSkipStep(ErrorRecoveryMode.normal),
          onWaitCompletePressed: () =>
              _handleWaitComplete(ErrorRecoveryMode.normal),
        ),
    ];
  }

  // 비상정지 해제 에러복구 절차 (8단계)
  List<Widget> _buildEmergencyReleaseSteps() {
    final step1Complete = _stepCompletedEmergency[0]; // 비상정지 해제
    final step2Complete = _stepCompletedEmergency[1]; // 알람 클리어 & 로봇 활성화
    final step3Complete = _stepCompletedEmergency[2]; // 스크립트 정지
    final step4Complete = _stepCompletedEmergency[3]; // 그리퍼 OPEN
    final step5Complete = _stepCompletedEmergency[4]; // 바스켓 위치 확인
    final step6Complete = _stepCompletedEmergency[5]; // HOME 위치 이동
    final step7Complete = _stepCompletedEmergency[6]; // 스크립트 실행
    final step8Complete = _stepCompletedEmergency[7]; // 명령 처리

    final basketInfo = _tcpService.basketManipulationInfo;
    final basketDesc = basketInfo != null
        ? '바스켓이 제자리에 있는지 확인해 주세요.\n($basketInfo)'
        : '바스켓이 제자리에 있는지 확인해 주세요.';

    return [
      // 1단계: 비상정지 해제 (EmergencyStop(0) 명령)
      _buildEmergencyReleaseButtonCard(
        stepNumber: 1,
        title: '비상정지 해제',
        description: '비상정지 해제',
        titleColor: const Color(0xFF2196F3), // 파란색 (자동)
        isCompleted: step1Complete,
        isPreviousStepCompleted: true, // 1단계는 이전 단계 없음
        onButtonPressed: _isEmergencyStopDetected
            ? () => _handleEmergencyRelease()
            : null,
      ),
      SizedBox(width: 5 * widget.scale),
      _buildArrowForEmergency(isCompleted: step1Complete),
      SizedBox(width: 5 * widget.scale),
      // 2단계: 알람 클리어 & 로봇 활성화
      _buildEmergencyStepCard(
        stepNumber: 2,
        title: '초기화',
        description: '통신 연결 → 경보 해제 → 로봇 활성화',
        titleColor: const Color(0xFF2196F3), // 파란색
        isManual: false,
        isCompleted: step2Complete,
        isPreviousStepCompleted: step1Complete,
        onButtonPressed: step1Complete
            ? () => _handleEmergencyAlarmClearAndEnableRobot()
            : null,
      ),
      SizedBox(width: 5 * widget.scale),
      _buildArrowForEmergency(isCompleted: step2Complete),
      SizedBox(width: 5 * widget.scale),
      // 3단계: 스크립트 정지
      _buildEmergencyStepCard(
        stepNumber: 3,
        title: '스크립트 정지',
        description: '스크립트 정지 명령을 전송합니다.',
        titleColor: const Color(0xFF2196F3), // 파란색
        isManual: false,
        isCompleted: step3Complete,
        isPreviousStepCompleted: step2Complete,
        onButtonPressed: step2Complete
            ? () => _handleStopScript(ErrorRecoveryMode.emergency)
            : null,
      ),
      SizedBox(width: 5 * widget.scale),
      _buildArrowForEmergency(isCompleted: step3Complete),
      SizedBox(width: 5 * widget.scale),
      // 4단계: 그리퍼 OPEN
      _buildEmergencyStepCard(
        stepNumber: 4,
        title: '그리퍼 열기',
        description: '그리퍼 열기 명령을 전송하고 5초간 대기합니다.',
        titleColor: const Color(0xFF2196F3), // 파란색
        isManual: false,
        isCompleted: step4Complete,
        isPreviousStepCompleted: step3Complete,
        onButtonPressed: step3Complete
            ? () => _handleGripperOpen(ErrorRecoveryMode.emergency)
            : null,
        isLoading: _isWaitingForGripperEmergency,
        progressAnimation: _isWaitingForGripperEmergency
            ? _gripperProgressAnimation
            : null,
      ),
      SizedBox(width: 5 * widget.scale),
      _buildArrowForEmergency(isCompleted: step4Complete),
      SizedBox(width: 5 * widget.scale),
      // 5단계: 바스켓 위치 확인 (수동)
      _buildStepCardForEmergency(
        stepNumber: 5,
        title: '바스켓 확인',
        description: basketDesc,
        titleColor: const Color(0xFFFF9800), // 주황색
        isManual: true,
        isCompleted: step5Complete,
        isPreviousStepCompleted: step4Complete,
        onButtonPressed: step4Complete
            ? () => _completeStep(4, ErrorRecoveryMode.emergency)
            : null,
      ),
      SizedBox(width: 5 * widget.scale),
      _buildArrowForEmergency(isCompleted: step5Complete),
      SizedBox(width: 5 * widget.scale),
      // 6단계: HOME 위치 이동 (수동)
      _buildStepCardForEmergency(
        stepNumber: 6,
        title: '기본위치 이동',
        description: '수동으로 로봇을 초기 위치로 이동해 주세요.',
        titleColor: const Color(0xFFF44336), // 빨간색
        isManual: true,
        isCompleted: step6Complete,
        isPreviousStepCompleted: step5Complete,
        onButtonPressed: step5Complete
            ? () => _completeStep(5, ErrorRecoveryMode.emergency)
            : null,
      ),
      SizedBox(width: 5 * widget.scale),
      _buildArrowForEmergency(isCompleted: step6Complete),
      SizedBox(width: 5 * widget.scale),
      // 7단계: 스크립트 실행
      _buildEmergencyStepCard(
        stepNumber: 7,
        title: '스크립트 실행',
        description: '스크립트 시작',
        titleColor: const Color(0xFF2196F3), // 파란색
        isManual: false,
        isCompleted: step7Complete,
        isPreviousStepCompleted: step6Complete,
        onButtonPressed: step6Complete
            ? () => _handleRunScript(ErrorRecoveryMode.emergency)
            : null,
      ),
      SizedBox(width: 5 * widget.scale),
      _buildArrowForEmergency(isCompleted: step7Complete),
      SizedBox(width: 5 * widget.scale),
      // 8단계: 명령 처리 (두 개의 카드로 분리)
      // motion_end 미수신일 때: 동작 미완료 → 재수행 카드
      if (_isEmergencyStopDetected &&
          step7Complete &&
          !step8Complete &&
          _tcpService.getLastWorkCommand() != null &&
          _tcpService.getLastWorkCommand()!.isNotEmpty &&
          !_tcpService.lastCommandMotionEndReceived) ...[
        _buildCommandReexecuteCardForEmergency(
          stepNumber: 8,
          title: '동작 미완료',
          description: _tcpService.basketManipulationInfo != null
              ? '중단된 명령:\n${_tcpService.basketManipulationInfo}'
              : '재수행',
          titleColor: const Color(0xFFFF9800), // 주황색
          isCompleted: step8Complete,
          isPreviousStepCompleted: step7Complete,
          onButtonPressed: () =>
              _handleReexecuteCommand(ErrorRecoveryMode.emergency),
        ),
      ]
      // motion_end 수신일 때: 동작 완료 → 다음 명령 수행 카드
      else if (_isEmergencyStopDetected &&
          step7Complete &&
          !step8Complete &&
          _tcpService.lastCommandMotionEndReceived) ...[
        _buildCommandNextCardForEmergency(
          stepNumber: 8,
          title: '동작 완료',
          description: _tcpService.nextQueueCommandInfo != null
              ? '다음 명령:\n${_tcpService.nextQueueCommandInfo}'
              : '대기 중인 명령 없음',
          titleColor: const Color(0xFF4CAF50), // 초록색
          isCompleted: step8Complete,
          isPreviousStepCompleted: step7Complete,
          hasNextQueueCommand: _tcpService.queueLength > 0,
          onNextCommandPressed: () =>
              _handleNextCommand(ErrorRecoveryMode.emergency),
          onWaitCompletePressed: () =>
              _handleWaitComplete(ErrorRecoveryMode.emergency),
        ),
      ]
      // 비활성화일 때: 상황에 따라 다른 카드 표시
      else ...[
        // 작업 명령어가 없고 큐에도 명령어가 없으면: 명령 대기 카드
        if (_isEmergencyStopDetected &&
            (_tcpService.getLastWorkCommand() == null ||
                _tcpService.getLastWorkCommand()!.isEmpty) &&
            _tcpService.queueLength == 0)
          _buildCommandNextCardForEmergency(
            stepNumber: 8,
            title: '명령 대기',
            description: '다음 명령 대기',
            titleColor: const Color(0xFF2196F3), // 파란색
            isCompleted: step8Complete,
            isPreviousStepCompleted: step7Complete,
            hasNextQueueCommand: false,
            onNextCommandPressed: () =>
                _handleNextCommand(ErrorRecoveryMode.emergency),
            onWaitCompletePressed: () =>
                _handleWaitComplete(ErrorRecoveryMode.emergency),
          )
        // 그 외: 기존 카드 유지
        else
          _buildDualButtonStepCardForEmergency(
            stepNumber: 8,
            title: '명령 처리',
            description: '이전 명령 상태에 따라 재수행하거나 다음 명령을 실행합니다.',
            titleColor: const Color(0xFF4CAF50), // 초록색
            isCompleted: step8Complete,
            isPreviousStepCompleted: step7Complete,
            motionEndReceived: _tcpService.lastCommandMotionEndReceived,
            hasWorkCommand:
                _tcpService.getLastWorkCommand() != null &&
                _tcpService.getLastWorkCommand()!.isNotEmpty,
            hasNextQueueCommand: _tcpService.queueLength > 0,
            onReexecutePressed: () =>
                _handleReexecuteCommand(ErrorRecoveryMode.emergency),
            onNextCommandPressed: () =>
                _handleNextCommand(ErrorRecoveryMode.emergency),
            onSkipPressed: () => _handleSkipStep(ErrorRecoveryMode.emergency),
            onWaitCompletePressed: () =>
                _handleWaitComplete(ErrorRecoveryMode.emergency),
          ),
      ],
    ];
  }

  // 비상정지 해제 버튼 카드 (1단계 전용)
  Widget _buildEmergencyReleaseButtonCard({
    required int stepNumber,
    required String title,
    required String description,
    required Color titleColor,
    required bool isCompleted,
    required bool isPreviousStepCompleted,
    VoidCallback? onButtonPressed,
  }) {
    // 박스 배경색 결정
    Color boxColor;
    Color borderColor;
    if (isCompleted) {
      boxColor = const Color(0xFFE8F5E9); // 완료: 연한 초록색 배경
      borderColor = const Color(0xFF4CAF50); // 완료: 초록색 테두리
    } else if (_isEmergencyStopDetected && isPreviousStepCompleted) {
      boxColor = const Color(0xFFFFFFFF); // 활성화: 흰색 배경
      borderColor = const Color(0xFFFF9800); // 활성화: 주황색 테두리
    } else {
      boxColor = const Color(0xFFF5F5F5).withValues(alpha: 0.5); // 비활성화: 회색 배경
      borderColor = const Color(0xFFBDBDBD); // 비활성화: 회색 테두리
    }

    return Container(
      width: _emergencyCardWidth ?? 360 * widget.scale, // 비상정지 카드 너비 사용
      height: 500 * widget.scale,
      padding: EdgeInsets.all(25 * widget.scale),
      decoration: BoxDecoration(
        color: boxColor,
        borderRadius: BorderRadius.circular(26 * widget.scale),
        border: Border.all(color: borderColor, width: isCompleted ? 4 : 2),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.max,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 단계 번호와 제목
          Row(
            children: [
              Container(
                width: 50 * widget.scale,
                height: 50 * widget.scale,
                decoration: BoxDecoration(
                  color: isCompleted
                      ? const Color(0xFF4CAF50)
                      : (_isEmergencyStopDetected && isPreviousStepCompleted
                            ? const Color(0xFFFF9800) // 활성화: 주황색
                            : const Color(0xFFBDBDBD)),
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: isCompleted
                      ? Icon(
                          Icons.check,
                          color: Colors.white,
                          size: 30 * widget.scale,
                        )
                      : Text(
                          '$stepNumber',
                          style: TextStyle(
                            fontSize: 30 * widget.scale,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                ),
              ),
              SizedBox(width: 12 * widget.scale),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 40 * widget.scale,
                    fontWeight: FontWeight.bold,
                    color: isCompleted
                        ? const Color(0xFF4CAF50)
                        : (_isEmergencyStopDetected && isPreviousStepCompleted
                              ? const Color(0xFFFF9800) // 활성화: 주황색
                              : const Color(0xFF9E9E9E)),
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: 15 * widget.scale),
          // 설명
          Text(
            description,
            style: TextStyle(
              fontSize: 32 * widget.scale,
              color: !_isEmergencyStopDetected
                  ? const Color(0xFF9E9E9E)
                  : const Color(0xFF333333),
            ),
          ),
          const Spacer(),
          // 버튼
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed:
                  (isCompleted ||
                      !isPreviousStepCompleted ||
                      onButtonPressed == null)
                  ? null
                  : onButtonPressed,
              style: ElevatedButton.styleFrom(
                backgroundColor: isCompleted
                    ? const Color(0xFF4CAF50)
                    : (isPreviousStepCompleted && onButtonPressed != null
                          ? const Color(0xFFFF9800) // 활성화: 주황색
                          : const Color(0xFFBDBDBD)),
                disabledBackgroundColor: isCompleted
                    ? const Color(0xFF4CAF50)
                    : const Color(0xFFBDBDBD),
                padding: EdgeInsets.symmetric(vertical: 15 * widget.scale),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18 * widget.scale),
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (isCompleted) ...[
                    Icon(
                      Icons.check_circle,
                      color: Colors.white,
                      size: 28 * widget.scale,
                    ),
                    SizedBox(width: 8 * widget.scale),
                  ],
                  Text(
                    isCompleted ? '완료됨' : '실행',
                    style: TextStyle(
                      fontSize: 32 * widget.scale,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // 비상정지 해제용 스텝 카드 (자동 작업용 - 크기 축소)
  Widget _buildEmergencyStepCard({
    required int stepNumber,
    required String title,
    required String description,
    required Color titleColor,
    required bool isManual,
    required bool isCompleted,
    required bool isPreviousStepCompleted,
    VoidCallback? onButtonPressed,
    bool isLoading = false,
    Animation<double>? progressAnimation,
  }) {
    // 박스 배경색 결정
    Color boxColor;
    Color borderColor;
    if (isCompleted) {
      boxColor = const Color(0xFFE8F5E9);
      borderColor = const Color(0xFF4CAF50);
    } else if (_isEmergencyStopDetected && isPreviousStepCompleted) {
      boxColor = const Color(0xFFFFFFFF);
      borderColor = const Color(0xFFFF9800); // 활성화: 주황색
    } else {
      boxColor = const Color(0xFFF5F5F5).withValues(alpha: 0.5);
      borderColor = const Color(0xFFBDBDBD);
    }

    return Container(
      width: _emergencyCardWidth ?? 360 * widget.scale, // 비상정지 카드 너비 사용
      height: 500 * widget.scale,
      padding: EdgeInsets.all(20 * widget.scale),
      decoration: BoxDecoration(
        color: boxColor,
        borderRadius: BorderRadius.circular(22 * widget.scale),
        border: Border.all(color: borderColor, width: isCompleted ? 4 : 2),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.max,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 단계 번호와 제목
          Row(
            children: [
              Container(
                width: 45 * widget.scale,
                height: 45 * widget.scale,
                decoration: BoxDecoration(
                  color: isCompleted
                      ? const Color(0xFF4CAF50)
                      : (_isEmergencyStopDetected && isPreviousStepCompleted
                            ? const Color(0xFFFF9800) // 활성화: 주황색
                            : const Color(0xFFBDBDBD)),
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: isCompleted
                      ? Icon(
                          Icons.check,
                          color: Colors.white,
                          size: 26 * widget.scale,
                        )
                      : Text(
                          '$stepNumber',
                          style: TextStyle(
                            fontSize: 26 * widget.scale,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                ),
              ),
              SizedBox(width: 10 * widget.scale),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 40 * widget.scale,
                    fontWeight: FontWeight.bold,
                    color: isCompleted
                        ? const Color(0xFF4CAF50)
                        : (_isEmergencyStopDetected && isPreviousStepCompleted
                              ? const Color(0xFFFF9800) // 활성화: 주황색
                              : const Color(0xFF9E9E9E)),
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: 12 * widget.scale),
          // 설명
          Text(
            description,
            style: TextStyle(
              fontSize: 32 * widget.scale,
              color: !_isEmergencyStopDetected
                  ? const Color(0xFF9E9E9E)
                  : const Color(0xFF333333),
            ),
          ),
          const Spacer(),
          // 버튼
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed:
                  (isCompleted ||
                      isLoading ||
                      !isPreviousStepCompleted ||
                      onButtonPressed == null)
                  ? null
                  : onButtonPressed,
              style: ElevatedButton.styleFrom(
                backgroundColor: isCompleted
                    ? const Color(0xFF4CAF50)
                    : (isPreviousStepCompleted && onButtonPressed != null
                          ? const Color(0xFFFF9800) // 활성화: 주황색
                          : const Color(0xFFBDBDBD)),
                disabledBackgroundColor: isCompleted
                    ? const Color(0xFF4CAF50)
                    : const Color(0xFFBDBDBD),
                padding: EdgeInsets.symmetric(vertical: 14 * widget.scale),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16 * widget.scale),
                ),
              ),
              child: isLoading
                  ? SizedBox(
                      width: 24 * widget.scale,
                      height: 24 * widget.scale,
                      child: const CircularProgressIndicator(
                        strokeWidth: 2.5,
                        valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                      ),
                    )
                  : Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (isCompleted) ...[
                          Icon(
                            Icons.check_circle,
                            color: Colors.white,
                            size: 24 * widget.scale,
                          ),
                          SizedBox(width: 6 * widget.scale),
                        ],
                        Text(
                          isCompleted ? '완료됨' : '실행',
                          style: TextStyle(
                            fontSize: 32 * widget.scale,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
            ),
          ),
          // 프로그레스바
          if (isLoading && progressAnimation != null)
            Padding(
              padding: EdgeInsets.only(top: 10 * widget.scale),
              child: AnimatedBuilder(
                animation: progressAnimation,
                builder: (context, child) {
                  return Column(
                    children: [
                      LinearProgressIndicator(
                        value: progressAnimation.value,
                        backgroundColor: const Color(0xFFE0E0E0),
                        valueColor: const AlwaysStoppedAnimation<Color>(
                          Color(0xFFFF9800),
                        ),
                        minHeight: 5 * widget.scale,
                      ),
                      SizedBox(height: 5 * widget.scale),
                      Text(
                        '${(progressAnimation.value * 5).toStringAsFixed(1)}초 / 5초',
                        style: TextStyle(
                          fontSize: 20 * widget.scale,
                          fontWeight: FontWeight.w500,
                          color: const Color(0xFF666666),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  // 비상정지 해제용 화살표
  Widget _buildArrowForEmergency({bool isCompleted = false}) {
    final arrowColor = !_isEmergencyStopDetected
        ? const Color(0xFFBDBDBD)
        : (isCompleted ? const Color(0xFF4CAF50) : const Color(0xFFFF9800));

    return Align(
      alignment: Alignment.center,
      child: SizedBox(
        width: 80 * widget.scale,
        height: 50 * widget.scale,
        child: CustomPaint(
          painter: _ArrowPainter(
            color: arrowColor,
            strokeWidth: 3 * widget.scale,
          ),
          size: Size(80 * widget.scale, 50 * widget.scale),
        ),
      ),
    );
  }

  // 비상정지 해제용 스텝 카드 (수동 작업용)
  Widget _buildStepCardForEmergency({
    required int stepNumber,
    required String title,
    required String description,
    required Color titleColor,
    required bool isManual,
    required bool isCompleted,
    required bool isPreviousStepCompleted,
    VoidCallback? onButtonPressed,
  }) {
    // 박스 배경색 결정
    Color boxColor;
    Color borderColor;
    if (isCompleted) {
      boxColor = const Color(0xFFE8F5E9);
      borderColor = const Color(0xFF4CAF50);
    } else if (_isEmergencyStopDetected && isPreviousStepCompleted) {
      boxColor = const Color(0xFFFFFFFF);
      borderColor = const Color(0xFFFF9800); // 활성화: 주황색
    } else {
      boxColor = const Color(0xFFF5F5F5).withValues(alpha: 0.5);
      borderColor = const Color(0xFFBDBDBD);
    }

    return Container(
      width: _emergencyCardWidth ?? 360 * widget.scale, // 비상정지 카드 너비 사용
      height: 500 * widget.scale,
      padding: EdgeInsets.all(25 * widget.scale),
      decoration: BoxDecoration(
        color: boxColor,
        borderRadius: BorderRadius.circular(26 * widget.scale),
        border: Border.all(color: borderColor, width: isCompleted ? 4 : 2),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.max,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 단계 번호와 제목
          Row(
            children: [
              Container(
                width: 50 * widget.scale,
                height: 50 * widget.scale,
                decoration: BoxDecoration(
                  color: isCompleted
                      ? const Color(0xFF4CAF50)
                      : (_isEmergencyStopDetected && isPreviousStepCompleted
                            ? const Color(0xFFFF9800) // 활성화: 주황색
                            : const Color(0xFFBDBDBD)),
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: isCompleted
                      ? Icon(
                          Icons.check,
                          color: Colors.white,
                          size: 30 * widget.scale,
                        )
                      : Text(
                          '$stepNumber',
                          style: TextStyle(
                            fontSize: 30 * widget.scale,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                ),
              ),
              SizedBox(width: 12 * widget.scale),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 40 * widget.scale,
                    fontWeight: FontWeight.bold,
                    color: isCompleted
                        ? const Color(0xFF4CAF50)
                        : (_isEmergencyStopDetected && isPreviousStepCompleted
                              ? const Color(0xFFFF9800) // 활성화: 주황색
                              : const Color(0xFF9E9E9E)),
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: 15 * widget.scale),
          // 설명
          Text(
            description,
            style: TextStyle(
              fontSize: 32 * widget.scale,
              color: !_isEmergencyStopDetected
                  ? const Color(0xFF9E9E9E)
                  : const Color(0xFF333333),
            ),
          ),
          SizedBox(height: 15 * widget.scale),
          const Spacer(),
          // 수동 작업 표시
          if (!isCompleted)
            Container(
              width: double.infinity,
              padding: EdgeInsets.all(15 * widget.scale),
              decoration: BoxDecoration(
                color: const Color(0xFFFFEBEE),
                borderRadius: BorderRadius.circular(18 * widget.scale),
                border: Border.all(color: const Color(0xFFF44336), width: 2),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.warning,
                    color: const Color(0xFFF44336),
                    size: 30 * widget.scale,
                  ),
                  SizedBox(width: 10 * widget.scale),
                  Text(
                    '수동 작업 필요',
                    style: TextStyle(
                      fontSize: 26 * widget.scale,
                      fontWeight: FontWeight.bold,
                      color: const Color(0xFFF44336),
                    ),
                  ),
                ],
              ),
            ),
          if (!isCompleted) SizedBox(height: 12 * widget.scale),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed:
                  (isCompleted ||
                      !isPreviousStepCompleted ||
                      onButtonPressed == null)
                  ? null
                  : onButtonPressed,
              style: ElevatedButton.styleFrom(
                backgroundColor: isCompleted
                    ? const Color(0xFF4CAF50)
                    : (isPreviousStepCompleted && onButtonPressed != null
                          ? const Color(0xFFFF9800) // 활성화: 주황색
                          : const Color(0xFFBDBDBD)),
                disabledBackgroundColor: isCompleted
                    ? const Color(0xFF4CAF50)
                    : const Color(0xFFBDBDBD),
                padding: EdgeInsets.symmetric(vertical: 15 * widget.scale),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18 * widget.scale),
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (isCompleted) ...[
                    Icon(
                      Icons.check_circle,
                      color: Colors.white,
                      size: 28 * widget.scale,
                    ),
                    SizedBox(width: 8 * widget.scale),
                  ],
                  Text(
                    isCompleted ? '완료됨' : '완료',
                    style: TextStyle(
                      fontSize: 30 * widget.scale,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // 비상정지 해제용 동작 미완료 → 재수행 카드
  Widget _buildCommandReexecuteCardForEmergency({
    required int stepNumber,
    required String title,
    required String description,
    required Color titleColor,
    required bool isCompleted,
    required bool isPreviousStepCompleted,
    VoidCallback? onButtonPressed,
  }) {
    // 박스 배경색 결정
    Color boxColor;
    Color borderColor;
    if (isCompleted) {
      boxColor = const Color(0xFFE8F5E9); // 완료: 연한 초록색 배경
      borderColor = const Color(0xFF4CAF50); // 완료: 초록색 테두리
    } else if (_isEmergencyStopDetected && isPreviousStepCompleted) {
      boxColor = const Color(0xFFFFFFFF); // 활성화: 흰색 배경
      borderColor = const Color(0xFFFF9800); // 활성화: 주황색 테두리
    } else {
      boxColor = const Color(0xFFF5F5F5).withValues(alpha: 0.5); // 비활성화: 회색 배경
      borderColor = const Color(0xFFBDBDBD); // 비활성화: 회색 테두리
    }

    return Container(
      width: 380 * widget.scale,
      height: 500 * widget.scale,
      padding: EdgeInsets.all(25 * widget.scale),
      decoration: BoxDecoration(
        color: boxColor,
        borderRadius: BorderRadius.circular(26 * widget.scale),
        border: Border.all(color: borderColor, width: isCompleted ? 4 : 2),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.max,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 단계 번호와 제목
          Row(
            children: [
              Container(
                width: 50 * widget.scale,
                height: 50 * widget.scale,
                decoration: BoxDecoration(
                  color: isCompleted
                      ? const Color(0xFF4CAF50) // 완료: 초록색
                      : (_isEmergencyStopDetected && isPreviousStepCompleted
                            ? const Color(0xFFFF9800) // 활성화: 주황색
                            : const Color(0xFFBDBDBD)), // 비활성화: 회색
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: isCompleted
                      ? Icon(
                          Icons.check,
                          color: Colors.white,
                          size: 30 * widget.scale,
                        )
                      : Text(
                          '$stepNumber',
                          style: TextStyle(
                            fontSize: 30 * widget.scale,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                ),
              ),
              SizedBox(width: 12 * widget.scale),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 40 * widget.scale,
                    fontWeight: FontWeight.bold,
                    color: isCompleted
                        ? const Color(0xFF4CAF50) // 완료: 초록색
                        : (_isEmergencyStopDetected && isPreviousStepCompleted
                              ? const Color(0xFFFF9800) // 활성화: 주황색
                              : const Color(0xFF9E9E9E)), // 비활성화: 회색
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: 15 * widget.scale),
          // 설명
          Text(
            description,
            style: TextStyle(
              fontSize: 32 * widget.scale,
              color: !_isEmergencyStopDetected
                  ? const Color(0xFF9E9E9E)
                  : const Color(0xFF333333),
            ),
          ),
          const Spacer(),
          // 버튼
          if (!isCompleted)
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed:
                    (isCompleted ||
                        !isPreviousStepCompleted ||
                        onButtonPressed == null)
                    ? null
                    : onButtonPressed,
                style: ElevatedButton.styleFrom(
                  backgroundColor: isCompleted
                      ? const Color(0xFF4CAF50) // 완료: 초록색
                      : (isPreviousStepCompleted && onButtonPressed != null
                            ? const Color(0xFFFF9800) // 활성화: 주황색
                            : const Color(0xFFBDBDBD)), // 비활성화: 회색
                  disabledBackgroundColor: const Color(0xFFBDBDBD),
                  padding: EdgeInsets.symmetric(vertical: 15 * widget.scale),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18 * widget.scale),
                  ),
                ),
                child: Text(
                  '명령 재수행',
                  style: TextStyle(
                    fontSize: 32 * widget.scale,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
              ),
            )
          else
            // 완료 표시
            Container(
              width: double.infinity,
              padding: EdgeInsets.all(15 * widget.scale),
              decoration: BoxDecoration(
                color: const Color(0xFF4CAF50),
                borderRadius: BorderRadius.circular(18 * widget.scale),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.check_circle,
                    color: Colors.white,
                    size: 28 * widget.scale,
                  ),
                  SizedBox(width: 8 * widget.scale),
                  Text(
                    '완료됨',
                    style: TextStyle(
                      fontSize: 32 * widget.scale,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  // 비상정지 해제용 동작 완료 → 다음 명령 수행 카드
  Widget _buildCommandNextCardForEmergency({
    required int stepNumber,
    required String title,
    required String description,
    required Color titleColor,
    required bool isCompleted,
    required bool isPreviousStepCompleted,
    required bool hasNextQueueCommand,
    required VoidCallback onNextCommandPressed,
    required VoidCallback onWaitCompletePressed,
  }) {
    // hasNextQueueCommand에 따라 제목과 설명 동적 변경
    final displayTitle = hasNextQueueCommand ? title : '명령 대기';
    final displayDescription = hasNextQueueCommand ? description : '다음 명령 대기';

    // 박스 배경색 결정
    Color boxColor;
    Color borderColor;
    if (isCompleted) {
      boxColor = const Color(0xFFE8F5E9); // 완료: 연한 초록색 배경
      borderColor = const Color(0xFF4CAF50); // 완료: 초록색 테두리
    } else if (_isEmergencyStopDetected && isPreviousStepCompleted) {
      boxColor = const Color(0xFFFFFFFF); // 활성화: 흰색 배경
      borderColor = const Color(0xFFFF9800); // 활성화: 주황색 테두리
    } else {
      boxColor = const Color(0xFFF5F5F5).withValues(alpha: 0.5); // 비활성화: 회색 배경
      borderColor = const Color(0xFFBDBDBD); // 비활성화: 회색 테두리
    }

    return Container(
      width: 380 * widget.scale,
      height: 500 * widget.scale,
      padding: EdgeInsets.all(25 * widget.scale),
      decoration: BoxDecoration(
        color: boxColor,
        borderRadius: BorderRadius.circular(26 * widget.scale),
        border: Border.all(color: borderColor, width: isCompleted ? 4 : 2),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.max,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 단계 번호와 제목
          Row(
            children: [
              Container(
                width: 50 * widget.scale,
                height: 50 * widget.scale,
                decoration: BoxDecoration(
                  color: isCompleted
                      ? const Color(0xFF4CAF50) // 완료: 초록색
                      : (_isEmergencyStopDetected && isPreviousStepCompleted
                            ? const Color(0xFFFF9800) // 활성화: 주황색
                            : const Color(0xFFBDBDBD)), // 비활성화: 회색
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: isCompleted
                      ? Icon(
                          Icons.check,
                          color: Colors.white,
                          size: 30 * widget.scale,
                        )
                      : Text(
                          '$stepNumber',
                          style: TextStyle(
                            fontSize: 30 * widget.scale,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                ),
              ),
              SizedBox(width: 12 * widget.scale),
              Expanded(
                child: Text(
                  displayTitle,
                  style: TextStyle(
                    fontSize: 40 * widget.scale,
                    fontWeight: FontWeight.bold,
                    color: isCompleted
                        ? const Color(0xFF4CAF50) // 완료: 초록색
                        : (_isEmergencyStopDetected && isPreviousStepCompleted
                              ? const Color(0xFFFF9800) // 활성화: 주황색
                              : const Color(0xFF9E9E9E)), // 비활성화: 회색
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: 15 * widget.scale),
          // 설명
          Text(
            displayDescription,
            style: TextStyle(
              fontSize: 32 * widget.scale,
              color: !_isEmergencyStopDetected
                  ? const Color(0xFF9E9E9E)
                  : const Color(0xFF333333),
            ),
          ),
          const Spacer(),
          // 버튼
          if (!isCompleted)
            hasNextQueueCommand
                // 큐에 다음 명령어 있음: 다음 명령어 실행 버튼
                ? SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: (isCompleted || !isPreviousStepCompleted)
                          ? null
                          : onNextCommandPressed,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: isPreviousStepCompleted
                            ? const Color(0xFF4CAF50) // 활성화: 초록색
                            : const Color(0xFFBDBDBD), // 비활성화: 회색
                        disabledBackgroundColor: const Color(0xFFBDBDBD),
                        padding: EdgeInsets.symmetric(
                          vertical: 15 * widget.scale,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            18 * widget.scale,
                          ),
                        ),
                      ),
                      child: Text(
                        '다음 명령어 실행',
                        style: TextStyle(
                          fontSize: 32 * widget.scale,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  )
                // 그 외 (큐 비어있음): 다음 명령 대기 버튼
                : SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: (isCompleted || !isPreviousStepCompleted)
                          ? null
                          : onWaitCompletePressed,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: isPreviousStepCompleted
                            ? const Color(0xFFFF9800) // 활성화: 주황색
                            : const Color(0xFFBDBDBD), // 비활성화: 회색
                        disabledBackgroundColor: const Color(0xFFBDBDBD),
                        padding: EdgeInsets.symmetric(
                          vertical: 15 * widget.scale,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            18 * widget.scale,
                          ),
                        ),
                      ),
                      child: Text(
                        '다음 명령 대기',
                        style: TextStyle(
                          fontSize: 32 * widget.scale,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  )
          else
            // 완료 표시
            Container(
              width: double.infinity,
              padding: EdgeInsets.all(15 * widget.scale),
              decoration: BoxDecoration(
                color: const Color(0xFF4CAF50),
                borderRadius: BorderRadius.circular(18 * widget.scale),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.check_circle,
                    color: Colors.white,
                    size: 28 * widget.scale,
                  ),
                  SizedBox(width: 8 * widget.scale),
                  Text(
                    '완료됨',
                    style: TextStyle(
                      fontSize: 32 * widget.scale,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  // 비상정지 해제용 듀얼 버튼 카드 (명령 처리)
  Widget _buildDualButtonStepCardForEmergency({
    required int stepNumber,
    required String title,
    required String description,
    required Color titleColor,
    required bool isCompleted,
    required bool isPreviousStepCompleted,
    required bool motionEndReceived,
    required bool hasWorkCommand,
    required bool hasNextQueueCommand,
    required VoidCallback onReexecutePressed,
    required VoidCallback onNextCommandPressed,
    required VoidCallback onSkipPressed,
    required VoidCallback onWaitCompletePressed,
  }) {
    // 박스 배경색 결정
    Color boxColor;
    Color borderColor;
    if (isCompleted) {
      boxColor = const Color(0xFFE8F5E9);
      borderColor = const Color(0xFF4CAF50);
    } else if (_isEmergencyStopDetected && isPreviousStepCompleted) {
      boxColor = const Color(0xFFFFFFFF);
      borderColor = const Color(0xFFFF9800); // 활성화: 주황색
    } else {
      boxColor = const Color(0xFFF5F5F5).withValues(alpha: 0.5);
      borderColor = const Color(0xFFBDBDBD);
    }

    return Container(
      width: _emergencyCardWidth ?? 360 * widget.scale, // 비상정지 카드 너비 사용
      height: 500 * widget.scale,
      padding: EdgeInsets.all(25 * widget.scale),
      decoration: BoxDecoration(
        color: boxColor,
        borderRadius: BorderRadius.circular(26 * widget.scale),
        border: Border.all(color: borderColor, width: isCompleted ? 4 : 2),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.max,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 단계 번호와 제목
          Row(
            children: [
              Container(
                width: 50 * widget.scale,
                height: 50 * widget.scale,
                decoration: BoxDecoration(
                  color: isCompleted
                      ? const Color(0xFF4CAF50)
                      : (_isEmergencyStopDetected && isPreviousStepCompleted
                            ? const Color(0xFFFF9800) // 활성화: 주황색
                            : const Color(0xFFBDBDBD)),
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: isCompleted
                      ? Icon(
                          Icons.check,
                          color: Colors.white,
                          size: 30 * widget.scale,
                        )
                      : Text(
                          '$stepNumber',
                          style: TextStyle(
                            fontSize: 30 * widget.scale,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                ),
              ),
              SizedBox(width: 12 * widget.scale),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 40 * widget.scale,
                    fontWeight: FontWeight.bold,
                    color: isCompleted
                        ? const Color(0xFF4CAF50)
                        : (_isEmergencyStopDetected && isPreviousStepCompleted
                              ? const Color(0xFFFF9800) // 활성화: 주황색
                              : const Color(0xFF9E9E9E)),
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: 15 * widget.scale),
          // 설명
          Text(
            description,
            style: TextStyle(
              fontSize: 32 * widget.scale,
              color: !_isEmergencyStopDetected
                  ? const Color(0xFF9E9E9E)
                  : const Color(0xFF333333),
            ),
          ),
          SizedBox(height: 15 * widget.scale),
          const Spacer(),
          // 버튼 영역
          if (!isCompleted)
            (hasWorkCommand && !motionEndReceived)
                ? SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: (isCompleted || !isPreviousStepCompleted)
                          ? null
                          : onReexecutePressed,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: isPreviousStepCompleted
                            ? const Color(0xFFFF9800)
                            : const Color(0xFFBDBDBD),
                        disabledBackgroundColor: const Color(0xFFBDBDBD),
                        padding: EdgeInsets.symmetric(
                          vertical: 15 * widget.scale,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            18 * widget.scale,
                          ),
                        ),
                      ),
                      child: Text(
                        '명령 재수행',
                        style: TextStyle(
                          fontSize: 32 * widget.scale,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  )
                : hasNextQueueCommand
                ? SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: (isCompleted || !isPreviousStepCompleted)
                          ? null
                          : onNextCommandPressed,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: isPreviousStepCompleted
                            ? const Color(0xFF4CAF50)
                            : const Color(0xFFBDBDBD),
                        disabledBackgroundColor: const Color(0xFFBDBDBD),
                        padding: EdgeInsets.symmetric(
                          vertical: 15 * widget.scale,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            18 * widget.scale,
                          ),
                        ),
                      ),
                      child: Text(
                        '다음 명령어 실행',
                        style: TextStyle(
                          fontSize: 32 * widget.scale,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  )
                : SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: (isCompleted || !isPreviousStepCompleted)
                          ? null
                          : onWaitCompletePressed,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: isPreviousStepCompleted
                            ? const Color(0xFF2196F3)
                            : const Color(0xFFBDBDBD),
                        disabledBackgroundColor: const Color(0xFFBDBDBD),
                        padding: EdgeInsets.symmetric(
                          vertical: 15 * widget.scale,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            18 * widget.scale,
                          ),
                        ),
                      ),
                      child: Text(
                        '다음 명령 대기',
                        style: TextStyle(
                          fontSize: 32 * widget.scale,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  )
          else
            Container(
              width: double.infinity,
              padding: EdgeInsets.all(15 * widget.scale),
              decoration: BoxDecoration(
                color: const Color(0xFF4CAF50),
                borderRadius: BorderRadius.circular(18 * widget.scale),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.check_circle,
                    color: Colors.white,
                    size: 28 * widget.scale,
                  ),
                  SizedBox(width: 8 * widget.scale),
                  Text(
                    '완료됨',
                    style: TextStyle(
                      fontSize: 32 * widget.scale,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

// 가로로 긴 화살표를 그리는 CustomPainter
class _ArrowPainter extends CustomPainter {
  final Color color;
  final double strokeWidth;

  _ArrowPainter({required this.color, required this.strokeWidth});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    final fillPaint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    // 화살표 몸통 (가로 선) - 왼쪽에서 오른쪽으로
    final lineStartX = 0.0;
    final lineEndX = size.width - size.height * 0.4; // 화살촉 부분 제외
    final centerY = size.height / 2;

    canvas.drawLine(
      Offset(lineStartX, centerY),
      Offset(lineEndX, centerY),
      paint,
    );

    // 화살촉 (삼각형)
    final arrowHeadPath = Path();
    final arrowTipX = size.width;
    final arrowBaseX = lineEndX;
    final arrowHeight = size.height * 0.35;

    arrowHeadPath.moveTo(arrowTipX, centerY); // 화살촉 끝점
    arrowHeadPath.lineTo(arrowBaseX, centerY - arrowHeight); // 위쪽
    arrowHeadPath.lineTo(arrowBaseX, centerY + arrowHeight); // 아래쪽
    arrowHeadPath.close();

    canvas.drawPath(arrowHeadPath, fillPaint);
  }

  @override
  bool shouldRepaint(covariant _ArrowPainter oldDelegate) {
    return oldDelegate.color != color || oldDelegate.strokeWidth != strokeWidth;
  }
}
