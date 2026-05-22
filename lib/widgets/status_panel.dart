import 'dart:async';
import 'package:flutter/material.dart';
import 'chicken_menu_popup.dart';
import '../config/menu_config.dart';
import '../models/fryer_state.dart';
import '../models/basket_state.dart';
import '../models/complete_tray_state.dart';
import '../models/robot_feedback_data.dart';
import '../services/config_service.dart';
import '../services/sound_service.dart';
import '../services/tcp_service.dart';

class StatusPanel extends StatefulWidget {
  final double scale;
  final Function(MenuConfig)? onMenuSelected;
  final FryerState? manualFryerState;
  final bool isBasket1Empty;
  final bool isPreFryPopupDelayed; // 초벌 30초 메뉴 딜레이 중
  final bool isPreFryDelayDone; // 30초 딜레이 완료 (바스켓1 대기용)
  final List<String>? commandQueue; // 명령어 큐
  final VoidCallback? onCancelPreFryer; // 초벌 취소 콜백
  final List<BasketState> basketStates; // 바스켓 상태 목록
  final List<CompleteTrayState> completeTrayStates; // 완료 트레이 상태 목록
  final List<CompleteTrayState> completeHistoryStates;
  final Function(int trayIndex)? onClearTray; // 완료 트레이 수동 초기화 콜백

  const StatusPanel({
    super.key,
    required this.scale,
    this.onMenuSelected,
    this.manualFryerState,
    this.isBasket1Empty = true,
    this.isPreFryPopupDelayed = false,
    this.isPreFryDelayDone = false,
    this.commandQueue,
    this.onCancelPreFryer,
    this.basketStates = const [],
    this.completeTrayStates = const [],
    this.completeHistoryStates = const [],
    this.onClearTray,
  });

  @override
  State<StatusPanel> createState() => _StatusPanelState();
}

