import 'dart:async';
import 'package:flutter/material.dart';
import '../services/tcp_service.dart';
import '../services/bridge_service.dart';
import '../models/robot_feedback_data.dart';
import '../pages/home_page.dart';

/// 에러 유형
enum ErrorType { collision, emergency }

/// 복구 단계 상태
enum StepState { idle, running, done, failed }

/// 충돌/비상정지 감지 시 자동 팝업되는 에러 복구 다이얼로그.
/// MainScreen에서 robotFeedback을 구독하여 에러 감지 시 showDialog()로 표시.
class ErrorRecoveryDialog extends StatefulWidget {
  final double scale;
  final ErrorType errorType;

  const ErrorRecoveryDialog({
    super.key,
    required this.scale,
    required this.errorType,
  });

  @override
  State<ErrorRecoveryDialog> createState() => _ErrorRecoveryDialogState();
}

class _ErrorRecoveryDialogState extends State<ErrorRecoveryDialog> {
  final TcpService _tcp = TcpService.instance;

  // 복구 단계 상태
  StepState _releaseStep = StepState.idle; // 비상정지 해제 (emergency only)
  StepState _clearEnableStep = StepState.idle; // 알람 클리어 + 로봇 활성화
  StepState _scriptStopStep = StepState.idle; // 스크립트 정지 (emergency only)
  StepState _gripperStep = StepState.idle; // 그리퍼 열기
  StepState _basketCheckStep = StepState.idle; // 바스켓 확인
  StepState _directTeachStep = StepState.idle; // 직접교시
  StepState _scriptRunStep = StepState.idle; // 스크립트 실행
  StepState _autoStep = StepState.idle; // 복구 후 동작 결정
  bool _isRecovering = false;
  String _statusText = '';
  StreamSubscription<RobotFeedbackData>? _feedbackSub;
  bool _robotModeNormalized = false; // 로봇 모드가 정상으로 돌아왔는지
  bool _waitingGripperConfirm = false; // 그리퍼 열기 전 사람 확인 대기
  bool _waitingBasketConfirm = false; // 바스켓 확인 대기
  bool _directTeaching = false; // 직접교시 진행 중
  bool _directTeachStarted = false; // 직접교시 시작 눌렀는지
  Completer<void>? _gripperConfirmCompleter;
  Completer<void>? _basketConfirmCompleter;
  Completer<void>? _directTeachCompleter;
  String _autoDecisionLabel = '복구 후 동작 결정'; // Step 4 동적 라벨
  StreamSubscription<int>? _queueSub; // 대기 모드에서 큐 변경 감시
  int _gripperCountdown = 0; // 그리퍼 열기 전 카운트다운 (초)
  Timer? _gripperCountdownTimer;

  @override
  void initState() {
    super.initState();
    _statusText = widget.errorType == ErrorType.emergency
        ? '비상정지가 감지되었습니다'
        : '충돌이 감지되었습니다';

    // 로봇 피드백 구독 (복구 완료 감지)
    _feedbackSub = _tcp.robotFeedbackDataStream.listen((data) {
      if (mounted) {
        final mode = data.robotMode;
        // 복구 완료: 로봇 모드가 5(활성화) 또는 7(실행 모드)로 돌아옴
        if (mode == 5 || mode == 7) {
          _robotModeNormalized = true;
        }
      }
    });
  }

  @override
  void dispose() {
    _feedbackSub?.cancel();
    _queueSub?.cancel();
    _gripperCountdownTimer?.cancel();
    super.dispose();
  }

  bool get _allDone {
    if (widget.errorType == ErrorType.emergency) {
      return _releaseStep == StepState.done &&
          _clearEnableStep == StepState.done &&
          _scriptStopStep == StepState.done &&
          _gripperStep == StepState.done &&
          _basketCheckStep == StepState.done &&
          _directTeachStep == StepState.done &&
          _scriptRunStep == StepState.done &&
          _autoStep == StepState.done;
    }
    return _clearEnableStep == StepState.done &&
        _gripperStep == StepState.done &&
        _basketCheckStep == StepState.done &&
        _directTeachStep == StepState.done &&
        _scriptRunStep == StepState.done &&
        _autoStep == StepState.done;
  }

