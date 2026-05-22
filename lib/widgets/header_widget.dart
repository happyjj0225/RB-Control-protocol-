import 'dart:io';
import 'package:flutter/material.dart';
import 'dart:async';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:window_manager/window_manager.dart';
import '../services/tcp_service.dart';
import '../services/config_service.dart';
import '../services/bridge_service.dart';
import '../models/robot_feedback_data.dart';
import '../models/detection_summary.dart';

class HeaderWidget extends StatefulWidget {
  final double scale;

  const HeaderWidget({super.key, required this.scale});

  @override
  State<HeaderWidget> createState() => _HeaderWidgetState();
}

class _HeaderWidgetState extends State<HeaderWidget> {
  final TcpService _tcpService = TcpService.instance;
  String _robotMode = "초기화";
  Color _ledColor = const Color(0xFF95A5A6); // 기본 회색
  bool _isBlinking = false; // 스크립트 실행 시 LED 깜박임 여부
  double _blinkOpacity = 1.0; // LED 투명도 (깜박임 효과용)
  Timer? _blinkTimer;
  StreamSubscription<RobotFeedbackData>? _feedbackSubscription;
  StreamSubscription<bool>? _robotConnectionSubscription;
  StreamSubscription<bool>? _robotFeedbackConnectionSubscription;
  StreamSubscription<String>? _commandResponseSubscription; // 명령어 응답 구독
  StreamSubscription<String>? _operatingModeSubscription; // 운영 모드 변경 구독
  Timer? _operatingModeCheckTimer; // 운영 모드 주기적 확인 타이머
  bool _hasControlSettingsProblem = false; // 제어설정 문제 상태
  bool _isBridgeConnected = false; // Bridge 중계서버 연결 상태
  StreamSubscription<bool>? _bridgeConnectionSubscription;
  StreamSubscription<bool>? _runningStateSubscription;
  bool _isRunning = false; // RUNNING 상태 캐시
  DetectionSummary _detection = const DetectionSummary(); // 비전 감지 결과
  StreamSubscription<DetectionSummary>? _detectionSubscription;
  String _storeName = ''; // 서버에서 가져온 매장명
  StreamSubscription<String>? _storeNameSubscription;
  String _appVersion = ''; // 앱 버전

  // 로봇 상태 추가 (제어설정 체크용)
  bool _isRobotEnabled = false; // 로봇 활성화 상태 (robotMode == 5 또는 7)
  bool _isScriptRunning = false; // 스크립트 실행 상태 (programState == 1.0)
  bool _isEmergencyStop = false; // 비상정지 상태 (robotMode == 9)

  bool _computeControlSettingsProblem() {
    // 제어설정의 로봇상태 토글이 하나라도 OFF이면 true 반환
    // 모든 토글이 ON이면 false 반환 (문제 없음)
    // 체크 항목:
    // 1. 로봇 명령어 포트 연결 (29999)
    // 2. 로봇 피드백 포트 연결 (30004)
    // 3. 로봇 활성화 상태 (robotMode == 5 또는 7)
    // 4. 비상정지 해제 (robotMode != 9)
    // 5. 스크립트 실행 상태 (programState == 1.0)
    // 주의: 6601 서버 연결은 제어설정 확인에서 제외
    return !_tcpService.isRobotConnected ||
        !_tcpService.isRobotFeedbackConnected ||
        !_isRobotEnabled ||
        _isEmergencyStop ||
        !_isScriptRunning;
  }

  @override
  void initState() {
    super.initState();
    _subscribeToRobotFeedback();
    _subscribeToConnectionStatus();
    _subscribeToCommandResponse(); // RobotMode() 응답 구독
    _subscribeToOperatingModeChange(); // 운영 모드 변경 구독
    _subscribeToBridgeConnection(); // Bridge 연결 상태 구독
    _subscribeToDetection(); // 비전 감지 결과 구독
    _subscribeToStoreName(); // 매장명 구독
    _subscribeToRunningState(); // RUNNING 상태 구독
    // 초기 상태 확인
    _hasControlSettingsProblem = _computeControlSettingsProblem();
    _isBridgeConnected = BridgeService.instance.isConnected;
    _isRunning = _isRunning;
    _detection = BridgeService.instance.latestDetection;
    _storeName = BridgeService.instance.storeName;
    _loadAppVersion();
  }