class _StatusPanelState extends State<StatusPanel>
    with SingleTickerProviderStateMixin {
  final TcpService _tcpService = TcpService.instance;
  late AnimationController _outputBlinkController;
  late Animation<double> _outputBlinkAnimation;

  void _showAlertPopup(BuildContext context, String title, String message) {
    showDialog(
      context: context,
      builder: (context) => Dialog(
        backgroundColor: Colors.transparent,
        child: Container(
          width: 800 * widget.scale,
          padding: EdgeInsets.all(40 * widget.scale),
          decoration: BoxDecoration(
            color: const Color(0xFFFFFFFF),
            borderRadius: BorderRadius.circular(30 * widget.scale),
            border: Border.all(
              color: const Color(0xFF000000),
              width: 3 * widget.scale,
            ),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFF000000).withValues(alpha: 0.25),
                blurRadius: 20 * widget.scale,
                spreadRadius: 5 * widget.scale,
                offset: Offset(0, 5 * widget.scale),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 60 * widget.scale,
                  fontWeight: FontWeight.bold,
                  color: const Color(0xFF000000),
                  letterSpacing: 2 * widget.scale,
                ),
              ),
              SizedBox(height: 10 * widget.scale),
              Container(
                height: 2 * widget.scale,
                color: const Color(0xFFE0E0E0),
              ),
              SizedBox(height: 30 * widget.scale),
              Text(
                message,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 42 * widget.scale,
                  fontWeight: FontWeight.w600,
                  color: const Color(0xFF333333),
                ),
              ),
              SizedBox(height: 40 * widget.scale),
              SizedBox(
                width: double.infinity,
                height: 90 * widget.scale,
                child: Container(
                  decoration: BoxDecoration(
                    color: const Color(0xFFFF9800),
                    borderRadius: BorderRadius.circular(25 * widget.scale),
                    border: Border.all(
                      color: const Color(0xFF000000),
                      width: 2 * widget.scale,
                    ),
                  ),
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      onTap: () => Navigator.of(context).pop(),
                      borderRadius: BorderRadius.circular(25 * widget.scale),
                      child: Center(
                        child: Text(
                          '확인',
                          style: TextStyle(
                            fontSize: 42 * widget.scale,
                            fontWeight: FontWeight.bold,
                            color: const Color(0xFFFFFFFF),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // 제어설정 및 실행모드 체크용
  bool _hasControlSettingsProblem = false;
  bool _isRunningMode = false; // 실행모드 (robotMode == 7)
  bool _isScriptRunning = false; // 스크립트 실행 상태 (programState == 1.0)
  StreamSubscription<RobotFeedbackData>? _feedbackSubscription;
  StreamSubscription<bool>? _robotConnectionSubscription;
  StreamSubscription<bool>? _robotFeedbackConnectionSubscription;

  // 1번 트레이 타이머/애니메이션
  Timer? _tray1BlinkTimer;
  Timer? _tray1SoundTimer;
  Timer? _tray1ElapsedTimer; // 경과 시간 업데이트 타이머
  bool _isTray1Blinking = false;
  double _tray1BlinkOpacity = 1.0;
  DateTime? _tray1LastProcessedCompletedTime; // 이미 처리한 completedTime 추적

  // 2번 트레이 타이머/애니메이션
  Timer? _tray2BlinkTimer;
  Timer? _tray2SoundTimer;
  Timer? _tray2ElapsedTimer; // 경과 시간 업데이트 타이머
  bool _isTray2Blinking = false;
  double _tray2BlinkOpacity = 1.0;
  DateTime? _tray2LastProcessedCompletedTime; // 이미 처리한 completedTime 추적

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
    // robotMode 체크 제거: 스크립트가 실행 중이면 로봇이 정상 동작 중
    return !_tcpService.isRobotConnected ||
        !_tcpService.isRobotFeedbackConnected ||
        !_isScriptRunning;
  }

  @override
  void initState() {
    super.initState();
    _subscribeToRobotFeedback();
    _subscribeToConnectionStatus();
    // 초기 상태 확인
    _hasControlSettingsProblem = _computeControlSettingsProblem();
    // 완료대기 꺼내기중 바스켓 번호 부드러운 깜빡임
    _outputBlinkController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 800),
    );
    _outputBlinkAnimation = Tween<double>(begin: 1.0, end: 0.2).animate(
      CurvedAnimation(parent: _outputBlinkController, curve: Curves.easeInOut),
    );
    _outputBlinkController.repeat(reverse: true);
  }

  void _subscribeToRobotFeedback() {
    _feedbackSubscription = _tcpService.robotFeedbackDataStream.listen((
      feedbackData,
    ) {
      if (mounted) {
        final modeNumber = feedbackData.robotMode;
        setState(() {
          _isRunningMode = (modeNumber == 7); // 실행모드 확인
          _isScriptRunning = feedbackData.isScriptRunning; // 스크립트 실행 상태 확인
          _hasControlSettingsProblem = _computeControlSettingsProblem();
        });
      }
    });
  }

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

  @override
  void didUpdateWidget(StatusPanel oldWidget) {
    super.didUpdateWidget(oldWidget);

    // 1번 완료 트레이 상태
    final tray1 = widget.completeTrayStates.isNotEmpty
        ? widget.completeTrayStates[0]
        : CompleteTrayState(trayNumber: 1);

    // 2번 완료 트레이 상태
    final tray2 = widget.completeTrayStates.length > 1
        ? widget.completeTrayStates[1]
        : CompleteTrayState(trayNumber: 2);

    // 1번 트레이: completedTime이 새로 설정되고 아직 처리 안 했으면 타이머 시작
    final tray1HasNewCompletedTime =
        tray1.completedTime != null &&
        tray1.completedTime != _tray1LastProcessedCompletedTime;

    if (tray1HasNewCompletedTime) {
      _tray1LastProcessedCompletedTime = tray1.completedTime;
      _isTray1Blinking = false;
      _tray1BlinkOpacity = 1.0;

      // 경과 시간 업데이트 타이머 시작 (1초마다)
      _tray1ElapsedTimer?.cancel();
      _tray1ElapsedTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!mounted) {
          timer.cancel();
          return;
        }
        setState(() {});
      });

      // 10초 후 빨간색 깜빡임 + 음성 시작
      _tray1BlinkTimer?.cancel();
      _tray1BlinkTimer = Timer(const Duration(seconds: 10), () {
        final currentTray1 = widget.completeTrayStates.isNotEmpty
            ? widget.completeTrayStates[0]
            : CompleteTrayState(trayNumber: 1);
        // 아직 비워지지 않았으면 (completedTime이 있으면) 알림 시작
        if (mounted && currentTray1.completedTime != null) {
          setState(() {
            _isTray1Blinking = true;
          });
          _startTray1BlinkAnimation();
          _startTray1SoundRepeat();
        }
      });
    }

    // 1번 트레이가 비어지면 (completedTime이 null이 되면) 타이머와 애니메이션 정리
    if (tray1.completedTime == null &&
        _tray1LastProcessedCompletedTime != null) {
      _tray1LastProcessedCompletedTime = null;
      _tray1BlinkTimer?.cancel();
      _tray1SoundTimer?.cancel();
      _tray1ElapsedTimer?.cancel();
      _tray1BlinkTimer = null;
      _tray1SoundTimer = null;
      _tray1ElapsedTimer = null;
      _isTray1Blinking = false;
      _tray1BlinkOpacity = 1.0;
    }

    // 2번 트레이: completedTime이 새로 설정되고 아직 처리 안 했으면 타이머 시작
    final tray2HasNewCompletedTime =
        tray2.completedTime != null &&
        tray2.completedTime != _tray2LastProcessedCompletedTime;

    if (tray2HasNewCompletedTime) {
      _tray2LastProcessedCompletedTime = tray2.completedTime;
      _isTray2Blinking = false;
      _tray2BlinkOpacity = 1.0;

      // 경과 시간 업데이트 타이머 시작 (1초마다)
      _tray2ElapsedTimer?.cancel();
      _tray2ElapsedTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!mounted) {
          timer.cancel();
          return;
        }
        setState(() {});
      });

      // 10초 후 빨간색 깜빡임 + 음성 시작
      _tray2BlinkTimer?.cancel();
      _tray2BlinkTimer = Timer(const Duration(seconds: 10), () {
        final currentTray2 = widget.completeTrayStates.length > 1
            ? widget.completeTrayStates[1]
            : CompleteTrayState(trayNumber: 2);
        // 아직 비워지지 않았으면 (completedTime이 있으면) 알림 시작
        if (mounted && currentTray2.completedTime != null) {
          setState(() {
            _isTray2Blinking = true;
          });
          _startTray2BlinkAnimation();
          _startTray2SoundRepeat();
        }
      });
    }

    // 2번 트레이가 비어지면 (completedTime이 null이 되면) 타이머와 애니메이션 정리
    if (tray2.completedTime == null &&
        _tray2LastProcessedCompletedTime != null) {
      _tray2LastProcessedCompletedTime = null;
      _tray2BlinkTimer?.cancel();
      _tray2SoundTimer?.cancel();
      _tray2ElapsedTimer?.cancel();
      _tray2BlinkTimer = null;
      _tray2SoundTimer = null;
      _tray2ElapsedTimer = null;
      _isTray2Blinking = false;
      _tray2BlinkOpacity = 1.0;
    }
  }

  // 1번 트레이 음성 반복 재생 (10초마다)
  void _startTray1SoundRepeat() {
    final currentTray1 = widget.completeTrayStates.isNotEmpty
        ? widget.completeTrayStates[0]
        : CompleteTrayState(trayNumber: 1);

    // completedTime이 null이면 (OUT_OFF 수신됨) 음성 정지
    if (!mounted || currentTray1.completedTime == null) {
      return;
    }

    // 음성 재생
    SoundService.instance.playSound('TRAY_1_REMOVE');

    // 10초 후 다시 재생 (반복)
    _tray1SoundTimer?.cancel();
    _tray1SoundTimer = Timer(const Duration(seconds: 10), () {
      _startTray1SoundRepeat();
    });
  }

  // 2번 트레이 음성 반복 재생 (10초마다)
  void _startTray2SoundRepeat() {
    final currentTray2 = widget.completeTrayStates.length > 1
        ? widget.completeTrayStates[1]
        : CompleteTrayState(trayNumber: 2);

    // completedTime이 null이면 (OUT_OFF 수신됨) 음성 정지
    if (!mounted || currentTray2.completedTime == null) {
      return;
    }

    // 음성 재생
    SoundService.instance.playSound('TRAY_2_REMOVE');

    // 10초 후 다시 재생 (반복)
    _tray2SoundTimer?.cancel();
    _tray2SoundTimer = Timer(const Duration(seconds: 10), () {
      _startTray2SoundRepeat();
    });
  }

  void _startTray1BlinkAnimation() {
    if (!_isTray1Blinking) return;

    _tray1BlinkTimer?.cancel();
    _tray1BlinkTimer = Timer.periodic(const Duration(milliseconds: 300), (
      timer,
    ) {
      if (!mounted || !_isTray1Blinking) {
        timer.cancel();
        return;
      }
      setState(() {
        // 빠르게 깜빡이도록 300ms, 투명도 0.2 ~ 1.0
        _tray1BlinkOpacity = _tray1BlinkOpacity > 0.6 ? 0.2 : 1.0;
      });
    });
  }

  void _startTray2BlinkAnimation() {
    if (!_isTray2Blinking) return;

    _tray2BlinkTimer?.cancel();
    _tray2BlinkTimer = Timer.periodic(const Duration(milliseconds: 300), (
      timer,
    ) {
      if (!mounted || !_isTray2Blinking) {
        timer.cancel();
        return;
      }
      setState(() {
        // 빠르게 깜빡이도록 300ms, 투명도 0.2 ~ 1.0
        _tray2BlinkOpacity = _tray2BlinkOpacity > 0.6 ? 0.2 : 1.0;
      });
    });
  }

  // 경과 시간 표시 위젯 (조리 바스켓 타이머와 동일한 스타일)
  Widget _buildElapsedTime(DateTime completedTime, double scale) {
    final now = DateTime.now();
    final elapsed = now.difference(completedTime);
    final totalSeconds = elapsed.inSeconds;
    final minutes = totalSeconds ~/ 60;
    final seconds = totalSeconds % 60;
    final elapsedText =
        '경과시간 : ${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';

    // 조리 바스켓 타이머와 동일한 스타일
    return Text(
      elapsedText,
      textAlign: TextAlign.right,
      style: TextStyle(
        fontSize: 43 * scale, // 조리 바스켓과 동일
        fontWeight: FontWeight.bold,
        color: const Color(0xFF000000),
      ),
      softWrap: false,
      overflow: TextOverflow.ellipsis,
    );
  }

  // 완료 트레이 수동 초기화 확인 다이얼로그
  void _showClearTrayDialog(
    BuildContext context,
    int trayIndex,
    String trayLabel,
    double scale,
  ) {
    final s = scale;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        alignment: Alignment.center,
        child: Container(
          width: 1000 * s,
          padding: EdgeInsets.all(60 * s),
          decoration: BoxDecoration(
            color: const Color(0xFFFFFFFF),
            borderRadius: BorderRadius.circular(30 * s),
            border: Border.all(color: const Color(0xFF000000), width: 3 * s),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFF000000).withValues(alpha: 0.25),
                blurRadius: 20 * s,
                spreadRadius: 5 * s,
                offset: Offset(0, 5 * s),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '$trayLabel 완료 트레이',
                style: TextStyle(
                  fontSize: 72 * s,
                  fontWeight: FontWeight.bold,
                  color: const Color(0xFF000000),
                  letterSpacing: 2 * s,
                ),
              ),
              SizedBox(height: 30 * s),
              Container(
                height: 2 * s,
                color: const Color(0xFFE0E0E0),
                margin: EdgeInsets.symmetric(vertical: 20 * s),
              ),
              Text(
                '트레이를 비우시겠습니까?',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 53 * s,
                  fontWeight: FontWeight.w500,
                  color: const Color(0xFF333333),
                ),
              ),
              SizedBox(height: 40 * s),
              Row(
                children: [
                  Expanded(
                    child: Container(
                      height: 110 * s,
                      decoration: BoxDecoration(
                        color: const Color(0xFFE0E0E0),
                        borderRadius: BorderRadius.circular(25 * s),
                        border: Border.all(
                          color: const Color(0xFF000000),
                          width: 2 * s,
                        ),
                      ),
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: () => Navigator.pop(ctx),
                          borderRadius: BorderRadius.circular(25 * s),
                          child: Center(
                            child: Text(
                              '취소',
                              style: TextStyle(
                                fontSize: 48 * s,
                                fontWeight: FontWeight.bold,
                                color: const Color(0xFF333333),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  SizedBox(width: 20 * s),
                  Expanded(
                    child: Container(
                      height: 110 * s,
                      decoration: BoxDecoration(
                        color: const Color(0xFFf59e0b),
                        borderRadius: BorderRadius.circular(25 * s),
                        border: Border.all(
                          color: const Color(0xFF000000),
                          width: 2 * s,
                        ),
                      ),
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: () {
                            Navigator.pop(ctx);
                            if (widget.onClearTray != null) {
                              widget.onClearTray!(trayIndex);
                            }
                          },
                          borderRadius: BorderRadius.circular(25 * s),
                          child: Center(
                            child: Text(
                              '비우기',
                              style: TextStyle(
                                fontSize: 48 * s,
                                fontWeight: FontWeight.bold,
                                color: const Color(0xFFFFFFFF),
                              ),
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
      ),
    );
  }

  @override
  void dispose() {
    _outputBlinkController.dispose();
    _tray1BlinkTimer?.cancel();
    _tray1SoundTimer?.cancel();
    _tray1ElapsedTimer?.cancel();
    _tray2BlinkTimer?.cancel();
    _tray2SoundTimer?.cancel();
    _tray2ElapsedTimer?.cancel();
    _feedbackSubscription?.cancel();
    _robotConnectionSubscription?.cancel();
    _robotFeedbackConnectionSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 조리 버튼 활성화 여부 (설정에서 토글)
    final isChickenButtonEnabled = ConfigService.isMenuButtonEnabled();

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: 40 * widget.scale, // 좌우 마진 조금 더 넓게
        vertical: 2 * widget.scale,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 왼쪽: 판교 본사점과 1 투입, 수동 조리 튀김기
          Expanded(
            flex: 5,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 1 투입 위쪽 마진
                SizedBox(height: 20 * widget.scale),
                // 1 투입
                _buildCircleNumberLabel(1, '투입', widget.scale),
                SizedBox(height: 20 * widget.scale), // 간격 늘리기 (2 → 10)
                // 메뉴 선택 버튼
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 조리 버튼
                    SizedBox(
                      height: 490 * widget.scale,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          // 조리 버튼
                          Container(
                            width: 600 * widget.scale,
                            height: 490 * widget.scale,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: isChickenButtonEnabled
                                    ? const [
                                        Color(0xFFFFFFFF),
                                        Color(0xFFE8E8E8),
                                        Color(0xFFCFCFCF),
                                      ]
                                    : const [
                                        Color(0xFFDADADA),
                                        Color(0xFFC4C4C4),
                                        Color(0xFFAFAFAF),
                                      ],
                              ),
                              borderRadius: BorderRadius.circular(
                                30 * widget.scale,
                              ),
                              border: Border.all(
                                color: isChickenButtonEnabled
                                    ? const Color(0xFF2B2B2B)
                                    : const Color(0xFF8A8A8A),
                                width: 2 * widget.scale,
                              ),
                              boxShadow: isChickenButtonEnabled
                                  ? [
                                      BoxShadow(
                                        color: const Color(
                                          0xFF000000,
                                        ).withValues(alpha: 0.28),
                                        blurRadius: 10 * widget.scale,
                                        offset: Offset(0, 8 * widget.scale),
                                      ),
                                      BoxShadow(
                                        color: const Color(
                                          0xFFFFFFFF,
                                        ).withValues(alpha: 0.9),
                                        blurRadius: 4 * widget.scale,
                                        offset: Offset(0, -3 * widget.scale),
                                      ),
                                    ]
                                  : null,
                            ),
                            child: Material(
                              color: const Color(0x00000000),
                              child: InkWell(
                                onTap: !isChickenButtonEnabled
                                    ? null
                                    : () {
                                        // 그립테스트 중이면 차단
                                        if (widget.basketStates.any(
                                          (b) => b.isCleaning,
                                        )) {
                                          _showAlertPopup(
                                            context,
                                            '그립테스트 중',
                                            '그립테스트 완료 후\n메뉴를 선택해주세요.',
                                          );
                                          return;
                                        }
                                        showDialog(
                                          context: context,
                                          builder: (context) =>
                                              ChickenMenuPopup(
                                                scale: widget.scale,
                                                onMenuSelected:
                                                    (MenuConfig menu) {
                                                      if (widget
                                                              .onMenuSelected !=
                                                          null) {
                                                        widget.onMenuSelected!(
                                                          menu,
                                                        );
                                                      }
                                                    },
                                              ),
                                        );
                                      },
                                borderRadius: BorderRadius.circular(
                                  30 * widget.scale,
                                ),
                                child: Center(
                                  child: Text(
                                    '조리',
                                    style: TextStyle(
                                      fontSize: 72 * widget.scale,
                                      fontWeight: FontWeight.w800,
                                      color: isChickenButtonEnabled
                                          ? Colors.black
                                          : const Color(
                                              0xFF757575,
                                            ), // 비활성화 시 회색 텍스트
                                      shadows: isChickenButtonEnabled
                                          ? [
                                              Shadow(
                                                color: Colors.white.withValues(
                                                  alpha: 0.85,
                                                ),
                                                offset: Offset(
                                                  0,
                                                  -1.5 * widget.scale,
                                                ),
                                              ),
                                              Shadow(
                                                color: Colors.black.withValues(
                                                  alpha: 0.18,
                                                ),
                                                offset: Offset(
                                                  0,
                                                  2 * widget.scale,
                                                ),
                                                blurRadius: 2 * widget.scale,
                                              ),
                                            ]
                                          : null,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          // 오른쪽: 완료 영역
          Expanded(
            flex: 4,
            child: Padding(
              padding: EdgeInsets.only(left: 40 * widget.scale),
              child: _buildCompleteArea(widget.scale),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCircleNumberLabel(int number, String text, double scale) {
    // '투입' 또는 '완료'일 경우 이미지 사용
    final useImage = text == '투입' || text == '완료';
    final imagePath = text == '투입'
        ? 'assets/images/투입.png'
        : 'assets/images/완료.png';

    return Row(
      children: [
        useImage
            ? Image.asset(
                imagePath,
                width: 70 * scale,
                height: 70 * scale,
                fit: BoxFit.contain,
                errorBuilder: (context, error, stackTrace) {
                  // 이미지가 없을 경우 기존 숫자 표시
                  return Container(
                    width: 70 * scale,
                    height: 70 * scale,
                    decoration: BoxDecoration(
                      color: const Color(0xFFF5D44C),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: const Color(0xFF000000),
                        width: 1,
                      ),
                    ),
                    child: Center(
                      child: Text(
                        number.toString(),
                        style: TextStyle(
                          fontSize: 14 * scale,
                          fontWeight: FontWeight.bold,
                          color: const Color(0xFF000000),
                        ),
                      ),
                    ),
                  );
                },
              )
            : Container(
                width: 26 * scale,
                height: 26 * scale,
                decoration: BoxDecoration(
                  color: const Color(0xFFF5D44C),
                  shape: BoxShape.circle,
                  border: Border.all(color: const Color(0xFF000000), width: 1),
                ),
                child: Center(
                  child: Text(
                    number.toString(),
                    style: TextStyle(
                      fontSize: 16 * scale,
                      fontWeight: FontWeight.bold,
                      color: const Color(0xFF000000),
                    ),
                  ),
                ),
              ),
        SizedBox(width: 10 * scale),
        Text(
          text,
          style: TextStyle(
            fontSize: 50 * scale,
            fontWeight: FontWeight.bold,
            color: const Color(0xFF000000),
          ),
        ),
      ],
    );
  }

  Widget _buildCompleteArea(double scale) {
    final historyItems = widget.completeHistoryStates
        .where((item) => item.menu != null && item.completedTime != null)
        .toList();

    // 동적 바스켓 대기 상태 계산 - 우선순위 정렬:
    // 1. 꺼내고 있는 것 (isOutputting) 제일 앞에
    // 2. 큐에 OUTPUT/E_OUTPUT이 있는 바스켓 → 큐 순서대로
    // 3. 나머지: 오버쿡 시간 많은 것 → 남은시간 적은 것

    // MOVE 명령어가 큐에 있는지 확인 (1번 바스켓이 이동할 수 있음)
    final hasMoveCommand =
        widget.commandQueue?.any(
          (cmd) => cmd.toUpperCase().startsWith('MOVE_'),
        ) ??
        false;
    // E_OUTPUT_0이 있으면 1번 바스켓에서 직접 배출됨
    final hasEmergencyOutput0 =
        widget.commandQueue?.any((cmd) {
          final upperCmd = cmd.toUpperCase();
          return upperCmd == 'E_OUTPUT_0';
        }) ??
        false;

    // 1번 바스켓 정보 (이동 중일 때 타이머 비교용)
    final basket1 = widget.basketStates.isNotEmpty
        ? widget.basketStates[0]
        : null;

    final waitingBaskets =
        widget.basketStates.where((b) {
          // 꺼내고 있거나, 조리 중이거나, 흔들기 중이거나, 오버쿡 중이거나 포함
          // 1번 바스켓 이동중(MOTION_START~MOTION_END)에도 →?번 표시 유지
          // isArrivingSoon 제외: 타겟 바스켓은 MOTION_END 후 isCooking으로 자연 등장
          final isWaitingCondition =
              b.isOutputting ||
              (b.isCooking && b.cookRemainingTime > 0) ||
              b.isShaking || // 흔들기 중인 바스켓도 포함
              b.isOvercooking || // 오버쿡 중인 바스켓도 포함 (0초 포함)
              (b.basketNumber == 1 &&
                  b.isMoving &&
                  b.pendingMoveTo != null); // 이동중 (MOTION_END에서 사라짐)

          if (!isWaitingCondition) return false;

          // 1번 바스켓인 경우: MOVE 명령어가 있고 E_OUTPUT_0이 없으면 제외
          // (이동할 예정이므로 완료 바스켓에서 직접 배출되지 않음)
          // 단, 이동중(isMoving)이면 →?번 표시를 위해 유지
          if (b.basketNumber == 1 &&
              hasMoveCommand &&
              !hasEmergencyOutput0 &&
              !b.isMoving) {
            return false;
          }

          return true;
        }).toList()..sort((a, b) {
          // 1순위: 꺼내고 있는 것 우선
          if (a.isOutputting && !b.isOutputting) return -1;
          if (!a.isOutputting && b.isOutputting) return 1;

          // 2순위: 큐에 OUTPUT/E_OUTPUT이 있는 바스켓 → 큐 순서대로
          final queue = widget.commandQueue ?? [];
          final aIdx = a.basketNumber - 1;
          final bIdx = b.basketNumber - 1;
          final aQueuePos = queue.indexWhere((cmd) {
            final u = cmd.toUpperCase();
            return (u == 'OUTPUT_$aIdx' || u == 'E_OUTPUT_$aIdx');
          });
          final bQueuePos = queue.indexWhere((cmd) {
            final u = cmd.toUpperCase();
            return (u == 'OUTPUT_$bIdx' || u == 'E_OUTPUT_$bIdx');
          });
          final aInQueue = aQueuePos >= 0;
          final bInQueue = bQueuePos >= 0;
          if (aInQueue && !bInQueue) return -1;
          if (!aInQueue && bInQueue) return 1;
          if (aInQueue && bInQueue) return aQueuePos.compareTo(bQueuePos);

          // 3순위: 오버쿡 시간이 많은 것 우선 (내림차순)
          final aOvercookTime = a.isArrivingSoon && basket1 != null
              ? basket1.overcookTime
              : a.overcookTime;
          final bOvercookTime = b.isArrivingSoon && basket1 != null
              ? basket1.overcookTime
              : b.overcookTime;
          if (aOvercookTime != bOvercookTime) {
            return bOvercookTime.compareTo(aOvercookTime);
          }

          // 4순위: 조리 타이머가 적게 남은 것 우선 (오름차순)
          final aCookRemainingTime = a.isArrivingSoon && basket1 != null
              ? basket1.cookRemainingTime
              : a.cookRemainingTime;
          final bCookRemainingTime = b.isArrivingSoon && basket1 != null
              ? basket1.cookRemainingTime
              : b.cookRemainingTime;
          return aCookRemainingTime.compareTo(bCookRemainingTime);
        });
    // 도착 예정/대기 바스켓 목록 (표시용)
    final waitingBasketNumbers = waitingBaskets
        .map((b) => b.basketNumber)
        .toList();

    // 트레이 박스/대기 영역 높이
    // - 완료 트레이 높이: 310 * scale
    // - 완료 대기 상태 높이: 160 * scale
    final historyHeight = 310 * scale;
    final traySpacing = 20 * scale;
    final waitingHeight = 160 * scale;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // 투입과 높이 맞추기 위한 상단 마진
        SizedBox(height: 20 * scale),
        // 완료 헤더 (투입과 조리처럼 3 동그라미)
        _buildCircleNumberLabel(3, '완료', scale),
        SizedBox(height: 20 * scale), // 투입 섹션과 동일한 간격
        Container(
          width: double.infinity,
          height: historyHeight,
          padding: EdgeInsets.all(12 * scale),
          decoration: BoxDecoration(
            color: const Color(0xFFFFF8E1),
            borderRadius: BorderRadius.circular(30 * scale),
            border: Border.all(color: const Color(0xFF000000), width: 1),
          ),
          child: historyItems.isEmpty
              ? Center(
                  child: Text(
                    '완료 이력 : 없음',
                    style: TextStyle(
                      fontSize: 42 * scale,
                      fontWeight: FontWeight.bold,
                      color: const Color(0xFF999999),
                    ),
                  ),
                )
              : ListView.separated(
                  padding: EdgeInsets.zero,
                  itemCount: historyItems.length,
                  separatorBuilder: (context, index) =>
                      SizedBox(height: 8 * scale),
                  itemBuilder: (context, index) {
                    final item = historyItems[index];
                    return _buildCompleteHistoryRow(item, index + 1, scale);
                  },
                ),
        ),
        SizedBox(height: traySpacing),
        // 완료 대기 상태 (이전 스타일)
        Container(
          width: double.infinity,
          height: waitingHeight,
          padding: EdgeInsets.all(10 * scale),
          decoration: BoxDecoration(
            color: const Color(0xFFE5E5E5),
            borderRadius: BorderRadius.circular(30 * scale),
            border: Border.all(color: const Color(0xFF000000), width: 1),
          ),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: EdgeInsets.all(10 * scale),
              child: waitingBasketNumbers.isEmpty
                  ? Text(
                      '완료 대기 : 없음',
                      style: TextStyle(
                        fontSize: 42 * scale,
                        fontWeight: FontWeight.bold,
                        color: const Color(0xFF999999),
                      ),
                    )
                  : Row(
                      children: [
                        Text(
                          '완료 대기 : ',
                          style: TextStyle(
                            fontSize: 42 * scale,
                            fontWeight: FontWeight.bold,
                            color: const Color(0xFF000000),
                          ),
                        ),
                        for (int i = 0; i < waitingBaskets.length; i++) ...[
                          if (i != 0)
                            Text(
                              ' → ',
                              style: TextStyle(
                                fontSize: 42 * scale,
                                fontWeight: FontWeight.bold,
                                color: const Color(0xFF000000),
                              ),
                            ),
                          if (waitingBaskets[i].isOutputting)
                            AnimatedBuilder(
                              animation: _outputBlinkAnimation,
                              builder: (context, child) => Opacity(
                                opacity: _outputBlinkAnimation.value,
                                child: child,
                              ),
                              child: Text(
                                '${waitingBaskets[i].basketNumber}번',
                                style: TextStyle(
                                  fontSize: 53 * scale,
                                  fontWeight: FontWeight.bold,
                                  color: _getWaitingBasketColor(
                                    waitingBaskets[i],
                                  ),
                                ),
                              ),
                            )
                          else
                            Text(
                              '${waitingBaskets[i].basketNumber}번',
                              style: TextStyle(
                                fontSize: 53 * scale,
                                fontWeight: FontWeight.bold,
                                color: _getWaitingBasketColor(
                                  waitingBaskets[i],
                                ),
                              ),
                            ),
                          if (waitingBaskets[i].basketNumber == 1 &&
                              waitingBaskets[i].pendingMoveTo != null)
                            Text(
                              '(→${waitingBaskets[i].pendingMoveTo}번)',
                              style: TextStyle(
                                fontSize: 38 * scale,
                                color: const Color(0xFF3498DB),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                        ],
                      ],
                    ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildCompleteHistoryRow(
    CompleteTrayState item,
    int displayIndex,
    double scale,
  ) {
    final completedTime = item.completedTime;
    final timeText = completedTime == null
        ? ''
        : '${completedTime.hour.toString().padLeft(2, '0')}:'
              '${completedTime.minute.toString().padLeft(2, '0')}:'
              '${completedTime.second.toString().padLeft(2, '0')}';

    return Container(
      height: 66 * scale,
      padding: EdgeInsets.symmetric(horizontal: 16 * scale),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFFFF),
        borderRadius: BorderRadius.circular(14 * scale),
        border: Border.all(color: const Color(0xFFE0E0E0), width: 1),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 62 * scale,
            child: Text(
              '$displayIndex',
              style: TextStyle(
                fontSize: 30 * scale,
                fontWeight: FontWeight.w800,
                color: const Color(0xFF555555),
              ),
            ),
          ),
          Expanded(
            child: Text(
              item.menu?.displayName ?? '',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 34 * scale,
                fontWeight: FontWeight.bold,
                color: const Color(0xFF000000),
              ),
            ),
          ),
          SizedBox(width: 10 * scale),
          _buildWaitingBadge(
            scale,
            '흔들기',
            isCompleted: item.hasShakingCompleted,
            isActive: false,
          ),
          SizedBox(width: 16 * scale),
          Text(
            timeText,
            style: TextStyle(
              fontSize: 30 * scale,
              fontWeight: FontWeight.w700,
              color: const Color(0xFF666666),
            ),
          ),
        ],
      ),
    );
  }

  // 완료 대기 흔/성 배지
  Widget _buildWaitingBadge(
    double scale,
    String label, {
    required bool isCompleted,
    required bool isActive,
  }) {
    final Color color = isCompleted
        ? const Color(0xFF2E7D32)
        : isActive
        ? const Color(0xFF1565C0)
        : const Color(0xFF9E9E9E);
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 8 * scale, vertical: 3 * scale),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isCompleted || isActive ? 0.15 : 0.10),
        borderRadius: BorderRadius.circular(6 * scale),
        border: Border.all(
          color: isCompleted || isActive ? color : const Color(0xFFBDBDBD),
          width: 1.5,
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 24 * scale,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }

  // 완료 대기 바스켓 색상: 꺼내기 중=빨강, 조리 80% 이상=주황, 나머지=검정
  Color _getWaitingBasketColor(BasketState basket) {
    if (basket.isOutputting) {
      return const Color(0xFFE74C3C); // 빨간색
    }
    if (basket.isOvercooking) {
      return const Color(0xFFE74C3C); // 오버쿡도 빨간색
    }
    final menu = basket.selectedMenu;
    if (menu != null && menu.cookTime > 0) {
      final elapsed = menu.cookTime - basket.cookRemainingTime;
      final progress = elapsed / menu.cookTime;
      if (progress >= 0.8) {
        return const Color(0xFFE65100); // 진한 주황색 (80% 이상)
      }
    }
    return const Color(0xFF000000); // 검정
  }
}