  /// 원클릭 전체 복구 실행
  Future<void> _runFullRecovery() async {
    if (_isRecovering) return;
    setState(() => _isRecovering = true);

    // 비상정지 해제 (emergency only)
    if (widget.errorType == ErrorType.emergency) {
      await _doEmergencyRelease();
      if (_releaseStep == StepState.failed) {
        setState(() => _isRecovering = false);
        return;
      }
    }

    // 알람 클리어 + 로봇 활성화
    await _doClearAndEnable();
    if (_clearEnableStep == StepState.failed) {
      setState(() => _isRecovering = false);
      return;
    }

    // 스크립트 정지 (emergency only)
    if (widget.errorType == ErrorType.emergency) {
      await _doStopScript();
      if (_scriptStopStep == StepState.failed) {
        setState(() => _isRecovering = false);
        return;
      }
    }

    // 그리퍼 열기 - 사람 확인 대기
    _gripperConfirmCompleter = Completer<void>();
    setState(() {
      _waitingGripperConfirm = true;
      _gripperStep = StepState.running;
      _statusText = '그리퍼를 열겠습니다. 잡을 준비가 되면 눌러주세요';
    });
    await _gripperConfirmCompleter!.future;

    await _doGripperOpen();

    // 바스켓 확인 - 항상 수동 확인 대기
    _basketConfirmCompleter = Completer<void>();
    final basketInfo = _tcp.basketManipulationInfo;
    setState(() {
      _waitingBasketConfirm = true;
      _basketCheckStep = StepState.running;
      _statusText = basketInfo != null
          ? '$basketInfo 중 중단됨 - 바스켓을 제자리에 놓은 후 확인해주세요'
          : '바스켓이 제자리에 있는지 확인 후 눌러주세요';
    });
    await _basketConfirmCompleter!.future;
    setState(() {
      _basketCheckStep = StepState.done;
      _statusText = '바스켓 확인 완료';
    });
    await Future.delayed(const Duration(milliseconds: 500));

    // 직접교시 - 수동으로 로봇 위치 조정
    _directTeachCompleter = Completer<void>();
    setState(() {
      _directTeaching = true;
      _directTeachStep = StepState.running;
      _statusText = '직접교시 시작 버튼을 눌러 로봇을 수동으로 이동시키세요';
    });
    await _directTeachCompleter!.future;
    setState(() {
      _directTeachStep = StepState.done;
      _statusText = '직접교시 완료';
    });
    await Future.delayed(const Duration(milliseconds: 500));

    // 스크립트 실행
    await _doRunScript();
    if (_scriptRunStep == StepState.failed) {
      setState(() => _isRecovering = false);
      return;
    }

    // 완료 트레이 상태를 로봇에 전송 (스크립트 실행 후 로봇이 초기화되므로)
    final homePageState = HomePage.instance;
    debugPrint(
      '[팝업] 완료트레이 INIT 전송 시도: homePageState=${homePageState != null ? "OK" : "NULL"}',
    );
    homePageState?.sendTrayStatusToRobot();

    await _doAutoDecision();

    setState(() {
      _isRecovering = false;
    });

    if (mounted) Navigator.of(context).pop(true);
  }

  /// 비상정지 해제
  Future<void> _doEmergencyRelease() async {
    setState(() {
      _releaseStep = StepState.running;
      _statusText = '비상정지 해제 중...';
    });

    final ok = await _sendWithRetry(
      () => _tcp.emergencyRelease(),
      'EmergencyStop(0)',
    );

    setState(() {
      _releaseStep = ok ? StepState.done : StepState.failed;
      _statusText = ok ? '비상정지 해제 완료' : '비상정지 해제 실패 - 재시도해주세요';
    });

    if (ok) await Future.delayed(const Duration(seconds: 1));
  }