  Future<void> _loadAppVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final versionParts = info.version.split('.');
      final displayVersion = versionParts.length == 3 && versionParts[2] == '0'
          ? '${versionParts[0]}.${versionParts[1]}'
          : info.version;
      if (mounted) {
        setState(() {
          _appVersion = 'v$displayVersion';
        });
      }
    } catch (e) {
      debugPrint('[Header] 앱 버전 로드 실패: $e');
    }
  }

  // 운영 모드 변경 구독 (설정 페이지에서 변경 시 헤더 업데이트)
  void _subscribeToOperatingModeChange() {
    // 초기 운영 모드 확인 (JSON 로드 후 즉시 반영)
    // JSON 로드가 완료될 때까지 여러 번 시도
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Future.delayed(const Duration(milliseconds: 100), () {
        if (mounted) {
          setState(() {
            // 초기 운영 모드 반영
          });
        }
      });
      Future.delayed(const Duration(milliseconds: 500), () {
        if (mounted) {
          setState(() {
            // JSON 로드 완료 후 운영 모드 반영
          });
        }
      });
    });

    // 운영 모드 변경 구독
    _operatingModeSubscription = ConfigService.operatingModeStream.listen((
      mode,
    ) {
      if (mounted) {
        setState(() {
          // 운영 모드가 변경되면 UI 업데이트
        });
      }
    });

    // 주기적으로 운영 모드 확인 (JSON 로드 지연 대비, 처음 5초 동안만)
    int checkCount = 0;
    _operatingModeCheckTimer = Timer.periodic(
      const Duration(milliseconds: 500),
      (timer) {
        checkCount++;
        if (mounted) {
          setState(() {
            // 운영 모드 주기적 확인 및 UI 업데이트
          });
        }
        // 5초 후 타이머 중지 (10회 체크)
        if (checkCount >= 10) {
          timer.cancel();
        }
      },
    );
  }

  // 명령어 응답 구독 (RobotMode() 응답 파싱)
  void _subscribeToCommandResponse() {
    _commandResponseSubscription = _tcpService.commandStream.listen((message) {
      if (mounted) {
        // RobotMode() 응답 파싱: "0,{7},RobotMode();"
        final robotModeMatch = RegExp(
          r'\{(\d+)\},RobotMode\(\)',
        ).firstMatch(message);
        if (robotModeMatch != null) {
          final modeNumber = int.tryParse(robotModeMatch.group(1) ?? '');
          if (modeNumber != null && modeNumber >= 1 && modeNumber <= 11) {
            final modeText = _getRobotModeText(modeNumber);
            setState(() {
              _robotMode = modeText;
              _ledColor = _getColorForRobotBoard(modeNumber);
              _updateBlinkingState(_robotMode);
              _isRobotEnabled = (modeNumber == 5 || modeNumber == 7);
              _isEmergencyStop = (modeNumber == 9);
              _hasControlSettingsProblem = _computeControlSettingsProblem();
            });
          }
        }
        // EnableRobot/DisableRobot 응답 파싱
        final upperMsg = message.toUpperCase();
        if (upperMsg.contains('ENABLEROBOT')) {
          setState(() {
            _isRobotEnabled = true;
            _hasControlSettingsProblem = _computeControlSettingsProblem();
          });
        } else if (upperMsg.contains('DISABLEROBOT')) {
          setState(() {
            _isRobotEnabled = false;
            _hasControlSettingsProblem = _computeControlSettingsProblem();
          });
        }
      }
    });
  }

  // 로봇 모드 번호를 텍스트로 변환
  String _getRobotModeText(int robotMode) {
    const robotModes = {
      1: "초기화",
      2: "브레이크 열림",
      3: "전원 끄기",
      4: "비활성화",
      5: "활성화",
      6: "직접교시 모드",
      7: "실행 모드",
      8: "싱글 모션",
      9: "에러 감지",
      10: "일시정지",
      11: "충돌 감지",
    };
    return robotModes[robotMode] ?? "알 수 없음";
  }

  // 연결 상태 구독 추가
  void _subscribeToConnectionStatus() {
    // 로봇 명령어 포트 연결 상태 구독
    _robotConnectionSubscription = _tcpService.robotConnectionStream.listen((
      isConnected,
    ) {
      if (mounted) {
        setState(() {
          _hasControlSettingsProblem = _computeControlSettingsProblem();
        });
      }
    });

    // 로봇 피드백 포트 연결 상태 구독
    _robotFeedbackConnectionSubscription = _tcpService
        .robotFeedbackConnectionStream
        .listen((isConnected) {
          if (mounted) {
            setState(() {
              _hasControlSettingsProblem = _computeControlSettingsProblem();
            });
          }
        });
  }

  void _subscribeToRobotFeedback() {
    _feedbackSubscription = _tcpService.robotFeedbackDataStream.listen((
      feedbackData,
    ) {
      if (mounted) {
        final modeText = feedbackData.robotModeText;
        final modeNumber = feedbackData.robotMode;
        // 로봇 보드 1-11만 업데이트, 그 외에는 이전 값 유지
        // RobotMode() 응답이 없을 때만 피드백 데이터로 업데이트
        // (RobotMode() 응답이 우선순위가 높음)
        if (modeNumber >= 1 && modeNumber <= 11 && modeText.isNotEmpty) {
          setState(() {
            _robotMode = modeText;
            _ledColor = _getColorForRobotBoard(modeNumber);
            _updateBlinkingState(_robotMode);
            _isRobotEnabled = (modeNumber == 5 || modeNumber == 7);
            _isEmergencyStop = (modeNumber == 9);
            _isScriptRunning = (modeNumber == 7);
            _hasControlSettingsProblem = _computeControlSettingsProblem();
          });
        }
      }
    });
  }

  // 스크립트 실행(실행 모드)일 때만 LED 깜박임
  void _updateBlinkingState(String mode) {
    final isScriptRunning = mode == "실행 모드";

    if (isScriptRunning) {
      if (_blinkTimer == null) {
        _isBlinking = true;
        _blinkTimer = Timer.periodic(const Duration(milliseconds: 800), (
          timer,
        ) {
          if (!mounted) return;
          setState(() {
            // 1.0 <-> 0.5 사이를 왕복
            _blinkOpacity = _blinkOpacity > 0.75 ? 0.5 : 1.0;
          });
        });
      }
    } else {
      _isBlinking = false;
      _blinkOpacity = 1.0;
      _blinkTimer?.cancel();
      _blinkTimer = null;
    }
  }

  // 로봇 보드 번호(1~11)에 따라 LED 색상 결정
  Color _getColorForRobotBoard(int robotMode) {
    switch (robotMode) {
      case 1: // 초기화
        return const Color(0xFF95A5A6); // 회색
      case 2: // 브레이크 열림
        return const Color(0xFF95A5A6); // 회색
      case 3: // 전원 끄기
        return const Color(0xFF95A5A6); // 회색
      case 4: // 비활성화
        return const Color(0xFF2196F3); // 파란색
      case 5: // 활성화
        return const Color(0xFF2ECC71); // 초록색
      case 6: // 직접교시 모드
        return const Color(0xFF9C27B0); // 보라색
      case 7: // 실행 모드
        return const Color(0xFF2ECC71); // 초록색 (스크립트 실행: 깜박임)
      case 8: // 싱글 모션
        return const Color(0xFF00BCD4); // 청록색
      case 9: // 에러 감지
        return const Color(0xFFE74C3C); // 빨간색
      case 10: // 일시정지
        return const Color(0xFFF39C12); // 주황색
      case 11: // 충돌 감지
        return const Color(0xFFFFC107); // 노란색
      default:
        return const Color(0xFF95A5A6); // 회색 (연결 중 등)
    }
  }

  // Bridge 연결 상태 구독
  void _subscribeToBridgeConnection() {
    _bridgeConnectionSubscription = BridgeService.instance.connectionStream
        .listen((isConnected) {
          if (mounted) {
            setState(() {
              _isBridgeConnected = isConnected;
            });
          }
        });
  }

  void _subscribeToRunningState() {
    _runningStateSubscription = _tcpService.runningStateStream.listen((
      isRunning,
    ) {
      if (mounted) {
        setState(() {
          _isRunning = isRunning;
        });
      }
    });
  }

  // 비전 감지 결과 구독
  void _subscribeToDetection() {
    _detectionSubscription = BridgeService.instance.detectionStream.listen((
      summary,
    ) {
      if (mounted) {
        setState(() {
          _detection = summary;
        });
      }
    });
  }

  // 매장명 구독
  void _subscribeToStoreName() {
    _storeNameSubscription = BridgeService.instance.storeNameStream.listen((
      name,
    ) {
      if (mounted) {
        setState(() {
          _storeName = name;
        });
      }
    });
  }

  // 비전 감지 상태 표시 위젯 (현재 미사용)
  Widget _buildDetectionStatus(double scale) {
    return const SizedBox.shrink();
  }

  Widget _buildLEDIndicator(double scale, Color ledColor) {
    return AnimatedOpacity(
      opacity: _isBlinking ? _blinkOpacity : 1.0,
      duration: const Duration(milliseconds: 250),
      child: Container(
        width: 35 * scale, // LED 크기 증가
        height: 35 * scale, // LED 크기 증가
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(
            colors: [
              ledColor,
              ledColor.withValues(alpha: 0.8),
              ledColor.withValues(alpha: 0.6),
            ],
            stops: const [0.0, 0.5, 1.0],
          ),
          boxShadow: [
            // 미묘한 발광 효과 (번짐 최소화)
            BoxShadow(
              color: ledColor.withValues(alpha: 0.3),
              blurRadius: 4 * scale,
              spreadRadius: 1 * scale,
            ),
            // 입체감을 주는 그림자
            BoxShadow(
              color: const Color(0xFF000000).withValues(alpha: 0.4),
              blurRadius: 3 * scale,
              offset: Offset(0, 2 * scale),
            ),
            // 내부 그림자 효과
            BoxShadow(
              color: const Color(0xFF000000).withValues(alpha: 0.2),
              blurRadius: 1 * scale,
              offset: Offset(0, 1 * scale),
            ),
          ],
        ),
        child: Stack(
          children: [
            // 상단 왼쪽 하이라이트
            Positioned(
              top: 7 * scale,
              left: 7 * scale,
              child: Container(
                width: 11 * scale, // 하이라이트 크기 비례 증가
                height: 11 * scale, // 하이라이트 크기 비례 증가
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: const Color(0xFFFFFFFF).withValues(alpha: 0.5),
                ),
              ),
            ),
            // 그라데이션 오버레이
            Container(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    const Color(0xFFFFFFFF).withValues(alpha: 0.3),
                    const Color(0x00000000),
                    const Color(0xFF000000).withValues(alpha: 0.1),
                  ],
                  stops: const [0.0, 0.5, 1.0],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _feedbackSubscription?.cancel();
    _robotConnectionSubscription?.cancel();
    _robotFeedbackConnectionSubscription?.cancel();
    _commandResponseSubscription?.cancel();
    _operatingModeSubscription?.cancel();
    _bridgeConnectionSubscription?.cancel();
    _runningStateSubscription?.cancel();
    _detectionSubscription?.cancel();
    _storeNameSubscription?.cancel();
    _operatingModeCheckTimer?.cancel();
    _blinkTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onPanStart: (_) {
        if (Platform.isWindows) windowManager.startDragging();
      },
      child: Container(
        height: 104 * widget.scale, // 120 * 0.87
        color: const Color(0xFF000000),
        padding: EdgeInsets.symmetric(
          horizontal: 17 * widget.scale, // 20 * 0.87
          vertical: 13 * widget.scale, // 15 * 0.87
        ),
        child: Row(
          children: [
            SizedBox(width: 10 * widget.scale), // 로고 왼쪽 마진
            // 교촌 로고
            Container(
              width: 261 * widget.scale,
              height: 86 * widget.scale,
              alignment: Alignment.centerLeft,
              child: FittedBox(
                fit: BoxFit.contain,
                alignment: Alignment.centerLeft,
                child: Text(
                  'COMPASS',
                  style: TextStyle(
                    color: const Color(0xFFFFFFFF),
                    fontSize: 50 * widget.scale,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0,
                    height: 1,
                  ),
                ),
              ),
            ),
            SizedBox(width: 20 * widget.scale),
            // 구분선
            Container(
              width: 2 * widget.scale,
              height: 60 * widget.scale,
              color: const Color(0xFFFFFFFF).withValues(alpha: 0.3),
            ),
            SizedBox(width: 20 * widget.scale),
            // 매장명
            Text(
              _storeName.isNotEmpty
                  ? _storeName
                  : BridgeService.instance.storeId,
              style: TextStyle(
                fontSize: 40 * widget.scale,
                fontWeight: FontWeight.bold,
                color: const Color(0xFFFFFFFF),
              ),
            ),
            if (_appVersion.isNotEmpty) ...[
              SizedBox(width: 12 * widget.scale),
              Padding(
                padding: EdgeInsets.only(top: 10 * widget.scale),
                child: Text(
                  _appVersion,
                  style: TextStyle(
                    fontSize: 22 * widget.scale,
                    fontWeight: FontWeight.w500,
                    color: const Color(0xFFFFFFFF).withValues(alpha: 0.6),
                  ),
                ),
              ),
            ],
            const Spacer(),
            // 제어설정 문제 표시 (LED 왼쪽)
            if (_hasControlSettingsProblem) ...[
              Icon(
                Icons.warning,
                color: const Color(0xFFFFD700), // 노란색 경고
                size: 30 * widget.scale,
              ),
              SizedBox(width: 5 * widget.scale),
              Text(
                '제어설정 확인',
                style: TextStyle(
                  fontSize: 28 * widget.scale,
                  fontWeight: FontWeight.bold,
                  color: const Color(0xFFFFD700),
                ),
              ),
              SizedBox(width: 20 * widget.scale),
              // 구분선
              Container(
                width: 2 * widget.scale,
                height: 60 * widget.scale,
                color: const Color(0xFFFFFFFF).withValues(alpha: 0.3),
              ),
              SizedBox(width: 20 * widget.scale),
            ],
            // 로봇 상태 LED
            _buildLEDIndicator(widget.scale, _ledColor),
            SizedBox(width: 13 * widget.scale),
            // 로봇 상태 텍스트
            Text(
              _robotMode,
              style: TextStyle(
                fontSize: 35 * widget.scale,
                fontWeight: FontWeight.bold,
                color: _ledColor, // LED와 동일한 색상
              ),
            ),
            SizedBox(width: 20 * widget.scale),
            // 구분선
            Container(
              width: 2 * widget.scale,
              height: 60 * widget.scale,
              color: const Color(0xFFFFFFFF).withValues(alpha: 0.3),
            ),
            SizedBox(width: 12 * widget.scale),
            // 동작 상태 (IS_RUNNING)
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: 12 * widget.scale,
                vertical: 6 * widget.scale,
              ),
              decoration: BoxDecoration(
                color: _isRunning
                    ? const Color(0xFFF39C12).withValues(alpha: 0.15)
                    : const Color(0xFF95A5A6).withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(6 * widget.scale),
                border: Border.all(
                  color: _isRunning
                      ? const Color(0xFFF39C12).withValues(alpha: 0.4)
                      : const Color(0xFF95A5A6).withValues(alpha: 0.4),
                  width: 1,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 10 * widget.scale,
                    height: 10 * widget.scale,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: _isRunning
                          ? const Color(0xFFF39C12)
                          : const Color(0xFF95A5A6),
                    ),
                  ),
                  SizedBox(width: 8 * widget.scale),
                  Text(
                    _isRunning ? '동작 중' : '대기',
                    style: TextStyle(
                      fontSize: 24 * widget.scale,
                      fontWeight: FontWeight.w600,
                      color: _isRunning
                          ? const Color(0xFFF39C12)
                          : const Color(0xFF95A5A6),
                    ),
                  ),
                  if (_tcpService.isProcessingQueue) ...[
                    SizedBox(width: 6 * widget.scale),
                    Container(
                      width: 10 * widget.scale,
                      height: 10 * widget.scale,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        color: Color(0xFFE74C3C),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            SizedBox(width: 20 * widget.scale),
            // 구분선
            Container(
              width: 2 * widget.scale,
              height: 60 * widget.scale,
              color: const Color(0xFFFFFFFF).withValues(alpha: 0.3),
            ),
            SizedBox(width: 20 * widget.scale),
            // 비전 감지 상태
            _buildDetectionStatus(widget.scale),
            if (_detection.hasDetections) SizedBox(width: 20 * widget.scale),
            if (_detection.hasDetections)
              Container(
                width: 2 * widget.scale,
                height: 60 * widget.scale,
                color: const Color(0xFFFFFFFF).withValues(alpha: 0.3),
              ),
            if (_detection.hasDetections) SizedBox(width: 20 * widget.scale),
            // A/S 정보 (심플한 디자인)
            Text(
              'A/S : 컴파스시스템 010-1991-1991',
              style: TextStyle(
                color: const Color(0xFFFFFFFF),
                fontSize: 35 * widget.scale,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