  /// 알람 클리어 + 로봇 활성화
  Future<void> _doClearAndEnable() async {
    setState(() {
      _clearEnableStep = StepState.running;
      _statusText = '알람 클리어 중...';
    });

    // 피드백 포트 연결 확인
    if (!_tcp.isRobotFeedbackConnected) {
      await _tcp.connectToFeedback();
    }

    // Dashboard 연결 해제 → 재연결
    final tempConn = await _tcp.connectToRobot();
    if (tempConn) {
      await _tcp.closeDashboard();
      await Future.delayed(const Duration(milliseconds: 500));
    }
    await _tcp.disconnectCommandOnly();
    await Future.delayed(const Duration(seconds: 2));

    // 소켓 재연결 (최대 3회)
    bool connected = false;
    for (int i = 0; i < 3 && !connected; i++) {
      connected = await _tcp.connectToRobot();
      if (!connected) await Future.delayed(const Duration(seconds: 2));
    }

    if (!connected) {
      setState(() {
        _clearEnableStep = StepState.failed;
        _statusText = '로봇 연결 실패';
      });
      return;
    }

    // 연결 대기
    await Future.delayed(const Duration(seconds: 1));

    // ClearError
    final clearResponseFuture = _waitResponse(
      'ClearError',
      const Duration(seconds: 5),
    );
    await _tcp.clearError();
    final clearOk = await clearResponseFuture;
    if (!clearOk) {
      setState(() {
        _clearEnableStep = StepState.failed;
        _statusText = '알람 클리어 실패';
      });
      return;
    }

    setState(() => _statusText = '로봇 활성화 중...');
    await Future.delayed(const Duration(seconds: 1));

    // EnableRobot
    final enableResponseFuture = _waitResponse(
      'EnableRobot',
      const Duration(seconds: 5),
    );
    await _tcp.enableRobot();
    final enableOk = await enableResponseFuture;

    setState(() {
      _clearEnableStep = enableOk ? StepState.done : StepState.failed;
      _statusText = enableOk ? '로봇 활성화 완료' : '로봇 활성화 실패';
    });

    if (enableOk) await Future.delayed(const Duration(seconds: 1));
  }

  /// 스크립트 정지
  Future<void> _doStopScript() async {
    setState(() {
      _scriptStopStep = StepState.running;
      _statusText = '스크립트 정지 중...';
    });

    try {
      await _tcp.stopScript();
      setState(() {
        _scriptStopStep = StepState.done;
        _statusText = '스크립트 정지 완료';
      });
      await Future.delayed(const Duration(milliseconds: 500));
    } catch (e) {
      debugPrint('스크립트 정지 실패: $e');
      setState(() {
        _scriptStopStep = StepState.failed;
        _statusText = '스크립트 정지 실패 - 재시도해주세요';
      });
    }
  }

  /// 그리퍼 열기 확인 (사람이 "준비 완료" 버튼을 누르면 5초 카운트다운 후 실행)
  void _confirmGripperOpen() {
    if (_gripperConfirmCompleter == null ||
        _gripperConfirmCompleter!.isCompleted)
      return;

    setState(() {
      _waitingGripperConfirm = false;
      _gripperCountdown = 5;
      _statusText = '5초 후 그리퍼가 열립니다...';
    });

    _gripperCountdownTimer?.cancel();
    _gripperCountdownTimer = Timer.periodic(const Duration(seconds: 1), (
      timer,
    ) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() {
        _gripperCountdown--;
        if (_gripperCountdown > 0) {
          _statusText = '$_gripperCountdown초 후 그리퍼가 열립니다...';
        }
      });
      if (_gripperCountdown <= 0) {
        timer.cancel();
        if (_gripperConfirmCompleter != null &&
            !_gripperConfirmCompleter!.isCompleted) {
          _gripperConfirmCompleter!.complete();
        }
      }
    });
  }

  /// 직접교시 시작 (StartDrag)
  Future<void> _startDirectTeach() async {
    await _tcp.startDirectTeach();
    setState(() {
      _directTeachStarted = true;
      _statusText = '직접교시 모드 - 로봇을 수동으로 이동시킨 후 완료를 눌러주세요';
    });
  }

  /// 직접교시 종료 후 다음 단계 진행 (StopDrag)
  Future<void> _stopDirectTeach() async {
    if (!_directTeachStarted) return; // 시작 안 눌렀으면 무시
    await _tcp.stopDirectTeach();
    setState(() {
      _directTeaching = false;
      _directTeachStarted = false;
    });
    if (_directTeachCompleter != null && !_directTeachCompleter!.isCompleted) {
      _directTeachCompleter!.complete();
    }
  }

  /// 직접교시 건너뛰기
  void _skipDirectTeach() {
    setState(() {
      _directTeaching = false;
    });
    if (_directTeachCompleter != null && !_directTeachCompleter!.isCompleted) {
      _directTeachCompleter!.complete();
    }
  }

  /// 바스켓 확인 완료
  void _confirmBasketCheck() {
    if (_basketConfirmCompleter == null || _basketConfirmCompleter!.isCompleted)
      return;

    // 바스켓 위치 확인 완료 → 타이머 복원 + 중단 표시 해제 + (MOVE 시) 1번 바스켓 상태 해제
    // resetBasket1Unavailable()은 home_page.dart의 리스너를 트리거하여
    // 모든 바스켓의 isStopped 해제 + isCooking 복원을 처리
    _tcp.resetBasket1Unavailable();

    setState(() {
      _waitingBasketConfirm = false;
    });
    _basketConfirmCompleter!.complete();
  }

  /// 그리퍼 열기 (확인 후 즉시 실행)
  Future<void> _doGripperOpen() async {
    setState(() {
      _gripperStep = StepState.running;
      _statusText = '그리퍼 열기 중...';
    });

    await _tcp.controlGripper('open_1');

    setState(() {
      _gripperStep = StepState.done;
      _statusText = '그리퍼 열기 완료';
    });

    await Future.delayed(const Duration(milliseconds: 500));
  }

  /// 스크립트 실행 (RunScript → 6601 재연결)
  Future<void> _doRunScript() async {
    setState(() {
      _scriptRunStep = StepState.running;
      _statusText = '스크립트 실행 중...';
    });

    _tcp.setRunningState(false);

    final ok = await _sendWithRetry(() => _tcp.runScript(), 'RunScript');

    setState(() {
      _scriptRunStep = ok ? StepState.done : StepState.failed;
      _statusText = ok ? '스크립트 실행 완료' : '스크립트 실행 실패';
    });

    if (ok) await Future.delayed(const Duration(seconds: 1));
  }

  /// 복구 후 자동 동작 결정 (motion_end + 큐 상태 기반)
  Future<void> _doAutoDecision() async {
    if (_tcp.isQueuePaused) {
      _tcp.resumeQueue();
    }

    final motionEndReceived = _tcp.lastCommandMotionEndReceived;
    final hasQueuedCommands = _tcp.queueLength > 0;

    if (!motionEndReceived) {
      // motion_end 미수신 → 중단된 명령 재수행 시도
      final cmdInfo = _tcp.basketManipulationInfo;
      _tcp.setRunningState(false);
      final ok = await _tcp.reexecutePendingCommand();
      _tcp.clearCollisionState(); // 재수행 슬롯 보존 (기본값 clearReexecution: false)

      if (ok) {
        setState(() {
          _autoStep = StepState.done;
          _autoDecisionLabel = cmdInfo != null
              ? '중단된 명령 재수행: $cmdInfo'
              : '중단된 명령 재수행';
          _statusText = cmdInfo != null ? '재수행: $cmdInfo' : '중단된 명령 재수행 완료';
        });
      } else {
        // 재수행할 명령어가 없으면 대기 모드로 전환 (실패가 아님)
        setState(() {
          _autoDecisionLabel = '대기 모드 전환';
          _autoStep = StepState.done;
          _statusText = '재수행할 명령 없음 - 대기 모드';
        });
      }
    } else if (hasQueuedCommands) {
      // motion_end 수신 + 큐에 다음 명령 있음 → 다음 명령 진행
      setState(() {
        _autoStep = StepState.running;
        _autoDecisionLabel = '다음 명령 진행';
        _statusText = '다음 명령 진행 중...';
      });

      _tcp.setRunningState(false);
      _tcp.clearCollisionState(clearReexecution: true); // 건너뛰기: 재수행 슬롯 클리어
      _tcp.processQueue();

      setState(() {
        _autoStep = StepState.done;
        _statusText = '다음 명령 진행';
      });
    } else {
      // motion_end 수신 + 큐 비어있음 → 대기 모드
      // 단, 큐에 명령이 들어오면 자동으로 다음 명령 진행으로 전환
      setState(() {
        _autoDecisionLabel = '대기 모드 전환';
        _autoStep = StepState.done;
        _statusText = '대기 모드로 전환';
      });

      _tcp.setRunningState(false);
      _tcp.clearCollisionState(clearReexecution: true); // 건너뛰기: 재수행 슬롯 클리어

      // 큐 변경 감시: 대기 중 큐에 명령이 들어오면 즉시 다음 명령 진행
      _queueSub?.cancel();
      _queueSub = _tcp.queueUpdateStream.listen((queueLen) {
        if (queueLen > 0 && mounted) {
          _queueSub?.cancel();
          _queueSub = null;
          setState(() {
            _autoDecisionLabel = '다음 명령 진행';
            _autoStep = StepState.running;
            _statusText = '다음 명령 진행 중...';
          });
          _tcp.processQueue();
          setState(() {
            _autoStep = StepState.done;
            _statusText = '다음 명령 진행';
          });
        }
      });
    }
  }

  /// 명령 전송 + 응답 대기 (최대 3회 재시도)
  Future<bool> _sendWithRetry(
    Future<void> Function() sendCmd,
    String responsePattern, {
    int maxRetries = 3,
  }) async {
    for (int attempt = 0; attempt < maxRetries; attempt++) {
      final responseFuture = _waitResponsePattern(
        responsePattern,
        const Duration(seconds: 5),
      );
      await sendCmd();
      final ok = await responseFuture;
      if (ok) return true;
      if (attempt < maxRetries - 1) {
        await Future.delayed(const Duration(seconds: 1));
      }
    }
    return false;
  }

  /// 응답 대기 (패턴 매칭)
  Future<bool> _waitResponsePattern(String pattern, Duration timeout) async {
    final completer = Completer<bool>();
    StreamSubscription<String>? sub;
    Timer? timer;

    sub = _tcp.commandStream.listen((response) {
      if (response.contains(pattern) ||
          response.contains('OK') ||
          response.contains('SUCCESS') ||
          response.contains('DONE')) {
        if (!completer.isCompleted) {
          completer.complete(true);
          sub?.cancel();
          timer?.cancel();
        }
      }
    });

    timer = Timer(timeout, () {
      if (!completer.isCompleted) {
        completer.complete(false);
        sub?.cancel();
      }
    });

    final result = await completer.future;
    sub?.cancel();
    timer?.cancel();
    return result;
  }

  /// 명령어 이름 기반 응답 대기
  Future<bool> _waitResponse(String command, Duration timeout) async {
    return _waitResponsePattern(command, timeout);
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.scale;
    final isEmergency = widget.errorType == ErrorType.emergency;
    final accentColor = isEmergency
        ? const Color(0xFFE74C3C)
        : const Color(0xFFFFC107);

    return Dialog(
      backgroundColor: Colors.transparent,
      child: Container(
        width: 1400 * s,
        padding: EdgeInsets.all(50 * s),
        decoration: BoxDecoration(
          color: const Color(0xFF1A1A2E),
          borderRadius: BorderRadius.circular(24 * s),
          border: Border.all(
            color: accentColor.withValues(alpha: 0.6),
            width: 3 * s,
          ),
          boxShadow: [
            BoxShadow(
              color: accentColor.withValues(alpha: 0.3),
              blurRadius: 40 * s,
              spreadRadius: 5 * s,
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 헤더
            Row(
              children: [
                Container(
                  width: 70 * s,
                  height: 70 * s,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: accentColor.withValues(alpha: 0.2),
                  ),
                  child: Icon(
                    isEmergency ? Icons.emergency : Icons.warning_amber_rounded,
                    color: accentColor,
                    size: 40 * s,
                  ),
                ),
                SizedBox(width: 20 * s),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        isEmergency ? '비상정지 감지' : '충돌 감지',
                        style: TextStyle(
                          fontSize: 50 * s,
                          fontWeight: FontWeight.w800,
                          color: accentColor,
                        ),
                      ),
                      SizedBox(height: 4 * s),
                      Text(
                        _statusText,
                        style: TextStyle(
                          fontSize: 30 * s,
                          color: const Color(0xFF94A3B8),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),

            SizedBox(height: 40 * s),

            // 구분선
            Container(height: 1, color: const Color(0xFF334155)),

            SizedBox(height: 30 * s),

            // 복구 단계 표시
            if (isEmergency)
              _buildStepRow(s, '비상정지 해제', _releaseStep, accentColor),
            _buildStepRow(s, '알람 클리어 + 로봇 활성화', _clearEnableStep, accentColor),
            if (isEmergency)
              _buildStepRow(s, '스크립트 정지', _scriptStopStep, accentColor),
            _buildStepRow(s, '그리퍼 열기', _gripperStep, accentColor),
            _buildStepRow(s, '바스켓 위치 확인', _basketCheckStep, accentColor),
            _buildStepRow(s, '직접교시 (수동 이동)', _directTeachStep, accentColor),
            _buildStepRow(s, '스크립트 실행', _scriptRunStep, accentColor),
            _buildStepRow(s, _autoDecisionLabel, _autoStep, accentColor),

            // 중단된 명령 정보 (스크립트 완료 후, 명령 진행 대기 중일 때)
            if (_scriptRunStep == StepState.done &&
                !_isRecovering &&
                _autoStep != StepState.done)
              Builder(
                builder: (context) {
                  final cmdInfo = _tcp.basketManipulationInfo;
                  final hasPending =
                      _tcp.lastWorkCommandBeforeCollision != null;
                  if (!hasPending || cmdInfo == null)
                    return SizedBox(height: 40 * s);
                  return Column(
                    children: [
                      SizedBox(height: 30 * s),
                      Container(
                        width: double.infinity,
                        padding: EdgeInsets.symmetric(
                          horizontal: 24 * s,
                          vertical: 16 * s,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(
                            0xFFE65100,
                          ).withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(14 * s),
                          border: Border.all(
                            color: const Color(
                              0xFFE65100,
                            ).withValues(alpha: 0.4),
                            width: 2,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.warning_amber_rounded,
                              color: const Color(0xFFFF6D00),
                              size: 40 * s,
                            ),
                            SizedBox(width: 16 * s),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '중단된 명령',
                                    style: TextStyle(
                                      fontSize: 26 * s,
                                      color: const Color(0xFFFF8A65),
                                    ),
                                  ),
                                  SizedBox(height: 4 * s),
                                  Text(
                                    cmdInfo,
                                    style: TextStyle(
                                      fontSize: 42 * s,
                                      fontWeight: FontWeight.w800,
                                      color: const Color(0xFFFF6D00),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      SizedBox(height: 20 * s),
                    ],
                  );
                },
              )
            else
              SizedBox(height: 40 * s),

            // 버튼
            Row(
              children: [
                // 그리퍼 확인 대기 시 "준비 완료" 버튼 표시
                if (_waitingGripperConfirm)
                  Expanded(
                    flex: 3,
                    child: GestureDetector(
                      onTap: _confirmGripperOpen,
                      child: Container(
                        height: 100 * s,
                        decoration: BoxDecoration(
                          color: const Color(0xFF2563EB),
                          borderRadius: BorderRadius.circular(16 * s),
                        ),
                        child: Center(
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.pan_tool,
                                color: Colors.white,
                                size: 36 * s,
                              ),
                              SizedBox(width: 16 * s),
                              Text(
                                '준비 완료',
                                style: TextStyle(
                                  fontSize: 42 * s,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  )
                else if (_waitingBasketConfirm)
                  Expanded(
                    flex: 3,
                    child: GestureDetector(
                      onTap: _confirmBasketCheck,
                      child: Container(
                        height: 100 * s,
                        decoration: BoxDecoration(
                          color: const Color(0xFFF59E0B),
                          borderRadius: BorderRadius.circular(16 * s),
                        ),
                        child: Center(
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.inventory_2,
                                color: Colors.white,
                                size: 36 * s,
                              ),
                              SizedBox(width: 16 * s),
                              Text(
                                '바스켓 확인 완료',
                                style: TextStyle(
                                  fontSize: 42 * s,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  )
                else if (_directTeaching)
                  Expanded(
                    flex: 3,
                    child: Row(
                      children: [
                        // 직접교시 시작 버튼 (시작 전에만 활성)
                        Expanded(
                          flex: 1,
                          child: GestureDetector(
                            onTap: _directTeachStarted
                                ? null
                                : _startDirectTeach,
                            child: Container(
                              height: 100 * s,
                              decoration: BoxDecoration(
                                color: _directTeachStarted
                                    ? const Color(0xFF334155)
                                    : const Color(0xFF7C3AED),
                                borderRadius: BorderRadius.circular(16 * s),
                              ),
                              child: Center(
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.open_with,
                                      color: _directTeachStarted
                                          ? const Color(0xFF64748B)
                                          : Colors.white,
                                      size: 36 * s,
                                    ),
                                    SizedBox(width: 12 * s),
                                    Text(
                                      '직접교시 시작',
                                      style: TextStyle(
                                        fontSize: 38 * s,
                                        fontWeight: FontWeight.bold,
                                        color: _directTeachStarted
                                            ? const Color(0xFF64748B)
                                            : Colors.white,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        SizedBox(width: 12 * s),
                        // 교시 완료 버튼 (시작 후에만 활성)
                        Expanded(
                          flex: 1,
                          child: GestureDetector(
                            onTap: _directTeachStarted
                                ? _stopDirectTeach
                                : null,
                            child: Container(
                              height: 100 * s,
                              decoration: BoxDecoration(
                                color: _directTeachStarted
                                    ? const Color(0xFF2ECC71)
                                    : const Color(0xFF334155),
                                borderRadius: BorderRadius.circular(16 * s),
                              ),
                              child: Center(
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.check,
                                      color: _directTeachStarted
                                          ? Colors.white
                                          : const Color(0xFF64748B),
                                      size: 36 * s,
                                    ),
                                    SizedBox(width: 12 * s),
                                    Text(
                                      '교시 완료',
                                      style: TextStyle(
                                        fontSize: 38 * s,
                                        fontWeight: FontWeight.bold,
                                        color: _directTeachStarted
                                            ? Colors.white
                                            : const Color(0xFF64748B),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  // 복구 시작 / 명령 진행 버튼
                  Expanded(
                    flex: 3,
                    child:
                        _scriptRunStep == StepState.done &&
                            !_isRecovering &&
                            _autoStep != StepState.done
                        // 복구 완료 후: 명령 진행 버튼 (상황에 따라 라벨 변경)
                        ? Builder(
                            builder: (context) {
                              final motionEndReceived =
                                  _tcp.lastCommandMotionEndReceived;
                              final hasWorkCommand =
                                  _tcp.lastWorkCommandBeforeCollision != null;
                              final hasQueuedCommands = _tcp.queueLength > 0;
                              final cmdInfo = _tcp.basketManipulationInfo;

                              final String label;
                              final Color color;
                              final IconData icon;

                              if (hasWorkCommand && !motionEndReceived) {
                                label = '중단된 명령 재수행';
                                color = const Color(0xFFFF5722);
                                icon = Icons.replay;
                              } else if (hasQueuedCommands) {
                                label = '다음 명령 수행';
                                color = const Color(0xFF22C55E);
                                icon = Icons.skip_next;
                              } else {
                                label = '다음 명령 대기';
                                color = const Color(0xFF3B82F6);
                                icon = Icons.pause_circle_outline;
                              }

                              return GestureDetector(
                                onTap: () async {
                                  await _doAutoDecision();
                                  if (mounted) Navigator.of(context).pop(true);
                                },
                                child: Container(
                                  height: 100 * s,
                                  decoration: BoxDecoration(
                                    color: color,
                                    borderRadius: BorderRadius.circular(16 * s),
                                  ),
                                  child: Center(
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          icon,
                                          color: Colors.white,
                                          size: 36 * s,
                                        ),
                                        SizedBox(width: 12 * s),
                                        Text(
                                          label,
                                          style: TextStyle(
                                            fontSize: 42 * s,
                                            fontWeight: FontWeight.bold,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                          )
                        : _allDone
                        // 전부 완료: 닫기
                        ? GestureDetector(
                            onTap: () => Navigator.of(context).pop(true),
                            child: Container(
                              height: 100 * s,
                              decoration: BoxDecoration(
                                color: const Color(0xFF2ECC71),
                                borderRadius: BorderRadius.circular(16 * s),
                              ),
                              child: Center(
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.check_circle,
                                      color: Colors.white,
                                      size: 36 * s,
                                    ),
                                    SizedBox(width: 12 * s),
                                    Text(
                                      '닫기',
                                      style: TextStyle(
                                        fontSize: 42 * s,
                                        fontWeight: FontWeight.bold,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          )
                        // 복구 시작 / 진행 중
                        : GestureDetector(
                            onTap: _isRecovering ? null : _runFullRecovery,
                            child: Container(
                              height: 100 * s,
                              decoration: BoxDecoration(
                                color: _isRecovering
                                    ? const Color(0xFF475569)
                                    : accentColor,
                                borderRadius: BorderRadius.circular(16 * s),
                              ),
                              child: Center(
                                child: _isRecovering
                                    ? Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          SizedBox(
                                            width: 32 * s,
                                            height: 32 * s,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 3 * s,
                                              color: Colors.white,
                                            ),
                                          ),
                                          SizedBox(width: 16 * s),
                                          Text(
                                            _gripperCountdown > 0
                                                ? '$_gripperCountdown초 후 그리퍼 열림'
                                                : '복구 진행 중...',
                                            style: TextStyle(
                                              fontSize: 38 * s,
                                              fontWeight: FontWeight.bold,
                                              color: Colors.white,
                                            ),
                                          ),
                                        ],
                                      )
                                    : Text(
                                        '복구 시작',
                                        style: TextStyle(
                                          fontSize: 42 * s,
                                          fontWeight: FontWeight.bold,
                                          color: Colors.white,
                                        ),
                                      ),
                              ),
                            ),
                          ),
                  ),
                SizedBox(width: 20 * s),
                // 닫기 버튼
                Expanded(
                  flex: 1,
                  child: GestureDetector(
                    onTap: () {
                      if (_allDone) {
                        Navigator.of(context).pop(true);
                      } else if (!_isRecovering) {
                        // 복구 안 된 상태에서도 닫기 허용 (경고 포함)
                        Navigator.of(context).pop(false);
                      }
                    },
                    child: Container(
                      height: 100 * s,
                      decoration: BoxDecoration(
                        color: _isRecovering
                            ? const Color(0xFF1E293B)
                            : const Color(0xFF334155),
                        borderRadius: BorderRadius.circular(16 * s),
                        border: Border.all(
                          color: const Color(0xFF475569),
                          width: 2 * s,
                        ),
                      ),
                      child: Center(
                        child: Text(
                          '닫기',
                          style: TextStyle(
                            fontSize: 38 * s,
                            fontWeight: FontWeight.bold,
                            color: _isRecovering
                                ? const Color(0xFF475569)
                                : const Color(0xFFE2E8F0),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStepRow(double s, String label, StepState state, Color accent) {
    IconData icon;
    Color iconColor;
    String suffix = '';

    switch (state) {
      case StepState.idle:
        icon = Icons.radio_button_unchecked;
        iconColor = const Color(0xFF475569);
        suffix = '';
      case StepState.running:
        icon = Icons.hourglass_top;
        iconColor = const Color(0xFF3B82F6);
        suffix = '  진행 중';
      case StepState.done:
        icon = Icons.check_circle;
        iconColor = const Color(0xFF2ECC71);
        suffix = '  완료';
      case StepState.failed:
        icon = Icons.error;
        iconColor = const Color(0xFFE74C3C);
        suffix = '  실패';
    }

    return Padding(
      padding: EdgeInsets.symmetric(vertical: 10 * s),
      child: Row(
        children: [
          state == StepState.running
              ? SizedBox(
                  width: 32 * s,
                  height: 32 * s,
                  child: CircularProgressIndicator(
                    strokeWidth: 3 * s,
                    color: iconColor,
                  ),
                )
              : Icon(icon, color: iconColor, size: 32 * s),
          SizedBox(width: 16 * s),
          Text(
            '$label$suffix',
            style: TextStyle(
              fontSize: 32 * s,
              fontWeight: state == StepState.running
                  ? FontWeight.bold
                  : FontWeight.w500,
              color: state == StepState.idle
                  ? const Color(0xFF64748B)
                  : state == StepState.running
                  ? const Color(0xFFE2E8F0)
                  : iconColor,
            ),
          ),
        ],
      ),
    );
  }
}
